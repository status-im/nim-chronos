#
#          Chronos Asynchronous TLS Stream
#             (c) Copyright 2019-Present
#         Status Research & Development GmbH
#
#              Licensed under either of
#  Apache License, version 2.0, (LICENSE-APACHEv2)
#              MIT license (LICENSE-MIT)

## BoringSSL TLS backend. Stream integration is not yet available.

{.push raises: [].}

import pkg/boringssl
import ../asyncstream

export asyncstream

type
  TLSStreamError* = object of AsyncStreamError
  TLSStreamProtocolError* = object of TLSStreamError
    errCode*: int

  PEMElement* = object
    name*: string
    data*: seq[byte]

  TLSPrivateKeyObj = object
    handle: ptr EVP_PKEY

  TLSPrivateKey* = ref TLSPrivateKeyObj

  TLSCertificateObj = object
    handles: seq[ptr X509]

  TLSCertificate* = ref TLSCertificateObj

proc `=destroy`(key: var TLSPrivateKeyObj) =
  EVP_PKEY_free(key.handle)

proc `=destroy`(cert: var TLSCertificateObj) =
  for handle in cert.handles:
    X509_free(handle)
  `=destroy`(cert.handles)

proc protocolError(message: string): ref TLSStreamProtocolError =
  let code = ERR_peek_last_error()
  var detail: array[256, char]
  discard ERR_error_string_n(code, cast[cstring](addr detail[0]), detail.len.csize_t)
  ERR_clear_error()
  result = newException(
    TLSStreamProtocolError, message & ": " & $cast[cstring](addr detail[0])
  )
  result.errCode = int(code)

proc pemDecode*(
    data: openArray[char]
): seq[PEMElement] {.raises: [TLSStreamProtocolError].} =
  if data.len == 0:
    raise newException(TLSStreamProtocolError, "Empty PEM message")
  ERR_clear_error()
  let bio = BIO_new_mem_buf(unsafeAddr data[0], data.len.ossl_ssize_t)
  if bio == nil:
    raise protocolError("Could not allocate PEM decoder")
  defer:
    discard BIO_free(bio)

  while BIO_pending(bio) > 0:
    # PEM_read_bio reports an error for trailing whitespace, even after a valid block.
    var remaining: ptr uint8
    var length: csize_t
    if BIO_mem_contents(bio, addr remaining, addr length) != 1:
      raise protocolError("Could not read PEM data")
    let bytes = cast[ptr UncheckedArray[byte]](remaining)
    var whitespace = true
    for i in 0 ..< int(length):
      if char(bytes[i]) notin {' ', '\t', '\r', '\n'}:
        whitespace = false
        break
    if whitespace:
      break

    var
      name, header: cstring
      decoded: ptr uint8
      decodedLen: clong
    let status =
      PEM_read_bio(bio, addr name, addr header, addr decoded, addr decodedLen)
    defer:
      OPENSSL_free(name)
      OPENSSL_free(header)
      OPENSSL_free(decoded)
    if status != 1:
      raise protocolError("Invalid PEM encoding")
    var item = PEMElement(name: $name, data: newSeq[byte](int(decodedLen)))
    if decodedLen > 0:
      copyMem(addr item.data[0], decoded, int(decodedLen))
    result.add(move(item))

  if result.len == 0:
    raise newException(TLSStreamProtocolError, "Could not find any PEM objects")

proc init*(
    T: typedesc[TLSPrivateKey], data: openArray[byte]
): TLSPrivateKey {.raises: [TLSStreamProtocolError].} =
  if data.len == 0:
    raise newException(TLSStreamProtocolError, "Incorrect private key")
  ERR_clear_error()
  var cursor = cast[ptr uint8](unsafeAddr data[0])
  let handle = d2i_AutoPrivateKey(nil, addr cursor, data.len.clong)
  if handle == nil:
    raise protocolError("Could not decode private key")
  TLSPrivateKey(handle: handle)

proc init*(
    T: typedesc[TLSPrivateKey], data: openArray[char]
): TLSPrivateKey {.raises: [TLSStreamProtocolError].} =
  for item in pemDecode(data):
    if item.name == "PRIVATE KEY":
      return TLSPrivateKey.init(item.data)
  raise newException(TLSStreamProtocolError, "Could not find private key")

proc init*(
    T: typedesc[TLSCertificate], data: openArray[char]
): TLSCertificate {.raises: [TLSStreamProtocolError].} =
  result = TLSCertificate()
  for item in pemDecode(data):
    if item.name == "CERTIFICATE" and item.data.len > 0:
      ERR_clear_error()
      var cursor = cast[ptr uint8](unsafeAddr item.data[0])
      let handle = d2i_X509(nil, addr cursor, item.data.len.clong)
      if handle == nil:
        raise protocolError("Could not decode certificate")
      result.handles.add(handle)
  if result.handles.len == 0:
    raise newException(TLSStreamProtocolError, "Could not find any certificates")

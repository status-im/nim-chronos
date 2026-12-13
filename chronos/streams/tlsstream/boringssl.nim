#
#          Chronos Asynchronous TLS Stream
#             (c) Copyright 2019-Present
#         Status Research & Development GmbH
#
#              Licensed under either of
#  Apache License, version 2.0, (LICENSE-APACHEv2)
#              MIT license (LICENSE-MIT)

## BoringSSL TLS backend. Application-data I/O is not yet available.

{.push raises: [].}

import pkg/boringssl
import ../asyncstream

export asyncstream

type
  TLSStreamError* = object of AsyncStreamError
  TLSStreamInitError* = object of TLSStreamError
  TLSStreamHandshakeError* = object of TLSStreamError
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

  TLSVersion* {.pure.} = enum
    TLS12 = 0x0303
    TLS13 = 0x0304

  TrustAnchorStoreObj = object
    handle: ptr X509_STORE

  TrustAnchorStore* = ref TrustAnchorStoreObj

  TLSConnectionObj = object
    handle: ptr SSL

  TLSAsyncStream* = ref object
    connection: TLSConnectionObj
    rsource: AsyncStreamReader
    wsource: AsyncStreamWriter
    handshakeLock: AsyncLock
    handshaked*: bool
    error: ref AsyncStreamError

proc `=destroy`(store: var TrustAnchorStoreObj) =
  X509_STORE_free(store.handle)

proc `=destroy`(connection: var TLSConnectionObj) =
  SSL_free(connection.handle)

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

proc init*(
    T: typedesc[TrustAnchorStore], data: openArray[char]
): TrustAnchorStore {.raises: [TLSStreamProtocolError].} =
  ## Load explicit trust anchors from PEM certificates.
  let certificates = TLSCertificate.init(data)
  ERR_clear_error()
  result = TrustAnchorStore(handle: X509_STORE_new())
  if result.handle == nil:
    raise protocolError("Could not allocate trust store")
  for certificate in certificates.handles:
    if X509_STORE_add_cert(result.handle, certificate) != 1:
      raise protocolError("Could not add trust anchor")

proc newTLSStream(
    rsource: AsyncStreamReader,
    wsource: AsyncStreamWriter,
    server: bool,
    serverName: string,
    trustAnchors: TrustAnchorStore,
    privateKey: TLSPrivateKey,
    certificate: TLSCertificate,
    minVersion, maxVersion: TLSVersion,
): TLSAsyncStream {.raises: [TLSStreamInitError].} =
  if minVersion > maxVersion:
    raise newException(TLSStreamInitError, "Invalid TLS version range")
  if server and (
    privateKey == nil or privateKey.handle == nil or certificate == nil or
    certificate.handles.len == 0
  ):
    raise newException(TLSStreamInitError, "Server credentials are required")
  if not server and (
    trustAnchors == nil or trustAnchors.handle == nil or serverName.len == 0 or
    '\0' in serverName
  ):
    raise newException(TLSStreamInitError, "Trust anchors and server name are required")
  ERR_clear_error()
  let context = SSL_CTX_new(TLS_method())
  if context == nil:
    raise newException(TLSStreamInitError, "Could not allocate TLS context")
  defer:
    SSL_CTX_free(context)
  template requireSuccess(operation: untyped) =
    if operation != 1:
      raise
        newException(TLSStreamInitError, protocolError("TLS initialization failed").msg)

  requireSuccess SSL_CTX_set_min_proto_version(context, uint16(minVersion))
  requireSuccess SSL_CTX_set_max_proto_version(context, uint16(maxVersion))
  if server:
    requireSuccess SSL_CTX_use_certificate(context, certificate.handles[0])
    requireSuccess SSL_CTX_use_PrivateKey(context, privateKey.handle)
    requireSuccess SSL_CTX_check_private_key(context)
    for i in 1 ..< certificate.handles.len:
      requireSuccess SSL_CTX_add1_chain_cert(context, certificate.handles[i])
  else:
    requireSuccess X509_STORE_up_ref(trustAnchors.handle)
    SSL_CTX_set_cert_store(context, trustAnchors.handle)
    SSL_CTX_set_verify(context, SSL_VERIFY_PEER, nil)

  result =
    TLSAsyncStream(rsource: rsource, wsource: wsource, handshakeLock: newAsyncLock())
  result.connection.handle = SSL_new(context)
  if result.connection.handle == nil:
    raise newException(TLSStreamInitError, "Could not allocate TLS connection")
  let incoming = BIO_new(BIO_s_mem())
  let outgoing = BIO_new(BIO_s_mem())
  if incoming == nil or outgoing == nil:
    discard BIO_free(incoming)
    discard BIO_free(outgoing)
    raise newException(TLSStreamInitError, "Could not allocate TLS buffers")
  discard BIO_set_mem_eof_return(incoming, -1)
  SSL_set_bio(result.connection.handle, incoming, outgoing)
  if server:
    SSL_set_accept_state(result.connection.handle)
  else:
    requireSuccess SSL_set_tlsext_host_name(
      result.connection.handle, serverName.cstring
    )
    requireSuccess X509_VERIFY_PARAM_set1_host(
      SSL_get0_param(result.connection.handle),
      serverName.cstring,
      serverName.len.csize_t,
    )
    SSL_set_connect_state(result.connection.handle)

proc newTLSClientAsyncStream*(
    rsource: AsyncStreamReader,
    wsource: AsyncStreamWriter,
    serverName: string,
    trustAnchors: TrustAnchorStore,
    minVersion = TLSVersion.TLS12,
    maxVersion = TLSVersion.TLS13,
): TLSAsyncStream {.raises: [TLSStreamInitError].} =
  ## Create a client with explicit trust anchors and mandatory peer verification.
  newTLSStream(
    rsource, wsource, false, serverName, trustAnchors, nil, nil, minVersion, maxVersion
  )

proc newTLSServerAsyncStream*(
    rsource: AsyncStreamReader,
    wsource: AsyncStreamWriter,
    privateKey: TLSPrivateKey,
    certificate: TLSCertificate,
    minVersion = TLSVersion.TLS12,
    maxVersion = TLSVersion.TLS13,
): TLSAsyncStream {.raises: [TLSStreamInitError].} =
  newTLSStream(
    rsource, wsource, true, "", nil, privateKey, certificate, minVersion, maxVersion
  )

proc handshake*(
    stream: TLSAsyncStream
) {.async: (raises: [CancelledError, AsyncStreamError]).} =
  ## Complete the handshake over the underlying asynchronous streams.
  await stream.handshakeLock.acquire()
  defer:
    stream.handshakeLock.release2()
  if stream.error != nil:
    raise stream.error
  if stream.handshaked:
    return

  try:
    var buffer: array[16384, byte]
    while true:
      ERR_clear_error()
      let status = SSL_do_handshake(stream.connection.handle)
      let error =
        if status == 1:
          SSL_ERROR_NONE
        else:
          SSL_get_error(stream.connection.handle, status)
      if error notin [SSL_ERROR_NONE, SSL_ERROR_WANT_READ, SSL_ERROR_WANT_WRITE]:
        raise newException(
          TLSStreamHandshakeError, protocolError("TLS handshake failed").msg
        )
      let outgoing = SSL_get_wbio(stream.connection.handle)
      while BIO_pending(outgoing) > 0:
        let count = BIO_read(outgoing, addr buffer[0], buffer.len.cint)
        if count <= 0:
          raise newException(TLSStreamHandshakeError, "Could not drain TLS output")
        await stream.wsource.write(addr buffer[0], int(count))
      if status == 1:
        stream.handshaked = true
        return
      if error == SSL_ERROR_WANT_READ:
        let count = await stream.rsource.readOnce(addr buffer[0], buffer.len)
        if count == 0:
          raise newException(TLSStreamHandshakeError, "EOF during TLS handshake")
        if BIO_write(SSL_get_rbio(stream.connection.handle), addr buffer[0], count.cint) !=
            count.cint:
          raise newException(TLSStreamHandshakeError, "Could not buffer TLS input")
  except CancelledError as exc:
    stream.error = newException(TLSStreamHandshakeError, "TLS handshake cancelled")
    raise exc
  except AsyncStreamError as exc:
    stream.error = exc
    raise exc

proc getNegotiatedVersion*(stream: TLSAsyncStream): TLSVersion =
  ## Return the negotiated TLS version after a successful handshake.
  doAssert stream.handshaked
  TLSVersion(SSL_version(stream.connection.handle))

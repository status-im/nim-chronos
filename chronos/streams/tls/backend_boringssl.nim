#
#          Chronos Asynchronous TLS Stream
#             (c) Copyright 2026-Present
#         Status Research & Development GmbH
#
#              Licensed under either of
#  Apache License, version 2.0, (LICENSE-APACHEv2)
#              MIT license (LICENSE-MIT)

## TLS stream on top of BoringSSL
## <https://boringssl.googlesource.com/boringssl>, through the `boringssl`
## package. It is the default TLS backend on Nim 2.0 and newer.
##
## It offers the TLS stream API of chronos, including
## `TrustAnchorStore.new(pem)`, the `trustAnchors` parameter of the server,
## `getNegotiatedVersion`, `getPeerCertificates`, `TLSVersion.TLS13`, and
## `shutdownWait`.
##
## `finish()` and `closeWait()` send nothing, and a transport that ends
## without `close_notify` is a normal end of stream. `shutdownWait` sends
## `close_notify`. On TLS 1.3 each side closes its own direction.

{.push raises: [].}

import std/algorithm
import stew/ptrops
import boringssl
import ../../[asyncloop, asyncsync, config]
import ../asyncstream, ../../transports/stream
import ./common as tlscommon

export asyncloop, asyncsync, asyncstream, tlscommon

const
  TLSStreamTrackerName* = "tls.stream"
  TLSSessionCacheBufferSize* = chronosTLSSessionCacheBufferSize
  MozillaRootsPem = staticRead("cacert.pem")
    ## Mozilla's public roots, compiled in from curl's ``cacert.pem``
    ## (Mozilla Public License 2.0).
  MaxPlaintext = 16384
    ## Application bytes given to BoringSSL per call: one TLS record. It
    ## bounds what waits in memory for the transport.
  SessionIdContext = "chronos"

type
  TLSVersion* {.pure.} = enum
    TLS10 = 0x0301, TLS11 = 0x0302, TLS12 = 0x0303, TLS13 = 0x0304

  TLSStreamKind {.pure.} = enum
    Client, Server

  # Each BoringSSL handle sits in a non-copyable value owner with a destructor
  # instead of a ref finalizer. Under ORC, a finalizer replaces the compiler's
  # destructor for the enclosing ref object, which would leak its Nim fields.

  PrivateKeyHandle = object
    pkey: ptr EVP_PKEY

  CertStackHandle = object
    certs: ptr OPENSSL_STACK

  TrustAnchorHandle = object
    store: ptr X509_STORE
    certs: ptr OPENSSL_STACK

  SessionCacheHandle = object
    ctx: ptr SSL_CTX

  StreamHandle = object
    ctx: ptr SSL_CTX
    ssl: ptr SSL
    rbio, wbio: ptr BIO
      # Owned by `ssl`. Bytes from the network go into `rbio`, bytes for the
      # network come out of `wbio`.

  TLSPrivateKey* = ref object
    handle: PrivateKeyHandle

  TLSCertificate* = ref object
    handle: CertStackHandle
      # A stack of `X509`, the leaf first

  TrustAnchorStore* = ref object
    handle: TrustAnchorHandle
      # `store` holds the anchors; `certs` holds the same certificates as a
      # stack of `X509` so a server sends their names when asking for a client
      # certificate.
    digest: array[32, byte]
      # SHA-256 over the certificates in the store, used to partition server
      # session resumption by client-certificate policy.

  TLSSessionCache* = ref object
    handle: SessionCacheHandle
      # Server streams created with this cache share this context, and with
      # it BoringSSL's session cache and ticket keys.

  TLSStreamWriter* = ref object of AsyncStreamWriter
    stream*: TLSAsyncStream
    lock: AsyncLock
      # Lock needed to order writes as they are sent to the next layer

  TLSStreamReader* = ref object of AsyncStreamReader
    stream*: TLSAsyncStream

  TLSAsyncStream* = ref object of RootRef
    kind*: TLSStreamKind
    reader*: TLSStreamReader
    writer*: TLSStreamWriter
    handshaked*: bool
    negotiated: bool
      # `SSL_do_handshake` has succeeded, though its last flight may still be
      # flushing to the transport. `handshaked` is set only after that flush
      # is confirmed.
    handle: StreamHandle
    inbuf: seq[byte]
      # Target of the transport read in flight
    outbuf: seq[byte]
      # Bytes handed to the transport write in flight. Not written to or
      # resized until that write completes.
    readFut: Future[int].Raising([CancelledError, AsyncStreamError])
    writeFut: Future[void].Raising([CancelledError, AsyncStreamError])
    eof: bool
      # The transport has ended
    sentShutdown: bool
      # Our close_notify has been queued
    fatal: ref AsyncStreamError
      # Set once the stream is broken in both directions
    version: cint
      # Negotiated protocol version, set when the handshake ends
    alpn: string
      # Negotiated application protocol, set when the handshake ends
    alpnWire: seq[byte]
      # Server: the protocols we support in wire format, best first
    failOnAlpnMismatch: bool
    tracked: bool
      # Counted in `TLSStreamTrackerName` from constructor return until `free`
    trustAnchors: TrustAnchorStore
    certificate: TLSCertificate
    privateKey: TLSPrivateKey
    cache: TLSSessionCache

  SomeTLSStreamType* = TLSStreamReader|TLSStreamWriter|TLSAsyncStream

proc certCount(stack: ptr OPENSSL_STACK): int =
  if isNil(stack): 0 else: int(OPENSSL_sk_num(stack))

proc certAt(stack: ptr OPENSSL_STACK, i: int): ptr X509 =
  cast[ptr X509](OPENSSL_sk_value(stack, csize_t(i)))

proc freeCerts(stack: ptr OPENSSL_STACK) =
  if not(isNil(stack)):
    for i in 0 ..< certCount(stack):
      X509_free(certAt(stack, i))
    OPENSSL_sk_free(stack)

proc `=copy`(dst: var PrivateKeyHandle, src: PrivateKeyHandle) {.error.}
proc `=destroy`(h: var PrivateKeyHandle) =
  if not(isNil(h.pkey)):
    EVP_PKEY_free(h.pkey)
    h.pkey = nil

proc `=copy`(dst: var CertStackHandle, src: CertStackHandle) {.error.}
proc `=destroy`(h: var CertStackHandle) =
  if not(isNil(h.certs)):
    freeCerts(h.certs)
    h.certs = nil

proc `=copy`(dst: var TrustAnchorHandle, src: TrustAnchorHandle) {.error.}
proc `=destroy`(h: var TrustAnchorHandle) =
  if not(isNil(h.store)):
    X509_STORE_free(h.store)
    h.store = nil
  if not(isNil(h.certs)):
    freeCerts(h.certs)
    h.certs = nil

proc `=copy`(dst: var SessionCacheHandle, src: SessionCacheHandle) {.error.}
proc `=destroy`(h: var SessionCacheHandle) =
  if not(isNil(h.ctx)):
    SSL_CTX_free(h.ctx)
    h.ctx = nil

proc free(h: var StreamHandle) =
  if not(isNil(h.ssl)):
    SSL_free(h.ssl) # Frees both BIOs too
    h.ssl = nil
    h.rbio = nil
    h.wbio = nil
  if not(isNil(h.ctx)):
    SSL_CTX_free(h.ctx)
    h.ctx = nil

proc `=copy`(dst: var StreamHandle, src: StreamHandle) {.error.}
proc `=destroy`(h: var StreamHandle) =
  # Also frees handles if a stream is dropped without being closed. Leaves the
  # leak counter alone so `checkLeaks` catches unclosed streams.
  h.free()

proc free(rws: TLSAsyncStream) =
  ## Releases the BoringSSL objects of the stream and drops its leak counter.
  ## Safe to call twice.
  if rws.tracked:
    rws.tracked = false
    untrackCounter(TLSStreamTrackerName)
  rws.handle.free()

proc newPrivateKey(pkey: ptr EVP_PKEY): TLSPrivateKey =
  ## Takes ownership of `pkey`.
  let res = TLSPrivateKey()
  res.handle.pkey = pkey
  res

proc newCertificate(): TLSCertificate =
  let res = TLSCertificate()
  res.handle.certs = OPENSSL_sk_new_null()
  doAssert not(isNil(res.handle.certs)), "Out of memory"
  res

proc newTrustAnchorStore(): TrustAnchorStore =
  let res = TrustAnchorStore()
  res.handle.store = X509_STORE_new()
  res.handle.certs = OPENSSL_sk_new_null()
  doAssert not(isNil(res.handle.store)) and not(isNil(res.handle.certs)),
    "Out of memory"
  # Every certificate in the store is an anchor, not only self-signed ones:
  # a peer that presents exactly a certificate from the store is accepted.
  discard X509_STORE_set_flags(res.handle.store,
                               culong(X509_V_FLAG_PARTIAL_CHAIN))
  res

proc newSessionCache(ctx: ptr SSL_CTX): TLSSessionCache =
  ## Takes ownership of `ctx`.
  let res = TLSSessionCache()
  res.handle.ctx = ctx
  res

proc newTLSStreamProtocolError(message: string,
                               code = 0): ref TLSStreamProtocolError =
  let err = newException(TLSStreamProtocolError, message)
  err.errCode = code
  err

proc raiseTLSStreamProtocolError(message: string) {.
     noreturn, noinline, raises: [TLSStreamProtocolError].} =
  raise newTLSStreamProtocolError(message)

proc errorText(code: uint32): string =
  var buf: array[256, char]
  discard ERR_error_string_n(code, cast[cstring](addr buf[0]),
                             csize_t(len(buf)))
  $cast[cstring](addr buf[0])

proc queuedError(what: string): ref TLSStreamProtocolError =
  ## Turns the oldest entry of BoringSSL's error queue, which is usually the
  ## cause, into an exception, and empties the queue. `errCode` is
  ## BoringSSL's packed error code.
  let code = ERR_peek_error()
  ERR_clear_error()
  if code == 0:
    newTLSStreamProtocolError(what)
  else:
    newTLSStreamProtocolError(what & ": " & errorText(code), int(code))

proc pemDecode*(data: openArray[char]): seq[PEMElement] {.
     raises: [TLSStreamProtocolError].} =
  ## Decode PEM encoded string and get array of binary blobs.
  if len(data) == 0:
    raiseTLSStreamProtocolError("Empty PEM message")
  let bio = BIO_new_mem_buf(unsafeAddr data[0], ossl_ssize_t(len(data)))
  if isNil(bio):
    raiseTLSStreamProtocolError("Could not read PEM message")
  var res: seq[PEMElement]
  while true:
    var
      name, header: cstring
      blob: ptr uint8
      blobLen: clong
    if PEM_read_bio(bio, addr name, addr header, addr blob,
                    addr blobLen) == 0:
      break
    var elem = PEMElement(name: $name, data: newSeq[byte](int(blobLen)))
    if blobLen > 0:
      copyMem(addr elem.data[0], blob, int(blobLen))
    OPENSSL_free(cast[pointer](name))
    OPENSSL_free(cast[pointer](header))
    OPENSSL_free(blob)
    res.add(elem)
  discard BIO_free(bio)
  # The reader stops with "no start line" when the input simply ends. Any
  # other reason means a block was broken.
  let reason = ERR_peek_last_error() and 0xfff'u32
  ERR_clear_error()
  if len(res) == 0 or reason != uint32(PEM_R_NO_START_LINE):
    raiseTLSStreamProtocolError("Invalid PEM encoding")
  res

proc init*(tt: typedesc[TLSPrivateKey], data: openArray[byte]): TLSPrivateKey {.
     raises: [TLSStreamProtocolError].} =
  ## Initialize TLS private key from array of bytes ``data``.
  ##
  ## This procedure initializes private key using raw, DER-encoded format,
  ## or wrapped in an unencrypted PKCS#8 archive (again DER-encoded).
  if len(data) == 0:
    raiseTLSStreamProtocolError("Incorrect private key")
  var p = cast[ptr uint8](unsafeAddr data[0])
  # Accepts PKCS#8 and the raw RSA and EC formats
  let pkey = d2i_AutoPrivateKey(nil, addr p, clong(len(data)))
  if isNil(pkey):
    raise queuedError("Could not decode private key")
  ERR_clear_error() # Left behind by the formats that were tried first
  let keyType = EVP_PKEY_id(pkey)
  if keyType != cint(EVP_PKEY_RSA) and keyType != cint(EVP_PKEY_EC):
    EVP_PKEY_free(pkey)
    raiseTLSStreamProtocolError("Unknown key type (" & $keyType & ")")
  newPrivateKey(pkey)

proc init*(tt: typedesc[TLSPrivateKey], data: openArray[char]): TLSPrivateKey {.
     raises: [TLSStreamProtocolError].} =
  ## Initialize TLS private key from string ``data``.
  ##
  ## This procedure initializes private key using unencrypted PKCS#8 PEM
  ## encoded string.
  ##
  ## Note that PKCS#1 PEM encoded objects are not supported.
  var res: TLSPrivateKey
  for item in pemDecode(data):
    if item.name == "PRIVATE KEY":
      res = TLSPrivateKey.init(item.data)
      break
  if isNil(res):
    raiseTLSStreamProtocolError("Could not find private key")
  res

proc decodeCertificate(der: openArray[byte]): ptr X509 =
  ## Returns nil when `der` is not a certificate.
  if len(der) == 0:
    return nil
  var p = cast[ptr uint8](unsafeAddr der[0])
  let x = d2i_X509(nil, addr p, clong(len(der)))
  if isNil(x):
    ERR_clear_error()
  x

proc addCert(stack: ptr OPENSSL_STACK, x: ptr X509) =
  ## Gives `x` to the stack, which frees it later.
  doAssert OPENSSL_sk_push(stack, x) != 0, "Out of memory"

proc init*(tt: typedesc[TLSCertificate],
           data: openArray[char]): TLSCertificate {.
     raises: [TLSStreamProtocolError].} =
  ## Initialize TLS certificates from string ``data``.
  ##
  ## This procedure initializes array of certificates from PEM encoded string.
  let res = newCertificate()
  for item in pemDecode(data):
    if item.name == "CERTIFICATE" and len(item.data) > 0:
      let x = decodeCertificate(item.data)
      if isNil(x):
        raiseTLSStreamProtocolError("Could not decode certificate")
      res.handle.certs.addCert(x)
  if certCount(res.handle.certs) == 0:
    raiseTLSStreamProtocolError("Could not find any certificates")
  res

proc cmpDigest(a, b: array[32, byte]): int =
  for i in 0 ..< len(a):
    if a[i] < b[i]:
      return -1
    if a[i] > b[i]:
      return 1
  0

proc new*(T: typedesc[TrustAnchorStore],
          pem: openArray[char]): TrustAnchorStore {.
     raises: [TLSStreamProtocolError].} =
  ## Create a trust anchor store from PEM encoded certificates.
  ##
  ## Every ``CERTIFICATE`` block becomes one trust anchor, in input order.
  ## Blocks with other labels are ignored. A certificate marked as a CA
  ## anchors the chains that lead to it. Any other certificate is trusted
  ## directly: a peer that presents exactly that certificate is accepted.
  ##
  ## Raises ``TLSStreamProtocolError`` if the PEM is malformed, holds no
  ## certificate, or holds a certificate that cannot be used. It never
  ## returns a partial store.
  ##
  ## Building a store takes time. Build it once and reuse it.
  let res = newTrustAnchorStore()
  var certDigests: seq[array[32, byte]]
  for item in pemDecode(pem):
    if item.name != "CERTIFICATE":
      continue
    let x = decodeCertificate(item.data)
    if isNil(x):
      raiseTLSStreamProtocolError("Could not decode certificate")
    res.handle.certs.addCert(x) # `res` frees it from here on
    # Require a readable RSA or EC public key and a non-empty subject.
    let pkey = X509_get0_pubkey(x)
    if isNil(pkey):
      ERR_clear_error()
      raiseTLSStreamProtocolError("Could not decode certificate")
    let keyType = EVP_PKEY_id(pkey)
    if keyType != cint(EVP_PKEY_RSA) and keyType != cint(EVP_PKEY_EC):
      raiseTLSStreamProtocolError("Unsupported key type in certificate")
    if X509_NAME_entry_count(X509_get_subject_name(x)) == 0:
      raiseTLSStreamProtocolError("Could not decode certificate")
    # The store takes its own reference. A certificate that is already in
    # it is ignored.
    if X509_STORE_add_cert(res.handle.store, x) != 1:
      raise queuedError("Could not use certificate")
    var
      cd: array[32, byte]
      cdLen: cuint
    if X509_digest(x, EVP_sha256(), addr cd[0], addr cdLen) != 1 or
       cdLen != 32'u32:
      raise queuedError("Could not digest certificate")
    certDigests.add(cd)
  if certCount(res.handle.certs) == 0:
    raiseTLSStreamProtocolError("Could not find any certificates")
  # Derive a canonical content digest independent of duplicates or order.
  certDigests.sort(cmpDigest)
  var uniqueBytes = newSeqOfCap[byte](len(certDigests) * 32)
  for i in 0 ..< len(certDigests):
    if i == 0 or certDigests[i] != certDigests[i - 1]:
      let offset = len(uniqueBytes)
      uniqueBytes.setLen(offset + 32)
      copyMem(addr uniqueBytes[offset], unsafeAddr certDigests[i][0], 32)
  var outLen: cuint
  if EVP_Digest(addr uniqueBytes[0], csize_t(len(uniqueBytes)),
                addr res.digest[0], addr outLen, EVP_sha256(), nil) != 1 or
     outLen != 32'u32:
    raise queuedError("Could not digest trust anchor store")
  res

var defaultRoots {.threadvar.}: TrustAnchorStore

proc getDefaultRoots(): TrustAnchorStore {.raises: [TLSStreamInitError].} =
  ## Mozilla's roots, parsed on first use and then shared by the streams of
  ## this thread.
  if isNil(defaultRoots):
    try:
      defaultRoots = TrustAnchorStore.new(MozillaRootsPem)
    except TLSStreamProtocolError as exc:
      raise newException(TLSStreamInitError,
                         "Could not load the default roots: " & exc.msg)
  defaultRoots

template rsource(s: TLSAsyncStream): AsyncStreamReader =
  s.reader.rsource

template wsource(s: TLSAsyncStream): AsyncStreamWriter =
  s.writer.wsource

# BoringSSL calls `alpnSelect` and `verifyIgnoreTrust`, so their parameters have
# its C types. `SSL` and `X509_STORE_CTX` are Nim objects, which are other types
# to a C compiler, and calling a function through a pointer to a function with
# other parameter types is undefined behavior.
{.emit: """/*TYPESECTION*/
struct ssl_st;
struct x509_store_ctx_st;
""".}

type
  CSsl {.importc: "struct ssl_st", incompleteStruct.} = object
  CStoreCtx {.importc: "struct x509_store_ctx_st", incompleteStruct.} = object
  ConstByte {.importc: "const unsigned char", incompleteStruct.} = object

  AlpnSelectCb = proc(ssl: ptr SSL, outp: ptr ptr uint8, outLen: ptr uint8,
                      inp: ptr uint8, inLen: cuint, arg: pointer): cint {.cdecl.}

proc alpnSelect(ssl: ptr CSsl, outp: ptr ptr ConstByte, outLen: ptr uint8,
                inp: ptr ConstByte, inLen: cuint, arg: pointer): cint {.
     cdecl.} =
  ## Server side of ALPN. BoringSSL only takes this callback on a context,
  ## and a context may be shared, so the stream is found through the
  ## connection's application data.
  let rws {.cursor.} =
    cast[TLSAsyncStream](SSL_get_ex_data(cast[ptr SSL](ssl), 0))
  if isNil(rws) or len(rws.alpnWire) == 0:
    return cint(SSL_TLSEXT_ERR_NOACK)
  # Our order of preference decides, as RFC 7301 recommends.
  let offered = cast[ptr UncheckedArray[uint8]](inp)
  var s = 0
  while s < len(rws.alpnWire):
    let slen = int(rws.alpnWire[s])
    var c = 0
    while c < int(inLen):
      let clen = int(offered[c])
      if clen == slen and c + 1 + clen <= int(inLen) and
         equalMem(addr offered[c + 1], addr rws.alpnWire[s + 1], slen):
        # The result has to point into the client's list, which outlives
        # this call.
        outp[] = cast[ptr ConstByte](addr offered[c + 1])
        outLen[] = uint8(clen)
        return cint(SSL_TLSEXT_ERR_OK)
      c += 1 + clen
    s += 1 + slen
  if rws.failOnAlpnMismatch:
    cint(SSL_TLSEXT_ERR_ALERT_FATAL) # Sends `no_application_protocol`
  else:
    cint(SSL_TLSEXT_ERR_NOACK) # Go on without ALPN

proc verifyIgnoreTrust(ok: cint, storeCtx: ptr CStoreCtx): cint {.cdecl.} =
  ## Verification callback for `NoVerifyHost`. It forgives one thing only:
  ## that the chain does not lead to a trusted root. Validity dates, the
  ## server name and every other check still fail the handshake.
  if ok == 1:
    return 1
  let
    ctx = cast[ptr X509_STORE_CTX](storeCtx)
    err = X509_STORE_CTX_get_error(ctx)
  if err == cint(X509_V_ERR_UNABLE_TO_GET_ISSUER_CERT) or
     err == cint(X509_V_ERR_UNABLE_TO_GET_ISSUER_CERT_LOCALLY) or
     err == cint(X509_V_ERR_DEPTH_ZERO_SELF_SIGNED_CERT) or
     err == cint(X509_V_ERR_SELF_SIGNED_CERT_IN_CHAIN):
    X509_STORE_CTX_set_error(ctx, cint(X509_V_OK))
    return 1
  0

proc newContext(cached: bool): ptr SSL_CTX =
  ## `cached = false`: the private context of one stream. Nothing is cached
  ## and no tickets are issued, so no session is ever resumed.
  ## `cached = true`: the context of a `TLSSessionCache`. BoringSSL's server
  ## cache and session tickets are on. Tickets have to be: this BoringSSL
  ## resumes TLS 1.3 through tickets only.
  ##
  ## Cipher suites, groups and signature algorithms are BoringSSL's defaults.
  let ctx = SSL_CTX_new(TLS_method())
  if isNil(ctx):
    return nil
  if cached:
    discard SSL_CTX_set_session_cache_mode(ctx, cint(SSL_SESS_CACHE_SERVER))
    discard SSL_CTX_set_session_id_context(
      ctx, cast[ptr uint8](cstring(SessionIdContext)),
      csize_t(len(SessionIdContext)))
  else:
    discard SSL_CTX_set_session_cache_mode(ctx, cint(SSL_SESS_CACHE_OFF))
    discard SSL_CTX_set_options(ctx, uint32(SSL_OP_NO_TICKET))
  # Through `pointer`, because Nim 2.0 drops a cast between two proc types
  let callback = cast[pointer](alpnSelect)
  SSL_CTX_set_alpn_select_cb(ctx, cast[AlpnSelectCb](callback), nil)
  ctx

proc alpnWireFormat(protocols: openArray[string]): seq[byte] {.
     raises: [TLSStreamInitError].} =
  ## Protocol names the way ALPN sends them: each one behind its length.
  var res: seq[byte]
  for proto in protocols:
    if len(proto) == 0 or len(proto) > 255:
      raise newException(TLSStreamInitError, "Incorrect ALPN protocol name")
    res.add(byte(len(proto)))
    for ch in proto:
      res.add(byte(ch))
  res

template cancelReadWrite(rws: TLSAsyncStream) =
  let
    rf = move(rws.readFut)
    wf = move(rws.writeFut)
    cancel =
      if not(rf.isNil) and not(rf.finished()):
        if not(wf.isNil) and not(wf.finished()):
          cancelAndWait(rf, wf)
        else:
          cancelAndWait(rf)
      elif not(wf.isNil) and not(wf.finished()):
        cancelAndWait(wf)
      else:
        nil

  if cancel != nil:
    await cancel

proc markError(rw: AsyncStreamRW, error: ref AsyncStreamError) =
  if not(rw.closed()):
    rw.setError(error)

template setError(
    rws: TLSAsyncStream, error: ref AsyncStreamError
) =
  # Failures in any direction in the underlying stream result in the TLS stream
  # being broken in both directions. Mark `fatal` before awaiting cancellation
  # so concurrent tasks see the error at once and start no new I/O.
  if isNil(rws.fatal):
    rws.fatal = error
  rws.reader.markError(rws.fatal)
  rws.writer.markError(rws.fatal)
  rws.cancelReadWrite()

template setErrorAndRaise(
    rws: TLSAsyncStream, error: ref AsyncStreamError
) =
  rws.setError(error)
  raise rws.fatal

template checkUsable(rws: TLSAsyncStream) =
  ## To be called after every `await`, before BoringSSL is touched: the
  ## stream may have failed or been closed in the meantime.
  if not(isNil(rws.fatal)):
    raise rws.fatal
  if isNil(rws.handle.ssl) or (rws.reader.closed() and rws.writer.closed()):
    raiseAsyncStreamUseClosedError()

proc startWrite(rws: TLSAsyncStream) =
  ## Hands what BoringSSL has produced to the transport, unless a write is
  ## in flight or the stream can no longer start new writes.
  if rws.eof or not(isNil(rws.fatal)) or isNil(rws.handle.ssl) or
     not(isNil(rws.writeFut)) or
     (rws.reader.closed() and rws.writer.closed()):
    return
  let pending = int(BIO_pending(rws.handle.wbio))
  if pending == 0:
    return
  rws.outbuf.setLen(pending)
  let taken = BIO_read(rws.handle.wbio, addr rws.outbuf[0], cint(pending))
  doAssert int(taken) == pending
  rws.writeFut = rws.wsource.write(addr rws.outbuf[0], len(rws.outbuf))

proc startRead(rws: TLSAsyncStream) =
  ## Asks the transport for more bytes, unless a read is in flight.
  if rws.eof or not(isNil(rws.fatal)) or isNil(rws.handle.ssl) or
     not(isNil(rws.readFut)) or
     (rws.reader.closed() and rws.writer.closed()):
    return
  rws.readFut = rws.rsource.readOnce(addr rws.inbuf[0], len(rws.inbuf))

proc settle(rws: TLSAsyncStream) {.
     async: (raises: [CancelledError, AsyncStreamError]).} =
  ## Deals with the transport read and write that have finished. Several
  ## loops can run on one stream, a reader and a writer for example. Each of
  ## them comes through here, and whichever is first does the work.
  if not(rws.writeFut.isNil) and rws.writeFut.finished():
    let fut = move(rws.writeFut)
    if fut.failed() or fut.cancelled():
      rws.setErrorAndRaise(
        (ref TLSStreamWriteError)(msg: "TLS write failed: " & fut.error.msg)
      )
    rws.outbuf.setLen(0)

  if not(rws.readFut.isNil) and rws.readFut.finished():
    let fut = move(rws.readFut)
    if fut.failed() or fut.cancelled():
      rws.setErrorAndRaise(
        (ref TLSStreamReadError)(msg: "TLS read failed: " & fut.error.msg)
      )

    if fut.value == 0:
      # The transport read side has ended; any write already in flight is
      # left to finish so it is neither dropped nor sent a second time.
      rws.eof = true
    elif not(isNil(rws.handle.ssl)):
      let n = BIO_write(rws.handle.rbio, addr rws.inbuf[0], cint(fut.value))
      doAssert n == cint(fut.value)

proc pump(rws: TLSAsyncStream, wantRead: bool) {.
     async: (raises: [CancelledError, AsyncStreamError]).} =
  ## One round of transport I/O: starts the write that is due, starts a read
  ## if `wantRead`, waits for the first of the two to finish and deals with
  ## it. Returns at once when there is nothing to wait for. Callers loop.
  ##
  ## Cancelling a caller cancels only its wait; any transport I/O in flight
  ## stays alive so bytes already handed to the transport are never dropped
  ## or duplicated.
  rws.checkUsable()
  rws.startWrite()
  if wantRead:
    rws.startRead()
  if rws.readFut.isNil and rws.writeFut.isNil:
    return

  let readWriteDone =
    if not(rws.readFut.isNil):
      if not(rws.writeFut.isNil):
        race(rws.readFut, rws.writeFut)
      else:
        race(FutureBase(rws.readFut)) # await without reading the underlying future outcome
    else:
      race(FutureBase(rws.writeFut)) # await without reading the underlying future outcome
  discard await readWriteDone
  await rws.settle()

proc flush(rws: TLSAsyncStream) {.
     async: (raises: [CancelledError, AsyncStreamError]).} =
  ## Returns once everything BoringSSL has produced has been confirmed by
  ## the transport. Raises if the transport fails or ends before all
  ## pending output can be sent.
  while true:
    rws.checkUsable()
    rws.startWrite()
    if rws.writeFut.isNil:
      if BIO_pending(rws.handle.wbio) == 0:
        break
      raiseAsyncStreamWriteEOFError()
    await rws.pump(false)

proc sslFailure(rws: TLSAsyncStream): ref TLSStreamProtocolError =
  ## The exception for a failed BoringSSL call. To be called right after the
  ## call, while its errors are still queued.
  let code = ERR_peek_error()
  ERR_clear_error()
  var msg = if code == 0: "TLS failure" else: errorText(code)
  if (code and 0xfff'u32) == uint32(SSL_R_CERTIFICATE_VERIFY_FAILED):
    let verify = SSL_get_verify_result(rws.handle.ssl)
    if verify != clong(X509_V_OK):
      msg.add(" (" & $X509_verify_cert_error_string(verify) & ")")
  newTLSStreamProtocolError(msg, int(code))

proc failWith(rws: TLSAsyncStream, error: ref AsyncStreamError) {.
     async: (raises: [CancelledError, AsyncStreamError]).} =
  ## Breaks the stream in both directions and raises `error`. BoringSSL has
  ## queued a fatal alert when it fails: it is handed to the transport
  ## first, so that the peer learns why. That part is best effort.
  try:
    # Twice: for a write that was in flight, then for the alert itself
    for _ in 0 ..< 2:
      if rws.eof or not(isNil(rws.fatal)) or isNil(rws.handle.ssl):
        break
      rws.startWrite()
      let fut = rws.writeFut
      if isNil(fut):
        break
      discard await race(FutureBase(fut))
      if rws.writeFut == fut:
        rws.writeFut = nil
        if fut.completed():
          rws.outbuf.setLen(0)
      if not(fut.completed()):
        break
  except CancelledError as exc:
    rws.setError(error)
    raise exc
  rws.setErrorAndRaise(error)

proc runHandshake(rws: TLSAsyncStream) {.
     async: (raises: [CancelledError, AsyncStreamError]).} =
  ## Drives the handshake until it is done or the transport ends. Several
  ## loops may be in here at once: BoringSSL just continues where it was.
  while not(rws.negotiated):
    rws.checkUsable()
    ERR_clear_error()
    let res = SSL_do_handshake(rws.handle.ssl)
    if res == 1:
      rws.version = SSL_version(rws.handle.ssl)
      var
        proto: ptr uint8
        protoLen: cuint
      SSL_get0_alpn_selected(rws.handle.ssl, addr proto, addr protoLen)
      if protoLen > 0:
        rws.alpn = newString(int(protoLen))
        copyMem(addr rws.alpn[0], proto, int(protoLen))
      rws.negotiated = true
    elif SSL_get_error(rws.handle.ssl, res) != cint(SSL_ERROR_WANT_READ):
      await rws.failWith(rws.sslFailure())
    elif rws.eof:
      return
    else:
      await rws.pump(true)
  # The last flight has to reach the peer before anything else happens. On
  # a TLS 1.3 server with a session cache this also sends the tickets.
  await rws.flush()
  rws.checkUsable()
  rws.handshaked = true

proc handshake*(rws: TLSAsyncStream): Future[void] {.
     async: (raises: [CancelledError, AsyncStreamError]).} =
  ## Wait until initial TLS handshake has been successfully performed - if this
  ## function is not called, errors will be reported on the first read or write.
  rws.checkUsable()
  if rws.handshaked:
    return

  await rws.runHandshake()

  if not(rws.handshaked) and rws.eof:
    raiseAsyncStreamWriteEOFError()

proc peerClosed(rws: TLSAsyncStream) {.
     async: (raises: [CancelledError, AsyncStreamError]).} =
  ## The peer's close_notify has arrived. Always raises the "Closed" error.
  let closed = newTLSStreamProtocolError("Closed")
  if rws.version >= cint(TLS1_3_VERSION):
    # TLS 1.3: the peer has closed its direction only. We do not answer,
    # and the writer stays usable.
    rws.reader.markError(closed)
    raise closed
  # TLS 1.2 and lower: a close ends both directions, and the receiver
  # answers it once.
  if not(rws.sentShutdown):
    rws.sentShutdown = true
    ERR_clear_error()
    if SSL_shutdown(rws.handle.ssl) < 0:
      ERR_clear_error()
  # Let shutdownWait finish before marking the stream closed. If its caller
  # cancelled, finish flushing the queued alert here.
  await rws.writer.lock.acquire()
  defer:
    rws.writer.lock.release2()
  try:
    await rws.flush()
  except AsyncStreamWriteEOFError:
    discard
  rws.setErrorAndRaise(closed)

proc readOnce(
    rstream: TLSStreamReader, pbytes: pointer, nbytes: int
): Future[int] {.async: (raises: [CancelledError, AsyncStreamError]).} =
  let rws = rstream.stream

  while true:
    rws.checkUsable()
    if not(rws.handshaked):
      if not(rws.eof):
        await rws.runHandshake()
        continue
    else:
      ERR_clear_error()
      let res = SSL_read(rws.handle.ssl, pbytes,
                         cint(min(nbytes, int(high(cint)))))
      if res > 0:
        # Reading can make BoringSSL produce output, the answer to a key
        # update for one. Start sending it, without waiting for it.
        rws.startWrite()
        return int(res)

      let err = SSL_get_error(rws.handle.ssl, res)
      if err == cint(SSL_ERROR_ZERO_RETURN):
        await rws.peerClosed()
      elif err != cint(SSL_ERROR_WANT_READ):
        await rws.failWith(rws.sslFailure())
      elif not(rws.eof):
        # Wait for data to arrive on the network
        await rws.pump(true)
        continue

    # The transport has ended without a close_notify; that is a normal end
    # of stream.
    if rstream.state == AsyncStreamState.Running:
      rstream.state = AsyncStreamState.Finished
    return 0

proc close(s: TLSStreamReader) {.async: (raises: []).} =
  # Cancel underlying reads/writes only if both directions are being closed
  if s.stream.writer.closed():
    s.stream.cancelReadWrite()
    s.stream.free()

proc write(
    wstream: TLSStreamWriter, pbytes: pointer, nbytes: int
) {.async: (raises: [CancelledError, AsyncStreamError]).} =
  let rws = wstream.stream

  # Prevent concurrent writes from being interleaved on the wire
  await wstream.lock.acquire()
  defer:
    wstream.lock.release2()

  var offset = 0
  while offset < nbytes:
    if (not(rws.writeFut.isNil) and rws.writeFut.finished()) or
       (not(rws.readFut.isNil) and rws.readFut.finished()):
      await rws.settle()

    rws.checkUsable()
    if wstream.closed():
      raiseAsyncStreamUseClosedError()

    if rws.eof or rws.sentShutdown:
      if wstream.state == AsyncStreamState.Running:
        wstream.state = AsyncStreamState.Finished
      raiseAsyncStreamWriteEOFError()

    if wstream.state != AsyncStreamState.Running:
      raiseAsyncStreamUseClosedError()

    if not(rws.handshaked):
      await rws.runHandshake()
      continue

    # Drain any encrypted output already in flight or queued in `wbio` before
    # accepting new plaintext, so repeated cancellations on a stalled transport
    # cannot grow `wbio` or enqueue additional cancelled writes.
    if not(rws.writeFut.isNil) or BIO_pending(rws.handle.wbio) > 0:
      try:
        await rws.flush()
      except AsyncStreamWriteEOFError as exc:
        if wstream.state == AsyncStreamState.Running:
          wstream.state = AsyncStreamState.Finished
        raise exc
      continue

    # One record at a time, so that memory use stays bounded
    ERR_clear_error()
    let res = SSL_write(rws.handle.ssl, pbytes.offset(offset),
                        cint(min(nbytes - offset, MaxPlaintext)))
    if res > 0:
      offset += int(res)
      # Write encrypted data to underlying stream
      try:
        await rws.flush()
      except AsyncStreamWriteEOFError as exc:
        if wstream.state == AsyncStreamState.Running:
          wstream.state = AsyncStreamState.Finished
        raise exc
    elif SSL_get_error(rws.handle.ssl, res) == cint(SSL_ERROR_WANT_READ):
      # BoringSSL is busy with handshake messages
      if not(rws.eof):
        await rws.pump(true)
    else:
      await rws.failWith(rws.sslFailure())

proc close(s: TLSStreamWriter) {.async: (raises: []).} =
  # Cancel underlying reads/writes only if both directions are being closed
  if s.stream.reader.closed():
    s.stream.cancelReadWrite()
    s.stream.free()

proc initReaderVtbl(bufferSize: int): AsyncStreamReaderVtbl =
  proc readOnceImpl(
      rstream: AsyncStreamReader, pbytes: pointer, nbytes: int
  ): Future[int] {.async: (raises: [CancelledError, AsyncStreamError], raw: true).} =
    TLSStreamReader(rstream).readOnce(pbytes, nbytes)

  proc closeImpl(rstream: AsyncStreamReader) {.async: (raises: [], raw: true).} =
    TLSStreamReader(rstream).close()

  var res = AsyncStreamReaderVtbl.initSimpleVtbl(readOnceImpl, bufferSize)
  res.close = closeImpl
  res

proc initWriterVtbl(): AsyncStreamWriterVtbl =
  proc writeImpl(
      wstream: AsyncStreamWriter, pbytes: pointer, nbytes: int
  ) {.async: (raises: [CancelledError, AsyncStreamError], raw: true).} =
    TLSStreamWriter(wstream).write(pbytes, nbytes)

  proc closeImpl(wstream: AsyncStreamWriter) {.async: (raises: [], raw: true).} =
    TLSStreamWriter(wstream).close()

  var res = AsyncStreamWriterVtbl.initSimpleVtbl(writeImpl)
  res.close = closeImpl
  res

proc raiseTLSStreamInitError(
    message = "Could not initialize TLS layer") {.
     noreturn, noinline, raises: [TLSStreamInitError].} =
  ERR_clear_error()
  raise newException(TLSStreamInitError, message)

proc newStream(kind: TLSStreamKind, ctx: ptr SSL_CTX, bufferSize: int,
               minVersion, maxVersion: TLSVersion): TLSAsyncStream {.
     raises: [TLSStreamInitError].} =
  ## What client and server streams have in common. Takes ownership of
  ## `ctx`. If it raises, or the caller raises later, the destructor of the
  ## half-built stream frees what was allocated.
  let res = TLSAsyncStream()
  res.kind = kind
  res.handle.ctx = ctx
  if isNil(ctx):
    raiseTLSStreamInitError()
  res.handle.ssl = SSL_new(ctx)
  if isNil(res.handle.ssl):
    raiseTLSStreamInitError()

  let
    rbio = BIO_new(BIO_s_mem())
    wbio = BIO_new(BIO_s_mem())
  if isNil(rbio) or isNil(wbio):
    discard BIO_free(rbio)
    discard BIO_free(wbio)
    raiseTLSStreamInitError()
  SSL_set_bio(res.handle.ssl, rbio, wbio) # The SSL owns both from here on
  res.handle.rbio = rbio
  res.handle.wbio = wbio

  # The values of `TLSVersion` are the ones the protocol uses
  if SSL_set_min_proto_version(res.handle.ssl, uint16(minVersion)) != 1 or
     SSL_set_max_proto_version(res.handle.ssl, uint16(maxVersion)) != 1:
    raiseTLSStreamInitError("Unsupported TLS version range")

  # Lets the ALPN callback find the stream. Slot 0 is the one BoringSSL
  # reserves for the application.
  discard SSL_set_ex_data(res.handle.ssl, 0, cast[pointer](res))

  res.inbuf = newSeq[byte](max(bufferSize, 4096))
  res

proc initEndpoints(res: TLSAsyncStream, rsource: AsyncStreamReader,
                   wsource: AsyncStreamWriter, bufferSize: int) =
  ## Attaches the reader and writer endpoints once all fallible setup has
  ## succeeded, so a failed constructor leaves no reference cycle.
  res.reader = TLSStreamReader(
    stream: res,
    rsource: rsource,
    tsource: rsource.tsource,
  )
  res.writer = TLSStreamWriter(
    stream: res,
    lock: newAsyncLock(),
    wsource: wsource,
    tsource: wsource.tsource,
  )
  block:
    let vtbl = initWriterVtbl()
    init(AsyncStreamWriter(res.writer), vtbl)
  block:
    let vtbl = initReaderVtbl(bufferSize)
    init(AsyncStreamReader(res.reader), vtbl)
  res.tracked = true
  trackCounter(TLSStreamTrackerName)

proc useCertificate(ssl: ptr SSL, certificate: TLSCertificate,
                    privateKey: TLSPrivateKey): bool =
  ## Gives the connection its certificate chain, leaf first, and its key.
  if SSL_use_certificate(ssl, certAt(certificate.handle.certs, 0)) != 1:
    return false
  for i in 1 ..< certCount(certificate.handle.certs):
    if SSL_add1_chain_cert(ssl, certAt(certificate.handle.certs, i)) != 1:
      return false
  SSL_use_PrivateKey(ssl, privateKey.handle.pkey) == 1

proc newTLSClientAsyncStream*(
       rsource: AsyncStreamReader,
       wsource: AsyncStreamWriter,
       serverName: string,
       bufferSize = TLSDefaultBufferSize,
       minVersion = TLSVersion.TLS12,
       maxVersion = TLSVersion.TLS13,
       flags: set[TLSFlags] = {},
       trustAnchors: TrustAnchorStore = nil,
       certificate: TLSCertificate = nil,
       privateKey: TLSPrivateKey = nil,
       alpnProtocols: openArray[string] = []
     ): TLSAsyncStream {.raises: [TLSStreamInitError].} =
  ## Create new TLS asynchronous stream for outbound (client) connections
  ## using reading stream ``rsource`` and writing stream ``wsource``.
  ##
  ## You can specify remote server name using ``serverName``, if while
  ## handshake server reports different name you will get an error. With
  ## ``TLSFlags.NoVerifyServerName`` the name is neither sent nor checked.
  ##
  ## ``bufferSize`` - size of the buffer for decrypted data.
  ##
  ## ``minVersion`` and ``maxVersion`` are the range of TLS versions you
  ## allow, from TLS 1.0 to TLS 1.3. The highest version in the range that
  ## both sides support is used.
  ##
  ## ``flags`` - custom TLS connection flags.
  ##
  ## ``trustAnchors`` - use this if you want to use certificate trust
  ## anchors other than the default ones, which are Mozilla's public roots.
  ## Reuse the same ``TrustAnchorStore`` for every call.
  ##
  ## ``certificate`` and ``privateKey`` - if both are provided, the client
  ## will use them for client certificate authentication when the server
  ## requests it.
  if not isNil(certificate) xor not isNil(privateKey):
    raise newException(TLSStreamInitError,
      "Both certificate and privateKey must be provided for client " &
      "certificate authentication")
  if not isNil(certificate) and certCount(certificate.handle.certs) == 0:
    raise newException(TLSStreamInitError, "Incorrect client certificate")
  if TLSFlags.NoVerifyServerName notin flags and len(serverName) == 0:
    raise newException(TLSStreamInitError,
                       "serverName must not be empty string")

  let res = newStream(TLSStreamKind.Client, newContext(cached = false),
                      bufferSize, minVersion, maxVersion)
  SSL_set_connect_state(res.handle.ssl)

  if TLSFlags.NoVerifyHost in flags:
    # Only the trust decision is skipped, so no roots are needed
    # Through `pointer`, because Nim 2.0 drops a cast between two proc types
    let callback = cast[pointer](verifyIgnoreTrust)
    SSL_set_verify(res.handle.ssl, cint(SSL_VERIFY_PEER),
                   cast[X509_STORE_CTX_verify_cb](callback))
  else:
    res.trustAnchors =
      if isNil(trustAnchors): getDefaultRoots() else: trustAnchors
    SSL_set_verify(res.handle.ssl, cint(SSL_VERIFY_PEER), nil)
    if SSL_set1_verify_cert_store(res.handle.ssl,
                                  res.trustAnchors.handle.store) != 1:
      raiseTLSStreamInitError()

  if TLSFlags.NoVerifyServerName notin flags:
    # The name goes to the server (SNI) and is checked against the
    # certificate: its subjectAltName, or its common name when it has none.
    if SSL_set_tlsext_host_name(res.handle.ssl, cstring(serverName)) != 1 or
       SSL_set1_host(res.handle.ssl, cstring(serverName)) != 1:
      raiseTLSStreamInitError()

  if not isNil(certificate):
    res.certificate = certificate
    res.privateKey = privateKey
    if not useCertificate(res.handle.ssl, certificate, privateKey):
      raiseTLSStreamInitError("Could not use client certificate")

  if alpnProtocols.len > 0:
    let wire = alpnWireFormat(alpnProtocols)
    # This one returns 0 on success
    if SSL_set_alpn_protos(res.handle.ssl, unsafeAddr wire[0],
                           csize_t(len(wire))) != 0:
      raiseTLSStreamInitError()

  res.initEndpoints(rsource, wsource, bufferSize)
  res

proc setSessionIdContext(ssl: ptr SSL, flags: set[TLSFlags],
                         trustAnchors: TrustAnchorStore): bool =
  ## Sets a per-connection session id context derived from the client
  ## certificate policy and trust anchor content, so a session created under
  ## one policy cannot be resumed on a stream of the same cache with another.
  var input: array[len(SessionIdContext) + 1 + 32, byte]
  copyMem(addr input[0], cstring(SessionIdContext), len(SessionIdContext))
  if isNil(trustAnchors):
    input[len(SessionIdContext)] = 0'u8
  else:
    input[len(SessionIdContext)] =
      if TLSFlags.TolerateNoClientAuth in flags: 1'u8 else: 2'u8
    copyMem(addr input[len(SessionIdContext) + 1],
            unsafeAddr trustAnchors.digest[0], 32)
  var
    sidCtx: array[32, byte]
    sidLen: cuint
  if EVP_Digest(addr input[0], csize_t(len(input)),
                addr sidCtx[0], addr sidLen, EVP_sha256(), nil) != 1 or
     sidLen != 32'u32:
    return false
  SSL_set_session_id_context(ssl, addr sidCtx[0], csize_t(sidLen)) == 1

proc newTLSServerAsyncStream*(rsource: AsyncStreamReader,
                              wsource: AsyncStreamWriter,
                              privateKey: TLSPrivateKey,
                              certificate: TLSCertificate,
                              bufferSize = TLSDefaultBufferSize,
                              minVersion = TLSVersion.TLS11,
                              maxVersion = TLSVersion.TLS13,
                              cache: TLSSessionCache = nil,
                              flags: set[TLSFlags] = {},
                              alpnProtocols: openArray[string] = [],
                              trustAnchors: TrustAnchorStore = nil
                              ): TLSAsyncStream {.
     raises: [TLSStreamInitError, TLSStreamProtocolError].} =
  ## Create new TLS asynchronous stream for inbound (server) connections
  ## using reading stream ``rsource`` and writing stream ``wsource``.
  ##
  ## You need to specify local private key ``privateKey`` and certificate
  ## ``certificate``.
  ##
  ## ``bufferSize`` - size of the buffer for decrypted data.
  ##
  ## ``minVersion`` and ``maxVersion`` are the range of TLS versions you
  ## allow, from TLS 1.0 to TLS 1.3. The highest version in the range that
  ## both sides support is used.
  ##
  ## ``cache`` - sessions of this server can be resumed when a cache is
  ## given. Use one cache per server identity. A session is resumed only on a
  ## stream with the same ``trustAnchors`` and the same
  ## ``TLSFlags.TolerateNoClientAuth`` setting as the stream that made it.
  ##
  ## ``flags`` - custom TLS connection flags.
  ##
  ## ``trustAnchors`` - when given, the server asks the client for a
  ## certificate and verifies it against this store. A client that sends
  ## none fails the handshake, unless ``TLSFlags.TolerateNoClientAuth`` is
  ## set. When ``nil``, no client certificate is requested.
  if isNil(privateKey) or isNil(privateKey.handle.pkey):
    raiseTLSStreamProtocolError("Incorrect private key")
  if isNil(certificate) or certCount(certificate.handle.certs) == 0:
    raiseTLSStreamProtocolError("Incorrect certificate")

  # A stream with a session cache uses the cache's context. Everything else
  # this stream needs is set on its own connection below.
  let ctx =
    if isNil(cache):
      newContext(cached = false)
    else:
      discard SSL_CTX_up_ref(cache.handle.ctx)
      cache.handle.ctx
  let res = newStream(TLSStreamKind.Server, ctx, bufferSize,
                      minVersion, maxVersion)
  SSL_set_accept_state(res.handle.ssl)
  res.cache = cache
  res.certificate = certificate
  res.privateKey = privateKey
  if not useCertificate(res.handle.ssl, certificate, privateKey):
    raiseTLSStreamInitError("Could not use server certificate")

  if TLSFlags.EnforceServerPref in flags:
    discard SSL_set_options(res.handle.ssl,
                            uint32(SSL_OP_CIPHER_SERVER_PREFERENCE))
  # TLSFlags.NoRenegotiation: nothing to do, a BoringSSL server always
  # refuses renegotiation.
  res.failOnAlpnMismatch = TLSFlags.FailOnAlpnMismatch in flags
  res.alpnWire = alpnWireFormat(alpnProtocols)

  if not isNil(trustAnchors):
    res.trustAnchors = trustAnchors
    var mode = cint(SSL_VERIFY_PEER)
    if TLSFlags.TolerateNoClientAuth notin flags:
      mode = mode or cint(SSL_VERIFY_FAIL_IF_NO_PEER_CERT)
    SSL_set_verify(res.handle.ssl, mode, nil)
    if SSL_set1_verify_cert_store(res.handle.ssl,
                                  trustAnchors.handle.store) != 1:
      raiseTLSStreamInitError()
    # The names of the anchors go into the certificate request.
    for i in 0 ..< certCount(trustAnchors.handle.certs):
      discard SSL_add_client_CA(res.handle.ssl,
                                certAt(trustAnchors.handle.certs, i))

  if not isNil(cache):
    if not setSessionIdContext(res.handle.ssl, flags, trustAnchors):
      raiseTLSStreamInitError()

  res.initEndpoints(rsource, wsource, bufferSize)
  res

proc init*(tt: typedesc[TLSSessionCache],
           size: int = TLSSessionCacheBufferSize): TLSSessionCache =
  ## Create new TLS session cache with size ``size``.
  ##
  ## ``size`` is in bytes, with one cached session counted as 100 bytes, and
  ## is capped at 4096.
  let rsize = min(size, 4096)
  let res = newSessionCache(newContext(cached = true))
  doAssert not(isNil(res.handle.ctx)), "Could not create TLS session cache"
  discard SSL_CTX_sess_set_cache_size(res.handle.ctx,
                                      culong(max(1, rsize div 100)))
  res

proc getSelectedAlpnProtocol*(stream: TLSAsyncStream): string =
  ## Returns the application protocol selected during the TLS handshake
  ## via ALPN. Returns an empty string if no protocol was negotiated.
  ## This proc should be called after the handshake is complete.
  stream.alpn

proc getNegotiatedVersion*(stream: TLSAsyncStream): TLSVersion =
  ## Returns the TLS version the handshake settled on. Calling it before the
  ## handshake has completed is a programming error.
  doAssert stream.handshaked, "The TLS handshake has not completed"
  TLSVersion(stream.version)

proc getPeerCertificates*(stream: TLSAsyncStream): seq[seq[byte]] =
  ## Returns the certificates the peer presented, DER encoded, leaf first.
  ## Empty if the peer sent none. Call it after the handshake and before
  ## the stream is closed.
  ##
  ## BoringSSL backend only.
  var res: seq[seq[byte]]
  if isNil(stream.handle.ssl):
    return res
  let chain = cast[ptr OPENSSL_STACK](
    SSL_get0_peer_certificates(stream.handle.ssl))
  if isNil(chain):
    return res
  for i in 0 ..< int(OPENSSL_sk_num(chain)):
    let buf = cast[ptr CRYPTO_BUFFER](OPENSSL_sk_value(chain, csize_t(i)))
    var der = newSeq[byte](int(CRYPTO_BUFFER_len(buf)))
    if len(der) > 0:
      copyMem(addr der[0], CRYPTO_BUFFER_data(buf), len(der))
    res.add(der)
  res

proc shutdownWait*(stream: TLSAsyncStream) {.
     async: (raises: [CancelledError, AsyncStreamError]).} =
  ## Close the write direction of the TLS session: everything written so far
  ## goes out, then a ``close_notify`` alert, and the writer is marked
  ## finished. Later writes raise, as they do after ``finish()``.
  ##
  ## It does not wait for the peer and does not touch the transport.
  ## ``shutdownWait()`` followed by ``closeWait()`` is a complete close.
  ##
  ## On TLS 1.3, reading keeps working until the peer closes its own
  ## direction. On TLS 1.2 and lower the peer answers and stops sending, so
  ## reads end with a "Closed" ``TLSStreamProtocolError``.
  ##
  ## Nothing is sent if the handshake has not completed.
  ##
  ## BoringSSL backend only. Named after the transport's ``shutdownWait``.
  let writer = stream.writer
  if writer.closed():
    raiseAsyncStreamUseClosedError()

  # Behind the writes that are in progress
  await writer.lock.acquire()
  defer:
    writer.lock.release2()

  if (not(stream.writeFut.isNil) and stream.writeFut.finished()) or
     (not(stream.readFut.isNil) and stream.readFut.finished()):
    await stream.settle()

  stream.checkUsable()
  if writer.closed():
    raiseAsyncStreamUseClosedError()

  if stream.handshaked:
    if not(stream.sentShutdown):
      if not(stream.writeFut.isNil) or BIO_pending(stream.handle.wbio) > 0:
        await stream.flush()
        stream.checkUsable()
        if writer.closed():
          raiseAsyncStreamUseClosedError()
      if not(stream.sentShutdown):
        ERR_clear_error()
        # Exactly once: a second call would start reading the peer's answer
        let res = SSL_shutdown(stream.handle.ssl)
        if res < 0:
          await stream.failWith(stream.sslFailure())
        stream.sentShutdown = true
    await stream.flush()
    stream.checkUsable()
  if writer.state == AsyncStreamState.Running:
    writer.state = AsyncStreamState.Finished

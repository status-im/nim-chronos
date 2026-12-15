#
#          Chronos Asynchronous TLS Stream
#             (c) Copyright 2019-Present
#         Status Research & Development GmbH
#
#              Licensed under either of
#  Apache License, version 2.0, (LICENSE-APACHEv2)
#              MIT license (LICENSE-MIT)

## BoringSSL TLS streams with explicit trust anchors.

{.push raises: [].}

import pkg/boringssl
import std/ssl_certs
import ../asyncstream, ../../config

export asyncstream

# The dependency compiles C++ sources even when the application uses `nim c`.
when defined(macosx) or defined(ios) or defined(android) or defined(freebsd) or
    defined(openbsd):
  {.passl: "-lc++".}
elif defined(linux) or defined(windows) or defined(netbsd) or defined(dragonfly):
  {.passl: "-lstdc++".}

const TLSSessionCacheBufferSize* = chronosTLSSessionCacheBufferSize

type
  TLSStreamError* = object of AsyncStreamError
  TLSStreamInitError* = object of TLSStreamError
  TLSStreamHandshakeError* = object of TLSStreamError
  TLSStreamReadError* = object of TLSStreamError
  TLSStreamWriteError* = object of TLSStreamError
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

  TLSFlags* {.pure.} = enum
    NoVerifyHost
    NoVerifyServerName
    EnforceServerPref
    NoRenegotiation
    TolerateNoClientAuth
    FailOnAlpnMismatch

  ALPNConfig = ref object
    protocols: seq[byte]
    failOnMismatch: bool

  TrustAnchorStoreObj = object
    handle: ptr X509_STORE

  TrustAnchorStore* = ref TrustAnchorStoreObj

  TLSSessionCacheObj = object
    context: ptr SSL_CTX
    alpn: ALPNConfig
    privateKey: TLSPrivateKey
    certificate: TLSCertificate
    trustAnchors: TrustAnchorStore
    flags: set[TLSFlags]
    minVersion, maxVersion: TLSVersion
    capacity: int

  TLSSessionCache* = ref TLSSessionCacheObj

  TLSSessionObj = object
    handle: ptr SSL_SESSION
    serverName: string
    flags: set[TLSFlags]
    trustAnchors: TrustAnchorStore
    privateKey: TLSPrivateKey
    certificate: TLSCertificate

  TLSSession* = ref TLSSessionObj

  TLSConnectionObj = object
    handle: ptr SSL

  TLSAsyncStream* = ref object
    connection: TLSConnectionObj
    rsource: AsyncStreamReader
    wsource: AsyncStreamWriter
    handshakeLock: AsyncLock
    writeLock: AsyncLock
    alpn: ALPNConfig
    session: TLSSession
    serverName: string
    flags: set[TLSFlags]
    handshakeStarted: bool
    trustAnchors: TrustAnchorStore
    privateKey: TLSPrivateKey
    certificate: TLSCertificate
    reader*: TLSStreamReader
    writer*: TLSStreamWriter
    handshaked*: bool
    error: ref AsyncStreamError
    readFut: Future[int].Raising([CancelledError, AsyncStreamError])
    writeFut: Future[void].Raising([CancelledError, AsyncStreamError])
    inputEpoch: uint64
    readBuffer: array[16384, byte]
    writeBuffer: array[16384, byte]

  TLSStreamReader* = ref object of AsyncStreamReader
    stream: TLSAsyncStream

  TLSStreamWriter* = ref object of AsyncStreamWriter
    stream: TLSAsyncStream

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

proc `=destroy`(session: var TLSSessionObj) =
  SSL_SESSION_free(session.handle)
  `=destroy`(session.serverName)
  `=destroy`(session.trustAnchors)
  `=destroy`(session.privateKey)
  `=destroy`(session.certificate)

proc `=destroy`(cache: var TLSSessionCacheObj) =
  SSL_CTX_free(cache.context)
  `=destroy`(cache.alpn)
  `=destroy`(cache.privateKey)
  `=destroy`(cache.certificate)
  `=destroy`(cache.trustAnchors)

proc init*(
    T: typedesc[TLSSessionCache], size = TLSSessionCacheBufferSize
): TLSSessionCache {.raises: [TLSStreamInitError].} =
  ## Share server sessions and rotating ticket keys between connections using
  ## the same credential and trust-store instances and TLS settings.
  ## ``size`` is an approximate byte budget for cached TLS 1.2 session IDs;
  ## BoringSSL manages ticket encryption and key rotation independently.
  if size <= 0:
    raise newException(TLSStreamInitError, "TLS session cache size must be positive")
  TLSSessionCache(capacity: max(1, size div 100))

proc captureSession(
    connection: ptr SSL, session: ptr SSL_SESSION
): cint {.cdecl, gcsafe.} =
  let stream = cast[TLSAsyncStream](SSL_get_ex_data(connection, 0))
  if stream != nil and SSL_SESSION_up_ref(session) == 1:
    stream.session = TLSSession(
      handle: session,
      serverName: stream.serverName,
      flags: stream.flags,
      trustAnchors: stream.trustAnchors,
      privateKey: stream.privateKey,
      certificate: stream.certificate,
    )
  0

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

proc new*(
    T: typedesc[TrustAnchorStore]
): TrustAnchorStore {.raises: [TLSStreamInitError].} =
  ## Load system PEM roots, honoring ``SSL_CERT_FILE`` and ``SSL_CERT_DIR``.
  ERR_clear_error()
  result = TrustAnchorStore(handle: X509_STORE_new())
  if result.handle == nil:
    raise newException(TLSStreamInitError, "Could not allocate system trust store")
  try:
    var loaded = false
    for path in scanSSLCertificates(useEnvVars = true):
      if X509_STORE_load_locations(result.handle, path.cstring, nil) == 1:
        loaded = true
      ERR_clear_error()
    if not loaded:
      raise newException(TLSStreamInitError, "Could not load system certificate roots")
  except OSError as exc:
    raise newException(
      TLSStreamInitError, "Could not load system certificate roots: " & exc.msg
    )

var systemTrustAnchors {.threadvar.}: TrustAnchorStore

proc defaultTrustAnchors(): TrustAnchorStore {.raises: [TLSStreamInitError].} =
  if systemTrustAnchors == nil:
    systemTrustAnchors = TrustAnchorStore.new()
  systemTrustAnchors

proc encodeALPN(
    protocols: openArray[string]
): seq[byte] {.raises: [TLSStreamInitError].} =
  for protocol in protocols:
    if protocol.len notin 1 .. 255:
      raise newException(TLSStreamInitError, "ALPN protocol length must be 1..255")
    if result.len + protocol.len + 1 > 65535:
      raise newException(TLSStreamInitError, "ALPN protocol list is too long")
    result.add(byte(protocol.len))
    for value in protocol:
      result.add(byte(value))

proc selectALPN(
    connection: ptr SSL,
    selected: ptr ptr uint8,
    selectedLen: ptr uint8,
    offered: ptr uint8,
    offeredLen: cuint,
    arg: pointer,
): cint {.cdecl, gcsafe.} =
  let config = cast[ALPNConfig](arg)
  # The first list determines preference order. BoringSSL copies the selection
  # before returning to Nim; config owns this buffer throughout the handshake.
  if config.protocols.len > 0 and
      SSL_select_next_proto(
        selected,
        selectedLen,
        addr config.protocols[0],
        config.protocols.len.cuint,
        offered,
        offeredLen,
      ) == OPENSSL_NPN_NEGOTIATED:
    return SSL_TLSEXT_ERR_OK
  if config.failOnMismatch: SSL_TLSEXT_ERR_ALERT_FATAL else: SSL_TLSEXT_ERR_NOACK

proc verifyWithoutAnchor(
    valid: cint, context: ptr X509_STORE_CTX
): cint {.cdecl, gcsafe.} =
  # Match BearSSL's no-anchor validator without disabling expiry, signatures,
  # key usage, or the separately configured hostname verification.
  if valid == 1:
    return 1
  case X509_STORE_CTX_get_error(context)
  of X509_V_ERR_DEPTH_ZERO_SELF_SIGNED_CERT, X509_V_ERR_SELF_SIGNED_CERT_IN_CHAIN:
    let certificate = X509_STORE_CTX_get_current_cert(context)
    let key = X509_get_pubkey(certificate)
    if key == nil:
      return 0
    result = X509_verify(certificate, key)
    EVP_PKEY_free(key)
  of X509_V_ERR_UNABLE_TO_GET_ISSUER_CERT_LOCALLY,
      X509_V_ERR_UNABLE_TO_VERIFY_LEAF_SIGNATURE, X509_V_ERR_CERT_UNTRUSTED:
    result = 1
  else:
    result = 0

proc initStreams(stream: TLSAsyncStream, bufferSize: int) {.gcsafe.}

proc newTLSStream(
    rsource: AsyncStreamReader,
    wsource: AsyncStreamWriter,
    server: bool,
    serverName: string,
    trustAnchors: TrustAnchorStore,
    privateKey: TLSPrivateKey,
    certificate: TLSCertificate,
    minVersion, maxVersion: TLSVersion,
    alpnProtocols: openArray[string],
    flags: set[TLSFlags],
    bufferSize: int,
    cache: TLSSessionCache,
): TLSAsyncStream {.raises: [TLSStreamInitError].} =
  if bufferSize <= 0:
    raise newException(TLSStreamInitError, "TLS buffer size must be positive")
  if minVersion > maxVersion:
    raise newException(TLSStreamInitError, "Invalid TLS version range")
  if server and (
    privateKey == nil or privateKey.handle == nil or certificate == nil or
    certificate.handles.len == 0
  ):
    raise newException(TLSStreamInitError, "Server credentials are required")
  if not server:
    if trustAnchors == nil or trustAnchors.handle == nil:
      raise newException(TLSStreamInitError, "Trust anchors are required")
    if TLSFlags.NoVerifyServerName notin flags and
        (serverName.len == 0 or '\0' in serverName):
      raise newException(TLSStreamInitError, "A valid server name is required")
  let alpn = ALPNConfig(
    protocols: encodeALPN(alpnProtocols),
    failOnMismatch: TLSFlags.FailOnAlpnMismatch in flags,
  )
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
  if (privateKey == nil) != (certificate == nil):
    raise newException(
      TLSStreamInitError, "Both certificate and privateKey must be provided"
    )
  if privateKey != nil and certificate != nil:
    if privateKey.handle == nil or certificate.handles.len == 0:
      raise newException(TLSStreamInitError, "Invalid TLS credentials")
    requireSuccess SSL_CTX_use_certificate(context, certificate.handles[0])
    requireSuccess SSL_CTX_use_PrivateKey(context, privateKey.handle)
    requireSuccess SSL_CTX_check_private_key(context)
    for i in 1 ..< certificate.handles.len:
      requireSuccess SSL_CTX_add1_chain_cert(context, certificate.handles[i])
  if server and trustAnchors != nil and trustAnchors.handle == nil:
    raise newException(TLSStreamInitError, "Invalid trust anchors")
  if trustAnchors != nil:
    requireSuccess X509_STORE_up_ref(trustAnchors.handle)
    SSL_CTX_set_cert_store(context, trustAnchors.handle)
    if server:
      var mode = cint(SSL_VERIFY_PEER)
      if TLSFlags.TolerateNoClientAuth notin flags:
        mode = mode or SSL_VERIFY_FAIL_IF_NO_PEER_CERT
      SSL_CTX_set_verify(context, mode, nil)
    elif TLSFlags.NoVerifyHost in flags:
      SSL_CTX_set_verify(context, SSL_VERIFY_PEER, verifyWithoutAnchor)
    else:
      SSL_CTX_set_verify(context, SSL_VERIFY_PEER, nil)

  if TLSFlags.EnforceServerPref in flags:
    discard SSL_CTX_set_options(context, uint32(SSL_OP_CIPHER_SERVER_PREFERENCE))

  if server:
    SSL_CTX_set_alpn_select_cb(context, selectALPN, cast[pointer](alpn))
  elif alpn.protocols.len > 0:
    # Unlike most SSL APIs, zero means success here.
    if SSL_CTX_set_alpn_protos(
      context, addr alpn.protocols[0], alpn.protocols.len.csize_t
    ) != 0:
      raise newException(TLSStreamInitError, "Could not configure ALPN protocols")

  result = TLSAsyncStream(
    rsource: rsource,
    wsource: wsource,
    handshakeLock: newAsyncLock(),
    writeLock: newAsyncLock(),
    alpn: alpn,
    serverName: serverName,
    flags: flags,
    trustAnchors: trustAnchors,
    privateKey: privateKey,
    certificate: certificate,
  )
  if not server:
    discard SSL_CTX_set_session_cache_mode(context, SSL_SESS_CACHE_CLIENT)
    SSL_CTX_sess_set_new_cb(context, captureSession)
  var selectedContext = context
  if server and cache != nil:
    if cache.context != nil and cache.privateKey == privateKey and
        cache.certificate == certificate and cache.trustAnchors == trustAnchors and
        cache.flags == flags and cache.minVersion == minVersion and
        cache.maxVersion == maxVersion and cache.alpn.protocols == alpn.protocols:
      selectedContext = cache.context
      result.alpn = cache.alpn
    else:
      # A separate context partitions session IDs and ticket keys whenever
      # credentials or authentication/protocol settings change.
      discard SSL_CTX_set_session_cache_mode(context, SSL_SESS_CACHE_SERVER)
      discard SSL_CTX_sess_set_cache_size(context, cache.capacity.culong)
      const sessionContext = "chronos"
      requireSuccess SSL_CTX_set_session_id_context(
        context, cast[ptr uint8](sessionContext.cstring), sessionContext.len.csize_t
      )
      requireSuccess SSL_CTX_up_ref(context)
      SSL_CTX_free(cache.context)
      cache.context = context
      cache.alpn = alpn
      cache.privateKey = privateKey
      cache.certificate = certificate
      cache.trustAnchors = trustAnchors
      cache.flags = flags
      cache.minVersion = minVersion
      cache.maxVersion = maxVersion
  result.connection.handle = SSL_new(selectedContext)
  if result.connection.handle == nil:
    raise newException(TLSStreamInitError, "Could not allocate TLS connection")
  requireSuccess SSL_set_ex_data(result.connection.handle, 0, cast[pointer](result))
  let incoming = BIO_new(BIO_s_mem())
  let outgoing = BIO_new(BIO_s_mem())
  if incoming == nil or outgoing == nil:
    discard BIO_free(incoming)
    discard BIO_free(outgoing)
    raise newException(TLSStreamInitError, "Could not allocate TLS buffers")
  discard BIO_set_mem_eof_return(incoming, -1)
  SSL_set_bio(result.connection.handle, incoming, outgoing)
  SSL_set_renegotiate_mode(result.connection.handle, ssl_renegotiate_never)
  if server:
    SSL_set_accept_state(result.connection.handle)
  else:
    if TLSFlags.NoVerifyServerName notin flags:
      requireSuccess SSL_set_tlsext_host_name(
        result.connection.handle, serverName.cstring
      )
      requireSuccess X509_VERIFY_PARAM_set1_host(
        SSL_get0_param(result.connection.handle),
        serverName.cstring,
        serverName.len.csize_t,
      )
    SSL_set_connect_state(result.connection.handle)
  result.initStreams(bufferSize)

proc newTLSClientAsyncStream*(
    rsource: AsyncStreamReader,
    wsource: AsyncStreamWriter,
    serverName: string,
    trustAnchors: TrustAnchorStore = nil,
    minVersion = TLSVersion.TLS12,
    maxVersion = TLSVersion.TLS13,
    alpnProtocols: openArray[string] = [],
    flags: set[TLSFlags] = {},
    bufferSize = AsyncStreamDefaultBufferSize,
    certificate: TLSCertificate = nil,
    privateKey: TLSPrivateKey = nil,
): TLSAsyncStream {.raises: [TLSStreamInitError].} =
  ## Create a TLS client with certificate-chain and hostname verification.
  if flags -
      {TLSFlags.NoVerifyHost, TLSFlags.NoVerifyServerName, TLSFlags.NoRenegotiation} !=
      {}:
    raise newException(TLSStreamInitError, "Unsupported TLS client flags")
  let roots =
    if trustAnchors == nil:
      defaultTrustAnchors()
    else:
      trustAnchors
  newTLSStream(
    rsource, wsource, false, serverName, roots, privateKey, certificate, minVersion,
    maxVersion, alpnProtocols, flags, bufferSize, nil,
  )

proc newTLSServerAsyncStream*(
    rsource: AsyncStreamReader,
    wsource: AsyncStreamWriter,
    privateKey: TLSPrivateKey,
    certificate: TLSCertificate,
    minVersion = TLSVersion.TLS12,
    maxVersion = TLSVersion.TLS13,
    flags: set[TLSFlags] = {},
    alpnProtocols: openArray[string] = [],
    bufferSize = AsyncStreamDefaultBufferSize,
    trustAnchors: TrustAnchorStore = nil,
    cache: TLSSessionCache = nil,
): TLSAsyncStream {.raises: [TLSStreamInitError].} =
  ## Create a TLS server. Providing trust anchors enables client authentication.
  if flags - {
    TLSFlags.FailOnAlpnMismatch, TLSFlags.EnforceServerPref, TLSFlags.NoRenegotiation,
    TLSFlags.TolerateNoClientAuth,
  } != {}:
    raise newException(TLSStreamInitError, "Unsupported TLS server flags")
  newTLSStream(
    rsource, wsource, true, "", trustAnchors, privateKey, certificate, minVersion,
    maxVersion, alpnProtocols, flags, bufferSize, cache,
  )

proc cancelIO(stream: TLSAsyncStream) {.async: (raises: []).} =
  let readFut = move(stream.readFut)
  let writeFut = move(stream.writeFut)
  if readFut != nil:
    await readFut.cancelAndWait()
  if writeFut != nil:
    await writeFut.cancelAndWait()

proc failIO(
    stream: TLSAsyncStream, error: ref AsyncStreamError
) {.async: (raises: []).} =
  if stream.error == nil:
    stream.error = error
  if not stream.reader.closed():
    stream.reader.setError(stream.error)
  if not stream.writer.closed():
    stream.writer.setError(stream.error)
  await stream.cancelIO()

proc pump(
    stream: TLSAsyncStream, needRead: bool
) {.async: (raises: [CancelledError, AsyncStreamError]).} =
  # Multiple callers can drive the connection. Consume each transport completion
  # once and retain separate buffers until its read/write has finished.
  let inputEpoch = stream.inputEpoch
  while true:
    if stream.error != nil:
      raise stream.error
    var received = false
    if stream.readFut != nil and stream.readFut.finished():
      let pending = move(stream.readFut)
      if pending.failed() or pending.cancelled():
        raise newException(TLSStreamReadError, pending.error.msg)
      if pending.value == 0:
        raise newException(TLSStreamReadError, "Unexpected EOF in TLS stream")
      if BIO_write(
        SSL_get_rbio(stream.connection.handle),
        addr stream.readBuffer[0],
        pending.value.cint,
      ) != pending.value.cint:
        raise newException(TLSStreamReadError, "Could not buffer TLS input")
      inc stream.inputEpoch
      received = true
    if stream.writeFut != nil and stream.writeFut.finished():
      let pending = move(stream.writeFut)
      if pending.failed() or pending.cancelled():
        raise newException(TLSStreamWriteError, pending.error.msg)
    let outgoing = SSL_get_wbio(stream.connection.handle)
    if stream.writeFut == nil and BIO_pending(outgoing) > 0:
      let count =
        BIO_read(outgoing, addr stream.writeBuffer[0], stream.writeBuffer.len.cint)
      if count <= 0:
        raise newException(TLSStreamWriteError, "Could not drain TLS output")
      stream.writeFut = stream.wsource.write(addr stream.writeBuffer[0], count.int)
    if needRead and (received or stream.inputEpoch != inputEpoch):
      return
    if not needRead and stream.writeFut == nil:
      return
    if needRead and stream.readFut == nil:
      stream.readFut =
        stream.rsource.readOnce(addr stream.readBuffer[0], stream.readBuffer.len)
    if stream.readFut != nil and stream.writeFut != nil:
      discard await race(stream.readFut, stream.writeFut)
    elif stream.writeFut != nil:
      discard await race(FutureBase(stream.writeFut))
    else:
      discard await race(FutureBase(stream.readFut))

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
    while true:
      ERR_clear_error()
      stream.handshakeStarted = true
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
      await stream.pump(error == SSL_ERROR_WANT_READ)
      if status == 1:
        stream.handshaked = true
        return
  except CancelledError as exc:
    await stream.failIO(
      newException(TLSStreamHandshakeError, "TLS handshake cancelled")
    )
    raise exc
  except AsyncStreamError as exc:
    let error = newException(TLSStreamHandshakeError, exc.msg)
    await stream.failIO(error)
    raise error

proc readOnce(
    reader: TLSStreamReader, data: pointer, length: int
): Future[int] {.async: (raises: [CancelledError, AsyncStreamError]).} =
  let stream = reader.stream
  try:
    await stream.handshake()
    while true:
      if stream.error != nil:
        raise stream.error
      ERR_clear_error()
      let count =
        SSL_read(stream.connection.handle, data, min(length, high(cint).int).cint)
      let error =
        if count > 0:
          SSL_ERROR_NONE
        else:
          SSL_get_error(stream.connection.handle, count)
      case error
      of SSL_ERROR_NONE:
        await stream.pump(false)
        return count.int
      of SSL_ERROR_ZERO_RETURN:
        reader.state = AsyncStreamState.Finished
        return 0
      of SSL_ERROR_WANT_READ, SSL_ERROR_WANT_WRITE:
        await stream.pump(error == SSL_ERROR_WANT_READ)
      else:
        raise protocolError("TLS read failed")
  except CancelledError as exc:
    await stream.failIO(newException(TLSStreamReadError, "TLS read cancelled"))
    raise exc
  except AsyncStreamError as exc:
    await stream.failIO(exc)
    raise exc

proc write(
    writer: TLSStreamWriter, data: pointer, length: int
) {.async: (raises: [CancelledError, AsyncStreamError]).} =
  let stream = writer.stream
  await stream.writeLock.acquire()
  defer:
    stream.writeLock.release2()
  try:
    await stream.handshake()
    var offset = 0
    while offset < length:
      if stream.error != nil:
        raise stream.error
      ERR_clear_error()
      # Limit each call to one record to bound the output BIO under backpressure.
      let count = SSL_write(
        stream.connection.handle,
        cast[pointer](cast[uint](data) + uint(offset)),
        min(length - offset, 16384).cint,
      )
      let error =
        if count > 0:
          SSL_ERROR_NONE
        else:
          SSL_get_error(stream.connection.handle, count)
      case error
      of SSL_ERROR_NONE:
        offset += count.int
        await stream.pump(false)
      of SSL_ERROR_WANT_READ, SSL_ERROR_WANT_WRITE:
        await stream.pump(error == SSL_ERROR_WANT_READ)
      else:
        raise protocolError("TLS write failed")
  except CancelledError as exc:
    await stream.failIO(newException(TLSStreamWriteError, "TLS write cancelled"))
    raise exc
  except AsyncStreamError as exc:
    await stream.failIO(exc)
    raise exc

proc finish(
    writer: TLSStreamWriter
) {.async: (raises: [CancelledError, AsyncStreamError]).} =
  let stream = writer.stream
  await stream.writeLock.acquire()
  defer:
    stream.writeLock.release2()
  try:
    await stream.handshake()
    ERR_clear_error()
    let status = SSL_shutdown(stream.connection.handle)
    if status < 0:
      raise protocolError("TLS shutdown failed")
    # Send close_notify without waiting for the peer's close_notify.
    await stream.pump(false)
    writer.state = AsyncStreamState.Finished
  except CancelledError as exc:
    await stream.failIO(newException(TLSStreamWriteError, "TLS shutdown cancelled"))
    raise exc
  except AsyncStreamError as exc:
    await stream.failIO(exc)
    raise exc

proc close(stream: TLSAsyncStream) {.async: (raises: []).} =
  if stream.reader.closed() and stream.writer.closed():
    if stream.error == nil:
      stream.error = newException(TLSStreamError, "TLS stream closed")
    await stream.cancelIO()

proc initStreams(stream: TLSAsyncStream, bufferSize: int) {.gcsafe.} =
  proc readImpl(
      reader: AsyncStreamReader, data: pointer, length: int
  ): Future[int] {.async: (raises: [CancelledError, AsyncStreamError], raw: true).} =
    TLSStreamReader(reader).readOnce(data, length)

  proc writeImpl(
      writer: AsyncStreamWriter, data: pointer, length: int
  ) {.async: (raises: [CancelledError, AsyncStreamError], raw: true).} =
    TLSStreamWriter(writer).write(data, length)

  proc finishImpl(
      writer: AsyncStreamWriter
  ) {.async: (raises: [CancelledError, AsyncStreamError], raw: true).} =
    TLSStreamWriter(writer).finish()

  proc closeReader(reader: AsyncStreamReader) {.async: (raises: [], raw: true).} =
    TLSStreamReader(reader).stream.close()

  proc closeWriter(writer: AsyncStreamWriter) {.async: (raises: [], raw: true).} =
    TLSStreamWriter(writer).stream.close()

  stream.reader = TLSStreamReader(
    stream: stream, rsource: stream.rsource, tsource: stream.rsource.tsource
  )
  stream.writer = TLSStreamWriter(
    stream: stream, wsource: stream.wsource, tsource: stream.wsource.tsource
  )
  var readerVtbl = AsyncStreamReaderVtbl.initSimpleVtbl(readImpl, bufferSize)
  readerVtbl.close = closeReader
  AsyncStreamReader(stream.reader).init(readerVtbl)
  var writerVtbl = AsyncStreamWriterVtbl.initSimpleVtbl(writeImpl)
  writerVtbl.close = closeWriter
  writerVtbl.finish = finishImpl
  AsyncStreamWriter(stream.writer).init(writerVtbl)

proc getSession*(stream: TLSAsyncStream): TLSSession =
  ## Retain the current resumable session after handshake and ticket processing.
  ## TLS 1.3 tickets arrive after the handshake and are processed by reads.
  if stream.session != nil and SSL_SESSION_is_resumable(stream.session.handle) == 1:
    return stream.session

proc setSession*(
    stream: TLSAsyncStream, session: TLSSession
) {.raises: [TLSStreamInitError].} =
  ## Offer a session to the same server with the same verification policy.
  ## Call before starting handshake or application I/O; TLS 1.3 tickets are single-use.
  if stream.handshakeStarted or session == nil or session.handle == nil or
      stream.serverName != session.serverName or stream.flags != session.flags or
      stream.trustAnchors != session.trustAnchors or
      stream.privateKey != session.privateKey or
      stream.certificate != session.certificate:
    raise newException(TLSStreamInitError, "Invalid TLS resumption session")
  if SSL_set_session(stream.connection.handle, session.handle) != 1:
    raise newException(TLSStreamInitError, "Could not set TLS resumption session")

proc sessionReused*(stream: TLSAsyncStream): bool =
  ## Whether the completed handshake resumed an earlier session.
  stream.handshaked and SSL_session_reused(stream.connection.handle) == 1

proc getSelectedAlpnProtocol*(stream: TLSAsyncStream): string =
  ## Return the negotiated ALPN protocol, or an empty string if none was selected.
  var data: ptr uint8
  var length: cuint
  SSL_get0_alpn_selected(stream.connection.handle, addr data, addr length)
  result = newString(int(length))
  if length > 0:
    copyMem(addr result[0], data, int(length))

proc getNegotiatedVersion*(stream: TLSAsyncStream): TLSVersion =
  ## Return the negotiated TLS version after a successful handshake.
  doAssert stream.handshaked
  TLSVersion(SSL_version(stream.connection.handle))

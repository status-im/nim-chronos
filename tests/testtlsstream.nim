#                Chronos Test Suite
#            (c) Copyright 2026-Present
#         Status Research & Development GmbH
#
#              Licensed under either of
#  Apache License, version 2.0, (LICENSE-APACHEv2)
#              MIT license (LICENSE-MIT)
import unittest2
import stew/byteutils
import ../chronos/config
import ../chronos/unittest2/asynctests
import ../chronos/streams/tlsstream
import ./tlsfixtures

{.used.}

when chronosBoringSSL:
  import std/importutils
  import boringssl

  privateAccess(TLSAsyncStream)
  privateAccess(typeof(default(TLSAsyncStream).handle))

  var savedSession {.threadvar.}: ptr SSL_SESSION
    ## The last session BoringSSL offered to the test client for reuse.

  # BoringSSL calls `saveSession`, so its parameters have BoringSSL's C types.
  {.emit: """/*TYPESECTION*/
struct ssl_st;
struct ssl_session_st;
""".}

  type
    CSsl {.importc: "struct ssl_st", incompleteStruct.} = object
    CSslSession {.importc: "struct ssl_session_st", incompleteStruct.} = object

  proc saveSession(ssl: ptr CSsl, session: ptr CSslSession): cint {.cdecl.} =
    # Returning 1 takes ownership of `session`
    if not(isNil(savedSession)):
      SSL_SESSION_free(savedSession)
    savedSession = cast[ptr SSL_SESSION](session)
    1

  # Through `pointer`, because Nim 2.0 drops a cast between two proc types
  let saveSessionPtr = cast[pointer](saveSession)

  proc dropSavedSession() =
    if not(isNil(savedSession)):
      SSL_SESSION_free(savedSession)
      savedSession = nil

when not chronosBoringSSL:
  # For `X509TrustAnchor`, the form in which BearSSL takes trust anchors
  import bearssl/x509

type
  Peer = ref object
    ## One end of a TCP connection, with the TLS stream that runs on it.
    transp: StreamTransport
    reader: AsyncStreamReader
    writer: AsyncStreamWriter
    tls: TLSAsyncStream

  Link = object
    ## A TCP connection over the loopback interface: `s` is the accepted
    ## side, `c` the connecting side.
    server: StreamServer
    s, c: Peer

proc newPeer(transp: StreamTransport): Peer =
  Peer(transp: transp, reader: newAsyncStreamReader(transp),
       writer: newAsyncStreamWriter(transp))

proc newLink(): Future[Link] {.async.} =
  let
    server = createStreamServer(initTAddress("127.0.0.1:0"),
                                flags = {ServerFlags.ReuseAddr})
    accepted = server.accept()
    ctransp = await connect(server.localAddress())
    stransp = await accepted
  Link(server: server, s: newPeer(stransp), c: newPeer(ctransp))

proc closeWait(peer: Peer) {.async.} =
  if not(isNil(peer.tls)):
    await peer.tls.reader.closeWait()
    await peer.tls.writer.closeWait()
  await peer.reader.closeWait()
  await peer.writer.closeWait()
  await peer.transp.closeWait()

proc closeWait(link: Link) {.async.} =
  await link.c.closeWait()
  await link.s.closeWait()
  await link.server.closeWait()

proc connectTls(link: Link): Future[tuple[server, client: ref CatchableError]] {.
     async.} =
  ## Runs both handshakes and returns the error of each side, `nil` when it
  ## succeeded. A side that fails is closed at once, so that the other side
  ## never waits for it forever.
  let
    sfut = link.s.tls.handshake()
    cfut = link.c.tls.handshake()
  discard await race(sfut, cfut)
  if sfut.finished() and sfut.failed():
    await link.s.closeWait()
  if cfut.finished() and cfut.failed():
    await link.c.closeWait()
  await allFutures(sfut, cfut)
  (
    (if sfut.failed(): sfut.error else: nil),
    (if cfut.failed(): cfut.error else: nil)
  )

proc tlsLink(version: TLSVersion): Future[Link] {.async.} =
  ## A connected pair of TLS streams that negotiated `version`.
  let
    key = TLSPrivateKey.init(SelfSignedRsaKey)
    cert = TLSCertificate.init(SelfSignedRsaCert)
    link = await newLink()
  link.s.tls = newTLSServerAsyncStream(
    link.s.reader, link.s.writer, key, cert,
    minVersion = version, maxVersion = version)
  link.c.tls = newTLSClientAsyncStream(
    link.c.reader, link.c.writer, "",
    minVersion = version, maxVersion = version,
    flags = {NoVerifyHost, NoVerifyServerName})
  let errors = await link.connectTls()
  doAssert isNil(errors.server) and isNil(errors.client), "handshake failed"
  link

proc echoCheck(a, b: Peer, text: string): Future[bool] {.async.} =
  ## Sends `text` from `a` to `b` and reports whether it arrived.
  await a.tls.writer.write(text)
  let data = await b.tls.reader.read(len(text))
  string.fromBytes(data) == text

proc tryRead(peer: Peer): Future[bool] {.async.} =
  ## Handshakes and reads one byte. Reports whether a byte arrived, and never
  ## raises.
  try:
    await peer.tls.handshake()
    let data = await peer.tls.reader.read(1)
    return len(data) == 1
  except AsyncStreamError:
    return false

proc canBeRoot(pem: string): bool =
  ## Whether `testRoots` can make the fixture certificate `pem` a root in
  ## this build.
  when chronosBoringSSL:
    true
  else:
    # The BearSSL backend takes trust anchors as BearSSL structs only. Two
    # of the fixtures exist in that form, see `tlsfixtures`.
    pem == SelfSignedRsaCert or pem == SelfSignedEcCert

proc testRoots(pems: varargs[string]): TrustAnchorStore =
  ## A store that trusts the given fixture certificates and nothing else.
  when chronosBoringSSL:
    var bundle = ""
    for pem in pems:
      bundle.add(pem)
    TrustAnchorStore.new(bundle)
  else:
    var anchors: seq[X509TrustAnchor]
    for pem in pems:
      doAssert canBeRoot(pem), "no BearSSL trust anchors for this fixture"
      if pem == SelfSignedRsaCert:
        anchors.add(SelfSignedTrustAnchors[0])
      else:
        anchors.add(SelfSignedEcTrustAnchors[0])
    TrustAnchorStore.new(anchors)

template checkHandshake(errors: tuple[server, client: ref CatchableError],
                        accepted: bool) =
  ## `accepted`: both handshakes succeeded. Otherwise: the client refused
  ## the server with a protocol error.
  let outcome = errors # `errors` may be an `await`: evaluate it once
  if accepted:
    check:
      isNil(outcome.server)
      isNil(outcome.client)
  else:
    check:
      not(isNil(outcome.client))
      outcome.client of TLSStreamProtocolError

suite "TLS stream":
  setup:
    let counters = getTrackerCounters()
  teardown:
    checkLeaks(counters)

  asyncTest "Client and server exchange data":
    let link = await tlsLink(TLSVersion.TLS12)
    check:
      await echoCheck(link.c, link.s, "ping")
      await echoCheck(link.s, link.c, "pong")
    await link.closeWait()

  test "Qualified names resolve through chronos/streams/tlsstream":
    var store: tlsstream.TrustAnchorStore
    let version = tlsstream.TLSVersion.TLS12
    check:
      isNil(store)
      version == TLSVersion.TLS12

  const RootCases = [
    # (test name, the client's roots, server key, server certificate, does
    #  the client accept the server?)
    ("RSA root", @[SelfSignedRsaCert], SelfSignedRsaKey, SelfSignedRsaCert,
     true),
    ("EC root", @[SelfSignedEcCert], SelfSignedEcKey, SelfSignedEcCert, true),
    ("bundle of two", @[SelfSignedRsaCert, SelfSignedEcCert], SelfSignedEcKey,
     SelfSignedEcCert, true),
    ("wrong root", @[SelfSignedEcCert], SelfSignedRsaKey, SelfSignedRsaCert,
     false),
    ("wrong root for leaf certificate", @[SelfSignedEcCert], ChainLeafEcKey,
     ChainLeafEcCert, false),
    # The certificates below have no BearSSL trust anchor fixture
    ("CA root with leaf certificate", @[ChainRootEcCert], ChainLeafEcKey,
     ChainLeafEcCert, true),
    ("CA root with leaf and root chain", @[ChainRootEcCert], ChainLeafEcKey,
     ChainLeafEcCert & ChainRootEcCert, true),
    ("pinned non-CA leaf certificate", @[ChainLeafEcCert], ChainLeafEcKey,
     ChainLeafEcCert, true),
  ]

  for (name, roots, serverKey, serverCert, accepted) in RootCases:
    var canRun = true
    for r in roots:
      if not canBeRoot(r):
        canRun = false
    if not canRun:
      continue
    asyncTest "Custom roots [" & name & "]":
      let
        key = TLSPrivateKey.init(serverKey)
        cert = TLSCertificate.init(serverCert)
        store = testRoots(roots)
      # The store has to keep alive everything it points to
      GC_fullCollect()
      let link = await newLink()
      link.s.tls = newTLSServerAsyncStream(
        link.s.reader, link.s.writer, key, cert)
      link.c.tls = newTLSClientAsyncStream(
        link.c.reader, link.c.writer, "",
        flags = {NoVerifyServerName}, trustAnchors = store)
      let errors = await link.connectTls()
      checkHandshake(errors, accepted)
      if accepted and isNil(errors.server) and isNil(errors.client):
        check await echoCheck(link.s, link.c, "hello")
      await link.closeWait()

  const NameCases = [
    # (test name, server key, server certificate, the name the client asks
    #  for, does the client accept the server?)
    ("common name with digits, dots and a colon", SelfSignedRsaKey,
     SelfSignedRsaCert, "127.0.0.1:43808", true),
    ("wrong name", SelfSignedRsaKey, SelfSignedRsaCert, "wrong.example.com",
     false),
    # The certificates below have no BearSSL trust anchor fixture
    ("common name", SelfSignedRsaKey2, SelfSignedRsaCert2,
     "chronos-server-test.com", true),
    ("subjectAltName", SanEcKey, SanEcCert, "chronos-san-test.com", true),
    ("common name is ignored when there is a subjectAltName", SanEcKey,
     SanEcCert, "chronos-cn-ignored.com", false),
  ]

  for (name, serverKey, serverCert, serverName, accepted) in NameCases:
    if not canBeRoot(serverCert):
      continue
    asyncTest "Server name check [" & name & "]":
      let
        key = TLSPrivateKey.init(serverKey)
        cert = TLSCertificate.init(serverCert)
        link = await newLink()
      link.s.tls = newTLSServerAsyncStream(
        link.s.reader, link.s.writer, key, cert)
      # The server's own certificate is the only root the client trusts
      link.c.tls = newTLSClientAsyncStream(
        link.c.reader, link.c.writer, serverName,
        trustAnchors = testRoots(serverCert))
      checkHandshake(await link.connectTls(), accepted)
      await link.closeWait()

  const NoFlags: set[TLSFlags] = {}

  const FlagCases = [
    # The server presents a self-signed certificate named
    # chronos-server-test.com, which the client's default roots do not know.
    # (test name, client flags, the name the client asks for, accepted?)
    ("NoVerifyHost, right name", {NoVerifyHost}, "chronos-server-test.com",
     true),
    ("NoVerifyHost, wrong name", {NoVerifyHost}, "wrong.example.com", false),
    ("NoVerifyHost and NoVerifyServerName",
     {NoVerifyHost, NoVerifyServerName}, "", true),
    ("NoVerifyServerName, untrusted certificate", {NoVerifyServerName}, "",
     false),
    ("no flags, untrusted certificate", NoFlags, "chronos-server-test.com",
     false),
  ]

  for (name, clientFlags, serverName, accepted) in FlagCases:
    asyncTest "Verification flags [" & name & "]":
      let
        key = TLSPrivateKey.init(SelfSignedRsaKey2)
        cert = TLSCertificate.init(SelfSignedRsaCert2)
        link = await newLink()
      link.s.tls = newTLSServerAsyncStream(
        link.s.reader, link.s.writer, key, cert)
      link.c.tls = newTLSClientAsyncStream(
        link.c.reader, link.c.writer, serverName, flags = clientFlags)
      checkHandshake(await link.connectTls(), accepted)
      await link.closeWait()

  const ChainNoVerifyCases = [
    # Non-CA leaf signed by an unknown CA, subjectAltName chronos-chain-test.com.
    # (test name, server certificate(s), server name, accepted?)
    ("leaf alone, right name", ChainLeafEcCert, "chronos-chain-test.com", true),
    ("leaf and root, right name", ChainLeafEcCert & ChainRootEcCert,
     "chronos-chain-test.com", true),
    ("leaf alone, wrong name", ChainLeafEcCert, "wrong.example.com", false),
  ]

  for (name, serverCert, serverName, accepted) in ChainNoVerifyCases:
    asyncTest "NoVerifyHost with unknown issuer [" & name & "]":
      let
        key = TLSPrivateKey.init(ChainLeafEcKey)
        cert = TLSCertificate.init(serverCert)
        link = await newLink()
      link.s.tls = newTLSServerAsyncStream(
        link.s.reader, link.s.writer, key, cert)
      link.c.tls = newTLSClientAsyncStream(
        link.c.reader, link.c.writer, serverName, flags = {NoVerifyHost})
      checkHandshake(await link.connectTls(), accepted)
      await link.closeWait()

  const ExpiredCases = [
    # (test name, client flags, is the expired certificate also the client's
    #  only root?)
    ("NoVerifyHost does not skip the dates",
     {NoVerifyHost, NoVerifyServerName}, false),
    # The expired certificate has no BearSSL trust anchor fixture
    ("trusted root", {NoVerifyServerName}, true),
  ]

  for (name, clientFlags, trusted) in ExpiredCases:
    if trusted and not canBeRoot(ExpiredEcCert):
      continue
    asyncTest "Expired certificate is refused [" & name & "]":
      let
        key = TLSPrivateKey.init(ExpiredEcKey)
        cert = TLSCertificate.init(ExpiredEcCert)
        link = await newLink()
      link.s.tls = newTLSServerAsyncStream(
        link.s.reader, link.s.writer, key, cert)
      link.c.tls =
        if trusted:
          newTLSClientAsyncStream(
            link.c.reader, link.c.writer, "", flags = clientFlags,
            trustAnchors = testRoots(ExpiredEcCert))
        else:
          newTLSClientAsyncStream(
            link.c.reader, link.c.writer, "", flags = clientFlags)
      checkHandshake(await link.connectTls(), false)
      await link.closeWait()

  const KeyCases = [
    ("RSA", SelfSignedRsaKey, SelfSignedRsaCert),
    ("EC P-256", SelfSignedEcKey, SelfSignedEcCert),
    ("EC P-384", P384EcKey, P384EcCert),
  ]

  for (name, serverKey, serverCert) in KeyCases:
    asyncTest "Server certificate key type [" & name & "]":
      let
        key = TLSPrivateKey.init(serverKey)
        cert = TLSCertificate.init(serverCert)
        link = await newLink()
      # Both flags act on the server only and must not get in the way
      link.s.tls = newTLSServerAsyncStream(
        link.s.reader, link.s.writer, key, cert,
        flags = {TLSFlags.EnforceServerPref, TLSFlags.NoRenegotiation})
      link.c.tls = newTLSClientAsyncStream(
        link.c.reader, link.c.writer, "",
        flags = {NoVerifyHost, NoVerifyServerName})
      let errors = await link.connectTls()
      checkHandshake(errors, true)
      if isNil(errors.server) and isNil(errors.client):
        check await echoCheck(link.c, link.s, "ping")
      await link.closeWait()

  asyncTest "Small bufferSize still moves large data":
    let
      key = TLSPrivateKey.init(SelfSignedRsaKey)
      cert = TLSCertificate.init(SelfSignedRsaCert)
      link = await newLink()
    var data = newSeq[byte](70_000)
    for i in 0 ..< len(data):
      data[i] = byte(i mod 251)
    link.s.tls = newTLSServerAsyncStream(
      link.s.reader, link.s.writer, key, cert, bufferSize = 1024)
    link.c.tls = newTLSClientAsyncStream(
      link.c.reader, link.c.writer, "", bufferSize = 1024,
      flags = {NoVerifyHost, NoVerifyServerName})
    let errors = await link.connectTls()
    checkHandshake(errors, true)
    if isNil(errors.server) and isNil(errors.client):
      let writing = link.s.tls.writer.write(data)
      let received = await link.c.tls.reader.read(len(data))
      await writing
      check received == data
    await link.closeWait()

  asyncTest "TLS inside TLS":
    let
      key = TLSPrivateKey.init(SelfSignedRsaKey2)
      cert = TLSCertificate.init(SelfSignedRsaCert2)
      link = await tlsLink(TLSVersion.TLS12)
      innerServer = newTLSServerAsyncStream(
        link.s.tls.reader, link.s.tls.writer, key, cert)
      innerClient = newTLSClientAsyncStream(
        link.c.tls.reader, link.c.tls.writer, "",
        flags = {NoVerifyHost, NoVerifyServerName})
      sfut = innerServer.handshake()
      cfut = innerClient.handshake()
    await allFutures(sfut, cfut)
    check:
      sfut.completed()
      cfut.completed()
    if sfut.completed() and cfut.completed():
      await innerClient.writer.write("inner")
      let data = await innerServer.reader.read(5)
      check string.fromBytes(data) == "inner"
    await innerClient.reader.closeWait()
    await innerClient.writer.closeWait()
    await innerServer.reader.closeWait()
    await innerServer.writer.closeWait()
    await link.closeWait()

  asyncTest "Server with a session cache serves several connections":
    let
      key = TLSPrivateKey.init(SelfSignedRsaKey)
      cert = TLSCertificate.init(SelfSignedRsaCert)
      cache = TLSSessionCache.init()
    for _ in 0 ..< 3:
      let link = await newLink()
      link.s.tls = newTLSServerAsyncStream(
        link.s.reader, link.s.writer, key, cert, cache = cache)
      link.c.tls = newTLSClientAsyncStream(
        link.c.reader, link.c.writer, "",
        flags = {NoVerifyHost, NoVerifyServerName})
      let errors = await link.connectTls()
      checkHandshake(errors, true)
      if isNil(errors.server) and isNil(errors.client):
        check await echoCheck(link.s, link.c, "hello")
      await link.closeWait()

  const AlpnCases = [
    # (test name, server protocols, client protocols, FailOnAlpnMismatch?,
    #  does the handshake work?, protocol both sides end up with)
    ("server preference wins", @["h2", "http/1.1"], @["http/1.1", "h2"],
     false, true, "h2"),
    ("no common protocol", @["h2"], @["http/1.1"], false, true, ""),
    ("no common protocol, FailOnAlpnMismatch", @["h2"], @["http/1.1"], true,
     false, ""),
  ]

  for (name, serverProtos, clientProtos, strict, works, selected) in AlpnCases:
    asyncTest "ALPN [" & name & "]":
      let
        key = TLSPrivateKey.init(SelfSignedRsaKey)
        cert = TLSCertificate.init(SelfSignedRsaCert)
        link = await newLink()
        serverFlags =
          if strict: {TLSFlags.FailOnAlpnMismatch} else: {}
      link.s.tls = newTLSServerAsyncStream(
        link.s.reader, link.s.writer, key, cert, flags = serverFlags,
        alpnProtocols = serverProtos)
      link.c.tls = newTLSClientAsyncStream(
        link.c.reader, link.c.writer, "",
        flags = {NoVerifyHost, NoVerifyServerName},
        alpnProtocols = clientProtos)
      let errors = await link.connectTls()
      if works:
        checkHandshake(errors, true)
        if isNil(errors.server) and isNil(errors.client):
          check:
            getSelectedAlpnProtocol(link.s.tls) == selected
            getSelectedAlpnProtocol(link.c.tls) == selected
      else:
        check not(isNil(errors.server))
      await link.closeWait()

  const ClosingVersions =
    when chronosBoringSSL:
      [TLSVersion.TLS12, TLSVersion.TLS13]
    else:
      [TLSVersion.TLS12]

  for version in ClosingVersions:
    asyncTest "finish() sends nothing and reading goes on [" & $version & "]":
      let link = await tlsLink(version)
      await link.c.tls.writer.finish()
      for text in ["one", "two", "three"]:
        check await echoCheck(link.s, link.c, text)
      await link.closeWait()

    asyncTest "Transport closed without close_notify is a normal end [" &
              $version & "]":
      let link = await tlsLink(version)
      await link.s.tls.writer.write("last words")
      await link.s.closeWait()
      let data = await link.c.tls.reader.read()
      check:
        string.fromBytes(data) == "last words"
        link.c.tls.reader.atEof()
      await link.closeWait()

    asyncTest "Connection cut during the handshake [" & $version & "]":
      let link = await newLink()
      link.c.tls = newTLSClientAsyncStream(
        link.c.reader, link.c.writer, "",
        minVersion = version, maxVersion = version,
        flags = {NoVerifyHost, NoVerifyServerName})
      let handshaking = link.c.tls.handshake()
      # The other side is a plain TCP peer that hangs up
      await link.s.closeWait()
      expect(AsyncStreamError):
        await handshaking
      await link.closeWait()

    asyncTest "Cancelled read does not drop an in-flight write [" &
              $version & "]":
      type
        GateWriter = ref object of AsyncStreamWriter
          inner: AsyncStreamWriter
          open: AsyncEvent
          blocked: AsyncEvent

        SignalReader = ref object of AsyncStreamReader
          inner: AsyncStreamReader
          armed: bool
          reached: AsyncEvent

      proc newGateWriter(inner: AsyncStreamWriter): GateWriter =
        let res = GateWriter(
          inner: inner,
          open: newAsyncEvent(),
          blocked: newAsyncEvent(),
          tsource: inner.tsource)
        res.open.fire()
        proc writeImpl(wstream: AsyncStreamWriter, pbytes: pointer,
                       nbytes: int) {.
             async: (raises: [CancelledError, AsyncStreamError]).} =
          let g = GateWriter(wstream)
          if not(g.open.isSet()):
            g.blocked.fire()
          await g.open.wait()
          await g.inner.write(pbytes, nbytes)
        init(AsyncStreamWriter(res),
             AsyncStreamWriterVtbl.initSimpleVtbl(writeImpl))
        res

      proc newSignalReader(inner: AsyncStreamReader): SignalReader =
        let res = SignalReader(
          inner: inner,
          reached: newAsyncEvent(),
          tsource: inner.tsource)
        proc readOnceImpl(rstream: AsyncStreamReader, pbytes: pointer,
                          nbytes: int): Future[int] {.
             async: (raises: [CancelledError, AsyncStreamError]).} =
          let r = SignalReader(rstream)
          if r.armed:
            r.armed = false
            r.reached.fire()
          await r.inner.readOnce(pbytes, nbytes)
        init(AsyncStreamReader(res),
             AsyncStreamReaderVtbl.initSimpleVtbl(readOnceImpl))
        res

      let
        key = TLSPrivateKey.init(SelfSignedRsaKey)
        cert = TLSCertificate.init(SelfSignedRsaCert)
        link = await newLink()
        sreader = newSignalReader(link.c.reader)
        gwriter = newGateWriter(link.c.writer)
      link.s.tls = newTLSServerAsyncStream(
        link.s.reader, link.s.writer, key, cert,
        minVersion = version, maxVersion = version)
      link.c.tls = newTLSClientAsyncStream(
        sreader, gwriter, "",
        minVersion = version, maxVersion = version,
        flags = {NoVerifyHost, NoVerifyServerName})
      let errors = await link.connectTls()
      checkHandshake(errors, true)

      # Start a read that gets nothing, and wait until it reaches the transport
      sreader.armed = true
      let rfut = link.c.tls.reader.read(1)
      check await sreader.reached.wait().withTimeout(5.seconds)

      # Hold outgoing writes back and write more than one TLS record (16384 B)
      var data = newSeq[byte](50_000)
      for i in 0 ..< len(data):
        data[i] = byte(i mod 251)
      gwriter.open.clear()
      let wfut = link.c.tls.writer.write(data)
      check await gwriter.blocked.wait().withTimeout(5.seconds)

      # Cancel the read while the write is in flight, then let writes proceed
      await rfut.cancelAndWait()
      gwriter.open.fire()

      let recvFut = link.s.tls.reader.read(len(data))
      let recvDone = await recvFut.withTimeout(5.seconds)
      check:
        recvDone
        recvFut.completed()
      if recvFut.completed():
        check recvFut.read() == data
      elif not(recvFut.finished()):
        await recvFut.cancelAndWait()

      let writeDone = await wfut.withTimeout(5.seconds)
      check:
        writeDone
        wfut.completed()
      if not(wfut.finished()):
        await wfut.cancelAndWait()

      await link.c.tls.reader.closeWait()
      await link.c.tls.writer.closeWait()
      link.c.tls = nil
      await sreader.closeWait()
      await gwriter.closeWait()
      await link.closeWait()

  when chronosBoringSSL:
    test "TrustAnchorStore.new rejects bad PEM":
      const
        garbage =
          "-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n"
        truncated = SelfSignedRsaCert[0 ..< len(SelfSignedRsaCert) div 2]
      for bad in [
        "",                           # empty
        "hello world\n",              # no PEM at all
        SelfSignedRsaKey,             # a key, no certificate
        garbage,                      # a block that is not a certificate
        truncated,                    # cut in the middle
        SelfSignedRsaCert & garbage,  # a good certificate, then a bad one
      ]:
        expect(TLSStreamProtocolError):
          discard TrustAnchorStore.new(bad)

    const VersionCases = [
      # (minVersion, maxVersion, the version that must be negotiated)
      (TLSVersion.TLS10, TLSVersion.TLS10, TLSVersion.TLS10),
      (TLSVersion.TLS11, TLSVersion.TLS11, TLSVersion.TLS11),
      (TLSVersion.TLS12, TLSVersion.TLS12, TLSVersion.TLS12),
      (TLSVersion.TLS13, TLSVersion.TLS13, TLSVersion.TLS13),
      (TLSVersion.TLS12, TLSVersion.TLS13, TLSVersion.TLS13),
    ]

    for (lo, hi, expected) in VersionCases:
      asyncTest "Versions " & $lo & " to " & $hi & " give " & $expected:
        let
          key = TLSPrivateKey.init(SelfSignedRsaKey)
          cert = TLSCertificate.init(SelfSignedRsaCert)
          link = await newLink()
        link.s.tls = newTLSServerAsyncStream(
          link.s.reader, link.s.writer, key, cert,
          minVersion = lo, maxVersion = hi)
        link.c.tls = newTLSClientAsyncStream(
          link.c.reader, link.c.writer, "",
          minVersion = lo, maxVersion = hi,
          flags = {NoVerifyHost, NoVerifyServerName})
        let errors = await link.connectTls()
        check:
          isNil(errors.server)
          isNil(errors.client)
        if isNil(errors.server) and isNil(errors.client):
          check:
            link.s.tls.getNegotiatedVersion() == expected
            link.c.tls.getNegotiatedVersion() == expected
            await echoCheck(link.c, link.s, "ping")
            await echoCheck(link.s, link.c, "pong")
        await link.closeWait()

    asyncTest "Default settings give TLS 1.3":
      let
        key = TLSPrivateKey.init(SelfSignedRsaKey)
        cert = TLSCertificate.init(SelfSignedRsaCert)
        link = await newLink()
      link.s.tls = newTLSServerAsyncStream(
        link.s.reader, link.s.writer, key, cert)
      link.c.tls = newTLSClientAsyncStream(
        link.c.reader, link.c.writer, "",
        flags = {NoVerifyHost, NoVerifyServerName})
      let errors = await link.connectTls()
      check:
        isNil(errors.server)
        isNil(errors.client)
      if isNil(errors.server) and isNil(errors.client):
        check:
          link.s.tls.getNegotiatedVersion() == TLSVersion.TLS13
          link.c.tls.getNegotiatedVersion() == TLSVersion.TLS13
      await link.closeWait()

    asyncTest "Server accepts a trusted client certificate":
      let
        key = TLSPrivateKey.init(SelfSignedRsaKey)
        cert = TLSCertificate.init(SelfSignedRsaCert)
        clientKey = TLSPrivateKey.init(SelfSignedEcKey)
        clientCert = TLSCertificate.init(SelfSignedEcCert)
        link = await newLink()
      link.s.tls = newTLSServerAsyncStream(
        link.s.reader, link.s.writer, key, cert,
        trustAnchors = TrustAnchorStore.new(SelfSignedEcCert))
      link.c.tls = newTLSClientAsyncStream(
        link.c.reader, link.c.writer, "",
        flags = {NoVerifyHost, NoVerifyServerName},
        certificate = clientCert, privateKey = clientKey)
      let errors = await link.connectTls()
      check:
        isNil(errors.server)
        isNil(errors.client)
      if isNil(errors.server) and isNil(errors.client):
        check await echoCheck(link.s, link.c, "welcome")
      await link.closeWait()

    asyncTest "Server accepts a client certificate signed by a trusted CA":
      let
        key = TLSPrivateKey.init(SelfSignedRsaKey)
        cert = TLSCertificate.init(SelfSignedRsaCert)
        clientKey = TLSPrivateKey.init(ChainLeafEcKey)
        clientCert = TLSCertificate.init(ChainLeafEcCert)
        link = await newLink()
      link.s.tls = newTLSServerAsyncStream(
        link.s.reader, link.s.writer, key, cert,
        trustAnchors = TrustAnchorStore.new(ChainRootEcCert))
      link.c.tls = newTLSClientAsyncStream(
        link.c.reader, link.c.writer, "",
        flags = {NoVerifyHost, NoVerifyServerName},
        certificate = clientCert, privateKey = clientKey)
      let errors = await link.connectTls()
      check:
        isNil(errors.server)
        isNil(errors.client)
      if isNil(errors.server) and isNil(errors.client):
        let peerCerts = link.s.tls.getPeerCertificates()
        check:
          len(peerCerts) == 1
          peerCerts[0] == pemDecode(ChainLeafEcCert)[0].data
          await echoCheck(link.s, link.c, "welcome")
      await link.closeWait()

    const ClientAuthFailures = [
      # (test name, does the client present a certificate?)
      ("no client certificate", false),
      ("untrusted client certificate", true),
    ]

    for (name, present) in ClientAuthFailures:
      asyncTest "Server refuses a client [" & name & "]":
        let
          key = TLSPrivateKey.init(SelfSignedRsaKey)
          cert = TLSCertificate.init(SelfSignedRsaCert)
          link = await newLink()
        # The server trusts only the EC certificate
        link.s.tls = newTLSServerAsyncStream(
          link.s.reader, link.s.writer, key, cert,
          trustAnchors = TrustAnchorStore.new(SelfSignedEcCert))
        link.c.tls =
          if present:
            newTLSClientAsyncStream(
              link.c.reader, link.c.writer, "",
              flags = {NoVerifyHost, NoVerifyServerName},
              certificate = cert, privateKey = key)
          else:
            newTLSClientAsyncStream(
              link.c.reader, link.c.writer, "",
              flags = {NoVerifyHost, NoVerifyServerName})
        # On TLS 1.3 the client's handshake ends before the server has looked
        # at the client certificate. So the server side is what is asserted,
        # and the client is only driven until it stops.
        let clientGotData = link.c.tryRead()
        var serverError: ref CatchableError
        try:
          await link.s.tls.handshake()
        except AsyncStreamError as exc:
          serverError = exc
        await link.s.closeWait()
        check:
          not(isNil(serverError))
          not(await clientGotData)
        await link.closeWait()

    asyncTest "TolerateNoClientAuth lets a client without certificate in":
      let
        key = TLSPrivateKey.init(SelfSignedRsaKey)
        cert = TLSCertificate.init(SelfSignedRsaCert)
        link = await newLink()
      link.s.tls = newTLSServerAsyncStream(
        link.s.reader, link.s.writer, key, cert,
        flags = {TLSFlags.TolerateNoClientAuth},
        trustAnchors = TrustAnchorStore.new(SelfSignedEcCert))
      link.c.tls = newTLSClientAsyncStream(
        link.c.reader, link.c.writer, "",
        flags = {NoVerifyHost, NoVerifyServerName})
      let errors = await link.connectTls()
      check:
        isNil(errors.server)
        isNil(errors.client)
      if isNil(errors.server) and isNil(errors.client):
        check await echoCheck(link.s, link.c, "welcome")
      await link.closeWait()

    proc readClosed(peer: Peer): Future[bool] {.async.} =
      ## True when reading reports the peer's close_notify.
      try:
        discard await peer.tls.reader.read(1)
        return false
      except TLSStreamProtocolError as exc:
        return exc.msg == "Closed"

    for version in ClosingVersions:
      asyncTest "The peer calls shutdownWait [" & $version & "]":
        let link = await tlsLink(version)
        await link.s.tls.shutdownWait()
        check await link.c.readClosed()
        if version == TLSVersion.TLS13:
          # Half-close: only the peer's direction is closed
          check await echoCheck(link.c, link.s, "still here")
        else:
          # A close ends both directions
          expect(AsyncStreamError):
            await link.c.tls.writer.write("too late")
        await link.closeWait()

      asyncTest "shutdownWait, then read [" & $version & "]":
        let link = await tlsLink(version)
        await link.c.tls.shutdownWait()
        check await link.s.readClosed()
        if version == TLSVersion.TLS13:
          # The server saw our close, keeps sending, then closes its side
          await link.s.tls.writer.write("goodbye")
          await link.s.tls.shutdownWait()
          let data = await link.c.tls.reader.read(7)
          check string.fromBytes(data) == "goodbye"
        # TLS 1.2: the server has answered our close_notify with its own
        check await link.c.readClosed()
        await link.closeWait()

      asyncTest "shutdownWait, then write [" & $version & "]":
        let link = await tlsLink(version)
        await link.c.tls.shutdownWait()
        expect(AsyncStreamError):
          await link.c.tls.writer.write("too late")
        await link.closeWait()

      asyncTest "Both sides call shutdownWait [" & $version & "]":
        let link = await tlsLink(version)
        await link.c.tls.shutdownWait()
        await link.s.tls.shutdownWait()
        check:
          await link.c.readClosed()
          await link.s.readClosed()
        await link.closeWait()

    proc connectOnce(cache: TLSSessionCache, version: TLSVersion,
                     offer: ptr SSL_SESSION): Future[bool] {.async.} =
      ## One connection to a server that uses `cache`. The client offers
      ## `offer` for resumption when it is not nil. Returns whether the
      ## session was resumed.
      let
        key = TLSPrivateKey.init(SelfSignedRsaKey)
        cert = TLSCertificate.init(SelfSignedRsaCert)
        link = await newLink()
      # ALPN and a client certificate request: on a server with a cache
      # these are set on the connection, not on the shared context.
      link.s.tls = newTLSServerAsyncStream(
        link.s.reader, link.s.writer, key, cert,
        minVersion = version, maxVersion = version, cache = cache,
        flags = {TLSFlags.TolerateNoClientAuth}, alpnProtocols = ["h2"],
        trustAnchors = TrustAnchorStore.new(SelfSignedEcCert))
      link.c.tls = newTLSClientAsyncStream(
        link.c.reader, link.c.writer, "",
        minVersion = version, maxVersion = version,
        flags = {NoVerifyHost, NoVerifyServerName}, alpnProtocols = ["h2"])
      # Let BoringSSL hand resumable sessions to `saveSession`
      discard SSL_CTX_set_session_cache_mode(link.c.tls.handle.ctx,
                                             SSL_SESS_CACHE_CLIENT)
      SSL_CTX_sess_set_new_cb(link.c.tls.handle.ctx,
                              cast[SSL_new_session_cb](saveSessionPtr))
      if not(isNil(offer)):
        doAssert SSL_set_session(link.c.tls.handle.ssl, offer) == 1
      let errors = await link.connectTls()
      doAssert isNil(errors.server) and isNil(errors.client)
      # A TLS 1.3 ticket arrives after the handshake. Reading processes it.
      doAssert await echoCheck(link.s, link.c, "x")
      doAssert getSelectedAlpnProtocol(link.s.tls) == "h2"
      let resumed = SSL_session_reused(link.c.tls.handle.ssl) == 1
      await link.closeWait()
      resumed

    for version in ClosingVersions:
      asyncTest "Session resumption with a cache [" & $version & "]":
        let cache = TLSSessionCache.init()
        dropSavedSession()
        let first = await connectOnce(cache, version, nil)
        check:
          not(first)
          not(isNil(savedSession))
        if not(isNil(savedSession)):
          let offer = savedSession
          savedSession = nil
          let second = await connectOnce(cache, version, offer)
          SSL_SESSION_free(offer)
          check second
        dropSavedSession()

      asyncTest "No session resumption without a cache [" & $version & "]":
        dropSavedSession()
        let first = await connectOnce(nil, version, nil)
        # Nothing is cached and no ticket is issued, so the client is never
        # handed a session it could resume.
        check:
          not(first)
          isNil(savedSession)
        dropSavedSession()

    proc probeSession(cache: TLSSessionCache, version: TLSVersion,
                      serverRoots: string, tolerateNoClientAuth: bool,
                      clientCertPem, clientKeyPem: string,
                      offer: ptr SSL_SESSION):
         Future[tuple[accepted, resumed: bool]] {.async.} =
      let
        key = TLSPrivateKey.init(SelfSignedRsaKey)
        cert = TLSCertificate.init(SelfSignedRsaCert)
        link = await newLink()
        sflags =
          if tolerateNoClientAuth: {TLSFlags.TolerateNoClientAuth} else: {}
        store =
          if len(serverRoots) > 0: TrustAnchorStore.new(serverRoots) else: nil
      link.s.tls = newTLSServerAsyncStream(
        link.s.reader, link.s.writer, key, cert,
        minVersion = version, maxVersion = version, cache = cache,
        flags = sflags, trustAnchors = store)
      link.c.tls =
        if len(clientCertPem) > 0:
          newTLSClientAsyncStream(
            link.c.reader, link.c.writer, "",
            minVersion = version, maxVersion = version,
            flags = {NoVerifyHost, NoVerifyServerName},
            certificate = TLSCertificate.init(clientCertPem),
            privateKey = TLSPrivateKey.init(clientKeyPem))
        else:
          newTLSClientAsyncStream(
            link.c.reader, link.c.writer, "",
            minVersion = version, maxVersion = version,
            flags = {NoVerifyHost, NoVerifyServerName})
      discard SSL_CTX_set_session_cache_mode(link.c.tls.handle.ctx,
                                             SSL_SESS_CACHE_CLIENT)
      SSL_CTX_sess_set_new_cb(link.c.tls.handle.ctx,
                              cast[SSL_new_session_cb](saveSessionPtr))
      if not(isNil(offer)):
        doAssert SSL_set_session(link.c.tls.handle.ssl, offer) == 1
      # On TLS 1.3 the client's handshake ends before the server verifies the
      # client certificate; reading waits for the server's decision and also
      # processes any NewSessionTicket.
      let clientGotData = link.c.tryRead()
      var accepted = false
      var resumed = false
      try:
        await link.s.tls.handshake()
        accepted = true
        resumed = SSL_session_reused(link.s.tls.handle.ssl) == 1
        await link.s.tls.writer.write("x")
        doAssert await clientGotData
      except AsyncStreamError:
        await link.s.closeWait()
        doAssert not(await clientGotData)
      await link.closeWait()
      (accepted, resumed)

    for version in ClosingVersions:
      asyncTest "Session from stream without client auth cannot bypass client auth [" &
                $version & "]":
        let cache = TLSSessionCache.init()
        dropSavedSession()
        let first = await probeSession(cache, version, "", false, "", "", nil)
        check:
          first.accepted
          not(first.resumed)
          not(isNil(savedSession))
        if not(isNil(savedSession)):
          let offer = savedSession
          savedSession = nil
          let second = await probeSession(
            cache, version, SelfSignedEcCert, false, "", "", offer)
          SSL_SESSION_free(offer)
          check not(second.accepted)
        dropSavedSession()

      asyncTest "Session from TolerateNoClientAuth stream cannot bypass required client auth [" &
                $version & "]":
        let cache = TLSSessionCache.init()
        dropSavedSession()
        let first = await probeSession(
          cache, version, SelfSignedEcCert, true, "", "", nil)
        check:
          first.accepted
          not(first.resumed)
          not(isNil(savedSession))
        if not(isNil(savedSession)):
          let offer = savedSession
          savedSession = nil
          let second = await probeSession(
            cache, version, SelfSignedEcCert, false, "", "", offer)
          SSL_SESSION_free(offer)
          check not(second.accepted)
        dropSavedSession()

      asyncTest "Session with client cert resumes only on matching trust anchors [" &
                $version & "]":
        let cache = TLSSessionCache.init()
        dropSavedSession()
        let first = await probeSession(
          cache, version, SelfSignedEcCert, false,
          SelfSignedEcCert, SelfSignedEcKey, nil)
        check:
          first.accepted
          not(first.resumed)
          not(isNil(savedSession))
        if not(isNil(savedSession)):
          let offer = savedSession
          savedSession = nil
          let same = await probeSession(
            cache, version, SelfSignedEcCert, false,
            SelfSignedEcCert, SelfSignedEcKey, offer)
          check:
            same.accepted
            same.resumed
          let other = await probeSession(
            cache, version, SelfSignedRsaCert2, false,
            SelfSignedEcCert, SelfSignedEcKey, offer)
          SSL_SESSION_free(offer)
          check not(other.accepted)
        dropSavedSession()

    asyncTest "getPeerCertificates returns the server's certificate":
      let link = await tlsLink(TLSVersion.TLS13)
      let certs = link.c.tls.getPeerCertificates()
      check:
        len(certs) == 1
        certs[0] == pemDecode(SelfSignedRsaCert)[0].data
        len(link.s.tls.getPeerCertificates()) == 0
      await link.closeWait()

    type
      ProbeGateWriter = ref object of AsyncStreamWriter
        inner: AsyncStreamWriter
        rawTransp: StreamTransport
        open: AsyncEvent
        blocked: AsyncEvent
        failNext: bool
        prefix: int
        writes: int
        holdWhen: proc(): bool {.gcsafe, raises: [].}

      ProbeSignalReader = ref object of AsyncStreamReader
        inner: AsyncStreamReader
        armed: bool
        reached: AsyncEvent

    proc newProbeGateWriter(inner: AsyncStreamWriter,
                            rawTransp: StreamTransport = nil): ProbeGateWriter =
      let res = ProbeGateWriter(
        inner: inner,
        rawTransp: rawTransp,
        open: newAsyncEvent(),
        blocked: newAsyncEvent(),
        tsource: inner.tsource)
      res.open.fire()
      proc sendBytes(g: ProbeGateWriter, p: pointer, n: int) {.
           async: (raises: [CancelledError, AsyncStreamError]).} =
        if not(isNil(g.rawTransp)):
          let wrote =
            try:
              await g.rawTransp.write(p, n)
            except TransportError as exc:
              raise (ref AsyncStreamWriteError)(msg: exc.msg)
          if wrote != n:
            raise (ref AsyncStreamIncompleteError)(msg: "Incomplete write")
        else:
          await g.inner.write(p, n)
      proc writeImpl(wstream: AsyncStreamWriter, pbytes: pointer,
                     nbytes: int) {.
           async: (raises: [CancelledError, AsyncStreamError]).} =
        let g = ProbeGateWriter(wstream)
        inc g.writes
        if not(isNil(g.holdWhen)) and g.holdWhen():
          g.open.clear()
        var sent = 0
        if g.prefix > 0 and not(g.open.isSet()):
          sent = min(g.prefix, nbytes - 1)
          g.prefix = 0
          await g.sendBytes(pbytes, sent)
        if not(g.open.isSet()):
          g.blocked.fire()
        await g.open.wait()
        if g.failNext:
          g.failNext = false
          raise (ref AsyncStreamWriteError)(msg: "gate failed write")
        let rest = cast[pointer](cast[uint](pbytes) + uint(sent))
        await g.sendBytes(rest, nbytes - sent)
      init(AsyncStreamWriter(res),
           AsyncStreamWriterVtbl.initSimpleVtbl(writeImpl))
      res

    proc newProbeSignalReader(inner: AsyncStreamReader): ProbeSignalReader =
      let res = ProbeSignalReader(
        inner: inner,
        reached: newAsyncEvent(),
        tsource: inner.tsource)
      proc readOnceImpl(rstream: AsyncStreamReader, pbytes: pointer,
                        nbytes: int): Future[int] {.
           async: (raises: [CancelledError, AsyncStreamError]).} =
        let r = ProbeSignalReader(rstream)
        if r.armed:
          r.armed = false
          r.reached.fire()
        await r.inner.readOnce(pbytes, nbytes)
      init(AsyncStreamReader(res),
           AsyncStreamReaderVtbl.initSimpleVtbl(readOnceImpl))
      res

    asyncTest "Closed connections and failed constructors reclaim Nim memory":
      let
        key = TLSPrivateKey.init(SelfSignedRsaKey)
        cert = TLSCertificate.init(SelfSignedRsaCert)

      proc runOneConn() {.async.} =
        let link = await newLink()
        link.s.tls = newTLSServerAsyncStream(
          link.s.reader, link.s.writer, key, cert)
        link.c.tls = newTLSClientAsyncStream(
          link.c.reader, link.c.writer, "",
          flags = {NoVerifyHost, NoVerifyServerName})
        let errors = await link.connectTls()
        doAssert isNil(errors.server) and isNil(errors.client)
        doAssert await echoCheck(link.c, link.s, "hello")
        await link.closeWait()

      proc runOneFailedInit() {.async.} =
        let link = await newLink()
        try:
          # Invalid ALPN fails after `newStream` has allocated `inbuf` and handles
          discard newTLSClientAsyncStream(
            link.c.reader, link.c.writer, "",
            flags = {NoVerifyHost, NoVerifyServerName},
            alpnProtocols = [""])
          doAssert false, "expected TLSStreamInitError"
        except TLSStreamInitError:
          discard
        await link.closeWait()

      # Warm up pools and allocator
      for _ in 0 ..< 10:
        await runOneConn()
        await runOneFailedInit()
      await sleepAsync(20.milliseconds)
      GC_fullCollect()

      const Rounds = 40
      let beforeConn = getOccupiedMem()
      for _ in 0 ..< Rounds:
        await runOneConn()
      await sleepAsync(20.milliseconds)
      GC_fullCollect()
      let keptPerConn = (getOccupiedMem() - beforeConn) div Rounds
      check keptPerConn < 8192

      let beforeFail = getOccupiedMem()
      for _ in 0 ..< Rounds:
        await runOneFailedInit()
      await sleepAsync(20.milliseconds)
      GC_fullCollect()
      let keptPerFail = (getOccupiedMem() - beforeFail) div Rounds
      check keptPerFail < 8192

    for version in ClosingVersions:
      asyncTest "EOF during in-flight write does not report false success [" &
                $version & "]":
        let
          key = TLSPrivateKey.init(SelfSignedRsaKey)
          cert = TLSCertificate.init(SelfSignedRsaCert)
          link = await newLink()
          sreader = newProbeSignalReader(link.c.reader)
          gwriter = newProbeGateWriter(link.c.writer)
        link.s.tls = newTLSServerAsyncStream(
          link.s.reader, link.s.writer, key, cert,
          minVersion = version, maxVersion = version)
        link.c.tls = newTLSClientAsyncStream(
          sreader, gwriter, "",
          minVersion = version, maxVersion = version,
          flags = {NoVerifyHost, NoVerifyServerName})
        checkHandshake(await link.connectTls(), true)

        sreader.armed = true
        var rbuf = newSeq[byte](64)
        let rfut = link.c.tls.reader.readOnce(addr rbuf[0], len(rbuf))
        check await sreader.reached.wait().withTimeout(5.seconds)

        var data = newSeq[byte](1000)
        for i in 0 ..< len(data):
          data[i] = byte(i mod 251)
        gwriter.open.clear()
        let wfut = link.c.tls.writer.write(data)
        check await gwriter.blocked.wait().withTimeout(5.seconds)

        # Peer closes its sending half; client read hits EOF while write is held
        await link.s.transp.shutdownWait()
        check:
          await rfut.withTimeout(5.seconds)
          rfut.completed()
          rfut.read() == 0
        await sleepAsync(50.milliseconds)
        # The write has not been confirmed by the transport and must still wait
        check not(wfut.finished())

        # Failing the held write must report failure, never success
        gwriter.failNext = true
        gwriter.open.fire()
        check:
          await wfut.withTimeout(5.seconds)
          wfut.failed()
          wfut.error of TLSStreamWriteError

        await link.c.tls.reader.closeWait()
        await link.c.tls.writer.closeWait()
        link.c.tls = nil
        await sreader.closeWait()
        await gwriter.closeWait()
        await link.closeWait()

      asyncTest "EOF during in-flight write lets started record finish, then raises EOF [" &
                $version & "]":
        let
          key = TLSPrivateKey.init(SelfSignedRsaKey)
          cert = TLSCertificate.init(SelfSignedRsaCert)
          link = await newLink()
          sreader = newProbeSignalReader(link.c.reader)
          gwriter = newProbeGateWriter(link.c.writer, link.c.transp)
        link.s.tls = newTLSServerAsyncStream(
          link.s.reader, link.s.writer, key, cert,
          minVersion = version, maxVersion = version)
        link.c.tls = newTLSClientAsyncStream(
          sreader, gwriter, "",
          minVersion = version, maxVersion = version,
          flags = {NoVerifyHost, NoVerifyServerName})
        checkHandshake(await link.connectTls(), true)

        sreader.armed = true
        var rbuf = newSeq[byte](64)
        let rfut = link.c.tls.reader.readOnce(addr rbuf[0], len(rbuf))
        check await sreader.reached.wait().withTimeout(5.seconds)

        # Single record: transport confirms it after peer half-closed its write side
        var data = newSeq[byte](1000)
        for i in 0 ..< len(data):
          data[i] = byte(i mod 251)
        gwriter.open.clear()
        let wfut = link.c.tls.writer.write(data)
        check await gwriter.blocked.wait().withTimeout(5.seconds)

        await link.s.transp.shutdownWait()
        check:
          await rfut.withTimeout(5.seconds)
          rfut.completed()
          rfut.read() == 0
        await sleepAsync(50.milliseconds)
        check not(wfut.finished())

        gwriter.open.fire()
        let recvFut = link.s.tls.reader.read(len(data))
        check:
          await wfut.withTimeout(5.seconds)
          wfut.completed()
          await recvFut.withTimeout(5.seconds)
          recvFut.completed()
          recvFut.read() == data

        # A new write after EOF still raises AsyncStreamWriteEOFError
        expect(AsyncStreamWriteEOFError):
          await link.c.tls.writer.write("after-eof")

        await link.c.tls.reader.closeWait()
        await link.c.tls.writer.closeWait()
        link.c.tls = nil
        await sreader.closeWait()
        await gwriter.closeWait()
        await link.closeWait()

      asyncTest "Cancelled read with partial write already sent does not corrupt TLS [" &
                $version & "]":
        let
          key = TLSPrivateKey.init(SelfSignedRsaKey)
          cert = TLSCertificate.init(SelfSignedRsaCert)
          link = await newLink()
          sreader = newProbeSignalReader(link.c.reader)
          gwriter = newProbeGateWriter(link.c.writer)
        link.s.tls = newTLSServerAsyncStream(
          link.s.reader, link.s.writer, key, cert,
          minVersion = version, maxVersion = version)
        link.c.tls = newTLSClientAsyncStream(
          sreader, gwriter, "",
          minVersion = version, maxVersion = version,
          flags = {NoVerifyHost, NoVerifyServerName})
        checkHandshake(await link.connectTls(), true)

        sreader.armed = true
        var rbuf = newSeq[byte](64)
        let rfut = link.c.tls.reader.readOnce(addr rbuf[0], len(rbuf))
        check await sreader.reached.wait().withTimeout(5.seconds)

        var data = newSeq[byte](1000)
        for i in 0 ..< len(data):
          data[i] = byte(i mod 251)
        gwriter.open.clear()
        gwriter.prefix = 10
        let wfut = link.c.tls.writer.write(data)
        check await gwriter.blocked.wait().withTimeout(5.seconds)

        # Cancel read after 10 bytes of the encrypted record already left
        await rfut.cancelAndWait()
        gwriter.open.fire()

        let recvFut = link.s.tls.reader.read(len(data))
        check:
          await wfut.withTimeout(5.seconds)
          wfut.completed()
          await recvFut.withTimeout(5.seconds)
          recvFut.completed()
          recvFut.read() == data

        await link.c.tls.reader.closeWait()
        await link.c.tls.writer.closeWait()
        link.c.tls = nil
        await sreader.closeWait()
        await gwriter.closeWait()
        await link.closeWait()

      asyncTest "Cancelled write with partial prefix lets later write wait cleanly [" &
                $version & "]":
        let
          key = TLSPrivateKey.init(SelfSignedRsaKey)
          cert = TLSCertificate.init(SelfSignedRsaCert)
          link = await newLink()
          gwriter = newProbeGateWriter(link.c.writer)
        link.s.tls = newTLSServerAsyncStream(
          link.s.reader, link.s.writer, key, cert,
          minVersion = version, maxVersion = version)
        link.c.tls = newTLSClientAsyncStream(
          link.c.reader, gwriter, "",
          minVersion = version, maxVersion = version,
          flags = {NoVerifyHost, NoVerifyServerName})
        checkHandshake(await link.connectTls(), true)

        var first = newSeq[byte](500)
        var second = newSeq[byte](500)
        for i in 0 ..< len(first):
          first[i] = byte(i mod 251)
          second[i] = byte((i + 77) mod 251)

        gwriter.open.clear()
        gwriter.prefix = 10
        let wfut1 = link.c.tls.writer.write(first)
        check await gwriter.blocked.wait().withTimeout(5.seconds)

        await wfut1.cancelAndWait()
        check wfut1.cancelled()

        # Next write must wait for the in-flight write rather than duplicating bytes
        let wfut2 = link.c.tls.writer.write(second)
        await sleepAsync(50.milliseconds)
        check not(wfut2.finished())

        gwriter.open.fire()
        let recvFut = link.s.tls.reader.read(len(first) + len(second))
        check:
          await wfut2.withTimeout(5.seconds)
          wfut2.completed()
          await recvFut.withTimeout(5.seconds)
          recvFut.completed()
          recvFut.read() == first & second

        await link.c.tls.reader.closeWait()
        await link.c.tls.writer.closeWait()
        link.c.tls = nil
        await gwriter.closeWait()
        await link.closeWait()

    for readerFirst in [true, false]:
      asyncTest "Error after closing one direction preserves Closed and frees stream [" &
                (if readerFirst: "reader first" else: "writer first") & "]":
        let link = await tlsLink(TLSVersion.TLS12)
        let c = link.c.tls
        if readerFirst:
          await c.reader.closeWait()
          check c.reader.state == AsyncStreamState.Closed
          await link.c.transp.closeWait()
          expect(AsyncStreamError):
            await c.writer.write("hello")
          check c.reader.state == AsyncStreamState.Closed
          await c.writer.closeWait()
          check c.writer.state == AsyncStreamState.Closed
        else:
          await c.writer.closeWait()
          check c.writer.state == AsyncStreamState.Closed
          await link.c.transp.closeWait()
          var buf: array[16, byte]
          expect(AsyncStreamError):
            discard await c.reader.readOnce(addr buf[0], len(buf))
          check c.writer.state == AsyncStreamState.Closed
          await c.reader.closeWait()
          check c.reader.state == AsyncStreamState.Closed
        link.c.tls = nil
        await link.closeWait()

    for failFlush in [true, false]:
      asyncTest "Handshake waits for final flight flush [" &
                (if failFlush: "flush fails" else: "flush succeeds") & "]":
        let
          key = TLSPrivateKey.init(SelfSignedRsaKey)
          cert = TLSCertificate.init(SelfSignedRsaCert)
          link = await newLink()
          cw = newProbeGateWriter(link.c.writer)
          sw = newProbeGateWriter(link.s.writer)
        # Hold the server's last flight once the client starts its second flight
        sw.holdWhen = proc(): bool {.gcsafe, raises: [].} = cw.writes >= 2
        link.s.tls = newTLSServerAsyncStream(
          link.s.reader, sw, key, cert,
          minVersion = TLSVersion.TLS12, maxVersion = TLSVersion.TLS12)
        link.c.tls = newTLSClientAsyncStream(
          link.c.reader, cw, "",
          minVersion = TLSVersion.TLS12, maxVersion = TLSVersion.TLS12,
          flags = {NoVerifyHost, NoVerifyServerName})
        let
          cfut = link.c.tls.handshake()
          sfut1 = link.s.tls.handshake()
        check await sw.blocked.wait().withTimeout(5.seconds)

        # Final flight is held: handshaked is false and a second caller waits
        check:
          not(link.s.tls.handshaked)
          not(sfut1.finished())
        let sfut2 = link.s.tls.handshake()
        await sleepAsync(50.milliseconds)
        check not(sfut2.finished())

        sw.holdWhen = nil
        sw.failNext = failFlush
        sw.open.fire()

        if failFlush:
          check:
            await sfut1.withTimeout(5.seconds)
            sfut1.failed()
            sfut1.error of TLSStreamWriteError
            await sfut2.withTimeout(5.seconds)
            sfut2.failed()
            sfut2.error of TLSStreamWriteError
            not(link.s.tls.handshaked)
          expect(TLSStreamWriteError):
            await link.s.tls.handshake()
          if not(cfut.finished()):
            await cfut.cancelAndWait()
        else:
          check:
            await sfut1.withTimeout(5.seconds)
            sfut1.completed()
            await sfut2.withTimeout(5.seconds)
            sfut2.completed()
            await cfut.withTimeout(5.seconds)
            cfut.completed()
            link.s.tls.handshaked
          # A third handshake() succeeds immediately
          await link.s.tls.handshake()
          check await echoCheck(link.s, link.c, "ready")

        await link.s.tls.reader.closeWait()
        await link.s.tls.writer.closeWait()
        link.s.tls = nil
        await link.c.tls.reader.closeWait()
        await link.c.tls.writer.closeWait()
        link.c.tls = nil
        await sw.closeWait()
        await cw.closeWait()
        await link.closeWait()

    for cancelShutdown in [false, true]:
      asyncTest "TLS 1.2 peer close preserves close_notify [" &
                (if cancelShutdown: "cancelled" else: "in flight") & "]":
        proc receivedClose(stream: TLSAsyncStream) {.async.} =
          while (SSL_get_shutdown(stream.handle.ssl) and SSL_RECEIVED_SHUTDOWN) == 0:
            await sleepAsync(1.milliseconds)

        let
          link = await tlsLink(TLSVersion.TLS12)
          gate = newProbeGateWriter(link.c.writer)
        link.c.tls.writer.wsource = gate
        gate.open.clear()
        let
          reading = link.c.readClosed()
          closing = link.c.tls.shutdownWait()
        check await gate.blocked.wait().withTimeout(5.seconds)
        if cancelShutdown:
          await closing.cancelAndWait()
          check closing.cancelled()

        # Hold our alert until the client has processed the peer's alert.
        await link.s.tls.shutdownWait()
        await receivedClose(link.c.tls).wait(5.seconds)
        check not(reading.finished())
        gate.open.fire()
        if not(cancelShutdown):
          check:
            await closing.withTimeout(5.seconds)
            closing.completed()
        check await reading.wait(5.seconds)
        # EOF alone must not count as receipt of the client's close_notify.
        await link.c.transp.shutdownWait()
        check await link.s.readClosed().wait(5.seconds)
        await gate.closeWait()
        await link.closeWait()

    for version in ClosingVersions:
      asyncTest "Repeated cancelled writes on stalled transport do not grow wbio [" &
                $version & "]":
        let
          key = TLSPrivateKey.init(SelfSignedRsaKey)
          cert = TLSCertificate.init(SelfSignedRsaCert)
          link = await newLink()
          gwriter = newProbeGateWriter(link.c.writer)
        link.s.tls = newTLSServerAsyncStream(
          link.s.reader, link.s.writer, key, cert,
          minVersion = version, maxVersion = version)
        link.c.tls = newTLSClientAsyncStream(
          link.c.reader, gwriter, "",
          minVersion = version, maxVersion = version,
          flags = {NoVerifyHost, NoVerifyServerName})
        checkHandshake(await link.connectTls(), true)

        var
          first = newSeq[byte](1000)
          cancelled = newSeq[byte](4000)
          finalMsg = newSeq[byte](500)
        for i in 0 ..< len(first):
          first[i] = byte(i mod 251)
        for i in 0 ..< len(cancelled):
          cancelled[i] = 0xAA'u8
        for i in 0 ..< len(finalMsg):
          finalMsg[i] = byte((i + 77) mod 251)

        gwriter.open.clear()
        gwriter.prefix = 10
        let wfut1 = link.c.tls.writer.write(first)
        check await gwriter.blocked.wait().withTimeout(5.seconds)

        await wfut1.cancelAndWait()
        check:
          wfut1.cancelled()
          int(BIO_pending(link.c.tls.handle.wbio)) == 0

        # Repeated cancelled writes while stalled must wait for the in-flight
        # record rather than calling SSL_write and growing wbio.
        for _ in 0 ..< 5:
          let wfut = link.c.tls.writer.write(cancelled)
          await sleepAsync(20.milliseconds)
          check not(wfut.finished())
          await wfut.cancelAndWait()
          check:
            wfut.cancelled()
            int(BIO_pending(link.c.tls.handle.wbio)) == 0

        let wfutFinal = link.c.tls.writer.write(finalMsg)
        await sleepAsync(20.milliseconds)
        check:
          not(wfutFinal.finished())
          int(BIO_pending(link.c.tls.handle.wbio)) == 0

        gwriter.open.fire()
        check:
          await wfutFinal.withTimeout(5.seconds)
          wfutFinal.completed()
        await link.c.tls.shutdownWait()

        let recvFut = link.s.tls.reader.read(len(first) + len(finalMsg))
        check:
          await recvFut.withTimeout(5.seconds)
          recvFut.completed()
          recvFut.read() == first & finalMsg
          await link.s.readClosed()

        await link.c.tls.reader.closeWait()
        await link.c.tls.writer.closeWait()
        link.c.tls = nil
        await gwriter.closeWait()
        await link.closeWait()

      asyncTest "Cancelled shutdownWait retries held flush and succeeds [" &
                $version & "]":
        let
          key = TLSPrivateKey.init(SelfSignedRsaKey)
          cert = TLSCertificate.init(SelfSignedRsaCert)
          link = await newLink()
          gwriter = newProbeGateWriter(link.c.writer)
        link.s.tls = newTLSServerAsyncStream(
          link.s.reader, link.s.writer, key, cert,
          minVersion = version, maxVersion = version)
        link.c.tls = newTLSClientAsyncStream(
          link.c.reader, gwriter, "",
          minVersion = version, maxVersion = version,
          flags = {NoVerifyHost, NoVerifyServerName})
        checkHandshake(await link.connectTls(), true)

        let writesBefore = gwriter.writes
        gwriter.open.clear()
        let sfut1 = link.c.tls.shutdownWait()
        check await gwriter.blocked.wait().withTimeout(5.seconds)

        await sfut1.cancelAndWait()
        check:
          sfut1.cancelled()
          link.c.tls.writer.state == AsyncStreamState.Running
          int(BIO_pending(link.c.tls.handle.wbio)) == 0

        # Retry must await the outstanding close_notify flush without queueing
        # a second close_notify or marking the writer finished prematurely.
        let sfut2 = link.c.tls.shutdownWait()
        await sleepAsync(50.milliseconds)
        check:
          not(sfut2.finished())
          link.c.tls.writer.state == AsyncStreamState.Running
          int(BIO_pending(link.c.tls.handle.wbio)) == 0

        gwriter.open.fire()
        check:
          await sfut2.withTimeout(5.seconds)
          sfut2.completed()
          link.c.tls.writer.state == AsyncStreamState.Finished
          gwriter.writes == writesBefore + 1
          await link.s.readClosed()

        if version == TLSVersion.TLS13:
          # TLS 1.3 half-close: server can still send and then close its side
          await link.s.tls.writer.write("still-open")
          await link.s.tls.shutdownWait()
          let data = await link.c.tls.reader.read(10)
          check string.fromBytes(data) == "still-open"
        check await link.c.readClosed()

        expect(AsyncStreamError):
          await link.c.tls.writer.write("too-late")

        await link.c.tls.reader.closeWait()
        await link.c.tls.writer.closeWait()
        link.c.tls = nil
        await gwriter.closeWait()
        await link.closeWait()

      for failBeforeRetry in [false, true]:
        asyncTest "Cancelled shutdownWait retry propagates failed flush [" &
                  (if failBeforeRetry: "failed before retry"
                   else: "failed while waiting") & ", " & $version & "]":
          let
            key = TLSPrivateKey.init(SelfSignedRsaKey)
            cert = TLSCertificate.init(SelfSignedRsaCert)
            link = await newLink()
            gwriter = newProbeGateWriter(link.c.writer)
          link.s.tls = newTLSServerAsyncStream(
            link.s.reader, link.s.writer, key, cert,
            minVersion = version, maxVersion = version)
          link.c.tls = newTLSClientAsyncStream(
            link.c.reader, gwriter, "",
            minVersion = version, maxVersion = version,
            flags = {NoVerifyHost, NoVerifyServerName})
          checkHandshake(await link.connectTls(), true)

          gwriter.open.clear()
          let sfut1 = link.c.tls.shutdownWait()
          check await gwriter.blocked.wait().withTimeout(5.seconds)

          await sfut1.cancelAndWait()
          check:
            sfut1.cancelled()
            link.c.tls.writer.state == AsyncStreamState.Running

          if failBeforeRetry:
            gwriter.failNext = true
            gwriter.open.fire()
            await sleepAsync(50.milliseconds)
            expect(TLSStreamWriteError):
              await link.c.tls.shutdownWait()
            check link.c.tls.writer.state == AsyncStreamState.Error
          else:
            let sfut2 = link.c.tls.shutdownWait()
            await sleepAsync(50.milliseconds)
            check:
              not(sfut2.finished())
              link.c.tls.writer.state == AsyncStreamState.Running
            gwriter.failNext = true
            gwriter.open.fire()
            check:
              await sfut2.withTimeout(5.seconds)
              sfut2.failed()
              sfut2.error of TLSStreamWriteError
              link.c.tls.writer.state == AsyncStreamState.Error

          expect(TLSStreamWriteError):
            await link.c.tls.shutdownWait()

          await link.c.tls.reader.closeWait()
          await link.c.tls.writer.closeWait()
          link.c.tls = nil
          await gwriter.closeWait()
          await link.closeWait()

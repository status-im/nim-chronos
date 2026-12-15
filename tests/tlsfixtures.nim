#                Chronos Test Suite
#            (c) Copyright 2026-Present
#         Status Research & Development GmbH
#
#              Licensed under either of
#  Apache License, version 2.0, (LICENSE-APACHEv2)
#              MIT license (LICENSE-MIT)

import std/strutils
import unittest2
import ../chronos/config
import ../chronos/streams/tlsstream
import ../chronos/unittest2/asynctests

export tlsstream, asynctests

# Reuse credentials without importing another module's test suites.
func credentialFixture*(data, name: string): string =
  let source = data.replace("\r\n", "\n")
  let start = source.find("const " & name & " = \"\"\"")
  doAssert start >= 0
  let first = source.find('\n', start) + 1
  let last = source.find("\"\"\"", first)
  source[first ..< last]

func fixture(name: string): string =
  credentialFixture(staticRead("testasyncstream.nim"), name)

const
  rsaKey* = fixture("SelfSignedRsaKey")
  ecKey* = fixture("SelfSignedEcKey")
  rsaCert* = fixture("SelfSignedRsaCert")
  ecCert* = fixture("SelfSignedEcCert")
  hasTLS13* = declared(TLSVersion.TLS13)
  hasClientSessions* = declared(TLSSession)
  hasSystemRoots* = chronosTLSBackend == "boringssl"
  tlsVersions* =
    when hasTLS13:
      @[TLSVersion.TLS12, TLSVersion.TLS13]
    else:
      @[TLSVersion.TLS12]
  latestTLSVersion* = tlsVersions[^1]

when hasClientSessions:
  type TestSession* = TLSSession
else:
  type TestSession* = ref object

when chronosTLSBackend == "bearssl":
  import bearssl/[ssl, x509]
  let rsaAnchors* {.importc: "SelfSignedTAs".}: array[1, X509TrustAnchor]
  let ecAnchors* {.importc: "SelfSignedEcTAs".}: array[1, X509TrustAnchor]
  {.compile: "testasyncstream.c".}
  const
    serverKey* = rsaKey
    serverCert* = rsaCert
    serverName* = "127.0.0.1:43808"
else:
  const
    serverKey* = fixture("SelfSignedRsaKey2")
    serverCert* = fixture("SelfSignedRsaCert2")
    serverName* = "chronos-server-test.com"

proc testTrustStore*(pem: string): TrustAnchorStore =
  when compiles(TrustAnchorStore.init(pem)):
    TrustAnchorStore.init(pem)
  else:
    # BearSSL takes decoded anchors rather than PEM trust stores.
    if pem == ecCert:
      TrustAnchorStore.new(ecAnchors)
    else:
      doAssert pem == rsaCert
      TrustAnchorStore.new(rsaAnchors)

proc handshakePair*(
    maximum: TLSVersion,
    name = serverName,
    roots = serverCert,
    serverPem = serverCert,
    serverKeyPem = serverKey,
    clientAlpn: seq[string] = @[],
    serverAlpn: seq[string] = @[],
    serverFlags: set[TLSFlags] = {},
    clientFlags: set[TLSFlags] = {},
    clientKey = "",
    clientCert = "",
    clientRoots = "",
    bufferSize = AsyncStreamDefaultBufferSize,
    cache: TLSSessionCache = nil,
    key: TLSPrivateKey = nil,
    cert: TLSCertificate = nil,
    session: TestSession = nil,
    trustStore: TrustAnchorStore = nil,
    actionTimeout = 5.seconds,
    action: proc(client, server: TLSAsyncStream): Future[void] {.gcsafe, raises: [].} =
      nil,
): Future[void] {.async.} =
  let listener = createStreamServer(initTAddress("127.0.0.1:0"))
  let outgoing = await connect(listener.localAddress())
  let incoming = await listener.accept()
  let
    cr = newAsyncStreamReader(outgoing)
    cw = newAsyncStreamWriter(outgoing)
    sr = newAsyncStreamReader(incoming)
    sw = newAsyncStreamWriter(incoming)
  var clientHandshake, serverHandshake, concurrentHandshake: Future[void]
  var client, server: TLSAsyncStream
  try:
    client = newTLSClientAsyncStream(
      cr,
      cw,
      name,
      trustAnchors = (
        if trustStore != nil: trustStore
        elif roots.len > 0: testTrustStore(roots)
        else: nil
      ),
      alpnProtocols = clientAlpn,
      flags = clientFlags,
      bufferSize = bufferSize,
      privateKey = (if clientKey.len > 0: TLSPrivateKey.init(clientKey)
      else: nil),
      certificate = (if clientCert.len > 0: TLSCertificate.init(clientCert)
      else: nil),
    )
    let privateKey =
      if key != nil:
        key
      else:
        TLSPrivateKey.init(serverKeyPem)
    let certificate =
      if cert != nil:
        cert
      else:
        TLSCertificate.init(serverPem)
    when compiles(
      newTLSServerAsyncStream(
        sr, sw, privateKey, certificate, trustAnchors = TrustAnchorStore()
      )
    ):
      server = newTLSServerAsyncStream(
        sr,
        sw,
        privateKey,
        certificate,
        maxVersion = maximum,
        cache = cache,
        flags = serverFlags,
        alpnProtocols = serverAlpn,
        bufferSize = bufferSize,
        trustAnchors = (if clientRoots.len > 0: testTrustStore(clientRoots)
        else: nil),
      )
    else:
      server = newTLSServerAsyncStream(
        sr,
        sw,
        privateKey,
        certificate,
        maxVersion = maximum,
        cache = cache,
        flags = serverFlags,
        alpnProtocols = serverAlpn,
        bufferSize = bufferSize,
      )
      if clientRoots.len > 0:
        let anchors =
          if clientRoots == ecCert:
            unsafeAddr ecAnchors[0]
          else:
            unsafeAddr rsaAnchors[0]
        x509MinimalInitFull(server.x509, anchors, 1)
        sslEngineSetDefaultRsavrfy(server.scontext.eng)
        sslEngineSetDefaultEcdsa(server.scontext.eng)
        sslEngineSetX509(server.scontext.eng, addr server.x509.vtable)
        sslServerSetTrustAnchorNamesAlt(server.scontext, anchors, 1)
    when hasClientSessions:
      if session != nil:
        client.setSession(session)
    clientHandshake = client.handshake()
    serverHandshake = server.handshake()
    when chronosTLSBackend == "boringssl":
      # This adapter supports joining an in-progress handshake.
      concurrentHandshake = client.handshake()
    # Observe either failure promptly instead of waiting for a peer alert.
    discard await race(clientHandshake, serverHandshake).wait(5.seconds)
    if serverHandshake.failed():
      await serverHandshake
    await clientHandshake.wait(5.seconds)
    await serverHandshake.wait(5.seconds)
    if concurrentHandshake != nil:
      await concurrentHandshake.wait(5.seconds)
    check client.handshaked
    check server.handshaked
    when compiles(client.getNegotiatedVersion()):
      check client.getNegotiatedVersion() == maximum
      check server.getNegotiatedVersion() == maximum
    await client.handshake()
    await server.handshake()
    if action != nil:
      await action(client, server).wait(actionTimeout)
  finally:
    if concurrentHandshake != nil:
      await noCancel(concurrentHandshake.cancelAndWait())
    if clientHandshake != nil:
      await noCancel(clientHandshake.cancelAndWait())
    if serverHandshake != nil:
      await noCancel(serverHandshake.cancelAndWait())
    if client != nil:
      await client.reader.closeWait()
      await client.writer.closeWait()
    if server != nil:
      await server.reader.closeWait()
      await server.writer.closeWait()
    await cr.closeWait()
    await cw.closeWait()
    await sr.closeWait()
    await sw.closeWait()
    await outgoing.closeWait()
    await incoming.closeWait()
    await listener.closeWait()

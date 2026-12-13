#                Chronos Test Suite
#            (c) Copyright 2026-Present
#         Status Research & Development GmbH
#
#              Licensed under either of
#  Apache License, version 2.0, (LICENSE-APACHEv2)
#              MIT license (LICENSE-MIT)

# Requires boringssl 0.0.17 and a C++ linker. Example (Linux/GCC):
# nim c -r -d:chronosTLSBackend=boringssl --path:/path/to/nim-boringssl --gcc.linkerexe:g++ tests/testtlscredentials.nim

import std/[strutils, sequtils]
import unittest2
import pkg/boringssl
import ../chronos/config

when chronosTLSBackend != "boringssl":
  {.fatal: "Run this test with -d:chronosTLSBackend=boringssl".}

import ../chronos/streams/tlsstream as tls
import ../chronos/unittest2/asynctests

{.used.}

# Reuse the existing RSA and EC fixtures without importing their test suites.
func fixture(name: string): string =
  const source = staticRead("testasyncstream.nim")
  let start = source.find("const " & name & " = \"\"\"")
  doAssert start >= 0
  let first = source.find('\n', start) + 1
  let last = source.find("\"\"\"", first)
  source[first ..< last]

const
  rsaKey = fixture("SelfSignedRsaKey")
  ecKey = fixture("SelfSignedEcKey")
  rsaCert = fixture("SelfSignedRsaCert")
  ecCert = fixture("SelfSignedEcCert")
  serverKey = fixture("SelfSignedRsaKey2")
  serverCert = fixture("SelfSignedRsaCert2")

suite "BoringSSL/TLS credentials":
  test "load RSA and EC PKCS8 keys as PEM and DER":
    for pem in [rsaKey, ecKey]:
      check TLSPrivateKey.init(pem) != nil
      let elements = tls.pemDecode(pem)
      require elements.len == 1
      check elements[0].name == "PRIVATE KEY"
      check TLSPrivateKey.init(elements[0].data) != nil

  test "load certificates and chains":
    check TLSCertificate.init(rsaCert) != nil
    check TLSCertificate.init(ecCert) != nil
    check TLSCertificate.init(rsaCert & ecCert) != nil
    let elements = tls.pemDecode(rsaCert & ecCert & " \t\r\n")
    check elements.len == 2
    for item in elements:
      check item.name == "CERTIFICATE"
      check item.data.len > 0

  test "reject empty and malformed PEM":
    for data in [
      "", " \t\n", "not PEM",
      "-----BEGIN CERTIFICATE-----\n!\n-----END CERTIFICATE-----\n",
    ]:
      expect TLSStreamProtocolError:
        discard tls.pemDecode(data)
      expect TLSStreamProtocolError:
        discard TLSPrivateKey.init(data)
      expect TLSStreamProtocolError:
        discard TLSCertificate.init(data)

  test "reject missing objects and malformed DER":
    expect TLSStreamProtocolError:
      discard TLSPrivateKey.init(rsaCert)
    expect TLSStreamProtocolError:
      discard TLSCertificate.init(rsaKey)
    for data in [newSeq[byte](), @[1.byte, 2, 3]]:
      expect TLSStreamProtocolError:
        discard TLSPrivateKey.init(data)
    expect TLSStreamProtocolError:
      discard TLSCertificate.init(
        "-----BEGIN CERTIFICATE-----\nAQID\n-----END CERTIFICATE-----\n"
      )

  test "reject an invalid certificate after a valid one":
    for i in 0 ..< 20:
      expect TLSStreamProtocolError:
        discard TLSCertificate.init(
          rsaCert & "-----BEGIN CERTIFICATE-----\nAQID\n-----END CERTIFICATE-----\n"
        )

  test "errors do not poison later parsing":
    expect TLSStreamProtocolError:
      discard TLSPrivateKey.init(@[0.byte])
    check TLSPrivateKey.init(ecKey) != nil
    check TLSCertificate.init(ecCert) != nil
    check ERR_peek_error() == 0

proc handshakePair(
    maximum: TLSVersion,
    name = "chronos-server-test.com",
    roots = serverCert,
    clientAlpn: seq[string] = @[],
    serverAlpn: seq[string] = @[],
    serverFlags: set[TLSFlags] = {},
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
  var clientHandshake, serverHandshake: Future[void]
  var client, server: TLSAsyncStream
  try:
    client = newTLSClientAsyncStream(
      cr, cw, name, TrustAnchorStore.init(roots), alpnProtocols = clientAlpn
    )
    server = newTLSServerAsyncStream(
      sr,
      sw,
      TLSPrivateKey.init(serverKey),
      TLSCertificate.init(serverCert),
      maxVersion = maximum,
      flags = serverFlags,
      alpnProtocols = serverAlpn,
    )
    clientHandshake = client.handshake()
    serverHandshake = server.handshake()
    let concurrentHandshake = client.handshake()
    try:
      discard await race(clientHandshake, serverHandshake).wait(5.seconds)
      if serverHandshake.failed():
        await serverHandshake
      await clientHandshake.wait(5.seconds)
      await serverHandshake.wait(5.seconds)
      await concurrentHandshake.wait(5.seconds)
    finally:
      await noCancel(concurrentHandshake.cancelAndWait())
    check client.handshaked
    check server.handshaked
    check client.getNegotiatedVersion() == maximum
    check server.getNegotiatedVersion() == maximum
    # Subsequent and concurrent callers must not start another handshake.
    await allFutures(client.handshake(), client.handshake())
    if action != nil:
      await action(client, server).wait(5.seconds)
  finally:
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

suite "BoringSSL/TLS ALPN":
  setup:
    let counters = getTrackerCounters()
  teardown:
    checkLeaks(counters)

  asyncTest "server preference determines selection":
    proc verify(client, server: TLSAsyncStream) {.async.} =
      check client.getSelectedAlpnProtocol() == "h2"
      check server.getSelectedAlpnProtocol() == "h2"

    for version in [TLSVersion.TLS12, TLSVersion.TLS13]:
      await handshakePair(
        version,
        clientAlpn = @["http/1.1", "h2"],
        serverAlpn = @["h2", "http/1.1"],
        action = verify,
      )

  asyncTest "optional mismatch and absent ALPN select nothing":
    proc verify(client, server: TLSAsyncStream) {.async.} =
      check client.getSelectedAlpnProtocol() == ""
      check server.getSelectedAlpnProtocol() == ""

    await handshakePair(
      TLSVersion.TLS13, clientAlpn = @["h2"], serverAlpn = @["other"], action = verify
    )
    await handshakePair(TLSVersion.TLS13, clientAlpn = @["h2"], action = verify)
    await handshakePair(TLSVersion.TLS13, serverAlpn = @["h2"], action = verify)

  asyncTest "fatal protocol mismatch rejects handshake":
    expect TLSStreamHandshakeError:
      await handshakePair(
        TLSVersion.TLS13,
        clientAlpn = @["h2"],
        serverAlpn = @["other"],
        serverFlags = {TLSFlags.FailOnAlpnMismatch},
      )

  asyncTest "255-byte protocol identifiers are accepted":
    proc verify(client, server: TLSAsyncStream) {.async.} =
      check client.getSelectedAlpnProtocol() == repeat("x", 255)
      check server.getSelectedAlpnProtocol() == repeat("x", 255)
      await client.writer.write("ALPN negotiated")
      check (await server.reader.read(15)) == cast[seq[byte]]("ALPN negotiated")

    await handshakePair(
      TLSVersion.TLS13,
      clientAlpn = @[repeat("x", 255)],
      serverAlpn = @[repeat("x", 255)],
      action = verify,
    )

  asyncTest "protocol identifiers are opaque bytes":
    proc verify(client, server: TLSAsyncStream) {.async.} =
      check client.getSelectedAlpnProtocol() == "a\0b"
      check server.getSelectedAlpnProtocol() == "a\0b"

    await handshakePair(
      TLSVersion.TLS13, clientAlpn = @["a\0b"], serverAlpn = @["a\0b"], action = verify
    )

  test "reject invalid protocol-list lengths":
    let key = TLSPrivateKey.init(serverKey)
    let cert = TLSCertificate.init(serverCert)
    let roots = TrustAnchorStore.init(serverCert)
    for protocols in [@[""], @[repeat("x", 256)], newSeqWith(256, repeat("x", 255))]:
      expect TLSStreamInitError:
        discard newTLSClientAsyncStream(
          nil, nil, "example.com", roots, alpnProtocols = protocols
        )
      expect TLSStreamInitError:
        discard newTLSServerAsyncStream(nil, nil, key, cert, alpnProtocols = protocols)

suite "BoringSSL/TLS application I/O":
  setup:
    let counters = getTrackerCounters()
  teardown:
    checkLeaks(counters)

  asyncTest "full duplex with blocked reads and multi-record writes":
    proc exchange(client, server: TLSAsyncStream) {.async.} =
      let left = repeat("client payload\n", 131072)
      let right = repeat("server payload\n", 131072)
      let clientRead = client.reader.read(right.len)
      let serverRead = server.reader.read(left.len)
      let clientWrite = client.writer.write(left)
      let serverWrite = server.writer.write(right)
      try:
        await clientWrite
        await serverWrite
        let receivedLeft = await serverRead
        let receivedRight = await clientRead
        check receivedLeft == cast[seq[byte]](left)
        check receivedRight == cast[seq[byte]](right)
      finally:
        await noCancel(
          allFutures(
            clientRead.cancelAndWait(),
            serverRead.cancelAndWait(),
            clientWrite.cancelAndWait(),
            serverWrite.cancelAndWait(),
          )
        )

    for version in [TLSVersion.TLS12, TLSVersion.TLS13]:
      await handshakePair(version, action = exchange)

  asyncTest "concurrent writes are not interleaved":
    proc exchange(client, server: TLSAsyncStream) {.async.} =
      let first = repeat("a", 100000)
      let second = repeat("b", 100000)
      let reading = server.reader.read(first.len + second.len)
      let writing1 = client.writer.write(first)
      let writing2 = client.writer.write(second)
      try:
        await writing1
        await writing2
        check (await reading) == cast[seq[byte]](first & second)
      finally:
        await noCancel(
          allFutures(
            reading.cancelAndWait(), writing1.cancelAndWait(), writing2.cancelAndWait()
          )
        )

    await handshakePair(TLSVersion.TLS13, action = exchange)

  asyncTest "finish sends close_notify and permits reverse-direction data":
    proc exchange(client, server: TLSAsyncStream) {.async.} =
      await client.writer.write("request")
      await client.writer.finish()
      check (await server.reader.read()) == cast[seq[byte]]("request")
      await server.writer.write("response")
      await server.writer.finish()
      check (await client.reader.read()) == cast[seq[byte]]("response")

    await handshakePair(TLSVersion.TLS13, action = exchange)

  asyncTest "cancel a write under transport backpressure":
    proc exchange(client, server: TLSAsyncStream) {.async.} =
      let pending = client.writer.write(repeat("x", 16 * 1024 * 1024))
      try:
        await sleepAsync(20.milliseconds)
        check not pending.finished()
        await pending.cancelAndWait()
        check pending.cancelled()
        expect AsyncStreamError:
          discard await client.reader.read(1)
      finally:
        await noCancel(pending.cancelAndWait())

    await handshakePair(TLSVersion.TLS13, action = exchange)

  asyncTest "unexpected transport EOF is not clean TLS EOF":
    proc exchange(client, server: TLSAsyncStream) {.async.} =
      await server.reader.tsource.closeWait()
      expect TLSStreamReadError:
        discard await client.reader.read(1)
      expect AsyncStreamError:
        await client.writer.write("cannot continue")

    await handshakePair(TLSVersion.TLS13, action = exchange)

  asyncTest "cancelled read fails both directions":
    proc exchange(client, server: TLSAsyncStream) {.async.} =
      let pending = client.reader.read(1)
      await pending.cancelAndWait()
      check pending.cancelled()
      expect AsyncStreamError:
        await client.writer.write("cannot continue")

    await handshakePair(TLSVersion.TLS13, action = exchange)

  asyncTest "closing both wrappers interrupts a pending read":
    proc exchange(client, server: TLSAsyncStream) {.async.} =
      let pending = client.reader.read(1)
      await client.reader.closeWait()
      await client.writer.closeWait()
      try:
        expect AsyncStreamError:
          discard await pending.wait(1.seconds)
        check client.reader.closed()
        check client.writer.closed()
      finally:
        await noCancel(pending.cancelAndWait())

    await handshakePair(TLSVersion.TLS13, action = exchange)

suite "BoringSSL/TLS handshake":
  setup:
    let counters = getTrackerCounters()
  teardown:
    checkLeaks(counters)

  test "reject invalid configuration before starting I/O":
    let key = TLSPrivateKey.init(serverKey)
    let cert = TLSCertificate.init(serverCert)
    let roots = TrustAnchorStore.init(serverCert)
    expect TLSStreamInitError:
      discard newTLSServerAsyncStream(nil, nil, nil, cert)
    expect TLSStreamInitError:
      discard newTLSServerAsyncStream(nil, nil, TLSPrivateKey(), cert)
    expect TLSStreamInitError:
      discard newTLSServerAsyncStream(nil, nil, key, TLSCertificate())
    expect TLSStreamInitError:
      discard newTLSServerAsyncStream(nil, nil, TLSPrivateKey.init(ecKey), cert)
    expect TLSStreamInitError:
      discard newTLSServerAsyncStream(
        nil,
        nil,
        key,
        cert,
        minVersion = TLSVersion.TLS13,
        maxVersion = TLSVersion.TLS12,
      )
    for name in ["", "example.com\0other"]:
      expect TLSStreamInitError:
        discard newTLSClientAsyncStream(nil, nil, name, roots)
    expect TLSStreamInitError:
      discard newTLSClientAsyncStream(nil, nil, "example.com", TrustAnchorStore())

  asyncTest "negotiate TLS 1.3 with a verified certificate":
    await handshakePair(TLSVersion.TLS13)

  asyncTest "fall back to TLS 1.2":
    await handshakePair(TLSVersion.TLS12)

  asyncTest "reject a wrong server name":
    expect TLSStreamHandshakeError:
      await handshakePair(TLSVersion.TLS13, name = "wrong.example")

  asyncTest "reject an untrusted certificate":
    expect TLSStreamHandshakeError:
      await handshakePair(TLSVersion.TLS13, roots = ecCert)

  asyncTest "reject transport EOF during handshake":
    let listener = createStreamServer(initTAddress("127.0.0.1:0"))
    let outgoing = await connect(listener.localAddress())
    let incoming = await listener.accept()
    let reader = newAsyncStreamReader(incoming)
    let writer = newAsyncStreamWriter(incoming)
    var server: TLSAsyncStream
    try:
      server = newTLSServerAsyncStream(
        reader, writer, TLSPrivateKey.init(serverKey), TLSCertificate.init(serverCert)
      )
      await outgoing.closeWait()
      expect TLSStreamHandshakeError:
        await server.handshake().wait(5.seconds)
      expect TLSStreamHandshakeError:
        await server.handshake()
    finally:
      if server != nil:
        await server.reader.closeWait()
        await server.writer.closeWait()
      await reader.closeWait()
      await writer.closeWait()
      await outgoing.closeWait()
      await incoming.closeWait()
      await listener.closeWait()

  asyncTest "cancel a stalled handshake":
    let listener = createStreamServer(initTAddress("127.0.0.1:0"))
    let outgoing = await connect(listener.localAddress())
    let incoming = await listener.accept()
    let reader = newAsyncStreamReader(incoming)
    let writer = newAsyncStreamWriter(incoming)
    var server: TLSAsyncStream
    try:
      server = newTLSServerAsyncStream(
        reader, writer, TLSPrivateKey.init(serverKey), TLSCertificate.init(serverCert)
      )
      let pending = server.handshake()
      await pending.cancelAndWait()
      check pending.cancelled()
      expect TLSStreamHandshakeError:
        await server.handshake()
    finally:
      if server != nil:
        await server.reader.closeWait()
        await server.writer.closeWait()
      await reader.closeWait()
      await writer.closeWait()
      await outgoing.closeWait()
      await incoming.closeWait()
      await listener.closeWait()

#                Chronos Test Suite
#            (c) Copyright 2026-Present
#         Status Research & Development GmbH
#
#              Licensed under either of
#  Apache License, version 2.0, (LICENSE-APACHEv2)
#              MIT license (LICENSE-MIT)

import std/[strutils, sequtils, base64]
import unittest2
import ./tlsfixtures
import ../chronos/config
import ../chronos/streams/tlsstream as tls

{.used.}

suite "TLS credentials":
  test "load fixtures from CRLF checkouts":
    const source = staticRead("testasyncstream.nim").replace("\r\n", "\n")
    let windowsSource = source.replace("\n", "\r\n")
    for name in ["SelfSignedRsaKey", "SelfSignedEcKey"]:
      check TLSPrivateKey.init(credentialFixture(windowsSource, name)) != nil
    for name in ["SelfSignedRsaCert", "SelfSignedEcCert"]:
      check TLSCertificate.init(credentialFixture(windowsSource, name)) != nil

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
    let elements = tls.pemDecode(rsaCert & ecCert)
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

when hasClientSessions:
  suite "TLS session resumption":
    setup:
      let counters = getTrackerCounters()
    teardown:
      checkLeaks(counters)

    asyncTest "resume across server connections with the same security policy":
      for version in tlsVersions:
        let cache = TLSSessionCache.init()
        let trustStore = testTrustStore(serverCert)
        let key = TLSPrivateKey.init(serverKey)
        let cert = TLSCertificate.init(serverCert)
        var session: TestSession
        proc capture(client, server: TLSAsyncStream) {.async.} =
          check not client.sessionReused()
          await server.writer.write("ticket")
          discard await client.reader.read(6)
          session = client.getSession()

        proc verify(client, server: TLSAsyncStream) {.async.} =
          check client.sessionReused()
          check server.sessionReused()

        await handshakePair(
          version,
          cache = cache,
          key = key,
          cert = cert,
          trustStore = trustStore,
          action = capture,
        )
        require session != nil
        expect TLSStreamInitError:
          await handshakePair(
            version, name = "other.example", session = session, trustStore = trustStore
          )
        expect TLSStreamInitError:
          await handshakePair(
            version,
            session = session,
            clientFlags = {TLSFlags.NoVerifyHost},
            trustStore = trustStore,
          )
        expect TLSStreamInitError:
          await handshakePair(
            version, session = session, trustStore = testTrustStore(ecCert)
          )
        await handshakePair(
          version,
          cache = cache,
          key = key,
          cert = cert,
          session = session,
          trustStore = trustStore,
          action = verify,
        )

    asyncTest "changed server settings cannot bypass client authentication":
      let cache = TLSSessionCache.init()
      let trustStore = testTrustStore(serverCert)
      let key = TLSPrivateKey.init(serverKey)
      let cert = TLSCertificate.init(serverCert)
      var session: TestSession
      proc capture(client, server: TLSAsyncStream) {.async.} =
        await server.writer.write("ticket")
        discard await client.reader.read(6)
        session = client.getSession()

      await handshakePair(
        latestTLSVersion,
        cache = cache,
        key = key,
        cert = cert,
        trustStore = trustStore,
        action = capture,
      )
      require session != nil
      expect TLSStreamError:
        await handshakePair(
          latestTLSVersion,
          cache = cache,
          key = key,
          cert = cert,
          session = session,
          trustStore = trustStore,
          clientRoots = ecCert,
        )

    test "cache budget must be positive":
      for size in [0, -1]:
        expect TLSStreamInitError:
          discard TLSSessionCache.init(size)

suite "TLS verification flags and client credentials":
  setup:
    let counters = getTrackerCounters()
  teardown:
    checkLeaks(counters)

  asyncTest "NoVerifyServerName retains chain verification":
    await handshakePair(
      latestTLSVersion, name = "", clientFlags = {TLSFlags.NoVerifyServerName}
    )
    expect TLSStreamError:
      await handshakePair(
        latestTLSVersion,
        name = "wrong.example",
        roots = ecCert,
        clientFlags = {TLSFlags.NoVerifyServerName},
      )

  asyncTest "NoVerifyHost retains hostname verification":
    await handshakePair(
      latestTLSVersion, roots = ecCert, clientFlags = {TLSFlags.NoVerifyHost}
    )
    expect TLSStreamError:
      await handshakePair(
        latestTLSVersion, name = "wrong.example", clientFlags = {TLSFlags.NoVerifyHost}
      )

  asyncTest "NoVerifyHost does not bypass certificate signatures":
    when chronosTLSBackend == "bearssl":
      # BearSSL accepts a directly trusted certificate without checking its
      # self-signature. This fixture is therefore not a signature test there.
      skip()
      return
    var damaged = tls.pemDecode(serverCert)[0].data
    damaged[^1] = damaged[^1] xor 1
    let pem =
      "-----BEGIN CERTIFICATE-----\n" & base64.encode(damaged) &
      "\n-----END CERTIFICATE-----\n"
    expect TLSStreamError:
      await handshakePair(
        latestTLSVersion,
        serverPem = pem,
        roots = ecCert,
        clientFlags = {TLSFlags.NoVerifyHost},
      )

  asyncTest "both verification flags accept an unanchored unnamed server":
    await handshakePair(
      latestTLSVersion,
      name = "",
      roots = ecCert,
      clientFlags = {TLSFlags.NoVerifyHost, TLSFlags.NoVerifyServerName},
    )

  asyncTest "RSA and EC client authentication":
    for version in tlsVersions:
      await handshakePair(
        version,
        clientKey = serverKey,
        clientCert = serverCert,
        clientRoots = serverCert,
      )
      await handshakePair(
        version, clientKey = ecKey, clientCert = ecCert, clientRoots = ecCert
      )

  asyncTest "required client authentication rejects missing or untrusted credentials":
    expect TLSStreamError:
      await handshakePair(latestTLSVersion, clientRoots = ecCert)
    expect TLSStreamError:
      await handshakePair(
        latestTLSVersion,
        clientKey = serverKey,
        clientCert = serverCert,
        clientRoots = ecCert,
      )

  asyncTest "optional client authentication accepts no certificate":
    await handshakePair(
      latestTLSVersion,
      clientRoots = ecCert,
      serverFlags = {
        TLSFlags.TolerateNoClientAuth, TLSFlags.EnforceServerPref,
        TLSFlags.NoRenegotiation,
      },
    )

  when chronosTLSBackend == "boringssl":
    # This API uses application buffer sizes; BearSSL requires record-sized buffers.
    asyncTest "small application buffers":
      proc exchange(client, server: TLSAsyncStream) {.async.} =
        await client.writer.write("message\r\n")
        check (await server.reader.readLine()) == "message"

      await handshakePair(latestTLSVersion, bufferSize = 1, action = exchange)

suite "TLS ALPN":
  setup:
    let counters = getTrackerCounters()
  teardown:
    checkLeaks(counters)

  asyncTest "server preference determines selection":
    proc verify(client, server: TLSAsyncStream) {.async.} =
      check client.getSelectedAlpnProtocol() == "h2"
      check server.getSelectedAlpnProtocol() == "h2"

    for version in tlsVersions:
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
      latestTLSVersion, clientAlpn = @["h2"], serverAlpn = @["other"], action = verify
    )
    await handshakePair(latestTLSVersion, clientAlpn = @["h2"], action = verify)
    await handshakePair(latestTLSVersion, serverAlpn = @["h2"], action = verify)

  asyncTest "fatal protocol mismatch rejects handshake":
    expect TLSStreamError:
      await handshakePair(
        latestTLSVersion,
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
      latestTLSVersion,
      clientAlpn = @[repeat("x", 255)],
      serverAlpn = @[repeat("x", 255)],
      action = verify,
    )

  when chronosTLSBackend == "boringssl":
    # The length-delimited ALPN API supports NUL bytes and validates input lengths.
    # BearSSL's public API takes NUL-terminated strings instead.
    asyncTest "protocol identifiers are opaque bytes":
      proc verify(client, server: TLSAsyncStream) {.async.} =
        check client.getSelectedAlpnProtocol() == "a\0b"
        check server.getSelectedAlpnProtocol() == "a\0b"

      await handshakePair(
        latestTLSVersion,
        clientAlpn = @["a\0b"],
        serverAlpn = @["a\0b"],
        action = verify,
      )

    test "reject invalid protocol-list lengths":
      let key = TLSPrivateKey.init(serverKey)
      let cert = TLSCertificate.init(serverCert)
      let roots = testTrustStore(serverCert)
      for protocols in [@[""], @[repeat("x", 256)], newSeqWith(256, repeat("x", 255))]:
        expect TLSStreamInitError:
          discard newTLSClientAsyncStream(
            nil, nil, "example.com", roots, alpnProtocols = protocols
          )
        expect TLSStreamInitError:
          discard
            newTLSServerAsyncStream(nil, nil, key, cert, alpnProtocols = protocols)

suite "TLS application I/O":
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
        check (await serverRead) == cast[seq[byte]](left)
        check (await clientRead) == cast[seq[byte]](right)
      finally:
        await noCancel(
          allFutures(
            clientRead.cancelAndWait(),
            serverRead.cancelAndWait(),
            clientWrite.cancelAndWait(),
            serverWrite.cancelAndWait(),
          )
        )

    for version in tlsVersions:
      # Debug builds on macOS need more time for multi-megabyte BIO pumping.
      await handshakePair(version, action = exchange, actionTimeout = 30.seconds)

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

    await handshakePair(latestTLSVersion, action = exchange)

  asyncTest "finish sends close_notify and permits reverse-direction data":
    when chronosTLSBackend == "bearssl":
      # The BearSSL adapter has no TLS close_notify implementation in finish().
      skip()
      return
    proc exchange(client, server: TLSAsyncStream) {.async.} =
      await client.writer.write("request")
      await client.writer.finish()
      check (await server.reader.read()) == cast[seq[byte]]("request")
      await server.writer.write("response")
      await server.writer.finish()
      check (await client.reader.read()) == cast[seq[byte]]("response")

    await handshakePair(latestTLSVersion, action = exchange)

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

    await handshakePair(latestTLSVersion, action = exchange)

  asyncTest "unexpected transport EOF is not clean TLS EOF":
    when chronosTLSBackend == "bearssl":
      # The existing BearSSL adapter reports transport EOF as stream EOF.
      skip()
      return
    proc exchange(client, server: TLSAsyncStream) {.async.} =
      await server.reader.tsource.closeWait()
      expect AsyncStreamError:
        discard await client.reader.read(1)
      expect AsyncStreamError:
        await client.writer.write("cannot continue")

    await handshakePair(latestTLSVersion, action = exchange)

  asyncTest "cancelled read fails both directions":
    proc exchange(client, server: TLSAsyncStream) {.async.} =
      let pending = client.reader.read(1)
      await pending.cancelAndWait()
      check pending.cancelled()
      expect AsyncStreamError:
        await client.writer.write("cannot continue")

    await handshakePair(latestTLSVersion, action = exchange)

  asyncTest "closing both wrappers interrupts a pending read":
    when chronosTLSBackend == "bearssl":
      # The current BearSSL adapter leaves an immediately started read pending.
      skip()
      return
    proc exchange(client, server: TLSAsyncStream) {.async.} =
      let pending = client.reader.read(1)
      await client.reader.closeWait()
      await client.writer.closeWait()
      try:
        expect AsyncStreamError:
          discard await pending.wait(1.seconds)
        check pending.finished()
        check client.reader.closed()
        check client.writer.closed()
      finally:
        await noCancel(pending.cancelAndWait())

    await handshakePair(latestTLSVersion, action = exchange)

suite "TLS handshake":
  setup:
    let counters = getTrackerCounters()
  teardown:
    checkLeaks(counters)

  when chronosTLSBackend == "boringssl":
    # Constructor validation for the API accepting TLS 1.3 and application buffers.
    test "reject invalid configuration before starting I/O":
      let key = TLSPrivateKey.init(serverKey)
      let cert = TLSCertificate.init(serverCert)
      let roots = testTrustStore(serverCert)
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
      for size in [0, -1]:
        expect TLSStreamInitError:
          discard
            newTLSClientAsyncStream(nil, nil, "example.com", roots, bufferSize = size)
        expect TLSStreamInitError:
          discard newTLSServerAsyncStream(nil, nil, key, cert, bufferSize = size)
      expect TLSStreamInitError:
        discard
          newTLSClientAsyncStream(nil, nil, "example.com", roots, certificate = cert)
      expect TLSStreamInitError:
        discard
          newTLSClientAsyncStream(nil, nil, "example.com", roots, privateKey = key)
      expect TLSStreamInitError:
        discard newTLSClientAsyncStream(
          nil,
          nil,
          "example.com",
          roots,
          certificate = cert,
          privateKey = TLSPrivateKey.init(ecKey),
        )
      for name in ["", "example.com\0other"]:
        expect TLSStreamInitError:
          discard newTLSClientAsyncStream(nil, nil, name, roots)
      expect TLSStreamInitError:
        discard newTLSClientAsyncStream(nil, nil, "example.com", TrustAnchorStore())

  asyncTest "negotiate supported TLS versions with a verified certificate":
    for version in tlsVersions:
      await handshakePair(version)

  asyncTest "concurrent handshake callers complete together":
    proc verify(client, server: TLSAsyncStream) {.async.} =
      await allFutures(client.handshake(), client.handshake())
      await allFutures(server.handshake(), server.handshake())

    await handshakePair(latestTLSVersion, action = verify)

  asyncTest "reject a wrong server name":
    expect TLSStreamError:
      await handshakePair(latestTLSVersion, name = "wrong.example")

  asyncTest "reject an untrusted certificate":
    expect TLSStreamError:
      await handshakePair(latestTLSVersion, roots = ecCert)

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
      expect AsyncStreamError:
        await server.handshake().wait(5.seconds)
      expect AsyncStreamError:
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
      when chronosTLSBackend == "boringssl":
        # Cancellation permanently fails this adapter's connection.
        expect AsyncStreamError:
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

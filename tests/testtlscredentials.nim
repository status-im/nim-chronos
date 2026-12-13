#                Chronos Test Suite
#            (c) Copyright 2026-Present
#         Status Research & Development GmbH
#
#              Licensed under either of
#  Apache License, version 2.0, (LICENSE-APACHEv2)
#              MIT license (LICENSE-MIT)

# Requires boringssl 0.0.17 and a C++ linker. Example (Linux/GCC):
# nim c -r --path:/path/to/nim-boringssl --gcc.linkerexe:g++ tests/testtlscredentials.nim

import std/strutils
import unittest2
import pkg/boringssl
import ../chronos/streams/tlsstream/boringssl as tls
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
    maximum: TLSVersion, name = "chronos-server-test.com", roots = serverCert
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
  try:
    let
      client = newTLSClientAsyncStream(cr, cw, name, TrustAnchorStore.init(roots))
      server = newTLSServerAsyncStream(
        sr,
        sw,
        TLSPrivateKey.init(serverKey),
        TLSCertificate.init(serverCert),
        maxVersion = maximum,
      )
    clientHandshake = client.handshake()
    serverHandshake = server.handshake()
    let concurrentHandshake = client.handshake()
    try:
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
  finally:
    if clientHandshake != nil:
      await noCancel(clientHandshake.cancelAndWait())
    if serverHandshake != nil:
      await noCancel(serverHandshake.cancelAndWait())
    await cr.closeWait()
    await cw.closeWait()
    await sr.closeWait()
    await sw.closeWait()
    await outgoing.closeWait()
    await incoming.closeWait()
    await listener.closeWait()

suite "BoringSSL/TLS handshake":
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
    try:
      let server = newTLSServerAsyncStream(
        reader, writer, TLSPrivateKey.init(serverKey), TLSCertificate.init(serverCert)
      )
      await outgoing.closeWait()
      expect TLSStreamHandshakeError:
        await server.handshake().wait(5.seconds)
      expect TLSStreamHandshakeError:
        await server.handshake()
    finally:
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
    try:
      let server = newTLSServerAsyncStream(
        reader, writer, TLSPrivateKey.init(serverKey), TLSCertificate.init(serverCert)
      )
      let pending = server.handshake()
      await pending.cancelAndWait()
      check pending.cancelled()
      expect TLSStreamHandshakeError:
        await server.handshake()
    finally:
      await reader.closeWait()
      await writer.closeWait()
      await outgoing.closeWait()
      await incoming.closeWait()
      await listener.closeWait()

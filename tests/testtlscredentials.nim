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

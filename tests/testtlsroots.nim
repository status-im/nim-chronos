#                Chronos Test Suite
#            (c) Copyright 2026-Present
#         Status Research & Development GmbH
#
#              Licensed under either of
#  Apache License, version 2.0, (LICENSE-APACHEv2)
#              MIT license (LICENSE-MIT)

# Run separately from testall: default roots are cached on first use per thread.
import unittest2
import ./tlsfixtures

when hasSystemRoots:
  import std/[os, tempfiles]

  suite "TLS system roots":
    setup:
      let counters = getTrackerCounters()
      let directory = createTempDir("chronos-roots-", "")
      let rootFile = directory / "roots.pem"
      let oldFile = getEnv("SSL_CERT_FILE")
      let oldDir = getEnv("SSL_CERT_DIR")
      let hadFile = existsEnv("SSL_CERT_FILE")
      let hadDir = existsEnv("SSL_CERT_DIR")
    teardown:
      if hadFile:
        putEnv("SSL_CERT_FILE", oldFile)
      else:
        delEnv("SSL_CERT_FILE")
      if hadDir:
        putEnv("SSL_CERT_DIR", oldDir)
      else:
        delEnv("SSL_CERT_DIR")
      removeDir(directory)
      checkLeaks(counters)

    test "missing or malformed configured roots fail closed":
      putEnv("SSL_CERT_FILE", rootFile)
      expect TLSStreamInitError:
        discard TrustAnchorStore.new()
      writeFile(rootFile, "not a certificate")
      expect TLSStreamInitError:
        discard TrustAnchorStore.new()

    test "load roots from a configured directory":
      delEnv("SSL_CERT_FILE")
      putEnv("SSL_CERT_DIR", directory)
      expect TLSStreamInitError:
        discard TrustAnchorStore.new()
      writeFile(rootFile, serverCert)
      check TrustAnchorStore.new() != nil

    asyncTest "default roots verify trusted peers and reject untrusted ones":
      putEnv("SSL_CERT_FILE", rootFile)
      expect TLSStreamInitError:
        await handshakePair(latestTLSVersion, roots = "")
      writeFile(rootFile, serverCert)
      await handshakePair(latestTLSVersion, roots = "")
      expect TLSStreamError:
        await handshakePair(
          latestTLSVersion,
          roots = "",
          serverPem = ecCert,
          serverKeyPem = ecKey,
          name = "127.0.0.1:43808",
        )
else:
  suite "TLS system roots":
    test "system-root discovery requires backend support":
      skip()

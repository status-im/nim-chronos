# Choosing the TLS backend

TLS streams, the HTTPS client and the HTTPS server can run on one of two TLS
libraries. The choice is made when the application is built.

| | BearSSL | BoringSSL |
|---|---|---|
| Selected | by default | with the `boringssl` feature |
| TLS versions | 1.0 to 1.2 | 1.0 to 1.3 |
| Needs | Nim 1.6, a C compiler | Nim 2.0, a C and C++ compiler |

Both are used through `chronos/streams/tlsstream`. Code that uses what the
two share builds with either. BearSSL will be removed in a later release.

Reading `chronos.nimble` needs nimble 0.18 or newer with either backend,
because it declares the `boringssl` feature. Nim 2.2.4 and later ship one;
older Nim releases need a newer nimble, or a build that does not go through
nimble.

## Using BoringSSL

1. Require chronos with the feature in your `.nimble` file:

   ```nim
   requires "chronos[boringssl]"
   ```

2. Link with a C++ linker. In your `config.nims`:

   ```nim
   when not defined(windows):
     when defined(macosx):
       switch("clang.linkerexe", "clang++")
     else:
       switch("gcc.linkerexe", "g++")
   ```

3. On Windows, install [NASM](https://www.nasm.us), or build with
   `-d:BORINGSSL_USE_ASM=false`.

A build that does not go through nimble adds the `boringssl` package itself
and passes `-d:features.chronos.boringssl`.

## What only BoringSSL has

- TLS 1.3. It is what default settings negotiate, and `TLSVersion.TLS13`
  names it.
- `TrustAnchorStore.new(pemText)` builds trust anchors from PEM
  certificates.
- `newTLSServerAsyncStream(..., trustAnchors = store)` makes a server ask
  for a client certificate and verify it.
- `getNegotiatedVersion(stream)` returns the TLS version of a connection.
- `getPeerCertificates(stream)` returns the certificates the peer presented.
- `shutdownWait(stream)` sends the TLS `close_notify` alert. On TLS 1.3 this
  closes one direction only: you can still read what the peer sends.

## What only BearSSL has

- The API that is made of BearSSL types: trust anchors as `X509TrustAnchor`
  values, `MozillaTrustAnchors`, `dumpState` and the engine fields of the
  stream.
- Some old algorithms that BoringSSL does not offer by default: 3DES, the
  CBC-SHA256 cipher suites, P-521, and renegotiation.

## Code for both backends

Code that uses something from the two lists above, and has to build with
both backends, imports `chronos/config` and branches on `chronosBoringSSL`:

```nim
import chronos/config

when chronosBoringSSL:
  let roots = TrustAnchorStore.new(pemText)
else:
  let roots = TrustAnchorStore.new(myBearSslAnchors)
```

Error codes in `TLSStreamProtocolError.errCode` belong to the backend. Code
for both looks at the exception type only.

## What is the same

- `finish()` and `closeWait()` send nothing, and a connection that ends
  without `close_notify` is a normal end of stream. As before, use TLS
  streams for protocols that know where their messages end, like HTTP.
- The default roots are Mozilla's. The BoringSSL backend compiles them in
  from `chronos/streams/tls/cacert.pem`, the list as curl publishes it;
  that file is under the Mozilla Public License 2.0, not under the licence
  of chronos.

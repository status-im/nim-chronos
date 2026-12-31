# Choosing the TLS backend

TLS streams, the HTTPS client and the HTTPS server use BoringSSL by default
on Nim 2.0 and newer. BearSSL can still be selected with
`-d:chronosBoringSSL=false`, and is what Nim 1.6 builds use. The choice is
made when the application is built.

| | BoringSSL | BearSSL |
|---|---|---|
| Selected | by default on Nim 2.0+ | with `-d:chronosBoringSSL=false` (default on Nim 1.6) |
| TLS versions | 1.0 to 1.3 | 1.0 to 1.2 |
| Needs | Nim 2.0, a C and C++ compiler | Nim 1.6, a C compiler |

Both are used through `chronos/streams/tlsstream`. Code that uses what the
two share builds with either. BearSSL will be removed in a later release.

## Building with BoringSSL

1. Link with a C++ linker. In your `config.nims`:

   ```nim
   when not defined(windows):
     when defined(macosx):
       switch("clang.linkerexe", "clang++")
     else:
       switch("gcc.linkerexe", "g++")
   ```

2. On 64-bit Windows, [NASM](https://www.nasm.us) on the `PATH` is optional
   and makes encryption faster.

A build that does not go through nimble adds the `boringssl` package to its
paths.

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
  from the `webpki_roots` package, the list as curl publishes it; that file is
  under the Mozilla Public License 2.0, not under the licence of chronos.

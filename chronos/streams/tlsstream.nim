#
#          Chronos Asynchronous TLS Stream
#             (c) Copyright 2019-Present
#         Status Research & Development GmbH
#
#              Licensed under either of
#  Apache License, version 2.0, (LICENSE-APACHEv2)
#              MIT license (LICENSE-MIT)

## Asynchronous TLS streams using BoringSSL or BearSSL.
##
## Select a backend with ``-d:chronosTLSBackend=boringssl`` or
## ``-d:chronosTLSBackend=bearssl``. BoringSSL supports TLS 1.2/1.3 and requires
## Nim 2.0 or newer and a C++ linker.

import ../config

when chronosTLSBackend == "bearssl":
  import ./tlsstream/bearssl
  export bearssl
elif chronosTLSBackend == "boringssl":
  when (NimMajor, NimMinor) < (2, 0):
    {.fatal: "The BoringSSL TLS backend requires Nim 2.0 or newer".}
  import ./tlsstream/boringssl
  export boringssl
else:
  {.fatal: "TLS backend `" & chronosTLSBackend & "` is not supported!".}

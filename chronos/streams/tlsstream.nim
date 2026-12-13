#
#          Chronos Asynchronous TLS Stream
#             (c) Copyright 2019-Present
#         Status Research & Development GmbH
#
#              Licensed under either of
#  Apache License, version 2.0, (LICENSE-APACHEv2)
#              MIT license (LICENSE-MIT)

## Asynchronous TLS streams selected with ``-d:chronosTLSBackend=bearssl``.

import ../config

when chronosTLSBackend == "bearssl":
  import ./tlsstream/bearssl
  export bearssl
else:
  {.fatal: "TLS backend `" & chronosTLSBackend & "` is not supported!".}

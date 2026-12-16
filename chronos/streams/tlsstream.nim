#
#          Chronos Asynchronous TLS Stream
#             (c) Copyright 2019-Present
#         Status Research & Development GmbH
#
#              Licensed under either of
#  Apache License, version 2.0, (LICENSE-APACHEv2)
#              MIT license (LICENSE-MIT)

## This module implements Transport Layer Security (TLS) stream.
##
## It is the import path for TLS streams. The implementation lives in
## `chronos/streams/tls/`.

{.push raises: [].}

import ../[asyncloop, asyncsync, config]
import ./asyncstream

when chronosBoringSSL:
  import ./tls/backend_boringssl
  export backend_boringssl
else:
  import ./tls/backend_bearssl
  export backend_bearssl

export asyncloop, asyncsync, asyncstream

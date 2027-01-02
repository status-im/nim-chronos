#                Chronos Test Suite
#            (c) Copyright 2018-Present
#         Status Research & Development GmbH
#
#              Licensed under either of
#  Apache License, version 2.0, (LICENSE-APACHEv2)
#              MIT license (LICENSE-MIT)
import unittest2
import ../chronos, ../chronos/oserrno, ../chronos/unittest2/asynctests

{.used.}

when not defined(windows):
  import posix

suite "Signal handling test suite":
  proc testSignal(signal, value: int): Future[bool] {.async.} =
    var
      signalCounter = 0
      handlerFut = newFuture[void]("signal.handler")

    closureScope:
      var sigFd: SignalHandle

      proc signalHandler(udata: pointer) {.gcsafe.} =
        signalCounter = cast[int](udata)
        let res = removeSignal2(sigFd)
        if res.isErr():
          handlerFut.fail(newException(ValueError, osErrorMsg(res.error())))
        else:
          handlerFut.complete()

      sigFd =
        block:
          let res = addSignal2(signal, signalHandler, cast[pointer](value))
          if res.isErr():
            raiseAssert osErrorMsg(res.error())
          res.get()

    GC_fullCollect()

    when defined(windows):
      discard raiseSignal(cint(signal))
    else:
      discard posix.kill(posix.getpid(), cint(signal))

    await handlerFut.wait(5.seconds)
    return signalCounter == value

  proc testWait(signal: int): Future[bool] {.async.} =
    var fut = waitSignal(signal)
    when defined(windows):
      discard raiseSignal(cint(signal))
    else:
      discard posix.kill(posix.getpid(), cint(signal))
    await fut.wait(5.seconds)
    return true

  when defined(windows):
    proc testCtrlC(): Future[bool] {.async, used.} =
      var fut = waitSignal(SIGINT)
      let res = raiseConsoleCtrlSignal()
      if res.isErr():
        raiseAssert osErrorMsg(res.error())
      await fut.wait(5.seconds)
      return true

  asyncTest "SIGINT test":
    check await testSignal(SIGINT, 31337)

  asyncTest "SIGTERM test":
    check await testSignal(SIGTERM, 65537)

  asyncTest "waitSignal(SIGINT) test":
    check await testWait(SIGINT)

  asyncTest "waitSignal(SIGTERM) test":
    check await testWait(SIGTERM)

  asyncTest "waitSignal() cancellation test":
    let fut = waitSignal(SIGINT)
    await fut.cancelAndWait()
    check fut.cancelled()

  asyncTest "waitSignal() signal handler restore test":
    when defined(windows):
      skip()
    else:
      proc handler(signal: cint) {.noconv.} =
        discard

      var
        action = Sigaction(sa_handler: handler)
        oldAction: Sigaction
      check:
        sigaction(SIGINT, action, oldAction) == 0
        await testWait(SIGINT)
        sigaction(SIGINT, oldAction, action) == 0
        action.sa_handler == handler

  when defined(linux):
    asyncTest "waitSignal() failure test":
      expect AsyncError:
        try:
          await waitSignal(65).wait(5.seconds)
        except AsyncTimeoutError:
          discard # AsyncTimeoutError is an AsyncError, but not a pass

  # This test doesn't work well in test suite, because it generates CTRL+C
  # event in Windows console, parent process receives this signal and stops
  # test suite execution.

  # asyncTest "Windows [CTRL+C] test":
  #   when defined(windows):
  #     check await testCtrlC()
  #   else:
  #     skip()

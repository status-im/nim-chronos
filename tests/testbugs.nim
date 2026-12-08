#                Chronos Test Suite
#            (c) Copyright 2018-Present
#         Status Research & Development GmbH
#
#              Licensed under either of
#  Apache License, version 2.0, (LICENSE-APACHEv2)
#              MIT license (LICENSE-MIT)
import unittest2
import ../chronos, ../chronos/unittest2/asynctests

when defined(posix):
  import stew/ptrops
  import ../chronos/[config, osdefs, osutils, selectors2]

when defined(windows):
  import ../chronos/osdefs

{.used.}

when defined(windows):
  proc stackMark(): uint {.noinline.} =
    var probe = 0'u8
    cast[uint](addr probe)

  suite "Windows API declaration test suite":
    test "RtlNtStatusToDosError() argument width":
      # `RtlNtStatusToDosError()` is `__stdcall`, so the callee pops the
      # arguments. Declaring its `NTSTATUS` parameter wider than 32 bits makes
      # the compiler push more bytes than `ntdll` removes, which displaces the
      # stack pointer by the difference on every call. On 32-bit Windows that
      # desynchronises `poll()`, which calls this for every completion carrying
      # a non-zero status.
      #
      # Measure the stack pointer across the calls instead of waiting for the
      # drift to become fatal: without a frame pointer it corrupts the caller's
      # frame immediately, but with one (`-d:debug`) it only misaligns the stack
      # and the crash surfaces later, in an unrelated callee.
      const
        StatusConnectionReset = 0xC000020D'u32
        ErrorNetnameDeleted = 64'u32
        Iterations1 = 8'u32
        Iterations2 = 21'u32

      template measure(iterations: uint32): uint =
        block:
          var total = 0'u32
          let before = stackMark()
          for _ in 0 ..< iterations:
            total += rtlNtStatusToDosError(ULONG(StatusConnectionReset))
          let after = stackMark()

          check total == iterations * ErrorNetnameDeleted
          after - before

      let
        stackGrowth1 = measure(Iterations1)
        stackGrowth2 = measure(Iterations2)
      check stackGrowth1 == stackGrowth2  # Growth may be non-0 under ASAN

    test "wcschr() calling convention":
      # `wcschr()` uses the C calling convention, where the caller removes the
      # arguments. Declaring it `stdcall` leaves two arguments on the stack on
      # 32-bit Windows after every call and makes `getProcessEnvironment()`
      # crash in optimized builds.
      const
        Iterations1 = 8
        Iterations2 = 21

      template measure(iterations: uint32): uint =
        block:
          var
            value = [WCHAR(0x0041), WCHAR(0x0042), WCHAR(0x0000)]
            found: LPWSTR

          let before = stackMark()
          for _ in 0 ..< iterations:
            found = wcschr(addr value[0], WCHAR(0x0000))
          let after = stackMark()

          check found == addr value[2]
          after - before

      let
        stackGrowth1 = measure(Iterations1)
        stackGrowth2 = measure(Iterations2)
      check stackGrowth1 == stackGrowth2  # Growth may be non-0 under ASAN

suite "Asynchronous issues test suite":
  const testsCount = 100

  asyncTest "Issue #6":
    const
      helloPort = 45679
      testMsg = "testmsg"
      msgLen = testMsg.len()

    type CustomData = ref object
      test: string

    proc udp4DataAvailable(transp: DatagramTransport,
                           remote: TransportAddress) {.async: (raises: []).} =
      try:
        var udata = getUserData[CustomData](transp)
        var expect = testMsg
        var data: seq[byte]
        var datalen: int
        transp.peekMessage(data, datalen)
        if udata.test == "CHECK" and datalen == msgLen and
          equalMem(addr data[0], addr expect[0], datalen):
          udata.test = "OK"
        transp.close()
      except CatchableError as exc:
        raiseAssert exc.msg

    var myself = initTAddress("127.0.0.1:" & $helloPort)
    var data = CustomData()
    data.test = "CHECK"
    var dsock4 = newDatagramTransport(udp4DataAvailable, udata = data,
                                      local = myself)
    await dsock4.sendTo(myself, testMsg, msgLen)
    await dsock4.join()
    check data.test == "OK"

  asyncTest "Callback-race double completion [wait()] test":
    for i in 0 ..< testsCount:
      try:
        await wait(sleepAsync(4.milliseconds), 4.milliseconds)
      except AsyncTimeoutError:
        discard

  asyncTest "Callback-race double completion [withTimeout()] test":
    for i in 0 ..< testsCount:
      discard await withTimeout(sleepAsync(4.milliseconds), 4.milliseconds)

  asyncTest "Multiple await on single future test [Nim's issue #13889]":
    var promise = newFuture[void]()
    var checkstr = ""

    proc believers(name: string) {.async.} =
      await promise
      checkstr = checkstr & name

    asyncSpawn believers("Foo")
    asyncSpawn believers("Bar")
    asyncSpawn believers("Baz")

    await sleepAsync(100.milliseconds)
    promise.complete()
    await sleepAsync(100.milliseconds)
    check checkstr == "FooBarBaz"

  asyncTest "Defer for asynchronous procedures test [Nim's issue #13899]":
    proc someConnect() {.async.} =
      await sleepAsync(100.milliseconds)

    proc someClose() {.async.} =
      await sleepAsync(100.milliseconds)

    proc testFooFails(): Future[bool] {.async.} =
      await someConnect()
      defer:
        await someClose()
        result = true

    proc testFooSucceed(): Future[bool] {.async.} =
      try:
        await someConnect()
      finally:
        await someClose()
        result = true

    check:
      await testFooFails()
      await testFooSucceed()

  asyncTest "`or` deadlock [#516] test":
    proc f(): Future[void] {.async.} =
      await sleepAsync(2.seconds) or sleepAsync(1.seconds)
    let fx = f()
    try:
      await fx.cancelAndWait().wait(2.seconds)
      check true
    except AsyncTimeoutError:
      check false

  when defined(posix):
    test "Selector notification test":
      let
        selector = newSelector[int]()
        event = newSelectEvent()
      var sockets: array[2, cint]
      check socketpair(osdefs.AF_UNIX, osdefs.SOCK_STREAM, 0, sockets) == 0
      selector.registerEvent(event, 0)
      selector.registerHandle(SocketHandle(sockets[0]), {Event.Read}, 0)
      selector.updateHandle(SocketHandle(sockets[0]), {Event.Write})
      event.trigger()
      var events: set[Event]
      for key in selector.select(0):
        events.incl(key.events)
      check events == {Event.User, Event.Write}
      selector.unregister(SocketHandle(sockets[0]))
      selector.unregister(event)
      event.close()
      selector.close()
      for socket in sockets:
        discard osdefs.close(socket)

    asyncTest "Reader notification with many descriptors [poll()] test":
      func setFlag(udata: pointer) =
        let flag = cast[ptr bool](udata)
        flag[] = true

      var
        sockets: array[chronosEventsCount div 2 + 1, array[2, cint]]
        readerFlag: bool
      for i in 0 ..< sockets.len:
        check socketpair(osdefs.AF_UNIX, osdefs.SOCK_STREAM, 0, sockets[i]) == 0
        for socket in sockets[i]:
          check:
            setDescriptorBlocking(socket, false).isOk()
            register2(AsyncFD(socket)).isOk()
            addReader2(AsyncFD(socket), setFlag, addr readerFlag).isOk()

      var b = 42.byte
      check handleEintr(osdefs.write(sockets[^1][0], addr b, 1)) == 1
      await sleepAsync(ZeroDuration)
      check readerFlag

      for pair in sockets:
        for socket in pair:
          check unregister2(AsyncFD(socket)).isOk()
          discard osdefs.close(socket)
      await sleepAsync(ZeroDuration)  # Spurious callbacks after unregister2

    asyncTest "Reader notification after buffer got full [poll()] test":
      var sockets: array[2, cint]
      check:
        socketpair(osdefs.AF_UNIX, osdefs.SOCK_STREAM, 0, sockets) == 0
        setDescriptorBlocking(sockets[0], false).isOk()
        setDescriptorBlocking(sockets[1], false).isOk()

      # Ensure {Event.Read} and {Event.Error} (EOF) are set
      var b = 42.byte
      check:
        handleEintr(osdefs.write(sockets[1], addr b, 1)) == 1
        osdefs.shutdown(SocketHandle(sockets[1]), SHUT_WR) == 0

      # Avoid {Event.Write} being set, by filling up the send buffer
      var buf: array[65536, byte]
      while handleEintr(osdefs.write(sockets[0], baseAddr buf, buf.len)) > 0:
        discard

      func setFlag(udata: pointer) =
        let flag = cast[ptr bool](udata)
        flag[] = true

      var readerFlag, writerFlag: bool
      check:
        register2(AsyncFD(sockets[0])).isOk()
        addReader2(AsyncFD(sockets[0]), setFlag, addr readerFlag).isOk()
        addWriter2(AsyncFD(sockets[0]), setFlag, addr writerFlag).isOk()
      await sleepAsync(ZeroDuration)
      check:
        readerFlag and writerFlag
        removeReader2(AsyncFD(sockets[0])).isOk()

      await sleepAsync(ZeroDuration)  # Spurious callbacks after removeReader2
      writerFlag = false
      await sleepAsync(10.milliseconds)
      check:
        not(writerFlag)
        unregister2(AsyncFD(sockets[0])).isOk()
      await sleepAsync(ZeroDuration)  # Spurious callbacks after unregister2

      discard osdefs.close(sockets[0])
      when chronosEventEngine != "poll":
        discard osdefs.close(sockets[1])

    asyncTest "Reader notification without datagram [poll()] test":
      var counter = 0
      proc client(transp: DatagramTransport,
                  remote: TransportAddress) {.async: (raises: []).} =
        inc(counter)

      let
        ta = initTAddress("127.0.0.1:0")
        transp1 = newDatagramTransport(client, local = ta)
        transp2 = newDatagramTransport(
          client, remote = transp1.localAddress(), local = ta)
      check osdefs.shutdown(SocketHandle(transp2.fd), SHUT_WR) == 0
      let sendFut = transp2.send(@[42.byte])
      await sleepAsync(10.milliseconds)
      check:
        counter == 0
        sendFut.finished()

      await allFutures(transp1.closeWait(), transp2.closeWait())

    template runDuplicateReadEventTest(numReadBytes, numWriteBytes: int) =
      var sockets: array[2, cint]
      check:
        socketpair(osdefs.AF_UNIX, osdefs.SOCK_STREAM, 0, sockets) == 0
        setDescriptorBlocking(sockets[0], false).isOk()
        setDescriptorBlocking(sockets[1], false).isOk()

      let transp = fromPipe(AsyncFD(sockets[0]))

      # Fill up the send buffer so subsequent write suspends
      var buf: array[65536, byte]
      while handleEintr(osdefs.write(sockets[0], baseAddr buf, buf.len)) > 0:
        discard
      let writeFut = transp.write(@[123.byte])
      check not(writeFut.finished())

      # Register read task
      var readBuf = newSeq[byte](numReadBytes)
      let readFut = transp.readOnce(baseAddr readBuf, readBuf.len)
      check not(readFut.finished())

      # Complete read task
      var writeBuf = newSeq[byte](numWriteBytes)
      for i in 0 ..< numWriteBytes:
        writeBuf[i] = 42
      check handleEintr(osdefs.write(
        sockets[1], baseAddr writeBuf, writeBuf.len)) == numWriteBytes

      # Complete write task (EOF)
      check osdefs.shutdown(SocketHandle(sockets[0]), SHUT_WR) == 0

      await sleepAsync(0.seconds)
      check:
        (await readFut) == min(numReadBytes, numWriteBytes)
        readBuf[0] == 42.byte

      transp.close()
      await transp.join()
      check:
        writeFut.finished()
        osdefs.close(sockets[1]) == 0

    asyncTest "Duplicate read event, direct read [poll()] test":
      runDuplicateReadEventTest(2 * DefaultStreamBufferSize, 1)

    asyncTest "Duplicate read event, partial buffer [poll()] test":
      runDuplicateReadEventTest(1, 1)

    asyncTest "Duplicate read event, full buffer [poll()] test":
      runDuplicateReadEventTest(1, DefaultStreamBufferSize)

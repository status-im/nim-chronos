mode = ScriptMode.Verbose

packageName   = "chronos"
# keep in sync: chronos/apps/http/httpagent.nim
version       = "4.6.0"
author        = "Status Research & Development GmbH"
description   = "Networking framework with async/await support"
license       = "MIT or Apache License 2.0"
skipDirs      = @["tests"]

requires "nim >= 1.6.16",
         "bearssl >= 0.2.14",
         "httputils >= 0.5.1",
         "results >= 0.5.0",
         "stew >= 0.5.0",
         "unittest2 >= 0.2.0"

# TLS on BoringSSL instead of BearSSL. An application opts in with
# `requires "chronos[boringssl]"`. The package is not in the nimble
# registry, hence the URL.
feature "boringssl":
  requires "https://github.com/vacp2p/nim-boringssl >= 0.0.17"

import os, strutils

let nimc = getEnv("NIMC", "nim") # Which nim compiler to use
let lang = getEnv("NIMLANG", "c") # Which backend (c/cpp/js)
let flags = getEnv("NIMFLAGS", "") # Extra flags for the compiler
let verbose = getEnv("V", "") notin ["", "0"]
let platform = getEnv("PLATFORM", "")
let testRunner = getEnv("NIM_TEST_RUNNER", "")
let testSuccessMarker = getEnv("NIM_TEST_SUCCESS_MARKER", "")
let testArguments =
  when defined(windows):
    [
      "-d:debug -d:chronosDebug -d:useSysAssert -d:useGcAssert",
      "-d:release",
    ]
  else:
    [
      "-d:debug -d:chronosDebug -d:useSysAssert -d:useGcAssert",
      "-d:debug -d:chronosDebug -d:chronosEventEngine=poll -d:useSysAssert -d:useGcAssert",
      "-d:release -d:chronosPreviewV5",
    ]

let cfg =
  " --styleCheck:usages --styleCheck:error" &
  (if verbose: "" else: " --verbosity:0 --hints:off") &
  " --skipParentCfg --skipUserCfg --outdir:build " &
  quoteShell("--nimcache:build/nimcache/$projectName")

proc build(args, path: string) =
  exec nimc & " " & lang & " " & cfg & " " & flags & " " & args & " " & path

proc run(args, path: string) =
  build args, path
  let executable = "build/" & path.splitPath[1]
  if testRunner.len == 0:
    exec executable
  else:
    # Cross-compiled tests need adb or simctl instead of direct host execution.
    exec testRunner & " " & quoteShell(executable)

proc tryExec(cmd: string) =
  try:
    exec cmd
  except Exception as e:
    echo e.msg

task examples, "Build examples":
  if (NimMajor, NimMinor) < (2, 0): # examples won't build with older Nim, and it's OK
    echo "Skip task: This task should only run with Nim 2.0+."
    return

  # Build book examples
  for file in listFiles("examples"):
    if file.endsWith(".nim"):
      build "--threads:on", file

  # Build HTTP client tutorial examples
  for file in listFiles("examples/http_client"):
    if file.endsWith(".nim"):
      build "--threads:on", file

  # Build HTTP server tutorial examples
  for file in listFiles("examples/http_server"):
    if file.endsWith(".nim"):
      build "--threads:on", file

task benchmarks, "Run benchmarks":
  # Make sure benchmarks compile
  for f in walkDirRec("benchmarks"):

    if f.contains("bench_") and f.endsWith(".nim"):
      run "-d:release", f[0..^5]

task test, "Run all tests":
  for args in testArguments:
    # First run tests with `refc` memory manager.
    run args & " --mm:refc", "tests/testall"
    if (NimMajor, NimMinor) >= (2, 2): # ORC on 2.0 is too broken to investigate
      run args & " --mm:orc", "tests/testall"

  # Make sure benchmarks compile
  for f in walkDirRec("benchmarks"):
    if f.startsWith("bench_") and f.endsWith(".nim"):
      build "", f[0..^5]

  if testSuccessMarker.len > 0:
    # Mobile CI uses this to confirm that the full task reached its end.
    writeFile(testSuccessMarker, "")

task test_boringssl, "Run all tests with the BoringSSL TLS backend":
  if (NimMajor, NimMinor) < (2, 0):
    echo "The BoringSSL backend needs Nim 2.0 or newer: nothing to do"
  else:
    # BoringSSL is C++ and needs a C++ linker. A cross build names its own
    # linker in NIMFLAGS.
    let linker =
      if defined(windows) or "linkerexe" in flags:
        ""
      else:
        " --clang.linkerexe:clang++ --gcc.linkerexe:g++"
    # This task calls `nim` itself, so it passes the feature's define itself.
    let backend =
      " -d:features.chronos.boringssl" & linker & " " &
      quoteShell("--nimcache:build/nimcache/boringssl/$projectName")
    # BoringSSL is compiled from source for every configuration, so this
    # runs fewer of them than `test`.
    for args in [
      "-d:debug -d:chronosDebug -d:useSysAssert -d:useGcAssert",
      "-d:release",
    ]:
      run args & backend & " --mm:refc", "tests/testall"
      if (NimMajor, NimMinor) >= (2, 2): # ORC on 2.0 is too broken to investigate
        run args & backend & " --mm:orc", "tests/testall"

    if testSuccessMarker.len > 0:
      # Mobile CI uses this to confirm that the full task reached its end.
      writeFile(testSuccessMarker, "")

task test_v3_compat, "Run all tests in v3 compatibility mode":
  for args in testArguments:
    if (NimMajor, NimMinor) >= (2, 2):
      # First run tests with `refc` memory manager.
      run args & " --mm:refc -d:chronosHandleException", "tests/testall"

    run args & " -d:chronosHandleException", "tests/testall"

task test_libbacktrace, "test with libbacktrace":
  if platform != "x86":
    let allArgs = @[
      "-d:release --debugger:native -d:chronosStackTrace -d:nimStackTraceOverride --import:libbacktrace",
    ]

    for args in allArgs:
      # First run tests with `refc` memory manager.
      run args & " --mm:refc", "tests/testall"
      if (NimMajor, NimMinor) >= (2, 2):
        run args & " --mm:orc", "tests/testall"

task api_docs, "Generate API documentation":
  exec nimc & " doc " &
    "--git.url:https://github.com/status-im/nim-chronos --git.commit:master --outdir:docs/book/api --project chronos/asyncproc.nim"
  exec nimc & " doc " &
    "--git.url:https://github.com/status-im/nim-chronos --git.commit:master --outdir:docs/book/api --project chronos"
  # Build the docs for modules that aren't part of the main module.
  for item in walkDir("chronos/apps/http"):
    if item.kind == pcFile and item.path.splitFile().ext == ".nim":
      exec nimc & " doc " &
        "--git.url:https://github.com/status-im/nim-chronos --git.commit:master --outdir:docs/book/api/chronos/apps/http " &
        item.path

task docs, "Generate Book":
  exec "mdbook build docs"
  exec "nimble api_docs"

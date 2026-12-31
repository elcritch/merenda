when (NimMajor, NimMinor, NimPatch) < (2, 4, 4):
  if getCommand() in [
    "build_apps", "install_apps", "build_fixpoint", "build_yoggy",
    "install_fixpoint", "install_yoggy",
  ]:
    quit "Merenda app tasks require Nim 2.4.4 or later. Found Nim " & NimVersion & "."

--define:
  useMalloc
--mm:
  arc
--threads:
  on
--define:
  release
--mangle:
  cpp
when defined(debugSymbols) or defined(library) or defined(merendaBuildingNimkit) or
    compileOption("noMain"):
  switch("debugger", "native")
--exceptions:
  goto
--stacktrace:
  off
--path:
  "src/"
--nimcache:
  "deps/.nimcache"
when defined(ios):
  # libbacktrace builds for the host. Keep iOS binaries self-contained.
  switch("stackTrace", "on")
  switch("lineTrace", "on")
  # The iOS arm64 baseline does not promise the CRC instructions used by zippy.
  switch("define", "zippyNoSimd")
elif defined(windows) and defined(vcc):
  # Use the configured Developer shell directly; vccexe expands response files
  # into command lines that exceed Windows' limit for large applications.
  switch("vcc.exe", "cl.exe")
  switch("vcc.linkerexe", "cl.exe")
  # MSVC emits PDBs; GNU libbacktrace expects DWARF and a GNU unwinder.
  switch("stackTrace", "on")
  switch("lineTrace", "on")
else:
  switch("define", "nimStackTraceOverride")
  switch("import", "libbacktrace")

when defined(windows) and defined(gcc):
  # Let libbacktrace open the MinGW executable via _pgmptr. Under Wine,
  # falling back to /proc/self/exe opens the Linux loader instead.
  put("backtrace_all.always", get("backtrace_all.always") & " -DHAVE_DECL__PGMPTR=1")
  # The C linker needs libstdc++ for libbacktrace's demangler. Select the
  # static archives explicitly: -static-libstdc++ only affects g++'s own link.
  switch("passL", "-static-libgcc")
  switch("passL", "-Wl,-Bstatic -lstdc++ -lwinpthread -Wl,-Bdynamic")

when defined(freebsd):
  --define:
    libbacktraceUseSystemLibs

when defined(linux) and defined(gcc):
  # GCC 15 promotes Siwin's generated typed-empty-sequence pointer warning to an error.
  switch("passC", "-Wno-error=incompatible-pointer-types")

when not defined(fullDebugSymbols) and not defined(library) and
    not defined(merendaBuildingNimkit) and not compileOption("noMain"):
  # Keep native source lines for libbacktrace, omit local variable details.
  for key in ["clang.options.debug", "clang.cpp.options.debug"]:
    put(key, get(key) & " -gline-tables-only")
  for key in ["gcc.options.debug", "gcc.cpp.options.debug"]:
    put(key, get(key) & " -g1")
  when defined(macosx) and not defined(ios):
    switch("passL", "-Wl,-dead_strip")
  elif defined(linux) or defined(freebsd):
    switch("passC", "-ffunction-sections -fdata-sections")
    switch("passL", "-Wl,--gc-sections")
    when defined(linux):
      switch("passL", "-Wl,--compress-debug-sections=zlib")
  elif defined(windows):
    # Nim can select a different compiler after evaluating this script.
    for key in ["gcc.options.always", "gcc.cpp.options.always"]:
      put(key, get(key) & " -ffunction-sections -fdata-sections")
    for key in ["gcc.options.linker", "gcc.cpp.options.linker"]:
      put(key, get(key) & " -Wl,--gc-sections")

# FigDraw owns Vulkan dispatch and loads the driver lazily. Disable the Vulkan
# bindings' process-wide eager loader so missing drivers can fall back to OpenGL.
switch("define", "vkCustomLoader")

# Give bounded TextMate regex probes room for generated native declarations.
switch("define", "MatterTimedRegexStepLimit=100000")

when not defined(ios) and not defined(figdrawTextBackend):
  when defined(harfbuzzyStatic) or defined(features.harfbuzzy.static):
    # FigDraw defaults static builds to Pixie; retain shaping in bundled builds.
    switch("define", "figdrawTextBackend=harfbuzzy")
  else:
    switch("define", "figdrawTextBackend=harfnim")

import std/strutils
import std/os

include "src/merenda/build/tasks.nims"

when defined(useNativeDynlib):
  quit "Remove -d:useNativeDynlib (FigDraw). To load Merenda's shared library, pass " &
    "-d:merenda.nimkitDynlib."

const
  referenceDir = "docs/reference"
  openStepSpecUrl = "https://levenez.com/NeXTSTEP/OpenStepSpec.pdf"

when defined(macosx) and defined(figdraw.moltenvkBrew):
  let moltenVkPrefix = gorgeEx("brew --prefix molten-vk").output.strip()
  if moltenVkPrefix.len == 0:
    quit "figdraw.moltenvkBrew requires Homebrew molten-vk"
  switch("passL", "-Wl,-rpath," & moltenVkPrefix & "/lib")

proc nimExec(subcmd, file: string, extraFlags = "", platform = "") =
  let nimFlags = getEnv("NIMFLAGS").strip()
  var cmd: string
  cmd.add(platform)
  cmd.add("nim " & subcmd)
  cmd.add(" " & nimFlags)
  cmd.add(" " & extraFlags)
  cmd.add(" " & file)
  exec(cmd)

proc nimFileStemHasPrefix(file, prefix: string): bool =
  let (_, stem, ext) = splitFile(file)
  ext == ".nim" and stem.startsWith(prefix)

proc downloadReference(url, outputFile: string) =
  exec("mkdir -p " & parentDir(outputFile).quoteShell())
  exec(
    "curl -L --fail --show-error -o " & outputFile.quoteShell() & " " & url.quoteShell()
  )

proc platforms(): seq[string] =
  when defined(linux) or defined(bsd):
    let
      sessionType = getEnv("XDG_SESSION_TYPE").toLowerAscii()
      hasWaylandDisplay = getEnv("WAYLAND_DISPLAY").len != 0
      hasX11Display = getEnv("DISPLAY").len != 0
      forceOpenGlOnly =
        getEnv("MERENDA_TEST_OPENGL_ONLY").normalize() in ["1", "true", "yes"]
    if hasWaylandDisplay or sessionType == "wayland":
      if not forceOpenGlOnly:
        result.add "XDG_SESSION_TYPE=wayland FIGDRAW_FORCE_OPENGL=0 "
      result.add "XDG_SESSION_TYPE=wayland FIGDRAW_FORCE_OPENGL=1 "
    if hasX11Display or sessionType == "x11":
      if not forceOpenGlOnly:
        result.add "XDG_SESSION_TYPE=x11 FIGDRAW_FORCE_OPENGL=0 "
      result.add "XDG_SESSION_TYPE=x11 FIGDRAW_FORCE_OPENGL=1 "
    if result.len == 0:
      result.add ""
  else:
    @[""]

task test, "run unit tests":
  for platformArg in platforms():
    if platformArg != "":
      echo "Running platform args: ", platformArg
    exec(platformArg & "atlas-run tests --unittest-failures=on --skip integrations.nim")

task integration, "run integration tests":
  for platformArg in platforms():
    if platformArg != "":
      echo "Running platform args: ", platformArg
    exec(platformArg & "atlas-run tests --unittest-failures=on")

task test_compile, "compile unit tests without running":
  for file in listFiles("tests"):
    if file.nimFileStemHasPrefix("nimkit_"):
      nimExec("ic", file)

task examples, "compile examples":
  for file in listFiles("examples"):
    if nimFileStemHasPrefix(file, ""):
      nimExec("c", file)

task test_compile_examples, "compile examples (legacy compatibility task)":
  for file in listFiles("examples"):
    if nimFileStemHasPrefix(file, ""):
      nimExec("c", file)

task test_emscripten, "build emscripten examples":
  for file in listFiles("examples"):
    if nimFileStemHasPrefix(file, "windy_"):
      nimExec("c", file, "-d:emscripten")

task download_references, "download local study copies of reference docs":
  let openStepSpecPdf = referenceDir / "OpenStepSpec.pdf"
  downloadReference(openStepSpecUrl, openStepSpecPdf)
  echo "Downloaded ", openStepSpecPdf
  echo "OpenStep UI guidelines remain link-only; their notice restricts copying."

proc localAppTask(action, apps: string) =
  var flags = (when defined(skipAtlas): " --skip-atlas" else: "")
  var debugFlags = ""
  when defined(debugSymbols):
    debugFlags.add " -d:debugSymbols"
    when defined(fullDebugSymbols):
      debugFlags.add " -d:fullDebugSymbols"
  when defined(skipBuild):
    flags.add " --skip-build"
  exec(
    quoteShell(getCurrentCompilerExe()) & debugFlags &
      " r --skipParentCfg --hints:off --nimcache:deps/.nimcache/local-apps" &
      " packaging/install_local.nim " & action & apps & flags
  )

proc localAppArgs(taskName: string): string =
  var afterTask = false
  for index in 1 .. paramCount():
    let argument = paramStr(index)
    if afterTask:
      result.add " " & quoteShell(argument)
    elif argument == taskName:
      afterTask = true

task build_apps, "build apps in build/<app> [--skip-atlas]":
  localAppTask("build", localAppArgs("build_apps"))

task install_apps, "build and install apps for the current user [--skip-atlas] [--skip-build]":
  localAppTask("install", localAppArgs("install_apps"))

task build_fixpoint, "build Fixpoint in build/fixpoint":
  localAppTask("build", " fixpoint")

task build_yoggy, "build Yoggy in build/yoggy":
  localAppTask("build", " yoggy")

task install_fixpoint, "build and install Fixpoint for the current user":
  localAppTask("install", " fixpoint")

task install_yoggy, "build and install Yoggy for the current user":
  localAppTask("install", " yoggy")

when defined(nimkitTerminalTrace):
  switch("define", "terminexTrace")

when defined(merenda.devControl) or (defined(merendaBuildingNimkit) and defined(posix)):
  switch("define", "figdraw.vulkanReadback=on")

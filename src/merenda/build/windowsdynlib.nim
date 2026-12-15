## Run Binny's Windows build with an ar response file for large archives.

proc exec(command: string)

# Binny 0.14.5 runs the archiver through NimScript's exec. Include its build
# driver here so the local exec can shorten that command before Windows sees it.
include binny/native_dynlib/build

proc exec(command: string) =
  if not command.startsWith("ar -rcs "):
    system.exec(command)
    return

  let
    arguments = parseCmdLine(command)
    archive = arguments[2]
    responsePath = archive & ".rsp"
  var objects: string
  for index in 3 ..< arguments.len:
    # GNU ar interprets backslashes as escapes in response files.
    objects.add "\"" & arguments[index].replace('\\', '/') & "\"\n"
  writeFile(responsePath, objects)
  defer:
    rmFile(responsePath)
  system.exec(quoteShellCommand(["ar", "-rcs", archive, "@" & responsePath]))

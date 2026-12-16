## File type checks for workers that read local content.
when defined(posix):
  from std/posix import Stat, S_ISREG, stat
else:
  import std/os

proc isRegularFile*(path: string): bool =
  ## Whether `path` is, or links to, a regular file. Reading a named pipe or
  ## device would block the worker indefinitely. `getFileInfo` reports those
  ## as `pcFile`, so POSIX systems check the mode directly.
  when defined(posix):
    var status: Stat
    result = stat(path.cstring, status) == 0 and S_ISREG(status.st_mode)
  else:
    try:
      result = getFileInfo(path, followSymlink = true).kind == pcFile
    except OSError:
      discard

import std/[json, jsonutils, os, parseopt, strutils]
import loadline/[appinfo, sysinfo, tui, serve, elevate]
import ./monitor/preferences
import ./dashboard
import ./branding

proc main() =
  var
    mode, address: string
    interval = 0
    admin = false
    uid = -1
  for kind, key, value in getopt():
    case key
    of "dump", "tui", "version", "v", "help", "h":
      mode = key
    of "serve":
      mode = key
      address = value
    of "interval":
      try:
        interval = parseInt(value)
      except ValueError:
        interval = -1
      if interval notin 100 .. 3_600_000:
        quit "--interval wants milliseconds between 100 and 3600000"
    of "admin":
      admin = true
    of "after", "user":
      try:
        if key == "after":
          waitForExit(parseInt(value))
        else:
          uid = parseInt(value)
      except ValueError:
        quit "Invalid " & key
    else:
      quit "unknown option: " & key & " (try --help)"
  useSettingsOf(uid)
  let settings = preferences()
  case mode
  of "dump":
    var sampler: Sampler
    discard sampler.sample()
    sleep 1000
    echo pretty(
      %*{"system": readSystemInfo().toJson, "sample": sampler.sample(topN = 10).toJson}
    )
  of "version", "v":
    echo displayName, " ", AppVersion
  of "help", "h":
    echo displayName,
      """ for Merenda
  --dump                 Print a JSON snapshot
  --tui                  Terminal dashboard
  --serve[:HOST:PORT]    Serve metrics (default 127.0.0.1:9100)
  --interval:MS          Sample period for --tui or --serve
  --admin                Request elevated access for the dashboard
  --version              Print application version"""
  of "tui":
    runTui(
      displayName,
      AppVersion,
      (if interval > 0: interval else: settings.interval),
      settings.fahrenheit,
    )
  of "serve":
    try:
      serve(address, (if interval > 0: interval else: 5000), AppVersion)
    except ValueError, OSError:
      quit "--serve: " & getCurrentExceptionMsg()
  else:
    if admin and not isAdmin():
      let (outcome, message) = startAsAdmin()
      if outcome == elFailed:
        quit "--admin: " & message
      quit(if outcome == elStarted: 0 else: 1)
    runDashboard(settings)

when isMainModule:
  main()

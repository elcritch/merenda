## Run a foreground project service under the test's ownership. The SSH
## substitute exercises the production relay, handshake and direct fallback.
import std/[net, os]
import ../../../apps/kosmo_agent_helper/kosmo_agent_helper

if paramCount() > 0 and paramStr(1) in ["--test-agent-service", "--test-agent-helper"]:
  let
    project = paramStr(paramCount())
    programs = [getAppFilename(), getAppFilename()]
  delEnv("KOSMO_CLAUDE_ACP")
  delEnv("KOSMO_CODEX_ACP")
  putEnv("HOME", project)
  putEnv("CLAUDE_CONFIG_DIR", project / ".claude")
  putEnv("CODEX_HOME", project / ".codex")
  if paramStr(1) == "--test-agent-service":
    let listener = localSocket()
    listener.bindUnix(endpoint(project))
    listener.listen()
    writeFile(project / "listening", "")
    serve(project, listener, programs = programs)
  else:
    runHelper(commandLineParams()[1 .. ^1], programs)
  quit(0)

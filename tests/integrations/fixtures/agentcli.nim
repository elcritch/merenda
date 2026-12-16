## Run the test binary as a local coding client, before the suites start.
import std/[json, monotimes, os, times]

if paramCount() >= 2 and paramStr(1) in ["exec", "-p"] and
    fileExists("agent-test-project"):
  let
    args = commandLineParams()
    prompt = stdin.readAll()
    project = readFile("agent-test-project")
    codex = args[0] == "exec"
    home = getEnv((if codex: "CODEX_HOME" else: "CLAUDE_CONFIG_DIR"))
    thread = (if codex: "codex-123" else: "claude-456")
  writeFile(
    "request.json",
    $(
      %*{
        "args": args, "prompt": prompt, "directory": home, "pid": getCurrentProcessId()
      }
    ),
  )
  if codex and "resume" in args and "--remote" notin args and
      prompt in ["shared", "already started", "busy"]:
    if prompt == "already started":
      echo $(%*{"type": "thread.started", "thread_id": thread})
    stderr.write(
      "Error: thread/resume: thread " & thread & " already has an active writer"
    )
    quit(1)
  if prompt == "busy" and "--remote" in args:
    stderr.write("Error: remote thread already has an active turn")
    quit(1)
  if prompt == "fail":
    stderr.write("Please sign in first")
    quit(1)
  if codex:
    echo $(%*{"type": "thread.started", "thread_id": thread})
    echo $(
      %*{
        "type": "item.started",
        "item": {
          "type": "command_execution",
          "id": "live",
          "command": "pwd",
          "status": "in_progress",
        },
      }
    )
    echo $(
      %*{
        "type": "item.completed",
        "item": {"type": "agent_message", "text": "First paragraph"},
      }
    )
  else:
    echo $(%*{"type": "system", "subtype": "init", "session_id": thread})
    if prompt == "use tool":
      echo $(
        %*{
          "type": "assistant",
          "message": {
            "content": [
              {
                "type": "tool_use",
                "id": "bash-1",
                "name": "Bash",
                "input": {"command": "pwd"},
              }
            ]
          },
        }
      )
    # The next block must replace only its own deltas, preserving this UTF-8 prefix.
    echo $(
      %*{
        "type": "assistant",
        "message": {"content": [{"type": "text", "text": "Résumé ✓"}]},
      }
    )
    echo $(
      %*{
        "type": "stream_event",
        "event": {
          "type": "content_block_delta",
          "delta": {"type": "text_delta", "text": "First paragraph"},
        },
      }
    )
  stdout.flushFile()
  if not fileExists("agent-finish"):
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while getMonoTime() < deadline and not fileExists("agent-finish"):
      sleep(5)
    if not fileExists("agent-finish"):
      quit(2)
  if codex:
    echo $(
      %*{
        "type": "item.completed",
        "item": {
          "type": "command_execution",
          "id": "live",
          "aggregated_output": "folder",
          "exit_code": 0,
          "status": "completed",
        },
      }
    )
    # Produce a real local transcript with an extra command, so the test
    # distinguishes a refreshed transcript from the provisional reply.
    let folder = home / "sessions"
    createDir(folder)
    let path = folder / "test.jsonl"
    let output = open(path, fmAppend)
    if "resume" notin args:
      output.writeLine $(
        %*{"type": "session_meta", "payload": {"id": thread, "cwd": project}}
      )
    let turn = $getCurrentProcessId()
    for item in [
      %*{"type": "UserMessage", "content": [{"type": "text", "text": prompt}]},
      %*{
        "type": "CommandExecution",
        "id": turn,
        "command": ["pwd"],
        "aggregated_output": "folder",
        "exit_code": 0,
        "status": "completed",
      },
      %*{
        "type": "AgentMessage", "content": [{"type": "Text", "text": "First paragraph"}]
      },
    ]:
      output.writeLine $(
        %*{
          "type": "event_msg",
          "payload": {"type": "item_completed", "turn_id": turn, "item": item},
        }
      )
    output.close()
    echo """{"type":"turn.completed"}"""
  else:
    echo $(
      %*{
        "type": "assistant",
        "message": {"content": [{"type": "text", "text": "First paragraph, complete."}]},
      }
    )
    if prompt == "use tool":
      echo $(
        %*{
          "type": "user",
          "message": {
            "content":
              [{"type": "tool_result", "tool_use_id": "bash-1", "content": "folder"}]
          },
        }
      )
      echo $(
        %*{
          "type": "assistant",
          "message": {"content": [{"type": "text", "text": "After the command"}]},
        }
      )
    # Omit the final newline to exercise draining on exit.
    stdout.write $(
      %*{"type": "result", "subtype": "success", "result": "First paragraph, complete."}
    )
  quit(0)

## Parse and relay only display fields. The CLI request kind identifies the provider.
import std/[json, os]
import ./types

proc parseAgentHookEvent*(content: string, provider = apClaude): AgentHookEvent =
  ## Keep the small, display-relevant fields of a hook's JSON input.
  ## Raises `ValueError` for input that is not a hook event.
  let node =
    try:
      parseJson(content)
    except CatchableError as error:
      raise newException(ValueError, "Invalid agent hook input: " & error.msg)
  if node.kind != JObject or node{"hook_event_name"}.getStr().len == 0:
    raise newException(ValueError, "agent hook input has no event name")
  result.provider = provider
  result.name = node{"hook_event_name"}.getStr()
  result.turnId = node{"turn_id"}.getStr()
  result.sessionId = node{"session_id"}.getStr()
  result.transcriptPath = node{"transcript_path"}.getStr()
  result.cwd = node{"cwd"}.getStr()
  result.toolName = node{"tool_name"}.getStr()
  result.filePath = node{"tool_input", "file_path"}.getStr()
  result.notificationType = node{"notification_type"}.getStr()
  result.message = (
    if node.hasKey("prompt"): node{"prompt"}.getStr()
    else: node{"message"}.getStr()
  ).truncated(AgentHookTextLimit)

func toJson*(event: AgentHookEvent): string =
  ## Serialize an event for transport to a running Kosmo process.
  $(
    %*{
      "hook_event_name": event.name,
      "session_id": event.sessionId,
      "turn_id": event.turnId,
      "transcript_path": event.transcriptPath,
      "cwd": event.cwd,
      "tool_name": event.toolName,
      "tool_input": {"file_path": event.filePath},
      "message": event.message,
      "notification_type": event.notificationType,
    }
  )

func changesFiles*(event: AgentHookEvent): bool =
  ## Whether the event follows a tool call that may have edited files.
  event.name == "PostToolUse" and (
    case event.provider
    of apClaude: event.toolName in ["Edit", "MultiEdit", "Write"]
    of apCodex: event.toolName == "apply_patch"
  )

func applyHookEvent*(status: var AgentSessionStatus, event: AgentHookEvent) =
  ## Update a session's live status from one hook event.
  if event.transcriptPath.len > 0:
    status.transcriptPath = event.transcriptPath
  if event.cwd.len > 0:
    status.cwd = event.cwd
  if event.turnId.len > 0 or event.name in ["UserPromptSubmit", "SessionStart"]:
    status.turnId = event.turnId
  case event.name
  of "SessionStart":
    status.activity = caIdle
    status.detail = ""
  of "UserPromptSubmit":
    status.activity = caWorking
    status.detail = event.message.firstLine().truncated(120)
  of "PreToolUse":
    status.activity = caWorking
    status.detail =
      if event.filePath.len > 0:
        event.toolName & " " & event.filePath.extractFilename()
      else:
        event.toolName
  of "PostToolUse", "SubagentStop":
    status.activity = caWorking
  of "PermissionRequest":
    status.activity = caWaiting
    status.detail = event.message.firstLine().truncated(120)
  of "Notification":
    # Older Claude Code versions omit the type; their notifications all ask
    # for input. `idle_prompt` only reports that an idle session is still idle,
    # and informational types such as `auth_success` leave activity as is.
    if event.notificationType in
        ["", "permission_prompt", "elicitation_dialog", "elicitation_url_dialog"]:
      status.activity = caWaiting
      status.detail = event.message.firstLine().truncated(120)
  of "Stop", "Interrupt":
    status.activity = caIdle
    status.detail = ""
  of "SessionEnd":
    status.activity = caEnded
    status.detail = ""
  else:
    discard

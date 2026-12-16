## Compatibility entry point for Claude Code clients.
import ./agentsessions/[claudecode as reader, hooks]
export reader, hooks

type
  ClaudeEditStatus* = AgentEditStatus
  ClaudeEdit* = AgentEdit
  ClaudePrompt* = AgentPrompt
  ClaudeSession* = AgentSession
  ClaudeSessionSummary* = AgentSessionSummary
  ClaudeFileStamp* = AgentFileStamp
  ClaudeActivity* = AgentActivity
  ClaudeHookEvent* = AgentHookEvent
  ClaudeSessionStatus* = AgentSessionStatus

const
  ClaudeSessionListLimit* = AgentSessionListLimit
  ClaudePromptPreviewLimit* = AgentPromptPreviewLimit
  ClaudeHookTextLimit* = AgentHookTextLimit

func toolUseId*(edit: AgentEdit): string =
  edit.editId
proc parseClaudeHookEvent*(content: string): ClaudeHookEvent =
  parseAgentHookEvent(content, apClaude)

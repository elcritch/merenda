## Compatibility names for the original Claude-only viewer.
import merenda/nimkit/text
import ./agentviewer
import ../services/claudecode
export agentviewer, claudecode

type KosmoClaudePanel* = KosmoAgentPanel
const
  KosmoClaudeTabIdentifier* = KosmoAgentTabIdentifier
  KosmoClaudeDiffTabIdentifier* = KosmoAgentDiffTabIdentifier
  ClaudeEditLinkPrefix* = AgentEditLinkPrefix
  ClaudePromptLinkPrefix* = AgentPromptLinkPrefix
  ClaudeOpenLinkPrefix* = AgentOpenLinkPrefix
  ClaudeSessionLinkPrefix* = AgentSessionLinkPrefix

proc newKosmoClaudePanel*(
    projectPath: string,
    markdownStyle = initMarkdownStyle(),
    configDirectory = claudeConfigDirectory(),
    reads = true,
): KosmoAgentPanel =
  newKosmoAgentPanel(
    projectPath, markdownStyle, configDirectory, reads, filter = afClaude
  )

proc waitForClaudeSessions*(
    panel: KosmoAgentPanel, timeoutMilliseconds = 60_000
): bool =
  panel.waitForAgentSessions(timeoutMilliseconds)

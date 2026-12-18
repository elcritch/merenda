## Provider choices for new turns: models, reasoning effort and permissions.
## Each client reports its own model list. The static lists here only cover
## clients that cannot be asked, such as older versions or failed probes.
import std/[json, os, strutils]
import ./types

type
  AgentModel* = object
    id*: string ## The value passed to the client. Empty selects its default.
    title*, detail*: string
    resolved*: string ## The model an alias currently selects, if reported.
    efforts*: seq[string]
    defaultEffort*: string
    more*: bool ## The client lists this model among older or additional ones.

  AgentAccess* = object
    id*, title*, detail*: string

  AgentCatalog* = object
    ## The choices a client offers, and what it uses when Kosmo passes nothing.
    models*: seq[AgentModel]
    defaults*: TurnSettings
    reported*: bool ## The client answered, rather than a built-in fallback.

const
  CommonEfforts* = @["low", "medium", "high", "xhigh"]
  ClaudeEfforts* = CommonEfforts & @["max"]

func claudeModels*(): seq[AgentModel] =
  ## Aliases accepted by every Claude Code version, for when it can't be asked.
  for alias in ["sonnet", "opus", "haiku", "fable"]:
    result.add AgentModel(
      id: alias, title: alias.capitalizeAscii(), efforts: ClaudeEfforts
    )

func claudeModelTitle*(id: string): string =
  ## Turn a full name such as `claude-opus-4-1-20250805` into `Opus 4.1`.
  if not id.startsWith("claude-"):
    return id
  var family, version: string
  for part in id["claude-".len .. ^1].split('-'):
    if part.len == 0:
      return id
    if part[0] in Digits:
      if part.len >= 8 and part.allCharsInSet(Digits):
        continue # A release date.
      if not part.allCharsInSet(Digits):
        return id
      version.add (if version.len > 0: "." else: "") & part
    elif family.len == 0:
      family = part.capitalizeAscii()
    else:
      return id
  if family.len == 0:
    return id
  result = family
  if version.len > 0:
    result.add " " & version

proc stringItems(node: JsonNode, key = ""): seq[string] =
  for item in node.arrayItems():
    let value = (if key.len > 0: item{key}.getStr() else: item.getStr())
    if value.len > 0:
      result.add value

proc parseClaudeModels*(response: JsonNode): seq[AgentModel] =
  ## Read the `models` of Claude Code's `initialize` control response. The
  ## `default` entry describes the account's recommended model, not a value.
  for entry in response{"models"}.arrayItems():
    let id = entry{"value"}.getStr()
    if id.len == 0 or id == "default":
      continue
    var model = AgentModel(
      id: id,
      title: entry{"displayName"}.getStr(claudeModelTitle(id)),
      detail: entry{"description"}.getStr(),
      resolved: entry{"resolvedModel"}.getStr(),
      more: entry{"overflow"}.getBool(),
    )
    if entry{"supportedEffortLevels"} != nil:
      model.efforts = entry{"supportedEffortLevels"}.stringItems()
    elif entry{"supportsEffort"}.getBool():
      model.efforts = ClaudeEfforts
    result.add move model

proc parseCodexModels*(response: JsonNode): seq[AgentModel] =
  ## Read one page of the Codex app server's `model/list` result.
  for entry in response{"data"}.arrayItems():
    let id = entry{"model"}.getStr(entry{"id"}.getStr())
    if id.len == 0 or entry{"hidden"}.getBool():
      continue
    result.add AgentModel(
      id: id,
      title: entry{"displayName"}.getStr(id),
      detail: entry{"description"}.getStr(),
      efforts: entry{"supportedReasoningEfforts"}.stringItems("reasoningEffort"),
      defaultEffort: entry{"defaultReasoningEffort"}.getStr(),
    )

proc codexModels*(stamp: AgentFileStamp): seq[AgentModel] =
  ## Read just the public picker entries from the CLI's local catalog. A missing
  ## or partially refreshed cache must never prevent loading a conversation.
  if stamp.size in 1 .. 16 * 1024 * 1024 and stamp.path.fileExists():
    try:
      let models = parseFile(stamp.path){"models"}
      if not models.isNil and models.kind == JArray:
        for entry in models:
          let id = entry{"slug"}.getStr()
          if id.len == 0 or entry{"visibility"}.getStr("list") != "list":
            continue
          var model = AgentModel(id: id, title: entry{"display_name"}.getStr(id))
          let levels = entry{"supported_reasoning_levels"}
          if not levels.isNil and levels.kind == JArray:
            for level in levels:
              let effort = level{"effort"}.getStr()
              if effort.len > 0:
                model.efforts.add effort
          result.add move model
    except CatchableError:
      discard
  if result.len == 0:
    for id in ["gpt-6.1-sol", "gpt-6.1-terra"]:
      result.add AgentModel(id: id, title: id, efforts: CommonEfforts)

proc parseCodexDefaults*(response: JsonNode): TurnSettings =
  ## Read the configured defaults from the Codex app server's `config/read`.
  let config = response{"config"}
  result.model = config{"model"}.getStr()
  result.effort = config{"model_reasoning_effort"}.getStr()
  result.access = config{"sandbox_mode"}.getStr()
  result.serviceTier = config{"service_tier"}.getStr()

proc claudeDefaults*(project, configDirectory: string): TurnSettings =
  ## Merge the user, project and local settings Claude Code applies without
  ## command-line overrides. Managed policies may still restrict them.
  for path in [
    configDirectory / "settings.json",
    project / ".claude" / "settings.json",
    project / ".claude" / "settings.local.json",
  ]:
    if not path.fileExists():
      continue
    try:
      let settings = parseFile(path)
      result.model = settings{"model"}.getStr(result.model)
      result.effort = settings{"effortLevel"}.getStr(result.effort)
      result.access = settings{"permissions", "defaultMode"}.getStr(result.access)
    except CatchableError:
      discard

func accessChoices*(provider: AgentProvider): seq[AgentAccess] =
  ## Permission levels each client accepts at startup.
  case provider
  of apClaude:
    @[
      AgentAccess(id: "manual", title: "Ask", detail: "Ask before edits and commands"),
      AgentAccess(
        id: "acceptEdits", title: "Accept edits", detail: "Edit files without asking"
      ),
      AgentAccess(
        id: "plan", title: "Plan", detail: "Read and plan without changing files"
      ),
      AgentAccess(
        id: "auto", title: "Auto", detail: "Let Claude Code decide when to ask"
      ),
      AgentAccess(
        id: "dontAsk", title: "Don't ask", detail: "Deny anything not already allowed"
      ),
      AgentAccess(
        id: "bypassPermissions",
        title: "Bypass permissions",
        detail: "Run every tool without asking",
      ),
    ]
  of apCodex:
    @[
      AgentAccess(
        id: "read-only", title: "Read only", detail: "Ask before edits and commands"
      ),
      AgentAccess(
        id: "workspace-write",
        title: "Workspace write",
        detail: "Edit the project, ask to go further",
      ),
      AgentAccess(
        id: "danger-full-access",
        title: "Full access",
        detail: "Run without a sandbox or approvals",
      ),
    ]

func accessTitle*(provider: AgentProvider, id: string): string =
  for choice in provider.accessChoices():
    if choice.id == id or (id == "default" and choice.id == "manual"):
      return choice.title
  id

proc fallbackCatalog*(provider: AgentProvider): AgentCatalog =
  case provider
  of apClaude:
    AgentCatalog(models: claudeModels())
  of apCodex:
    AgentCatalog(models: codexModels(AgentFileStamp()))

func findModel*(catalog: AgentCatalog, id: string): int =
  ## Find a model by the value passed to the client, or by the full name a
  ## transcript records for an alias.
  result = -1
  if id.len == 0:
    return
  for i, model in catalog.models:
    if model.id == id:
      return i
  for i, model in catalog.models:
    if model.resolved == id and not model.more:
      return i
  for i, model in catalog.models:
    if model.resolved == id:
      return i

func sameModel(catalog: AgentCatalog, left, right: string): bool =
  if left.len == 0 or right.len == 0:
    return false
  if left == right:
    return true
  let
    a = catalog.findModel(left)
    b = catalog.findModel(right)
  a >= 0 and b >= 0 and (
    a == b or (
      catalog.models[a].resolved.len > 0 and
      catalog.models[a].resolved == catalog.models[b].resolved
    )
  )

func chatSettings*(catalog: AgentCatalog, recorded: TurnSettings): TurnSettings =
  ## Express a chat's recorded model and effort as menu choices, leaving
  ## values that match the client's defaults to the client. Permissions are
  ## never inherited from a transcript.
  if recorded.model.len > 0 and
      not catalog.sameModel(recorded.model, catalog.defaults.model):
    let index = catalog.findModel(recorded.model)
    result.model = (if index >= 0: catalog.models[index].id
    else: recorded.model)
  if recorded.effort != catalog.defaults.effort:
    result.effort = recorded.effort

func modelTitle*(catalog: AgentCatalog, id: string): string =
  let index = catalog.findModel(id)
  if index >= 0:
    return catalog.models[index].title
  claudeModelTitle(id)

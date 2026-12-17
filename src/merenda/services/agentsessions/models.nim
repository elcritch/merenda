## Provider choices for new turns. Empty values inherit the client's settings.
import std/[json, os, strutils]
import ./types

type
  TurnSettings* = object
    model*, effort*: string

  AgentModel* = object
    id*, title*: string
    efforts*: seq[string]

const
  CommonEfforts* = @["low", "medium", "high", "xhigh"]
  ClaudeEfforts* = CommonEfforts & @["max"]

func claudeModels*(): seq[AgentModel] =
  for alias in ["sonnet", "opus", "haiku", "fable"]:
    result.add AgentModel(
      id: alias, title: alias.capitalizeAscii(), efforts: ClaudeEfforts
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

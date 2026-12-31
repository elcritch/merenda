## Grammar declarations shared by NimKit and its dynlib clients.

type MatterGrammarSource* = object
  ## An application-supplied TextMate grammar and optional root associations.
  path*, content*, scopeName*, languageId*: string
  extensions*, fileNames*: seq[string]

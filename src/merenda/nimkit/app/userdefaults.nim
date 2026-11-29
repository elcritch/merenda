when defined(merendaNimkitDynlib):
  import std/tables
  import sigils/[core, selectors]
else:
  import std/[options, tables]

  import sigils/core
  import sigils/selectors

  import ./notifications

type UserDefaults* = ref object of DynamicAgent
  xObjects: Table[string, DynamicAgent]

protocol UserDefaultsProvider {.selectorScope: protocol.}:
  method defaultsStore*(): DynamicAgent {.optional.}
  method defaultsScopeId*(): string {.optional.}

when not defined(merendaNimkitDynlib):
  include ./private/userdefaultsimpl

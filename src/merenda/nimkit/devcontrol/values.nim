## Shared message types and selector identities for the development-control protocol.
import std/json
import sigils/selectors
import ../../foundation/sigilnames

const
  DevProtocolVersion* = 1
  DevMaxRequestBytes* = 128 * 1024
  DevMaxResponseBytes* = 32 * 1024 * 1024

type
  DevCommand* = enum
    dcInfo
    dcWindows
    dcScreenshot
    dcPointer
    dcKey
    dcText
    dcThemeLoad
    dcThemeReload

  DevRequest* = object
    id*: string
    command*: DevCommand
    window*: string
    action*: string
    x*, y*, deltaX*, deltaY*: float32
    button*: string
    key*: string
    text*: string
    file*: string
    modifiers*: seq[string]

  DevResponse* = object
    id*: string
    result*: JsonNode
    errorCode*, errorMessage*: string

  DevProtocolError* = object of CatchableError
    code*: string

  DevPendingQuery* = object
    token*: string

let
  DevRequestSelector* = Selector[DevRequest, JsonNode](name: sig"request")
  DevResultSelector* = Selector[DevPendingQuery, JsonNode](name: sig"result")

## Development-control requests and client calls for inspecting a running app.
when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/devcontrol as wrapper
  import ./devcontrol/values
  import std/json

  export wrapper except sendDevRequest, sendDevRpcRequest
  export
    values.DevProtocolVersion, values.DevCommand, values.DevRequest, values.DevResponse,
    values.DevProtocolError, values.DevPendingQuery, values.DevRequestSelector,
    values.DevResultSelector

  proc sendDevRequest*(path: string, request: DevRequest, timeoutMs = 15000): JsonNode =
    wrapper.sendDevRequest(path, request, timeoutMs)

  proc sendDevRpcRequest*(
      path: string, request: JsonNode, timeoutMs = 15000
  ): JsonNode =
    wrapper.sendDevRpcRequest(path, request, timeoutMs)

else:
  import ./devcontrol/[protocol, transport]

  export
    DevCommand, DevRequest, DevResponse, DevProtocolError, DevProtocolVersion,
    DevPendingQuery, DevRequestSelector, DevResultSelector, parseDevRequest,
    requestJson, rpcRequestJson, responseJson, fromJsonHook, toJsonHook, devSocketPath,
    sendDevRequest, sendDevRpcRequest

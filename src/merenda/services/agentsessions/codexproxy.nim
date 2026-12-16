## "codex app-server proxy" carries WebSocket bytes over its stdio pipes.
## Adapt that stream to the same JSON messages as a private app-server.
import std/[base64, sha1, strutils, sysrand]

const MaxChatEvent* = 16 * 1024 * 1024

type CodexProxy* = object
  expected, buffer, fragments: string

proc connect*(proxy: var CodexProxy): string =
  let key = encode(urandom(16))
  proxy.expected =
    encode(Sha1Digest(secureHash(key & "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")))
  "GET / HTTP/1.1\r\nHost: localhost\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n" &
    "Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: " & key & "\r\n\r\n"

proc frame*(payload: string, opcode = 1): string =
  let mask = urandom(4)
  result = newStringOfCap(payload.len + 14)
  result.add char(128 or opcode)
  if payload.len < 126:
    result.add char(128 or payload.len)
  else:
    let count = (if payload.len <= 65535: 2 else: 8)
    result.add char(if count == 2: 254 else: 255)
    for i in countdown(count - 1, 0):
      result.add char((payload.len.uint64 shr (8 * i)) and 255)
  for b in mask:
    result.add char(b)
  for i, c in payload:
    result.add char(c.ord xor int(mask[i mod 4]))

proc receive*(
    proxy: var CodexProxy, data: openArray[char], outgoing: var string
): seq[string] =
  ## The empty string marks successful upgrade. Leave incomplete frames buffered.
  for c in data:
    proxy.buffer.add c
  var pos = 0
  template available(): int =
    proxy.buffer.len - pos

  template at(i: int): int =
    proxy.buffer[pos + i].ord

  if proxy.expected.len > 0:
    let last = proxy.buffer.find("\r\n\r\n")
    if last < 0:
      if available > 16384:
        raise newException(IOError, "Invalid Codex proxy handshake")
      return
    var matched = false
    for line in proxy.buffer[0 ..< last].splitLines():
      let parts = line.split(':', 1)
      if parts.len == 2 and parts[0].toLowerAscii == "sec-websocket-accept":
        matched = parts[1].strip() == proxy.expected
    if not matched or not proxy.buffer.startsWith("HTTP/1.1 101 "):
      raise newException(IOError, "Codex proxy refused the connection")
    proxy.expected = ""
    pos = last + 4
    result.add ""
  while available >= 2:
    let
      opcode = at(0) and 15
      final = (at(0) and 128) != 0
      size = at(1)
      extra = (if size == 126: 2 elif size == 127: 8 else: 0)
    if size >= 128 or (at(0) and 112) != 0:
      raise newException(IOError, "Invalid Codex proxy frame")
    if available < extra + 2:
      break
    var length = (if extra == 0: size else: 0)
    for i in 0 ..< extra:
      length = length * 256 + at(i + 2)
      if length > MaxChatEvent:
        raise newException(IOError, "Chat event exceeds 16 MiB")
    if available < 2 + extra + length:
      break
    pos += 2 + extra
    let payload = proxy.buffer[pos ..< pos + length]
    pos += length
    case opcode
    of 0, 1:
      if proxy.fragments.len + length > MaxChatEvent:
        raise newException(IOError, "Chat event exceeds 16 MiB")
      proxy.fragments.add payload
      if final and proxy.fragments.len > 0:
        result.add move proxy.fragments
    of 8:
      if result.len == 0:
        raise newException(IOError, "Codex proxy disconnected")
      break
    of 9:
      outgoing.add frame(payload, 10)
    of 10:
      discard
    else:
      raise newException(IOError, "Unexpected Codex proxy frame")
  if pos > 0:
    proxy.buffer.delete(0 ..< pos)

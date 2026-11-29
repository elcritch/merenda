## Concrete native entry points for Terminex's default cell and scrollback types.
import std/[monotimes, times]
import terminex/[ringbuffer, termscreen, termsessions]

type TerminalSession* = ref object of RootObj
  # The default session owns its PTY and a move-only scrollback buffer.
  native: typeof(termsessions.newTerminalSession())

proc nativeSession(
    session: TerminalSession
): typeof(termsessions.newTerminalSession()) =
  if not session.isNil:
    result = session.native

proc newTerminalSession*(
    columns = DefaultTerminalColumns,
    rows = DefaultTerminalRows,
    maxScrollback = DefaultTerminalScrollback,
): TerminalSession =
  TerminalSession(native: termsessions.newTerminalSession(columns, rows, maxScrollback))

proc processOutput*(session: TerminalSession, data: string) =
  session.native.processOutput(data)

proc screenInfo*(session: TerminalSession): TerminexScreenInfo =
  session.native.screenInfo()

proc lineAtAbsolute*(session: TerminalSession, row: int): TerminexLine =
  session.native.lineAtAbsolute(row)

proc resize*(session: TerminalSession, columns, rows: int) =
  session.native.resize(columns, rows)

proc clearScrollback*(session: TerminalSession) =
  session.nativeSession.clearScrollback()

proc start*(session: TerminalSession, options: TerminexSpawnOptions) =
  session.nativeSession.start(options)

proc poll*(session: TerminalSession): TerminexPollResult =
  session.native.poll()

proc write*(session: TerminalSession, data: string) =
  session.native.write(data)

proc state*(session: TerminalSession): TerminexSessionState =
  session.native.state()

proc exitCode*(session: TerminalSession): int =
  session.native.exitCode()

proc interrupt*(session: TerminalSession): bool =
  session.native.interrupt()

proc terminate*(session: TerminalSession): bool =
  session.native.terminate()

proc close*(session: TerminalSession) =
  session.nativeSession.close()

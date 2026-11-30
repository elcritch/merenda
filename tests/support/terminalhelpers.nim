## Observable command completion for tests of the asynchronous terminal API.
import std/[monotimes, os, times, unittest]
import sigils/threads

proc waitForCommands*(session: auto) =
  mixin pendingCommands, poll
  let deadline = getMonoTime() + initDuration(seconds = 10)
  while session.pendingCommands() > 0 and getMonoTime() < deadline:
    discard getCurrentSigilThread().pollAll(NonBlocking)
    discard session.poll()
    sleep(1)
  require session.pendingCommands() == 0

proc pollSettled*(view: auto): auto =
  mixin session, poll
  view.session().waitForCommands()
  view.poll()

proc closeAndWait*(session: auto) =
  mixin close
  session.close()
  session.waitForCommands()

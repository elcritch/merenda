## Imported before markdownparsing so this exit check runs after its guard,
## but before the globals of modules imported earlier are destroyed.
import std/atomics
import sigils/threads

var
  workerStarted*: Atomic[bool]
  exitStarted*: Atomic[bool]
  workerFinished*: Atomic[bool]
  workerPool*: SigilThreadPoolPtr

type CheckWorkerExit = object

proc `=destroy`(check: var CheckWorkerExit) =
  discard check
  if workerStarted.load(moAcquire):
    doAssert not workerPool.isNil and workerPool[].stopping,
      "Markdown module guard must stop the shared worker pool"
    doAssert workerFinished.load(moAcquire),
      "background worker must finish before imported globals are destroyed"

var checkWorkerExit {.used.}: CheckWorkerExit

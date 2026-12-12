## On-disk descriptions of Kosmo editor windows. A workflow contains local
## filenames and presentation state only. It never contains document contents.

import std/[json, jsonutils, os]
import ../foundation/atomicfiles

const
  KosmoWorkflowExtension* = "kosmo-workflow"
  WorkflowVersion = 1

type
  WorkflowTab* = object
    path*: string
    line*, column*, topLine*: int
    selected*, source*, detached*: bool

  WorkflowPane* = object
    ## A leaf holds tabs. A branch holds weighted children in visual order.
    weight*: float32 = 1
    horizontal*, active*: bool
    tabs*: seq[WorkflowTab]
    children*: seq[WorkflowPane]

  WorkflowWindow* = object
    x*, y*, width*, height*: float32
    pane*: WorkflowPane

  KosmoWorkflow* = object
    roots*: seq[string]
    sidebarWidth*: float32
    sidebarCollapsed*, searchSelected*: bool
    windows*: seq[WorkflowWindow]

func lastWorkflowPath*(configPath: string): string =
  ## Embedders without a configuration path do not save a last workflow.
  if configPath.len > 0:
    configPath.parentDir() / ("last." & KosmoWorkflowExtension)
  else:
    ""

func hasFiles*(pane: WorkflowPane): bool =
  pane.tabs.len > 0 or pane.children.len > 0

proc addPane*(parent: var WorkflowPane, child: sink WorkflowPane) =
  ## A missing file or closed group can expose two adjacent splits on the
  ## same axis. DockView merges these, so preserve each child's overall share.
  if not child.hasFiles():
    return
  if child.children.len > 0 and child.horizontal == parent.horizontal:
    var total = 0.0'f32
    for pane in child.children:
      total += pane.weight
    for pane in child.children.mitems:
      let share =
        (if total > 0: pane.weight / total else: 1 / child.children.len.float32)
      pane.weight = child.weight * share
      parent.children.add move(pane)
  else:
    parent.children.add move(child)

proc collapseSinglePane*(pane: var WorkflowPane) =
  if pane.children.len == 1:
    let weight = pane.weight
    var child = move(pane.children[0])
    child.weight = weight
    pane = move(child)

proc retainFiles(pane: var WorkflowPane, keep: proc(path: string): bool) =
  var tabs: seq[WorkflowTab]
  for tab in pane.tabs.mitems:
    if keep(tab.path):
      tabs.add move(tab)
  pane.tabs = move(tabs)
  var children = move(pane.children)
  for child in children.mitems:
    child.retainFiles(keep)
    pane.addPane(move child)
  pane.collapseSinglePane()

proc retainFiles*(workflow: var KosmoWorkflow, keep: proc(path: string): bool) =
  ## Omit unavailable files and collapse the splits and windows they emptied.
  var windows = move(workflow.windows)
  for window in windows.mitems:
    window.pane.retainFiles(keep)
    if window.pane.hasFiles():
      workflow.windows.add move(window)

proc validatePath(path: string) =
  if path.len == 0 or '\0' in path or not path.isAbsolute:
    raise newException(ValueError, "A workflow must contain absolute local paths.")

proc validate(pane: WorkflowPane) =
  if (pane.tabs.len == 0) == (pane.children.len == 0) or
      not (pane.weight >= 0 and pane.weight <= 1):
    raise newException(ValueError, "Invalid workflow split.")
  for tab in pane.tabs:
    tab.path.validatePath()
    if min(tab.line, min(tab.column, tab.topLine)) < 0:
      raise newException(ValueError, "Invalid workflow cursor position.")
  for child in pane.children:
    child.validate()

proc readWorkflow*(path: string): KosmoWorkflow =
  ## Validate the whole description before allocating any editor windows.
  let node = parseJson(readFile(path))
  if node{"version"}.getInt() != WorkflowVersion:
    raise newException(ValueError, "Unsupported Kosmo workflow version.")
  result.fromJson(node{"workspace"})
  if result.windows.len == 0 or
      not (result.sidebarWidth >= 0 and result.sidebarWidth <= 420):
    raise newException(ValueError, "Invalid workflow layout.")
  for root in result.roots:
    root.validatePath()
  for window in result.windows:
    if not (
      window.width > 0 and window.height > 0 and
      max(window.width, window.height) <= 65536 and abs(window.x) <= 65536 and
      abs(window.y) <= 65536
    ):
      raise newException(ValueError, "Invalid workflow window frame.")
    window.pane.validate()

proc writeWorkflow*(workflow: KosmoWorkflow, path: string, replace: bool) =
  ## The caller obtains confirmation before replacing a named workflow.
  if workflow.windows.len == 0:
    raise newException(ValueError, "Open a saved file before saving a workflow.")
  if not replace and fileExists(path):
    raise newException(IOError, "A workflow with this name already exists.")
  let directory = path.parentDir()
  if directory.len > 0:
    createDir(directory)
  let data = %*{"version": WorkflowVersion, "workspace": workflow.toJson()}
  atomicWriteFile(path, data.pretty())

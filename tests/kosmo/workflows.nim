## Saving and reopening file-backed Kosmo workspaces.

import std/[os, strutils, tempfiles, unittest]
import merenda/nimkit
import merenda/kosmo/[kosmo, workflows]
import ./fixtures/ui

suite "Kosmo workflows":
  test "named workflows reopen independent layouts without saving or replacing edits":
    let
      root = createTempDir("kosmo-workflows-", "")
      firstRoot = root / "first"
      secondRoot = root / "second"
      first = firstRoot / "one.txt"
      second = secondRoot / "two.txt"
      contents = "first line\nsecond line\n" & "another line\n".repeat(90)
      reading = root / "Reading.kosmo-workflow"
      review = root / "Review.kosmo-workflow"
      manager = newKosmoWindowManager(newApplication("Named workflows"))
    defer:
      manager.close()
      removeDir(root)
    createDir(firstRoot)
    createDir(secondRoot)
    writeFile(first, "one\n")
    writeFile(second, contents)
    let original = newKosmoApplication(manager, firstRoot, monitorsGitStatus = false)
    original.show()
    require original.openPath(first)
    original.saveWorkflow(reading)
    require original.openPath(secondRoot)
    require original.openPath(second & ":2:3")
    require original.window.makeFirstResponder(original.editorView)
    require original.window.dispatchKeyDown(
      KeyEvent(key: keyW, keyCode: keyW.ord, modifiers: {kmControl})
    )
    require original.window.dispatchKeyDown(KeyEvent(key: keyV, keyCode: keyV.ord))
    original.contentView.layoutSubtreeIfNeeded()
    require original.editorGroups().len == 2
    let
      split = SplitView(original.dockView.rootView())
      editor = original.editorView.editor
    split.setPositionOfDivider(0, split.bounds().size.width * 0.35'f32)
    original.splitView.setPositionOfDivider(0, 187)
    original.contentView.layoutSubtreeIfNeeded()
    require editor.handleKey("A")
    require editor.handleTextInput("private edit")
    require editor.handleKey("Esc")
    require editor.handleKey("j")
    require editor.handleKey("0")
    let scroll = original.editorGroups()[1].editorView.scrollBy(-8, row = 2, column = 2)
    require scroll.appliedRows == 8
    let position = editor.captureViewState().filePosition()
    original.saveWorkflow(review)
    expect IOError:
      original.saveWorkflow(reading)
    check "private edit" notin readFile(review)
    check readFile(second) == contents

    let restored = manager.openWorkflow(review, monitorsGitStatus = false)
    restored.contentView.layoutSubtreeIfNeeded()
    check restored.fileTree.rootPaths == @[firstRoot, secondRoot]
    check abs(restored.splitView.positionOfDivider(0) - 187) < 1
    let groups = restored.editorGroups()
    require groups.len == 2
    require restored.dockView.rootView() of SplitView
    let restoredSplit = SplitView(restored.dockView.rootView())
    check restoredSplit.splitAxis() == laHorizontal
    check restoredSplit.captureState().fractions == split.captureState().fractions
    require groups[0].pane.documentTabs.len == 2
    check groups[0].pane.documentTabs[0].title == "one.txt"
    check groups[0].pane.documentTabs.selectedItem().title == "two.txt"
    require groups[1].pane.documentTabs.len == 1
    check groups[1].pane.documentTabs.selectedItem().title == "two.txt"
    check restored.window.firstResponder() == Responder(groups[1].editorView)
    let reopened = restored.editorView.editor
    check reopened.tabs().len == 2
    check reopened.captureViewState().filePosition() == position
    groups[0].editorView.refresh()
    check reopened.bufferCursor() == KosmoBufferCursor(line: 1, column: 2)
    check editor.hasUnsavedFileChanges(second)
    check not reopened.hasUnsavedFileChanges(second)
    let simple = manager.openWorkflow(reading, monitorsGitStatus = false)
    check simple.fileTree.rootPaths == @[firstRoot]
    check simple.editorGroups().len == 1
    require simple.documentTabs.len == 1
    check simple.documentTabs.selectedItem().title == "one.txt"

  test "closing an empty window keeps the previous project available across launches":
    let
      root = createTempDir("kosmo-last-workflow-", "")
      config = root / "config.json"
      file = root / "editor.txt"
      manager =
        newKosmoWindowManager(newApplication("Last workflow"), configPath = config)
    defer:
      removeDir(root)
    writeFile(file, "on disk")
    let project = newKosmoApplication(manager, root, monitorsGitStatus = false)
    project.show()
    require project.openPath(file)
    project.splitView.setPaneCollapsed(0, true)
    project.window.close()
    require fileExists(lastWorkflowPath(config))
    let empty = newKosmoApplication(manager, root, monitorsGitStatus = false)
    empty.show()
    manager.close()
    let
      app = newApplication("Resume workflow")
      next = newKosmoWindowManager(app, configPath = config)
    defer:
      next.close()
    let resumed = next.resumeLastWorkflow(monitorsGitStatus = false)
    check resumed.splitView.isPaneCollapsed(0)
    check resumed.documentTabs.selectedItem().title == "editor.txt"
    for action in [
      KosmoSaveWorkflowAction, KosmoOpenWorkflowAction, KosmoResumeWorkflowAction
    ]:
      check not app.mainMenu().menuItemForAction(action).isNil

  test "unavailable files prune nested splits and detached windows without losing other tabs":
    let
      root = createTempDir("kosmo-workflow-splits-", "")
      saved = root / "workspace.kosmo-workflow"
      resaved = root / "updated.kosmo-workflow"
      manager = newKosmoWindowManager(newApplication("Workflow splits"))
    defer:
      manager.close()
      removeDir(root)
    proc leaf(name: string): WorkflowPane =
      WorkflowPane(weight: 0.5, tabs: @[WorkflowTab(path: root / name, selected: true)])

    let
      left = WorkflowPane(weight: 0.4, children: @[leaf("a"), leaf("b")])
      right = WorkflowPane(weight: 0.6, children: @[leaf("c"), leaf("d")])
      main = WorkflowPane(horizontal: true, children: @[left, right])
      workflow = KosmoWorkflow(
        windows: @[
          WorkflowWindow(width: 940, height: 600, pane: main),
          WorkflowWindow(width: 520, height: 400, pane: leaf("e")),
          WorkflowWindow(width: 520, height: 400, pane: leaf("f")),
        ]
      )
    for name in ["a", "b", "c", "e"]:
      writeFile(root / name, name)
    workflow.writeWorkflow(saved, replace = false)
    let restored = manager.openWorkflow(saved, monitorsGitStatus = false)
    check restored.editorGroups().len == 4
    check restored.detachedEditorWindows().len == 1
    check not restored.hasFileBrowser()
    check "Skipped 2" in restored.statusLabel.text
    restored.saveWorkflow(resaved)
    let updated = readWorkflow(resaved)
    require updated.windows.len == 2
    let pane = updated.windows[0].pane
    require pane.horizontal and pane.children.len == 2
    check pane.children[0].children.len == 2
    check pane.children[1].tabs[0].path == root / "c"
    check updated.windows[1].pane.tabs[0].path == root / "e"

  test "a missing or invalid workflow leaves existing windows and saved data alone":
    let
      root = createTempDir("kosmo-workflow-failure-", "")
      saved = root / "workspace.kosmo-workflow"
      file = root / "example.txt"
      manager = newKosmoWindowManager(newApplication("Unavailable workflow"))
      blank = newKosmoApplication(manager, root, monitorsGitStatus = false)
    defer:
      manager.close()
      removeDir(root)
    writeFile(saved, """{"version":42}""")
    expect ValueError:
      blank.saveWorkflow(saved, replace = true)
    check readFile(saved) == """{"version":42}"""
    expect ValueError:
      discard manager.openWorkflow(saved, monitorsGitStatus = false)
    writeFile(file, "test")
    require blank.openPath(file)
    blank.saveWorkflow(saved, replace = true)
    removeFile(file)
    expect IOError:
      discard manager.openWorkflow(saved, monitorsGitStatus = false)
    check manager.managedWindows() == @[blank]

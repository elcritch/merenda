import std/[monotimes, os, tempfiles, times, unittest]
import sigils/threads
import merenda/foundation/mainthreadwork
import merenda/nimkit
import merenda/kosmo/kosmo
import fixtures/ui

const Images = currentSourcePath().parentDir.parentDir.parentDir / "data"

proc waitForImage(view: KosmoImageView): bool =
  let deadline = getMonoTime() + initDuration(seconds = 60)
  while view.loading and getMonoTime() < deadline:
    discard getCurrentSigilThread().pollAll(NonBlocking)
    discard drainMainThreadWork()
    if view.loading:
      sleep(2)
  view.layoutSubtreeIfNeeded()
  not view.loading

proc click(view: KosmoImageView, label: string) =
  let button = view.buttonWithLabel(label)
  require not button.isNil
  discard button.send(performClick(), ActionArgs(sender: button))
  view.layoutSubtreeIfNeeded()

suite "Kosmo image tabs":
  test "an image opens alongside text, fits, zooms, and reuses its tab":
    let
      root = createTempDir("kosmo-image-", "")
      text = root / "notes.txt"
      picture = root / "large picture.PNG"
    defer:
      removeDir(root)
    writeFile(text, "Keep this document")
    copyFile(Images / "kosmo-icon.png", picture)
    let frontend =
      newKosmoApplication(newApplication(), text, monitorsGitStatus = false)
    defer:
      frontend.close()
    frontend.contentView.frame = rect(0, 0, 760, 500)
    frontend.contentView.layoutSubtreeIfNeeded()
    require frontend.openPath(picture)
    require frontend.editorPane.contentView of KosmoImageView
    let
      viewer = KosmoImageView(frontend.editorPane.contentView)
      tabs = frontend.documentTabs
      identifier = tabs.selectedIdentifier
    check tabs.len == 2
    check tabs.selectedItem().title == "large picture.PNG"
    frontend.editorView.refresh()
    check frontend.statusLabel.text == "large picture.PNG"
    check frontend.editorView.editor.tabs().len == 1
    require viewer.waitForImage()
    require not viewer.imageView.image().isNil
    let natural = viewer.imageView.image().size()
    require natural.height > viewer.scrollView.viewportSize().height
    check viewer.scrollView.maximumContentOffset() == initPoint(0, 0)
    check viewer.imageView.frame.size.height <= viewer.scrollView.viewportSize().height
    viewer.click("Show at 100%")
    check viewer.imageView.frame.size == natural
    check viewer.scrollView.maximumContentOffset().y > 0
    viewer.click("Zoom in")
    check viewer.imageView.frame.size.width > natural.width
    viewer.click("Fit image to pane")
    check viewer.scrollView.maximumContentOffset() == initPoint(0, 0)
    require frontend.openPath(text)
    require frontend.openPath(root / "." / picture.lastPathPart())
    check tabs.len == 2
    check tabs.selectedIdentifier == identifier
    check frontend.editorPane.contentView == View(viewer)
    require tabs.closeTab(identifier)
    check viewer.imageView.image().isNil
    check frontend.editorPane.contentView == View(frontend.editorView)

  test "browser image previews can be replaced during loading and pinned":
    let
      app = newKosmoApplication(newApplication(), Images, monitorsGitStatus = false)
      select = app.fileTree.onOpenFile()
      first = Images / "img1.png"
      second = Images / "arrow.png"
    defer:
      app.close()
    let initialCount = app.documentTabs.len
    select(first, fodTemporary)
    require app.editorPane.contentView of KosmoImageView
    let old = KosmoImageView(app.editorPane.contentView)
    select(second, fodTemporary)
    check app.documentTabs.len == initialCount + 1
    require app.editorPane.contentView of KosmoImageView
    let current = KosmoImageView(app.editorPane.contentView)
    require current.waitForImage()
    check current.path == second
    check not current.imageView.image().isNil
    check old.imageView.image().isNil
    select(second, fodPermanent)
    select(first, fodTemporary)
    check app.documentTabs.len == initialCount + 2
    check not current.imageView.image().isNil

  test "a corrupt image stays out of the editor and can be reloaded after repair":
    let
      root = createTempDir("kosmo-image-invalid-", "")
      path = root / "broken.jpg"
    defer:
      removeDir(root)
    writeFile(path, "invalid image")
    let app = newKosmoApplication(newApplication(), path, monitorsGitStatus = false)
    defer:
      app.close()
    require app.editorPane.contentView of KosmoImageView
    let view = KosmoImageView(app.editorPane.contentView)
    require view.waitForImage()
    check view.scrollView.hidden
    check view.imageView.image().isNil
    copyFile(Images / "img1.png", path)
    view.click("Reload image")
    require view.waitForImage()
    check not view.scrollView.hidden
    require not view.imageView.image().isNil
    check view.imageView.image().size() == initSize(100, 100)

  when defined(macosx):
    test "Image I/O opens an icon at full resolution":
      let viewer = newKosmoImageView(Images / "kosmo.ico")
      defer:
        viewer.close()
      require viewer.waitForImage()
      require not viewer.imageView.image().isNil
      check viewer.imageView.image().size() == initSize(256, 256)

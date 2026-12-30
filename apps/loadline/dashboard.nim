import std/[times, monotimes, strutils, sequtils]
import loadline/[sysinfo, traytext, tuiview]
import merenda/nimkit except performKeyEquivalent
from merenda/nimkit/core import performKeyEquivalent
import merenda/nimkit/mainthread
import sigils/selectors
import ./monitor/[worker, preferences, processes]
import ./[charts, processtable]
import ./branding

proc hardware(s: Snapshot, info: SystemInfo, fahrenheit: bool) =
  var text =
    info.hostname & "    " & info.os & "    " & info.kernel & "    " & info.arch & "\n" &
    info.cpuModel & "    " & $info.physicalCores & " physical cores" & "\nUptime " &
    fmtUptime(s.uptime) & "\nLoad averages " &
    s.load.mapIt(formatFloat(it, ffDecimal, 2)).join(" / ") & "\n"
  for group in s.cpu.groups:
    text.add "\n" & group.name & "    " & fmtPct(group.load)
    if group.freq.isSome:
      text.add "    " & fmtFreq(group.freq.get)
    for i in group.cores:
      text.add "\n    Core " & $i & "    " & fmtPct(s.cpu.cores[i])
  for g in s.gpus:
    text.add "\n\n" & g.name
    if g.util.isSome:
      text.add "    " & fmtPct(g.util.get)
    if g.temp.isSome:
      text.add "    " & fmtTemp(g.temp.get, fahrenheit)
    if g.memUsed.isSome:
      text.add "    " & fmtBytes(g.memUsed.get.float)
  text.add "\n\nStorage"
  for d in s.disks:
    text.add "\n" & d.mount & " (" & d.fs & ")    " & fmtPct(d.usedPct) & "    " &
      fmtBytes(d.free.float) & " free of " & fmtBytes(d.total.float)
  if s.drive.isSome:
    let drive = s.drive.get
    text.add "\nRead " & fmtRate(drive.readRate) & "    Write " &
      fmtRate(drive.writeRate)
  showReport("Hardware", text)

const LoadlineIcon = staticRead("../../deps/loadline/assets/icon.png")

type DashboardView = ref object of View
  filterField: TextField
  pauseButton: Button

# A native menu shortcut would consume Space before the field editor sees it.
protocol DashboardShortcuts of ResponderCommandDispatchProtocol:
  method performKeyEquivalent(view: DashboardView, event: KeyEvent): bool =
    if event.key == keySpace and event.modifiers == {} and not view.filterField.editing:
      if not event.repeated:
        discard view.pauseButton.sendAction()
      return true

proc runDashboard*(initial: Preferences) =
  var
    settings = initial
    sampler: Worker
    snapshot: Snapshot
    paused, waiting: bool
    prime = true
    next: MonoTime
    cancel: proc() {.closure.}
  let
    info = readSystemInfo()
    app = sharedApplication()
    window = newWindow(displayName, frame = rect(100, 100, 1160, 950))
    header = newStackView(laHorizontal)
    icon = newImageResourceFromData(LoadlineIcon, name = "loadline")
    heading = newBrand(icon, info)
    periods = newSegmentedControl(["0.1s", "0.25s", "0.5s", "1s", "2s", "5s"])
    devices = newButton("Hardware")
    animate = newButton("")
    pause = newButton("Pause")
    theme = newButton("")
    unit = newButton("")
    split = newSplitView(laVertical)
    panel = newCharts(info)
    processes = newView()
    ctrl = newProcessController()
    toolbar = newStackView(laHorizontal)
    tree = newButton("Tree")
    commands = newCheckBox("Command line")
    smoothed = newCheckBox("Smoothed")
    ports = newCheckBox("Ports")
    expand = newButton("Expand")
    footer = newStackView(laHorizontal)
    status = newStatusLabel("Sampling…")
    details = newButton("Details")
    reveal = newButton("Reveal")
    polite = newButton("Quit")
    force = newButton("Force Quit")
    table = ctrl.table
    root = DashboardView(filterField: ctrl.search, pauseButton: pause)

  root.initViewFields()
  discard root.withProtocol(DashboardShortcuts)
  app.icon = icon
  periods.cellSize = initSize(62, 32)
  window.minSize = initSize(980, 820)
  for bar in [header, toolbar, footer]:
    bar.spacing = 10
    bar.alignment = svaFill
  header.fillAvailableSpace(heading)
  header.addArrangedSubview(periods, pause, theme, unit, devices, animate)
  toolbar.addArrangedSubview(ctrl.count)
  toolbar.fillAvailableSpace(ctrl.search)
  toolbar.addArrangedSubview(tree, smoothed, commands, ports, expand)
  footer.fillAvailableSpace(status)
  footer.addArrangedSubview(details, reveal, polite, force)
  root.addSubviews(autoNames(header, split, footer))
  processes.addSubviews(autoNames(toolbar, table))
  split.addPane(panel, minSize = 520, collapsible = true)
  split.addPane(processes, minSize = 150)
  split.restoreState(SplitViewState(fractions: @[0.74'f32, 0.26'f32]))
  activateConstraints:
    header[atTop] == root[atTop] + 16
    header[atLeft] == root[atLeft] + 20
    header[atRight] == root[atRight] - 20
    header[atHeight] == 36
    split[atTop] == header[atBottom] + 16
    split[atLeft] == header[atLeft]
    split[atRight] == header[atRight]
    split[atBottom] == footer[atTop] - 12
    toolbar[atTop] == processes[atTop] + 8
    toolbar[atLeft] == processes[atLeft]
    toolbar[atRight] == processes[atRight]
    table[atTop] == toolbar[atBottom] + 14
    table[atLeft] == processes[atLeft]
    table[atRight] == processes[atRight]
    table[atBottom] == processes[atBottom]
    toolbar[atHeight] == 30
    footer[atLeft] == header[atLeft]
    footer[atRight] == header[atRight]
    footer[atHeight] == 30
    footer[atBottom] == root[atBottom] - 14

  proc configure(save: bool) =
    periods.selectedSegmentIndex = intervals.find(settings.interval)
    animate.title = (if settings.animate: "Animate" else: "Static")
    panel.animate = settings.animate
    unit.title = (if settings.fahrenheit: "°F" else: "°C")
    ctrl.query.commands = settings.commands
    ctrl.query.ports = settings.ports
    commands.state = (if settings.commands: bsOn else: bsOff)
    smoothed.state = (if settings.smoothed: bsOn else: bsOff)
    ports.state = (if settings.ports: bsOn else: bsOff)
    ctrl.table.columnWithIdentifier("command").hidden = not settings.commands
    ctrl.table.columnWithIdentifier("ports").hidden = not settings.ports
    ctrl.refresh()
    if save:
      try:
        settings.save()
      except IOError, OSError:
        discard
          app.runModal(newAlert("Could not save settings", getCurrentExceptionMsg()))

  proc tick() =
    if waiting:
      var reply = sampler.poll()
      if reply.dataAvailable:
        waiting = false
        if not paused:
          if prime:
            prime = false
            next = getMonoTime() + initDuration(milliseconds = 300)
          else:
            if settings.smoothed:
              reply.msg.processes.smoothMetrics(
                ctrl.processes, reply.msg.snapshot.time - snapshot.time
              )
            snapshot = move(reply.msg.snapshot)
            panel.update(snapshot, settings.fahrenheit)
            ctrl.processes = move(reply.msg.processes)
            ctrl.refresh()
            status.text =
              info.hostname & "    ·    Up " & fmtUptime(snapshot.uptime) & "    ·    " &
              $snapshot.procVisible & " of " & $snapshot.procCount & " visible"
    let now = getMonoTime()
    if not paused and not waiting and now >= next:
      sampler.request(
        Request(prime: prime, commands: settings.commands, ports: settings.ports)
      )
      waiting = true
      next = now + initDuration(milliseconds = settings.interval)
    if waiting or not paused:
      cancel = scheduleMainThreadTimer(
        (
          if waiting: initDuration(milliseconds = 35)
          else: max(initDuration(), next - now)
        ),
        tick,
      )

  proc bindButton(button: Button, handler: proc() {.closure.}) =
    button.action = actionSelector("loadline" & button.title.replace(" ", ""))
    button.target = newActionTarget(
      button.action,
      proc(sender: DynamicAgent) =
        handler(),
    )

  proc applyTheme() =
    let name = themeNames[settings.theme]
    theme.title = themeLabels[settings.theme]
    case name
    of "macos":
      theme.icon = sunIcon()
    of "macos-dark":
      theme.icon = moonIcon()
    else:
      theme.icon = default(typeof(sunIcon()))
    theme.accessibilityLabel = "Theme: " & theme.title
    theme.toolTip = "Switch to " & themeLabels[(settings.theme + 1) mod themeLabels.len]
    app.merendaSettingsThemeIdentifier = name
    app.setAppearance(initAppearance(initThemeByName(name)))

  configure(false)
  applyTheme()
  devices.bindButton() do ():
    hardware(snapshot, info, settings.fahrenheit)
  animate.bindButton() do ():
    settings.animate = not settings.animate
    configure(true)
  pause.bindButton() do ():
    paused = not paused
    pause.title = (if paused: "Resume" else: "Pause")
    if paused:
      status.text = "Paused"
    else:
      if cancel != nil:
        cancel()
      prime = true
      next = getMonoTime()
      tick()
  proc changePeriod(index: int) =
    if index notin 0 .. intervals.high or settings.interval == intervals[index]:
      return
    settings.interval = intervals[index]
    configure(true)
    if not paused and not waiting:
      cancel()
      next = getMonoTime()
      tick()

  periods.action = actionSelector("loadlinePeriod")
  periods.target = newActionTarget(
    periods.action,
    proc(sender: DynamicAgent) =
      changePeriod(periods.selectedSegmentIndex),
  )
  theme.bindButton() do ():
    settings.theme = (settings.theme + 1) mod themeNames.len
    applyTheme()
    configure(true)
  unit.bindButton() do ():
    settings.fahrenheit = not settings.fahrenheit
    if snapshot.time > 0:
      panel.update(snapshot, settings.fahrenheit, append = false)
    configure(true)
  commands.bindButton() do ():
    settings.commands = commands.state == bsOn
    configure(true)
  smoothed.bindButton() do ():
    settings.smoothed = smoothed.state == bsOn
    if not settings.smoothed:
      ctrl.processes.clearSmoothing()
    configure(true)
  ports.bindButton() do ():
    settings.ports = ports.state == bsOn
    configure(true)
  tree.bindButton() do ():
    ctrl.query.tree = not ctrl.query.tree
    tree.title = (if ctrl.query.tree: "List" else: "Tree")
    ctrl.refresh()
  expand.bindButton() do ():
    let expanded = not split.isPaneCollapsed(0)
    split.setPaneCollapsed(0, expanded)
    expand.title = (if expanded: "Restore" else: "Expand")
  proc bindProcess(button: Button) =
    button.bindButton() do ():
      ctrl.act(button.title)

  for button in [details, reveal, polite, force]:
    bindProcess(button)
  let
    main = newMenu("Main")
    viewMenu = newMenu("View")
    processMenu = newMenu("Process")
    context = newMenu("Process")
    find = newMenuItem(
      "Find Process",
      actionSelector("loadlineFind"),
      "f",
      (when defined(macosx): {kmCommand} else: {kmControl}),
    )
    findTarget = newActionTarget(
      find.action,
      proc(sender: DynamicAgent) =
        discard window.makeFirstResponder(ctrl.search),
    )
  find.target = findTarget
  discard viewMenu.add(find)
  proc addAction(menu: Menu, button: Button, title: string) =
    let item = newMenuItem(title, button.action)
    item.target = button.target
    discard menu.add(item)

  viewMenu.addAction(pause, "Pause or Resume")
  viewMenu.addAction(expand, "Expand or Restore Processes")
  viewMenu.addAction(tree, "Switch List or Tree")
  discard viewMenu.addSeparator()
  viewMenu.addAction(devices, "Hardware")
  viewMenu.addAction(theme, "Cycle Theme")
  viewMenu.addAction(unit, "Switch Temperature Unit")
  let cycle =
    newMenuItem("Cycle Refresh Interval", actionSelector("loadlineCycleInterval"))
  let cycleTarget = newActionTarget(
    cycle.action,
    proc(sender: DynamicAgent) =
      changePeriod((intervals.find(settings.interval) + 1) mod intervals.len),
  )
  cycle.target = cycleTarget
  discard viewMenu.add(cycle)
  for button in [details, reveal, polite, force]:
    processMenu.addAction(button, button.title)
    context.addAction(button, button.title)
  ctrl.table.menu = context
  if app.mainMenu.isNil:
    app.installStandardMainMenu()
  for standard in app.mainMenu.items:
    if standard.submenu == app.windowsMenu:
      for menu in [viewMenu, processMenu]:
        let item = newMenuItem(menu.title)
        item.submenu = menu
        discard main.add(item)
    discard main.add(standard)
  app.mainMenu = main
  sampler.start()
  defer:
    if cancel != nil:
      cancel()
    sampler.stop()
    periods.target = nil
    app.mainMenu = nil
    for button in [
      devices, animate, theme, unit, pause, tree, smoothed, commands, ports, expand,
      details, reveal, polite, force,
    ]:
      button.target = nil
  tick()
  app.runWindow(window, root)

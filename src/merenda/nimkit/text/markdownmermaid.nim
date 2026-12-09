## Native Mermaid rendering for Markdown views.

const MarkdownMermaidEnabled* =
  defined(features.merenda.mermaid) or defined(features.merenda.kosmo)

when MarkdownMermaidEnabled:
  import std/[locks, strutils, tables]
  import ./doctrees/doctree
  from nimaid/svg import buildMermaidSceneLoaded, initTextMetricsData, stText, toSvg

  const
    DiagramFontData = staticRead("../../../../data/Ubuntu.ttf")
    MaximumDiagramSourceBytes = 16 * 1024
    MaximumDiagramEdge = 2048

  var
    diagramLock: Lock
    diagramFontLoaded: bool
  initLock(diagramLock)

  proc renderDiagramSvg*(source: string): string {.gcsafe.} =
    if source.len == 0 or source.len > MaximumDiagramSourceBytes:
      return
    # Nimaid shares the font registry and label measurer across callers.
    withLock diagramLock:
      {.cast(gcsafe).}:
        try:
          if not diagramFontLoaded:
            diagramFontLoaded = initTextMetricsData("Ubuntu", DiagramFontData)
          if diagramFontLoaded:
            let drawing = buildMermaidSceneLoaded(source, 1.0, "")
            if drawing.width in 1 .. MaximumDiagramEdge and
                drawing.height in 1 .. MaximumDiagramEdge:
              result = toSvg(drawing, stText)
        except CatchableError:
          discard

  proc renderMermaidDiagrams*(tree: DocTree): Table[DocPos, string] =
    ## The SVG of each `mermaid` code block that renders, by position.
    for chunkIndex in 0 ..< tree.len:
      let chunk = tree[chunkIndex]
      for index in 0 ..< chunk.len:
        if chunk[index].kind == dkCodeBlock and
            chunk.attr(index, dakLanguage).cmpIgnoreCase("mermaid") == 0:
          var svg = renderDiagramSvg(chunk.innerText(index))
          if svg.len > 0:
            result[DocPos(chunk: chunk.id, node: uint32(index))] = move svg

## Native Mermaid rendering for Markdown views.

const MarkdownMermaidEnabled* =
  defined(features.merenda.mermaid) or defined(features.merenda.kosmo)

when MarkdownMermaidEnabled:
  import std/[lists, locks, strutils]
  import markdown as markdownParser
  from nimaid/svg import buildMermaidSceneLoaded, initTextMetricsData, stText, toSvg

  type MarkdownMermaidBlock* = ref object of markdownParser.CodeBlock
    svg*: string

  const
    DiagramFontData = staticRead("../../../../data/Ubuntu.ttf")
    MaximumDiagramSourceBytes = 16 * 1024
    MaximumDiagramEdge = 2048

  var
    diagramLock: Lock
    diagramFontLoaded: bool
  initLock(diagramLock)

  proc renderDiagramSvg(source: string): string {.gcsafe.} =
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

  proc prepareMermaidDiagrams*(token: markdownParser.Token) =
    ## Attach diagram SVG to the AST before handing it to the view.
    if token.isNil:
      return
    for node in token.children.nodes:
      let child = node.value
      if child of markdownParser.CodeBlock:
        let code = markdownParser.CodeBlock(child)
        if code.info.cmpIgnoreCase("mermaid") == 0:
          var svg = renderDiagramSvg(code.doc)
          if svg.len > 0:
            node.value = MarkdownMermaidBlock(
              doc: code.doc,
              pos: code.pos,
              children: code.children,
              info: code.info,
              svg: move svg,
            )
      else:
        child.prepareMermaidDiagrams()

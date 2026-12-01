## Native Mermaid rendering for Markdown views.

const MarkdownMermaidEnabled* =
  defined(features.merenda.mermaid) or defined(features.merenda.kosmo)

when MarkdownMermaidEnabled:
  import std/[lists, locks, strutils]
  import markdown as markdownParser
  from nimaid import buildMermaidSceneLoaded, initTextMetricsData
  from nimaid/gfx import renderRgba
  from nimaid/png import encodePng
  from nimaid/purevg import pvg_engine_init, PVG_RESULT_SUCCESS

  type MarkdownMermaidBlock* = ref object of markdownParser.CodeBlock
    png*: string

  const
    DiagramFontData = staticRead("../../../../data/Ubuntu.ttf")
    MaximumDiagramSourceBytes = 16 * 1024
    MaximumDiagramEdge = 2048

  var
    diagramLock: Lock
    diagramFontLoaded: bool
  initLock(diagramLock)

  proc renderDiagram(source: string): string {.gcsafe.} =
    if source.len == 0 or source.len > MaximumDiagramSourceBytes:
      return
    # Nimaid shares the font registry and label measurer across callers.
    withLock diagramLock:
      {.cast(gcsafe).}:
        try:
          if not diagramFontLoaded:
            diagramFontLoaded =
              pvg_engine_init(0) == PVG_RESULT_SUCCESS and
              initTextMetricsData("Ubuntu", DiagramFontData)
          if diagramFontLoaded:
            let drawing = buildMermaidSceneLoaded(source, 1.0, "")
            if drawing.width in 1 .. MaximumDiagramEdge and
                drawing.height in 1 .. MaximumDiagramEdge:
              let
                pixels = renderRgba(drawing.root, drawing.width, drawing.height)
                encoded = encodePng(pixels, drawing.width, drawing.height)
              result = newString(encoded.len)
              copyMem(addr result[0], unsafeAddr encoded[0], encoded.len)
        except CatchableError:
          discard

  proc prepareMermaidDiagrams*(token: markdownParser.Token) =
    ## Attach rendered diagrams to the AST before handing it to the view.
    if token.isNil:
      return
    for node in token.children.nodes:
      let child = node.value
      if child of markdownParser.CodeBlock:
        let code = markdownParser.CodeBlock(child)
        if code.info.cmpIgnoreCase("mermaid") == 0:
          var png = renderDiagram(code.doc)
          if png.len > 0:
            node.value = MarkdownMermaidBlock(
              doc: code.doc,
              pos: code.pos,
              children: code.children,
              info: code.info,
              png: move png,
            )
      else:
        child.prepareMermaidDiagrams()

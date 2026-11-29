## Container views for layout, scrolling, navigation, and collections.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/containers as wrapper
  import ./view
  from merenda/nimkit/bindings/dynlib import newStackView
  export view, newStackView
  export wrapper except
    newStackView, newView, pinEdges, contentLayoutGuide, newBindingScope, resumeBindings
else:
  import
    ./containers/[
      boxes, cascadingviews, collectionviews, compacttabviews, dockviews, documenttabs,
      filebrowsers, formviews, gridviews, listbasics, outlineviews, scrollergeometry,
      scrollviews, splitviews, stackviews, tabviews,
    ]

  export
    boxes, cascadingviews, collectionviews, compacttabviews, dockviews, documenttabs,
    filebrowsers, formviews, gridviews, listbasics, outlineviews, scrollergeometry,
    scrollviews, splitviews, stackviews, tabviews

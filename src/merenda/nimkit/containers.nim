## Container views for layout, scrolling, navigation, and collections.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/containers as wrapper
  import ./view
  export view, wrapper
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

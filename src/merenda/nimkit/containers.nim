## Container views for layout, scrolling, navigation, and collections.

when defined(merendaNimkitDynlib):
  import merenda_nimkit_containers
  export merenda_nimkit_containers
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

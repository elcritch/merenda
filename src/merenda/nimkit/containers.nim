## Container views for layout, scrolling, navigation, and collections.

when defined(merendaNimkitDynlib):
  include merenda_nimkit_containers
else:
  import
    ./containers/[
      boxes, cascadingviews, collapsiblesections, collectionviews, compacttabviews,
      dockviews, documenttabs, filebrowsers, formviews, gridviews, listbasics,
      outlineviews, scrollergeometry, scrollviews, splitviews, stackviews, tabviews,
    ]

  export
    boxes, cascadingviews, collapsiblesections, collectionviews, compacttabviews,
    dockviews, documenttabs, filebrowsers, formviews, gridviews, listbasics,
    outlineviews, scrollergeometry, scrollviews, splitviews, stackviews, tabviews

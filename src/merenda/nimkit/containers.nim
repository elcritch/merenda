## Container views for layout, scrolling, navigation, and collections.

when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
  import ./dynlibsetup

when defined(merendaNimkitDynlib) or
    (defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit)):
  when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
    include "../../../build/libmerenda_nimkit_bindings/merenda_nimkit_containers"
  else:
    include merenda_nimkit_containers
else:
  import
    ./containers/[
      boxes, cascadingviews, collapsiblesections, collectionviews, compacttabviews,
      dockviews, documenttabs, filebrowsers, formviews, gridviews, headerbars,
      listbasics, outlineviews, scrollergeometry, scrollviews, splitviews, stackviews,
      tabviews,
    ]

  export
    boxes, cascadingviews, collapsiblesections, collectionviews, compacttabviews,
    dockviews, documenttabs, filebrowsers, formviews, gridviews, headerbars, listbasics,
    outlineviews, scrollergeometry, scrollviews, splitviews, stackviews, tabviews

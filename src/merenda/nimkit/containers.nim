## Container views for layout, scrolling, navigation, and collections.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/containers as wrapper
  import ./view
  from merenda/nimkit/bindings/dynlib import nil
  export
    view, dynlib.newStackView, dynlib.initStackViewFields, dynlib.newBox,
    dynlib.newGroupBox, dynlib.newHorizontalSeparator, dynlib.newVerticalSeparator,
    dynlib.newFormView
  export wrapper except
    initViewFields, addSubviews, newBox, newGroupBox, newHorizontalSeparator,
    newVerticalSeparator, newFormView, initStackViewFields, newStackView, newView,
    pinEdges, contentLayoutGuide, newBindingScope, resumeBindings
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

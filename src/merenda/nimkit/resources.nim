## Backend-neutral loading, validation, inspection, and construction of NimKit UI resources.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/resources as wrapper
  export wrapper
else:
  import
    ./resources/[
      resrccbor, resrcconstruction, resrccore, resrcdocument, resrcgui, resrclayout,
      resrcregistry, resrcvalidation,
    ]

  export
    resrccbor, resrcconstruction, resrccore, resrcdocument, resrcgui, resrclayout,
    resrcregistry, resrcvalidation

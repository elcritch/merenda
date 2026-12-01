## Backend-neutral loading, validation, inspection, and construction of NimKit UI resources.

when defined(merendaNimkitDynlib):
  import merenda_nimkit_resources
  import ./resources/resrccore
  export merenda_nimkit_resources, resrccore
else:
  import
    ./resources/[
      resrccbor, resrcconstruction, resrccore, resrcdocument, resrcgui, resrclayout,
      resrcregistry, resrcvalidation,
    ]

  export
    resrccbor, resrcconstruction, resrccore, resrcdocument, resrcgui, resrclayout,
    resrcregistry, resrcvalidation

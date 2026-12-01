## Backend-neutral loading, validation, inspection, and construction of NimKit UI resources.

when defined(merendaNimkitDynlib):
  include merenda_nimkit_resources
  import ./resources/resrccore
  export resrccore
else:
  import
    ./resources/[
      resrccbor, resrcconstruction, resrccore, resrcdocument, resrcgui, resrclayout,
      resrcregistry, resrcvalidation,
    ]

  export
    resrccbor, resrcconstruction, resrccore, resrcdocument, resrcgui, resrclayout,
    resrcregistry, resrcvalidation

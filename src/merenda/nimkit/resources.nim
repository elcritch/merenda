## Backend-neutral loading, validation, inspection, and construction of NimKit UI resources.

when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
  import ./dynlibsetup

when defined(merendaNimkitDynlib) or
    (defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit)):
  when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
    include "../../../build/libmerenda_nimkit_bindings/merenda_nimkit_resources"
  else:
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

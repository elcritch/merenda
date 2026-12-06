## Work scheduling and source dispatch shared with the application thread.

when defined(merendaNimkitDynlib):
  include merenda_nimkit_mainthread
else:
  import ../foundation/[mainthreadwork, sourcedispatch]
  export mainthreadwork, sourcedispatch

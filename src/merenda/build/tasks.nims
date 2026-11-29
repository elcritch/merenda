## Include this file from a project config.nims to register Merenda's build tasks.
import ./dynlib

when defined(merenda.nimkitDynlib):
  switch("path", nimkitDynlibDir)
  switch("mm", "arc")
  switch("exceptions", "goto")
  switch("define", "useMalloc")

task buildDynlib, "Build the NimKit shared library and Nim bindings":
  buildNimkitDynlib()

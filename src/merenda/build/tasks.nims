## Include this file from a project config.nims to register Merenda's build tasks.
import ./dynlib

# Nim's incremental import scanner resolves single-identifier feature guards.
when defined(merenda.nimkitDynlib) or defined(merendaNimkitDynlib):
  switch("define", "merendaNimkitDynlib")
  switch("path", merendaSourceDir)
  switch("path", nimkitBindingsDir)
  switch("mm", "arc")
  switch("exceptions", "goto")
  switch("define", "useMalloc")

task buildDynlib, "Build the NimKit shared library and Nim bindings":
  buildNimkitDynlib()

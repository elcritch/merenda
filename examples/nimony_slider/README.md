# NimKit volume slider from Nimony

The Nimony program creates a NimKit slider through Binny, opens its window, and
prints the final volume when you close it. Drag the slider or use the arrow keys
to change the percentage.

With Nim 2.4.2 and Nimony 0.6.4 on your path, run these commands from the Merenda
checkout. You can also set `NIM` and `NIMONY` to the compiler executables.

```sh
atlas install -tuk --feature:nimonyDemo
examples/nimony_slider/run.sh
```

For a headless check, run `examples/nimony_slider/run.sh --check`. It sets the
volume above the maximum, checks that NimKit clamps it to 100, then sets it to
75 and prints `Volume: 75%`.

The runner compiles `volumeslider.nim` into a shared library. Binny generates
`nimkit_volume.nim` alongside it under `build/nimony_slider/`. Nimony compiles
`volume_demo.nim` against that module and releases the slider handle when it
goes out of scope.

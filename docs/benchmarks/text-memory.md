# Text memory measurements

These historical macOS release/ARC runs compare specific workloads. See
[allocation profiling](../../tests/benchmarks/ALLOCATION-PROFILING.md) for
the capture procedure and [raw results](../../tests/benchmarks/results/) for
source revisions, controls and checkpoints. Compare like checkpoints on the
same dependency tree. Live heap measures retained allocations, peak includes
temporary overlap, and cumulative requests include allocations later freed.
RSS can include pages retained by the allocator.

## Editing and highlighting

In the [8 MiB editing probe](../../tests/benchmarks/results/text-edit-allocations-2026-11-06.json),
32 ordinary edits with attributed deltas reduced logged live heap and VM from
309.8 MB to 47.8 MB. Peak fell from 317.8 MB to 64 MB, then to 56 MB with
single-buffer replacement. Replay still reconstructed flat strings. Cumulative
requests for edits, undo and redo fell from 1.62 GB to 890.2 MB with that
replacement, above the roughly 622 MB snapshot baseline.

On an [8 MiB Matter fallback line](../../tests/benchmarks/results/matter-line-memory-2026-11-06.json),
median peak RSS fell from 115.95 MiB to 51.78 MiB across three pairs.
Post-completion heap stayed at 16.15 MiB. The [single-source handoff](../../tests/benchmarks/results/matter-handoff-memory-2026-11-06.json)
showed little change in peak RSS. That fixture excludes edit bursts.

## Markdown and SynEdit allocations

Matched macOS arm64 binaries used the same Atlas dependencies. Each traced
process used Apple stack logging. Values retain the tools' original units.
Each row compares a separate change at its own checkpoint.

| Workload and captured checkpoint | Logged live allocations, before → after | Logged peak, before → after | Cumulative allocation bytes, before → after |
| --- | ---: | ---: | ---: |
| 2,000-row Markdown table, attributed storage constructed | 1.5 MB → 1.5 MB | 88.2 MB → 28.9 MB | 583.9 MB → 276.3 MB |
| 500-row table view, earlier table-compaction batch (historical) | 228.3 MB → 228.3 MB | 293.5 MB → 284.3 MB | 43.49 GB → 43.4 GB |
| 500-row table view, mixed-layout copy fix | 228.4 MB → 228.4 MB | 284.3 MB → 281.5 MB | 43.38 GB → 1.09 GB |
| SynEdit, tokenize 8 MiB of spaces | 8.2 MB → 8.2 MB | 16.2 MB → 8.2 MB | 17.6 MB → 9.6 MB |
| 2,000-row table, compact table cells → compact builder styles | 1.59M → 1.59M | 28.9 MB → 13.7 MB | 276.3 MB → 227.7 MB |

The [Markdown sharing probe](https://github.com/elcritch/kosmo/blob/main/tests/benchmarks/results/markdown-sharing-memory-2026-11-07.json)
measured two 2,883,958-byte structures before rendering or highlighting.
Median live heap fell from 103,391,168 to 83,827,616 bytes. In a separate
three-document Kosmo run, setting the soft budget to zero kept only the active
preview and reduced median heap from 486,869,952 to 316,819,728 bytes.
The default budget can retain more previews. Offscreen child release reduced
the view count, but RSS varied enough to reverse the ordering across runs.

## Layout and rendering

The macOS arm64 release/ARC profile retained both UI line nodes and isolated
replicas for 192,000 glyphs in 1,200 lines.

| Layout path | Heap after setup | Retained heap | RSS after setup | Retained RSS |
| --- | ---: | ---: | ---: | ---: |
| Copied line arrays | 25.4 MiB | 75.8 MiB | 31.1 MiB | 81.3 MiB |
| Shared range views | 25.4 MiB | 20.3 MiB | 31.1 MiB | 50.4 MiB |

The standalone benchmark is [layoutmemory.nim](../../tests/benchmarks/layoutmemory.nim).
Separate process runs were stable across three repetitions. RSS includes
allocator pages retained after the shared layout replaces the initial layout.
Live heap better reflects retained layout data. This profiles synthetic layout
retention and excludes font shaping.

The README load times are medians of four samples on macOS arm64 with release/ARC.

| Version | Parse and apply | Layout | First render |
| --- | ---: | ---: | ---: |
| `origin/main` | 74.8 ms | 130.5 ms | 3.6 ms |
| Shared layout before borrow fix | 75.1 ms | 4,863.8 ms | 3.1 ms |
| Shared layout with borrowed accessor | 76.0 ms | 128.0 ms | 3.3 ms |

The standalone benchmark is [benchmark_markdown_load.nim](../../tests/benchmark_markdown_load.nim).
The recorded run loaded the README (14,237 runes and 393 visual lines) and separated
construction, parse/apply, layout, and first render. A stack sample traced the
regression to deep copies of the full `GlyphArrangement` while computing line
fragments. An `if` expression in `xLayout` materialized a value on every access.
Returning `lent GlyphArrangement` directly from each branch makes the generated
code borrow the arrangement and restores layout time to the main-branch range.

## Earlier text and grid measurements

The text-editing profiles compared Merenda `dd933623` with `172eedf1` in three
standalone release/ARC runs per build on macOS, using the same static FigDraw
dependency tree. Values are median current RSS growth after each operation.
They include allocator retention.

| Workload | Before | After |
| --- | ---: | ---: |
| 8 MiB gap edit, undo disabled | 20,816 KiB | 4,384 KiB |
| 8 MiB gap edit, undo enabled | 20,864 KiB | 12,640 KiB |
| Tokenize 8 MiB of spaces with SynEdit | 81,968 KiB | 8,208 KiB |
| Apply 2,048 token styles over 1 MiB | 1,440 KiB | 1,312 KiB |

The bulk style update took about 0.336 s before and 0.006 s after, despite its
small RSS change. Over 8 MiB of UTF-8 (`4,194,304` `é` runes), iterating a
snapshot added 0 KiB current RSS. Materializing `toRunes()` added 16,432 KiB.

The [MonoText benchmark](../../tests/benchmarks/monotextmemory.nim) uses a 250 × 320
ASCII grid with one changed cell per frame. It compares parent `4cafb140` with
the compact row implementation after removing its uniform-style special case
and owned-grid adapters. Values are medians of three standalone macOS
release/ARC runs. Heap figures are live bytes across all malloc zones.
Allocation figures count Nim allocator calls.

| Measure | Before | After |
| --- | ---: | ---: |
| Synthetic upstream symbols, live heap | 2,692,128 B | 2,692,128 B |
| Populated Celina editor buffer, live heap | 5,258,224 B | 5,258,224 B |
| Populated Terminex screen, live heap | 5,769,568 B | 5,769,568 B |
| MonoText viewport, live heap | 12,939,280 B | 1,277,632 B |
| Initial grid allocation calls | 160,252 | 1,252 |
| One-cell changed frame allocation calls | 80,000 | 6 |
| Unchanged frame allocation calls | 80,000 | 1 |

The upstream buffers were measured separately from the viewport. This fixture
isolates grid transfer. It excludes Moe's render pass, terminal row extraction,
glyph creation, and varied-color screens. Changed generations still compare
visible cells. RSS varies with allocator page reuse, so the heap and allocation
figures are more useful for this comparison.

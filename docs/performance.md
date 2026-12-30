# Local performance

Measured on an Apple M5 Pro with 24 GB of memory and macOS 26.6.2. The fixtures are synthetic. Numbers are medians on one machine, in milliseconds.

| Work | Previous | Preview | Samples |
| --- | ---: | ---: | ---: |
| Group 80 search results | 1.19 | 0.24 | 31 |
| Group 800 search results | 9.77 | 2.22 | 31 |
| Group 2,400 search results | 29.31 | 6.74 | 31 |
| Read 128 short notes through the archive worker | 49.68 | 22.90 | 15 |

## Search

```sh
Tests/run.sh --benchmark-search
```

The fixture puts four photos and one overlapping video in each minute. The Swift benchmark runs with optimizations, compares item IDs and order in each row, then times both algorithms in the same process. It excludes database queries and SwiftUI drawing.

Search groups the visible rows without computing the timeline’s overlapping duration indicators. Only the latest grouping is retained. A result change clears it. Filters and column count are part of the cache key.

## Timeline startup

Run `Tests/run.sh --timeline-startup` with the local runtime. The fixture has 129 notes so a cold launch must deliver a first batch before completing the index. The home feed can display the newest authorized summaries while the rest of the temporary projection loads. Day and month totals wait for the complete window. A failed or superseded scan withdraws its preview. A new window can also preview the replacement scan after another process updates a previously loaded library. No preview persists on disk. The composer reads tag suggestions only while a tag is being entered.

## Archive

After a source build, run the benchmark with the archive interpreter.

```sh
python="$HOME/Library/Application Support/PersonOS/Runtime/kristal-0.2.3/bin/python"
"$python" -IB Tests/benchmark_archive.py --count 128 --repeats 15
```

Each scan reads every note through the worker pipe and checks its ID. Startup and fixture creation are excluded. Previously each SDK page required a separate round trip and lease. The worker now returns up to four pages of 32 items in one reply. The initial and browser replies stop at a page boundary after 524,288 top-level string characters. A validated full-library cursor can read up to four pages per continuation, checking an 8 MiB projected-text budget and 250 ms time budget between pages. One SDK page can exceed either budget. Writers can acquire the archive between batches. A revision change invalidates a pending read.

The first release contains only the optimized worker. To compare one page per call, copy `Mac/Kristal/archive.py` to a temporary directory, set `BATCH_PAGES = 1` in the copy and pass its path with `--worker`. No personal archive is used.

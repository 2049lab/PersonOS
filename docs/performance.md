# Local performance

Measured on an Apple M5 Pro with 24 GB of memory and macOS 26.6.2. The fixtures are synthetic. Numbers are medians on one machine, in milliseconds.

## Mac unlock, builds 12 and 13

```sh
Tests/run.sh --benchmark-unlock
```

The release-optimized harness seeds an isolated library with 2,048 journal entries and 12,000 photo metadata rows. It uses the Mac app delegate and a simulated device check. Each run measures one first unlock, then seven lock and unlock cycles with an explicit reload after each unlock. The test checks for both a note and a photo before accepting a sample. Times include scheduling and end when the model or timeline data is available. They exclude fixture setup, actual Touch ID latency and visible frame presentation.

The table shows the median and range in milliseconds over four fresh processes for build 12 and three for build 13. Each process contributes one first sample and one median of seven for each repeated operation. The baseline uses the same harness with the app sources and worker from `277c136`.

| Operation | Build 12 | Build 13 |
| --- | ---: | ---: |
| First unlock to workspace model | 287.48 (237.05–764.43) | 124.68 (89.82–155.65) |
| First unlock to timeline data | 3314.39 (2829.40–5455.99) | 964.46 (939.89–972.02) |
| Repeat unlock to timeline data | 45.97 (39.01–67.12) | 26.21 (20.83–54.95) |
| Refresh with unchanged sources | 21.78 (20.90–35.99) | 6.28 (6.13–8.70) |

Some runs overlapped other local tests. In one back-to-back comparison the median repeat unlock rose from 41.94 to 54.95 ms. Repeat unlock varies with scheduling. The clearest gains are first load and unchanged refresh.

The worker reuses item ordering within a single revision and scope. The browser cursor contains only browser document IDs. A filtered catalog uses Kristal's item-level read decision and must match the SDK's page and total before reuse. Each batch still goes through the SDK's authorization and audit. Runtimes that support omitting person attributions skip them in projection reads. Checking folder or browser collection policy does not build a search projection.

A timeline window can reuse pages while the filter, local and external database changes, photo index, session previews and time zone match. Locking cancels obsolete reads. Hub discovery and opening the Studio upload queue run off the main actor. Each of the session and folder scanners accepts up to two sources at once and coalesces duplicate pending work per source.

## Hub and title bar search

The same unlock harness ran in three new processes after the title bar and the second performance pass were integrated. One run overlapped other test workloads. Values are milliseconds. The comparison covers application source running in a test harness. A separate local build with title bar search alone was outside this test.

| Operation | Median | Range |
| --- | ---: | ---: |
| First unlock to timeline data | 1057.61 | 971.97–1094.05 |
| Repeat unlock to timeline data | 23.37 | 19.22–29.10 |
| Refresh with unchanged sources | 6.25 | 5.83–7.31 |

In a back-to-back run, the initial build 13 sources took 1082.26 ms for the first timeline and the integrated sources took 971.97 ms. The new work targets interaction, memory use and idle activity. These measurements do not establish an additional cold-start improvement over build 13.

Run `Tests/run.sh --media` to compare a 512-pixel thumbnail with the size needed to fill a 112-point square on a 2× display. For a synthetic 2,048 × 1,536 JPEG, decoded storage fell from 786,432 to 268,800 bytes. The check also opens the 2,048-pixel detail and verifies file replacement, removal and permission changes. This measures a single decoded bitmap and excludes the rest of the app.

Use `--tabs` and `--lock` to exercise title bar search, marked input, clearing results, keyboard navigation and concealment. Use `--access` to exercise request expiry, stationary pointer privacy and cancellation after replacing 55 ms pointer polling with tracking events.

## Earlier measurements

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

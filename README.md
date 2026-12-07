# Coresor

A native macOS app with a menu bar item. It shows how macOS spreads work across the Super (performance) and efficiency cores on Apple Silicon.

## Install

Download [Coresor.dmg](https://github.com/VasiHemanth/coresor/releases/latest/download/Coresor.dmg) from the latest release, open it and drag Coresor into Applications. The app isn't notarized yet, so macOS blocks the first launch: open System Settings → Privacy & Security and click Open Anyway, or run `xattr -dr com.apple.quarantine "/Applications/Coresor.app"`.

## Build from source

Needs macOS 14 or later on Apple Silicon and the Xcode command line tools (`xcode-select --install`).

```bash
cd swift
./build.sh
open "build/Coresor.app"
```

To keep it, drag `swift/build/Coresor.app` into `/Applications`. It's ad-hoc signed, so macOS may ask you to confirm the first time you open it.

## Where the numbers come from

| Reading | Source | Status |
| --- | --- | --- |
| Per-core load | `host_processor_info` | Measured |
| Per-core clocks, by core type | IOReport clock-state residency, weighted by the power manager's frequency table | Measured. Checked on an M5: with 10 normal-priority busy loops the efficiency cores read their top clock, 3048 MHz. |
| GPU utilization | IOKit `PerformanceStatistics` | Measured |
| GPU clock | IOReport GPU performance-state residency, weighted by the GPU frequency table | Measured. Checked on M5: idle runs at P1 = 338 MHz, a Metal Blender render at P7 to P12 = 1084 to 1578 MHz |
| Busy threads' QoS | `ps -M`, which can read root-owned processes | Measured |
| Likely cores | Inferred from QoS: background QoS runs only on efficiency cores, everything else prefers Super cores | Inferred, because macOS doesn't expose per-core placement |
| Pinned apps: split across core types, power, energy, IPC | Kernel per-process counters (`proc_pid_rusage` v6) | Measured, for processes you own |
| Thermal pressure | `com.apple.system.thermalpressurelevel` | Reported by macOS |
| Total chip power | Not shown | The IOReport energy counters stopped updating in macOS 27 |

IOReport is a private framework. It's loaded at run time, so if Apple changes it, the clock readings disappear and the rest of the app keeps working.

## Pinning, search and cooling

- **Pin** any process from the list (the pin icon) or from the "Why it runs there" card. Pins are kept by name, so they survive the app restarting. For apps you run, the pinned card shows **measured** values from the kernel's per-process counters:
  - the split of CPU time between Super and efficiency cores
  - power in watts and total energy
  - memory, thread count, and instructions per cycle

  For system processes macOS only allows the QoS view.
- **Search** covers every running process, not only the busiest ones, and matches by name or PID.
- **Cooling** shows macOS's thermal pressure level and flags throttling. A core type counts as throttling when it has been over 80% load for at least 20 s and its clock has fallen 10% or more below its early peak.
- **Settings** (⌘,):
  - appearance: match macOS (default), light or dark
  - menu bar style
  - update interval
  - list size
  - load-test length
  - a "This Mac" page listing the detected hardware and where each number comes from

Everything hardware-specific is detected at launch, so the same build adapts to other Apple Silicon Macs:
- chip, model, core counts and core type names
- clock tables, L2 sizes and GPU cores
- whether the Mac has a fan

## Tree, inspector, GPU, power

- **List / Tree**: the tree groups processes by app bundle (helpers included), same-name processes into one row, and each process's threads by QoS. Pin an app row to measure the whole app.
- **Inspector**: double-click any row, or use Inspect. Tabs:
  - Overview: CPU, power, memory, threads, GPU, disk, IPC, split across core types
  - Threads: with the names the app gives them
  - Files and ports: from `lsof`
  - Energy: watts, energy since the app started, idle wake-ups, and whether it's holding the Mac awake
  - Sample: macOS's `sample` tool, 3 s

  Quit and Force quit ask first. Measured details, files, samples and quitting work for apps you run; macOS needs admin rights for system processes.
- **GPU per app**: from the GPU driver's per-client counters, the same source as Activity Monitor's GPU tab. Works for every process.
- **Power card**: battery charge, time left, power draw on battery, cycle count, and health as macOS reports it (System Information's maximum capacity and condition), with the raw full-charge vs design capacity as detail, plus the apps holding the Mac or display awake.
- **Filters**: All, Mine, System, Using GPU, Holding awake.

## Chip view and GPU details

- **GPU details**: click GPU in the header. You get busy % with a 60 s graph, the apps using the GPU, and the core count.
- **Chip view**: open it from the header, the menu bar or the GPU popover. It's a stylized floor plan generated from the detected layout: one die on M5, a CPU die beside a GPU die on M5 Pro and Max.
  - **Whole Mac:** cores fill with live load and show their clocks, and GPU cells light with GPU busy %.
  - **A pinned app:** the floor plan lights by that app's measured share of each core type and its GPU share.
  - **Wiring:** memory controllers connect through buses and a spine to every block. Each route brightens with its block's load and carries packets in proportion. This shows activity, not measured bandwidth.
  - **Floor plan / 3D:** the 3D view tilts the die with its activity layer lifted above it. Drag to rotate.

  Block positions are illustrative, since Apple doesn't publish them; counts come from the Mac.
- **Core levels** come from macOS: `hw.nperflevels`, then each level's name, core count, clusters (`cpusperl2`) and L2. The app draws one card per core type, so it handles every layout so far:
  - two levels on M1 to M5
  - "Super" plus "Performance" on M5 Pro and Max, which have no efficiency cores
  - three levels on M6
- **Chip catalog** (`ChipCatalog.swift`): what macOS can't report, from Apple's specs. That's dies, Neural Engine size, peak bandwidth and system cache, for every chip from M1 to M6. M7 is still only rumored.
  - The floor plan follows the catalog: one die; a CPU die beside a GPU die on M5 Pro and Max; or two packages joined by UltraFusion on every Ultra.
  - **Preview** in the chip view draws any chip in the catalog with simulated load.
- **Core types by shape**, following the layout of Apple's die schematics (for example the M4 Pro, M4 Max and M5 newsroom images). The floor plan uses no Apple artwork:
  - the fastest tier: tall, narrow blocks (4 in a row on M5, two rows of 5 on M4 Pro, three rows of 4 on M4 Max)
  - efficiency cores: small, wide blocks, 2 across
  - a middle Performance tier: medium squares (M5 Pro, Max and M6)
  - each group of cores (an L2 cluster): an outline and its own L2 strip
- **Temperature**: chip die (hottest and average of the on-die sensors), SSD and battery. These come from the chip's own sensors through the HID event system, with no admin rights needed. macOS doesn't say where each die sensor sits, so the floor plan isn't heat-mapped.

## Command-line process inspector

Download [CoresorCLI.zip](https://github.com/VasiHemanth/coresor/releases/latest/download/CoresorCLI.zip), extract it, and move `coresor` to a directory on your `PATH`. You can also invoke the executable at `/Applications/Coresor.app/Contents/MacOS/Coresor` from the DMG installation. It runs on macOS 14 or later on Apple silicon, with the app closed and without `sudo`. If macOS blocks the ad-hoc-signed download, use System Settings → Privacy & Security → Open Anyway. The archive checksum is in [latest.json](https://github.com/VasiHemanth/coresor/releases/latest/download/latest.json).

```bash
coresor status
coresor status --json
coresor top --sort gpu --limit 10 --json
coresor inspect --pid "$$" --seconds 1 --json
coresor inspect --name Ollama --seconds 5 --json
```

- `status` shows per-core load by the Mac's detected tiers, clocks where mapped, GPU activity, thermals, memory pressure and swap, and battery data when available. In the terminal, core labels and load bars use the app's tier colors. Set `NO_COLOR` to disable color.
- `top` ranks processes by `cpu`, `gpu`, `power`, or `memory`. `--name` filters by case-insensitive substring. CPU percentages can exceed 100% for multithreaded processes. The row labels whether CPU percent came from an interval counter or the recent average reported by `ps`.
- `inspect` samples one running process. `--name` matches the executable name exactly, ignoring case. Ambiguous names return candidate PIDs. An exited or reused PID returns an error. CPU time, performance-class CPU time, CPU energy, mean CPU power, and IPC come from differences between kernel readings. Memory footprint and inferred QoS buckets describe the end of the window.

```bash
coresor watch --app Ollama --seconds 30 --interval 1 --jsonl > before.jsonl
# Repeat the same workload after changing one setting.
coresor watch --app Ollama --seconds 30 --interval 1 --jsonl > after.jsonl
coresor compare before.jsonl after.jsonl
coresor compare before.jsonl after.jsonl --before-units 100 --after-units 120 --json
```

`watch` accepts an app bundle name or `--pid PID` for a process tree. Each frame shows chip activity and process membership, including PIDs observed joining or leaving. Coverage counts show how many processes supplied each metric. Brief processes that start and exit between samples may be missed. GPU time uses the driver's counters and may be unavailable. Summed footprints may count shared memory more than once.

`compare` rejects incomplete captures and shows which readings have full observed coverage. It prints differences only for complete, comparable metrics and flags differences in chip, OS, target, sampling duration, or thermal conditions. Optional work counts show CPU energy per unit. Use equivalent workloads when comparing runs.

Set `--seconds` to 1–60 for snapshots, rankings and single-process inspections, or 1–300 for captures. JSON output is versioned and uses explicit units. `inspect` includes `kind`, `source`, and `value` for each reading. A `null` reading means unavailable, while zero is a reading. Exit status is 0 for a report, 1 for a runtime or capture error, and 2 for invalid arguments. From source, run `swift/package-cli.sh` and use `swift/build/coresor`.

For the downloadable skill and the copyable project instructions, see [Coresor agent setup](https://coresor.com/#agents).

## Checks from the command line

Run these from `swift/` after a build.

```bash
.build/release/Coresor --selftest 5            # prints readings once a second
PIN=Blender .build/release/Coresor --selftest 5 # also prints pinned-app measurements
.build/release/Coresor --snapshot /tmp/shots   # renders the window and menu to PNG
```

## Load test

The Background, Normal and Fill all buttons start busy loops so you can watch where macOS puts the work. Each loop exits on its own after the length set in Settings (60 s by default), even if the app is force-quit.

Built and tested on a MacBook Air (13-inch, M5) running macOS 27. Hardware is detected at launch, so other Apple Silicon Macs should work, but they haven't been tested.

## Releases and the landing page

- `swift/package-dmg.sh` builds the app and wraps it in `swift/build/Coresor.dmg`, with a link to Applications for drag-to-install.
- Pushing a tag such as `v1.0.0` runs `.github/workflows/release.yml`. It builds the DMG and CLI ZIP on a macOS runner and attaches them to the tagged GitHub Release.
- The landing page is `docs/index.html`. `.github/workflows/pages.yml` publishes it to GitHub Pages whenever `docs/` changes on main. Its download buttons point at `releases/latest/download/Coresor.dmg`, so they always fetch the newest release.
- Run the snapshot command with `SNAPSCALE=2` to get sharp screenshots for the page.

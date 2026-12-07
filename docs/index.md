# Coresor: see where every thread runs

Coresor is a free, native macOS app for Apple silicon Macs. It shows which cores macOS puts each app on and why, how the clocks respond, what an app costs in energy, and when heat starts to hold your Mac back.

- **Download:** [Coresor.dmg](https://github.com/VasiHemanth/coresor/releases/latest/download/Coresor.dmg) (latest release, about 1 MB)
- **Works on:** MacBook Air, MacBook Pro, Mac mini, iMac and Mac Studio with Apple silicon (M1 to M6, including Pro, Max and Ultra)
- **CLI:** Bundled at `/Applications/Coresor.app/Contents/MacOS/Coresor` when the Mac app is installed in Applications. For a command-line-only setup, get [CoresorCLI.zip](https://github.com/VasiHemanth/coresor/releases/latest/download/CoresorCLI.zip). Use `coresor status --json`, `coresor top --json`, `coresor inspect --name NAME --json`, or the `watch` and `compare` commands.
- **Agent setup:** [Download the skill or copy the AGENTS.md instructions](https://coresor.com/#agents).
- **Requires:** macOS 14 or later
- **Price:** free, no account, no admin password, no network access

## Three questions it answers

1. **Which cores?** Load and clock for every core, grouped by core type as macOS names them: Super, Performance and Efficiency.
2. **Why there?** Each app's busiest threads, sorted by QoS. Background work stays on efficiency cores, and everything else tries the fast cores first.
3. **At what cost?** Pin an app to see its measured split across core types, energy, instructions per cycle and GPU time, from the kernel's own counters.

## Pin and inspect

Pin the app you care about and Coresor measures it every second: which cores its threads run on, how hard it pushes the GPU, how much memory it holds and the power it draws. Open it in the Inspector for Overview, Threads by QoS, Files and ports, Energy, and a 3-second stack Sample.

Real captures on a MacBook Air (M5, 32 GB):

**Local LLM, inkling-2-mini in Ollama**

1. 90% of the whole GPU while it generates: the model runs on the GPU.
2. 21.2 GB memory footprint.
3. The CPU side is light: 48% CPU, almost all of it on efficiency cores.
4. Only 0.10 W of CPU power. The heavy lifting shows up as GPU time instead.

**3D rendering, Blender 5.1 Cycles render**

1. 551% CPU across 31 busy threads.
2. With every Super core full, macOS spilled 71% of its CPU time onto efficiency cores.
3. 3.7 GB memory footprint and 3.06 instructions per cycle.
4. 7.55 W of CPU power, measured by the kernel for Blender alone.

During the render, every Super core sat at 96% and macOS held them at 2.63 GHz, well under their 4.46 GHz single-core peak, to stay within the power budget. The rest spilled onto the efficiency cores at 2.8 GHz while the chip reached 84°C. On a MacBook Pro the fans carry more of that heat away, and the same view shows how long it holds its clocks.

## Features

- **Live chip floor plan**, generated from your Mac's detected layout. Core types are told apart by shape, as on Apple's die schematics: tall blocks for the fastest cores, medium squares for a middle Performance tier, small wide blocks for efficiency cores. Preview any chip from M1 to M6.
- **GPU per app:** busy time, clock and powered-on share for the whole GPU, plus which apps use it, from the GPU driver's per-client counters.
- **Menu bar panel:** both core types, clocks and the busiest apps at a glance.
- **Temperatures and throttling:** hottest and average on-die sensors, SSD and battery, macOS's thermal pressure, and the moment clocks drop under sustained load.
- **Battery:** maximum capacity and condition as System Information reports them, cycle count, and which apps hold your Mac awake.
- **Load test:** background or normal busy loops so you can watch the scheduler place them. They stop on their own.
- **Pins that remember:** pins survive restarts and show measured numbers whenever that app runs.
- **Process tree:** apps with their helpers folded together, searchable.
- **Light and dark themes**, following your Mac by default.

## Measured, not guessed

| Reading | Source | Status |
| --- | --- | --- |
| Per-core load | `host_processor_info` | Measured |
| Core clocks | IOReport clock-state residency × the power manager's frequency tables | Measured |
| GPU busy, clock, per-app time | IOReport GPU states, AGXAccelerator client counters | Measured |
| Pinned app split, energy, IPC | `proc_pid_rusage` v6 | Measured |
| Temperatures | On-die sensors through the HID event system | Measured |
| Thermal pressure, battery health | macOS notifications, System Information | Reported |
| Likely cores per app | From thread QoS: macOS doesn't expose per-core placement | Inferred |

## FAQ

**Does it work on a MacBook Pro or a desktop Mac?** Yes, on every Apple silicon Mac. It reads the core layout from macOS at launch, so core names and counts match your chip.

**Does it work on Intel Macs?** No. It reads Apple silicon's core types, clock tables and power counters.

**Does it need an admin password?** No. Measured per-app numbers are available for apps you run; for system processes the likely cores are inferred from thread QoS and labeled that way.

**Why does macOS warn me the first time I open it?** The app isn't notarized yet. Open System Settings → Privacy & Security and click Open Anyway, once.

**Does Coresor send any data?** No. The app has no network code and collects nothing.

**How is it different from Activity Monitor?** Activity Monitor shows how much CPU an app uses. Coresor shows where it runs, the clock of each core, thread QoS, measured power and IPC for pinned apps, GPU time per app, and a live floor plan of your chip.

**Can I watch a local LLM or a 3D render with it?** Yes. Pin Ollama, LM Studio or Blender and open it in the Inspector.

**Does it show fan speeds?** Not yet. Fan data is planned for a future release.

## Install

1. Download [Coresor.dmg](https://github.com/VasiHemanth/coresor/releases/latest/download/Coresor.dmg) and open it.
2. Drag Coresor onto the Applications folder.
3. Open System Settings → Privacy & Security and click Open Anyway, or run `xattr -dr com.apple.quarantine "/Applications/Coresor.app"`.

Or build from source with the Xcode command line tools:

```bash
git clone https://github.com/VasiHemanth/coresor.git
cd coresor/swift
./build.sh
open "build/Coresor.app"
```

Source: [github.com/VasiHemanth/coresor](https://github.com/VasiHemanth/coresor). Not affiliated with Apple.

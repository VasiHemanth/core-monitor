# Core Monitor

See how macOS runs work on an Apple Silicon chip: which cluster each app lands on and why, how the clocks respond, what an app really costs in power, and when a fanless Mac starts to throttle.

The project has three versions, newest first:

| Folder | What it is |
| --- | --- |
| [`swift/`](swift/) | The native macOS app with a menu bar item. This is the main version. See [swift/README.md](swift/README.md). |
| [`app/`](app/) | An earlier web version that runs as a Claude artifact and installs as a desktop app. |
| `monitor.py` | The first version: a terminal UI written with Textual. |

Built and tested on a MacBook Air (13-inch, M5) running macOS 27. Hardware details are detected at launch, so other Apple Silicon Macs should work, but they haven't been tested.

## Terminal version (`monitor.py`)

```bash
uv venv --python 3.14 .venv
uv pip install --python .venv/bin/python psutil textual
.venv/bin/python monitor.py
```

Run it with `sudo .venv/bin/python monitor.py` to add cluster clocks and power from `powermetrics`.

### What's measured and what's inferred

- **Per-core load** is measured with psutil. On this M5, cpu0 to cpu5 are the efficiency cores and cpu6 to cpu9 are Super cores. Confirmed on an M5 by running busy loops under `taskpolicy -b`, which stayed on cpu0 to cpu5.
- **Likely cluster** in the process table is inferred. macOS doesn't expose which core a process runs on without tracing. Each refresh, `ps -M` reads the priority of every thread in the top 25 processes and adds up their CPU time by QoS band. A process is labeled by the band using the most CPU, and `+mix` means a second band uses at least 20%. Priority 4 is background QoS, which is kept on efficiency cores. Anything higher can run on either cluster, preferring Super.
- A process's band can change between refreshes. macOS temporarily raises a daemon's thread priority while it serves a request from a higher-QoS app.
- **Clocks and power** come from `powermetrics` and need root. That path hasn't been tested yet.

### Keys

| Key | Action |
| --- | --- |
| `b` | Start 3 busy loops at background QoS. Only the efficiency bars should rise. |
| `f` | Start 3 normal busy loops. These go to the Super cores. |
| `k` | Stop the loops. They're also stopped on quit. |
| `q` | Quit |

Moving the cursor onto a process shows why macOS schedules it where it does.

"""Live terminal view of how macOS spreads work across Apple Silicon core clusters.

Per-core load is measured (psutil). Which cluster a process runs on is not
observable on macOS without tracing, so the process table infers it from the
scheduling priority (QoS band) of the threads using the CPU. Clock speed and power come
from powermetrics and only show when run as root.
"""

from __future__ import annotations

import os
import plistlib
import subprocess
import threading
from collections import deque

import psutil
from rich.text import Text
from textual.app import App, ComposeResult
from textual.containers import Horizontal, Vertical
from textual.widgets import DataTable, Footer, Header, Sparkline, Static


def sysctl(key: str, default: str = "") -> str:
    try:
        return subprocess.run(["sysctl", "-n", key], capture_output=True, text=True).stdout.strip() or default
    except OSError:
        return default


CHIP = sysctl("machdep.cpu.brand_string", "Apple Silicon")
N_PERF = int(sysctl("hw.perflevel0.physicalcpu", "0") or 0)
N_EFF = int(sysctl("hw.perflevel1.physicalcpu", "0") or 0)
PERF_NAME = sysctl("hw.perflevel0.name", "Performance")
MEM_GB = round(int(sysctl("hw.memsize", "0") or 0) / 2**30)
# The kernel numbers efficiency cores first: cpu 0..N_EFF-1, then the
# performance cores. Checked on an M5 by pinning busy loops to background QoS.
EFF_IDS = list(range(N_EFF))
PERF_IDS = list(range(N_EFF, N_EFF + N_PERF))

# Base priority macOS gives each QoS class (main thread).
def qos_band(pri: int) -> tuple[str, str, str]:
    """Return (label, likely cluster, explanation) for a scheduling priority."""
    if pri <= 4:
        return ("background", "efficiency only",
                "Background QoS: macOS keeps it on efficiency cores even when the "
                f"{PERF_NAME.lower()} cores are idle, so it never costs you speed or heat.")
    if pri <= 30:
        return ("utility", f"{PERF_NAME.lower()} first",
                "Utility QoS: long-running work. It can use any core but yields to "
                "anything you're waiting on, and gets bumped to efficiency cores under load.")
    if pri <= 36:
        return ("default", f"{PERF_NAME.lower()} first",
                "Default QoS: no class was set. Treated a bit below user-initiated; "
                f"lands on {PERF_NAME.lower()} cores when free, spills to efficiency when not.")
    if pri <= 46:
        return ("user-initiated", f"{PERF_NAME.lower()} first",
                "User-initiated QoS: something you clicked and are waiting on. "
                f"Prefers {PERF_NAME.lower()} cores and can preempt lower classes.")
    return ("user-interactive", f"{PERF_NAME.lower()} first",
            "User-interactive or higher (UI, compositor, audio): highest priority. "
            "It preempts lower-QoS threads so scrolling and typing stay smooth.")


BAND_STYLE = {
    "user-interactive": "bold #D85A30",
    "user-initiated": "#EF9F27",
    "default": "#85B7EB",
    "utility": "#1D9E75",
    "background": "#888780",
}


def bar(pct: float, width: int = 22) -> Text:
    filled = round(pct / 100 * width)
    color = "#D85A30" if pct > 80 else "#EF9F27" if pct > 40 else "#1D9E75"
    t = Text("█" * filled, style=color)
    t.append("░" * (width - filled), style="#444441")
    t.append(f" {pct:5.1f}%")
    return t


class PowerReader(threading.Thread):
    """Streams cluster clocks and CPU power from powermetrics (needs root)."""

    def __init__(self) -> None:
        super().__init__(daemon=True)
        self.latest: dict = {}
        self.error = ""
        self.proc: subprocess.Popen | None = None

    def run(self) -> None:
        try:
            self.proc = subprocess.Popen(
                ["powermetrics", "--samplers", "cpu_power", "-i", "1000", "-f", "plist"],
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
            buf = b""
            assert self.proc.stdout
            while chunk := self.proc.stdout.read1(65536):
                buf += chunk
                *docs, buf = buf.split(b"\0")
                for doc in docs:
                    if doc.strip():
                        try:
                            self.latest = plistlib.loads(doc.strip())
                        except Exception:
                            pass
        except OSError as e:
            self.error = str(e)

    def summary(self) -> Text:
        if self.error:
            return Text(f"powermetrics failed: {self.error}", style="#E24B4A")
        proc = self.latest.get("processor", {})
        if not proc:
            return Text("waiting for powermetrics…", style="#888780")
        t = Text()
        for c in proc.get("clusters", []):
            mhz = c.get("freq_hz", 0) / 1e6
            active = (1 - c.get("idle_ratio", 1)) * 100
            t.append(f"{c.get('name', '?'):>10}  ", style="bold")
            t.append(f"{mhz:6.0f} MHz  {active:5.1f}% active\n")
        for k in ("cpu_power", "gpu_power", "ane_power", "combined_power"):
            if k in proc:
                t.append(f"{k.replace('_power', '').upper():>10}  {proc[k]:6.0f} mW\n")
        return t


class Cluster(Static):
    def __init__(self, title: str, ids: list[int], label: str, **kw) -> None:
        super().__init__(**kw)
        self.title, self.ids, self.label = title, ids, label

    def update_load(self, per_cpu: list[float]) -> float:
        loads = [per_cpu[i] for i in self.ids]
        avg = sum(loads) / max(len(loads), 1)
        t = Text(f"{self.title}  ", style="bold")
        t.append(f"avg {avg:4.1f}%", style="#888780")
        state = "asleep" if avg < 3 else "busy" if avg > 60 else "active"
        t.append(f"  ({state})\n", style="#888780")
        for n, (cpu, pct) in enumerate(zip(self.ids, loads)):
            t.append(f"{self.label} {n} ", style="#B4B2A9")
            t.append(f"cpu{cpu:<2} ", style="#5F5E5A")
            t.append_text(bar(pct))
            t.append("\n")
        self.update(t)
        return avg


class CoreMonitor(App):
    TITLE = "M5 core monitor"
    CSS = """
    Screen { layout: vertical; }
    #clusters { height: auto; }
    .cluster { width: 1fr; border: round #5F5E5A; padding: 0 1; height: auto; }
    Sparkline { height: 3; margin: 0 1; }
    #lower { height: 1fr; }
    #procs { width: 3fr; border: round #5F5E5A; }
    #side { width: 2fr; }
    #explain, #power { border: round #5F5E5A; padding: 0 1; height: auto; }
    #explain { min-height: 7; }
    """
    BINDINGS = [
        ("b", "spawn(True)", "3 background loops"),
        ("f", "spawn(False)", "3 normal loops"),
        ("k", "kill_loops", "stop loops"),
        ("q", "quit", "quit"),
    ]

    def __init__(self) -> None:
        super().__init__()
        self.loops: list[subprocess.Popen] = []
        self.hist_p: deque[float] = deque([0.0] * 60, maxlen=60)
        self.hist_e: deque[float] = deque([0.0] * 60, maxlen=60)
        self.rows: dict[str, str] = {}
        self.selected_pid: str | None = None
        self.power = PowerReader() if os.geteuid() == 0 else None

    def compose(self) -> ComposeResult:
        yield Header()
        yield Static(Text.assemble(
            (f" {CHIP}", "bold"),
            f"  ·  {N_PERF} {PERF_NAME.lower()} + {N_EFF} efficiency cores  ·  {MEM_GB} GB unified memory  ·  "
            "1 thread per core (no SMT)", style="#B4B2A9"), id="banner")
        with Horizontal(id="clusters"):
            with Vertical(classes="cluster"):
                yield Cluster(f"{PERF_NAME} cluster", PERF_IDS, PERF_NAME, id="pc")
                yield Sparkline(list(self.hist_p), id="sp")
            with Vertical(classes="cluster"):
                yield Cluster("Efficiency cluster", EFF_IDS, "Eff", id="ec")
                yield Sparkline(list(self.hist_e), id="se")
        with Horizontal(id="lower"):
            yield DataTable(id="procs", cursor_type="row", zebra_stripes=True)
            with Vertical(id="side"):
                yield Static(id="explain")
                yield Static(id="power")
        yield Footer()

    def on_mount(self) -> None:
        t = self.query_one("#procs", DataTable)
        t.border_title = "Busiest processes  (cluster inferred from busiest threads' QoS, not measured)"
        t.add_columns("PID", "Process", "CPU %", "Thread QoS", "Likely cluster")
        self.query_one("#explain", Static).border_title = "Why it runs there"
        self.query_one("#explain", Static).update(
            Text("Move the cursor onto a process to see why macOS schedules it where it does.\n\n"
                 "Press b to start 3 background busy loops and watch only the efficiency bars rise. "
                 "Press f for 3 normal loops: they go to the free cores of the other cluster. k stops them.",
                 style="#B4B2A9"))
        pw = self.query_one("#power", Static)
        pw.border_title = "Clocks and power"
        if self.power:
            self.power.start()
        else:
            pw.update(Text("Not running as root, so clocks and power are hidden.\n"
                           "Run with: sudo .venv/bin/python monitor.py", style="#888780"))
        psutil.cpu_percent(percpu=True)
        self.set_interval(1.0, self.refresh_data)
        self.refresh_data()

    def refresh_data(self) -> None:
        per = psutil.cpu_percent(percpu=True)
        if len(per) >= N_EFF + N_PERF:
            self.hist_p.append(self.query_one("#pc", Cluster).update_load(per))
            self.hist_e.append(self.query_one("#ec", Cluster).update_load(per))
            self.query_one("#sp", Sparkline).data = list(self.hist_p)
            self.query_one("#se", Sparkline).data = list(self.hist_e)
        self.refresh_procs()
        if self.power:
            self.query_one("#power", Static).update(self.power.summary())

    def thread_mix(self, pids: list[str]) -> dict[str, dict[str, float]]:
        """CPU % per QoS band for each process, summed over its threads."""
        mix: dict[str, dict[str, float]] = {}
        try:
            out = subprocess.run(["ps", "-M", "-o", "pid=,pri=,pcpu=", "-p", ",".join(pids)],
                                 capture_output=True, text=True, timeout=3).stdout
        except (OSError, subprocess.TimeoutExpired):
            return mix
        for line in out.splitlines()[1:]:
            # -M prints its default columns first; the -o columns are the last three.
            parts = line.split()
            if len(parts) < 3:
                continue
            try:
                pid, pri, cpu = parts[-3], int(parts[-2].rstrip("T")), float(parts[-1])
            except ValueError:
                continue
            band = qos_band(pri)[0]
            mix.setdefault(pid, {}).setdefault(band, 0.0)
            mix[pid][band] += cpu
        return mix

    def refresh_procs(self) -> None:
        try:
            out = subprocess.run(["ps", "-axo", "pid=,pri=,pcpu=,comm=", "-r"],
                                 capture_output=True, text=True, timeout=3).stdout
        except (OSError, subprocess.TimeoutExpired):
            return
        top = [line.split(None, 3) for line in out.splitlines()[:25]]
        top = [p for p in top if len(p) == 4]
        mix = self.thread_mix([p[0] for p in top])
        table = self.query_one("#procs", DataTable)
        if table.row_count:
            self.selected_pid = table.coordinate_to_cell_key((table.cursor_row, 0)).row_key.value
        table.clear()
        self.rows.clear()
        for pid, pri, cpu, comm in top:
            if pid in self.rows:
                continue
            name = os.path.basename(comm)
            bands = {b: c for b, c in mix.get(pid, {}).items() if c > 0}
            total = sum(bands.values())
            if total >= 0.5:
                band = max(bands, key=bands.get)
                share = ", ".join(f"{b} {c / total * 100:.0f}%" for b, c in
                                  sorted(bands.items(), key=lambda kv: -kv[1]))
                basis = f"Busy threads by QoS: {share}."
            else:
                band = qos_band(int(pri.rstrip("T") or 0))[0]
                basis = f"Idle right now; using the main thread's priority ({pri})."
            label, cluster, why = qos_band({"background": 4, "utility": 20, "default": 31,
                                            "user-initiated": 37, "user-interactive": 47}[band])
            mixed = len([c for c in bands.values() if total and c / total >= 0.2]) > 1
            table.add_row(pid, name[:28], f"{float(cpu):5.1f}",
                          Text(label + (" +mix" if mixed else ""), style=BAND_STYLE[label]),
                          cluster, key=pid)
            self.rows[pid] = f"{name} (pid {pid})\n{basis}\n\n{why}"
        if table.row_count:
            try:
                row = table.get_row_index(self.selected_pid)
            except Exception:
                row = 0
            table.move_cursor(row=row)
        self.show_explain()

    def show_explain(self) -> None:
        table = self.query_one("#procs", DataTable)
        if not table.row_count:
            return
        pid = table.coordinate_to_cell_key((table.cursor_row, 0)).row_key.value
        if pid in self.rows:
            self.query_one("#explain", Static).update(self.rows[pid])

    def on_data_table_row_highlighted(self, event: DataTable.RowHighlighted) -> None:
        self.selected_pid = event.row_key.value
        self.show_explain()

    def action_spawn(self, background: bool) -> None:
        cmd = ["/bin/sh", "-c", "while :; do :; done"]
        if background:
            cmd = ["taskpolicy", "-b"] + cmd
        self.loops += [subprocess.Popen(cmd) for _ in range(3)]
        self.notify(f"Started 3 {'background' if background else 'normal'} busy loops (k to stop)")

    def stop_loops(self) -> None:
        for p in self.loops:
            p.kill()
            p.wait()
        self.loops.clear()

    def action_kill_loops(self) -> None:
        self.stop_loops()
        self.notify("Stopped busy loops")

    def on_unmount(self) -> None:
        self.stop_loops()
        if self.power and self.power.proc:
            self.power.proc.kill()


if __name__ == "__main__":
    CoreMonitor().run()

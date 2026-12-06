import ctypes, json, subprocess, sys, time
L = ctypes.CDLL("/usr/lib/libSystem.dylib")
L.mach_host_self.restype = ctypes.c_uint
L.vm_deallocate.argtypes = [ctypes.c_uint, ctypes.c_size_t, ctypes.c_size_t]
TASK = ctypes.c_uint.in_dll(L, "mach_task_self_").value
def sc(k):
    try: return subprocess.run(["sysctl", "-n", k], capture_output=True, text=True).stdout.strip()
    except Exception: return ""
def ticks():
    n, cnt = ctypes.c_uint(), ctypes.c_uint()
    info = ctypes.POINTER(ctypes.c_uint)()
    L.host_processor_info(L.mach_host_self(), 2, ctypes.byref(n), ctypes.byref(info), ctypes.byref(cnt))
    out = [[info[i * 4 + j] for j in range(4)] for i in range(n.value)]
    L.vm_deallocate(TASK, ctypes.cast(info, ctypes.c_void_p).value, cnt.value * 4)
    return out
def band(p):
    return "bg" if p <= 4 else "ut" if p <= 30 else "df" if p <= 36 else "in" if p <= 46 else "ui"
def procs():
    out = subprocess.run(["ps", "-axo", "pid=,pri=,pcpu=,comm=", "-r"], capture_output=True, text=True).stdout
    top = [l.split(None, 3) for l in out.splitlines()[:25]]
    top = [t for t in top if len(t) == 4]
    mix = {}
    th = subprocess.run(["ps", "-M", "-o", "pid=,pri=,pcpu=", "-p", ",".join(t[0] for t in top)],
                        capture_output=True, text=True).stdout
    for l in th.splitlines()[1:]:
        p = l.split()
        if len(p) < 3: continue
        try: pid, pri, c = p[-3], int(p[-2].rstrip("T")), float(p[-1])
        except ValueError: continue
        d = mix.setdefault(pid, {}); b = band(pri); d[b] = round(d.get(b, 0) + c, 1)
    seen, res = set(), []
    for pid, pri, c, comm in top:
        if pid in seen: continue
        seen.add(pid)
        res.append({"pid": pid, "name": comm.rsplit("/", 1)[-1], "cpu": float(c),
                    "pri": int(pri.rstrip("T") or 0), "mix": mix.get(pid, {})})
    return res
print(json.dumps({"info": {"chip": sc("machdep.cpu.brand_string"), "nperf": int(sc("hw.perflevel0.physicalcpu") or 0),
      "neff": int(sc("hw.perflevel1.physicalcpu") or 0), "perfname": sc("hw.perflevel0.name") or "Performance",
      "mem": round(int(sc("hw.memsize") or 0) / 2**30)}}), flush=True)
prev = ticks()
while True:
    time.sleep(1)
    cur = ticks()
    loads = []
    for a, b in zip(prev, cur):
        d = [(y - x) % 2**32 for x, y in zip(a, b)]
        tot = sum(d)
        loads.append(round(100 * (tot - d[2]) / tot, 1) if tot else 0.0)
    prev = cur
    try: ps = procs()
    except Exception: ps = []
    print(json.dumps({"cpus": loads, "procs": ps}), flush=True)

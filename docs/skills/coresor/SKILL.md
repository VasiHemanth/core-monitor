---
name: coresor
description: Investigate slow builds, local model inference, renders, thermal pressure, or per-process CPU energy and GPU activity on Apple silicon Macs using the Coresor CLI. Compare the same workload before and after a performance change.
---

# Coresor

Use the Coresor CLI to connect a performance symptom to observed process or chip activity. Choose the smallest measurement that answers the question. The examples use Coresor 1.2.0 or later on macOS 14 or later.

## Find the local executable

- Check `uname -s` and, on Darwin, `sysctl -n hw.optional.arm64`. Live readings describe the machine where the shell runs. If the workload is on a different machine, analyze a capture the user provides or explain that live measurements require access to that Mac.
- Use `coresor` if it is on PATH. If the user installed the DMG, try `/Applications/Coresor.app/Contents/MacOS/Coresor` with the same arguments. Check the command's help for available features. [CLI installation and reference](https://github.com/VasiHemanth/coresor#command-line-process-inspector)

## Choose a measurement

| Question | Command |
| --- | --- |
| Is the Mac busy, hot, or under memory pressure? | `coresor status --json` |
| Which running processes are using GPU time? | `coresor top --sort gpu --limit 8 --json` |
| How much CPU energy, GPU time, or memory does a running process use? | `coresor inspect --name Ollama --seconds 5 --json`, or replace `--name Ollama` with `--pid` and a PID from the process list |
| What happens throughout a build, render, or inference run? | `coresor watch --app Ollama --seconds 30 --jsonl`, or use `--pid` to follow a process tree |
| What changed between two workload runs? | `coresor compare before.jsonl after.jsonl --json` |

For CPU usage, footprint, or power rankings, set `top --sort` to `cpu`, `memory`, or `power`. For an ambiguous name, use the candidates to select the intended process. Capture the workload while it is active. Run `watch` with equivalent inputs and sampling windows for both trials, saving each JSONL stream to its own file. Supply `--before-units` and `--after-units` to `compare` when both runs have known work counts and energy per unit is useful.

## Interpret the result

- Treat `null` as unavailable and zero as a measured value. Check process coverage and comparison warnings before drawing a conclusion from totals or differences. Short-lived helpers may disappear between samples.
- CPU energy covers the process CPU counter. GPU time measures driver activity and thermal pressure describes the host. Thread QoS is inferred from base priority.
- Report the sampled target, time window, and the finding that changes the next diagnostic step. If telemetry is inconclusive, identify the missing evidence.

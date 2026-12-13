#!/usr/bin/env python3
"""Project 15 — CDC Toolkit: automated verification.

Proves two things on TWO simulators (Verilator + Icarus):
  1. The correct CDC structures (2-flop, req/ack handshake, Gray-pointer
     async FIFO) transfer data with zero errors under clock jitter and
     per-bit arrival skew.
  2. The broken structures (direct bus crossing, binary-pointer FIFO)
     are CAUGHT: torn values / underflow phantoms are detected and
     counted. The binary FIFO passes SOME seeds — that intermittency is
     exactly why CDC bugs ship to production; the docs discuss it.

Each check prints [PASS]/[FAIL]; the script exits nonzero on any failure.
"""
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RTL = ["rtl/twoflop_sync.sv", "rtl/gray_async_fifo.sv",
       "rtl/broken_binary_fifo.sv", "rtl/req_ack_sync.sv",
       "rtl/broken_direct_bus.sv"]
TB = "tb/tb_cdc.sv"

checks = 0
fails = 0


def check(ok, name):
    global checks, fails
    checks += 1
    if ok:
        print(f"[PASS] {name}")
    else:
        fails += 1
        print(f"[FAIL] {name}")


def run(cmd, **kw):
    return subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True,
                          timeout=600, **kw)


# ---------- 1. lint every RTL file ----------
for f in RTL:
    # req_ack_sync instantiates twoflop_sync — lint it with its child
    cmd = ["verilator", "--lint-only", "-Wno-fatal", "--timing", f]
    if "req_ack" in f:
        cmd.append("rtl/twoflop_sync.sv")
    r = run(cmd)
    check(r.returncode == 0, f"verilator lint {f}")

# ---------- 2. build both simulators ----------
r = run(["verilator", "--binary", "--quiet-build", "-Wno-fatal",
         "--timescale", "1ns/1ps", "-o", "sim_v"] + RTL + [TB])
check(r.returncode == 0 and (ROOT / "obj_dir/sim_v").exists(),
      "verilator build")

r = run(["iverilog", "-g2012", "-o", "sim_iv"] + RTL + [TB])
check(r.returncode == 0, "icarus build")

SIMS = {
    "verilator": [str(ROOT / "obj_dir/sim_v")],
    "icarus": ["vvp", str(ROOT / "sim_iv")],
}

VERDICT = re.compile(r"CDC_RESULT: (PASS|FAIL) mode=(\d+) seed=(\d+) "
                     r"(?:transfers|errors|toggles)=(\d+)")


def run_mode(sim, mode, seed):
    r = run(SIMS[sim] + [f"+MODE={mode}", f"+SEED={seed}"])
    m = VERDICT.search(r.stdout)
    if not m:
        return None, 0, r.stdout[-300:]
    return m.group(1), int(m.group(4)), r.stdout


# ---------- 3. correct structures must PASS ----------
for sim in SIMS:
    v, _, out = run_mode(sim, 0, 7)
    check(v == "PASS", f"{sim}: 2-flop synchronizer clean (200 toggles)")
    v, n, out = run_mode(sim, 1, 7)
    check(v == "PASS" and n == 400,
          f"{sim}: req/ack handshake 400/400 in order, zero errors")
    for seed in (3, 7, 11, 19):
        v, n, out = run_mode(sim, 3, seed)
        check(v == "PASS" and n == 400,
              f"{sim}: gray FIFO seed={seed} 400/400, zero errors")

# ---------- 4. broken structures must be CAUGHT ----------
for sim in SIMS:
    v, n, out = run_mode(sim, 2, 7)
    check(v == "FAIL" and "TORN" in out,
          f"{sim}: direct bus crossing CAUGHT (torn multi-bit samples)")

    # binary-pointer FIFO: must fail on a majority of a fixed 12-seed
    # sweep; the few seeds it passes are the intermittency lesson
    fails_n, passes_n = 0, 0
    for seed in range(1, 13):
        v, n, out = run_mode(sim, 4, seed)
        if v == "FAIL":
            fails_n += 1
        elif v == "PASS":
            passes_n += 1
    check(fails_n >= 8,
          f"{sim}: binary-pointer FIFO CAUGHT on {fails_n}/12 seeds "
          f"(intermittent: passed {passes_n})")

# ---------- 5. simulator agreement ----------
v1, _, _ = run_mode("verilator", 3, 7)
v2, _, _ = run_mode("icarus", 3, 7)
check(v1 == v2 == "PASS", "identical gray-FIFO verdict on both simulators")
v1, _, _ = run_mode("verilator", 4, 7)
v2, _, _ = run_mode("icarus", 4, 7)
check(v1 == v2 == "FAIL", "identical binary-FIFO verdict on both simulators")

print(f"\n{checks - fails}/{checks} checks passed.")
if fails:
    print("SOME CHECKS FAILED")
    sys.exit(1)
print("All Project 15 tests passed.")

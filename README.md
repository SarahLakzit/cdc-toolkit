# CDC Toolkit — clock-domain crossing, proven by breaking it

Every chip has multiple clocks, and every signal that crosses between
them can corrupt data in ways that **pass bench tests and fail in the
field**. CDC is a classic interview topic precisely because most
candidates have never watched one fail.

This repo implements the three standard **correct** structures and two
deliberately **broken** ones, then proves on two independent simulators
(Verilator + Icarus) that the testbench catches the broken ones while
the correct ones stay clean under jittered clocks and per-bit wire skew.

**25/25 automated checks pass** (`make test`).

## The results in one table

| Structure | Verdict | What happened |
|---|---|---|
| 2-flop synchronizer (`rtl/twoflop_sync.sv`) | ✅ PASS | 200 level crossings, 0 errors |
| req/ack handshake (`rtl/req_ack_sync.sv`) | ✅ PASS | 400/400 words, exact order |
| Gray-pointer async FIFO (`rtl/gray_async_fifo.sv`) | ✅ PASS | 400/400 words on **all 12 seeds** |
| direct bus crossing (`rtl/broken_direct_bus.sv`) | ❌ **CAUGHT** | torn multi-bit samples (7→15 …) |
| binary-pointer FIFO (`rtl/broken_binary_fifo.sv`) | ❌ **CAUGHT** | data loss + underflow phantoms on 10/12 seeds |

The broken FIFO passing **2 of 12 seeds** is the point, not a bug in the
test: CDC failures are intermittent by nature. See
[docs/cdc_explained.md](docs/cdc_explained.md).

## How the failure is made visible

`tb/tb_cdc.sv` models the two physical effects that digital simulation
*can* represent honestly:

1. **Jittered asynchronous clocks** — random relative phase, per-cycle
   period wobble.
2. **Per-bit arrival skew** on every crossing bus — each bit arrives
   0/1 cycle apart, re-drawn periodically (routing + clock jitter).

With those, a binary FIFO pointer sampled mid-increment is torn into a
value that never existed, full/empty flags glitch, and the checker
counts every lost, duplicated, and phantom word (including reads #401+
from a 400-word stream — FIFO underflow). Analog metastability itself
cannot be simulated digitally and is **not claimed** — the docs state
exactly what is and isn't proven.

## Reproduce

macOS: `brew install verilator icarus-verilog` · Python 3.10+.

```bash
make test       # 25 checks: lint, both simulators, all modes, 12 seeds
make verilator  # 5 modes on Verilator
make icarus     # 5 modes on Icarus
```

Run one mode by hand:

```bash
verilator --binary --quiet-build -Wno-fatal --timescale 1ns/1ps -o sim_v \
    rtl/*.sv tb/tb_cdc.sv
obj_dir/sim_v +MODE=4 +SEED=7     # broken FIFO: CDC_RESULT: FAIL ...
obj_dir/sim_v +MODE=3 +SEED=7     # Gray FIFO:   CDC_RESULT: PASS ...
```

## Repository layout

```
rtl/twoflop_sync.sv        correct: single-bit level crossing
rtl/req_ack_sync.sv        correct: multi-bit 4-phase handshake
rtl/gray_async_fifo.sv     correct: Cummings-style Gray-pointer FIFO
rtl/broken_direct_bus.sv   broken:  multi-bit bus flopped directly
rtl/broken_binary_fifo.sv  broken:  binary pointers across domains
tb/tb_cdc.sv               one portable TB, 5 modes, jitter + skew
verification/test_p15.py   25 automated checks
docs/cdc_explained.md      the physics, the results, the TB lessons
```

## Honest limitations

- Metastability (the analog 2-flop argument) is documented but **not
  measurable** in digital simulation; no MTBF number is claimed.
- Skew/jitter are TB-injected models — realistic in kind, not measured
  from a specific technology.
- No synthesis, no gate-level netlist, no silicon.

## Family

Projects 1–12 built and verified a full open-source NPU flow
(RTL → verification → layout → proof → generator). Project 13 did
UVM-style class-based verification, Project 14 multi-simulator
portable testbenches. This is Project 15: the CDC chapter — correct
structures proven, broken structures caught, intermittency measured.

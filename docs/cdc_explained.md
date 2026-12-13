# Clock-Domain Crossing, explained by breaking things

A clock-domain crossing (CDC) happens every time a signal produced by
one clock is sampled by a different clock. The two clocks are
asynchronous: their edges drift past each other, so the sampling flip-flop
will, sooner or later, look at the signal **while it is changing**.

## What actually goes wrong in silicon

**Metastability (analog).** A flip-flop that samples a changing input can
balance between 0 and 1 for a while before settling. You cannot
eliminate this; you can only give the signal *time* to settle before
anyone uses it. That is what the second flop in a 2-flop synchronizer
buys: the mean time between failures grows exponentially with the
settling time, so two flops turn "fails every week" into "fails once in
the age of the universe". This is an **analog, statistical** phenomenon
— see "What this simulation can and cannot prove" below.

**Multi-bit incoherency (digital, this repo's focus).** A bus that
changes several bits at once (a binary counter 7→8 flips four bits)
cannot be sampled atomically: routing makes each bit arrive at a
slightly different time, so the receiver latches **some bits old, some
bits new** — a torn value that never existed (7→8 can read as 15 or 0).
No number of per-bit synchronizer flops fixes this; you need a
structural solution:

| Data type | Correct structure |
|---|---|
| single-bit level | 2-flop synchronizer (`twoflop_sync.sv`) |
| single-bit pulse | handshake or toggle synchronizer |
| multi-bit word, occasional | 4-phase req/ack handshake (`req_ack_sync.sv`) |
| multi-bit stream | async FIFO with **Gray-coded** pointers (`gray_async_fifo.sv`) |

Gray code is the trick that makes the FIFO possible: a Gray-coded
pointer changes **exactly one bit** per increment, so a sample taken
mid-transition reads either the old or the new pointer — both valid.
The binary-pointer variant (`broken_binary_fifo.sv`) samples torn
pointers, which corrupt the full/empty flags; the empty-side failure is
the dangerous one (see below).

## The experiment this repo runs

`tb/tb_cdc.sv` drives every structure with two jittered asynchronous
clocks (random relative phase, per-cycle period wobble) and **per-bit
arrival skew** on every crossing bus, re-drawn periodically to model
arrival-time jitter. 400 words per run, seeds 1–12, on two independent
simulators.

Observed results (identical verdicts on Verilator 5.054 and Icarus 13.0):

| Structure | Verdict | Errors observed |
|---|---|---|
| 2-flop sync | PASS, 200 toggles | 0 |
| req/ack handshake | PASS, 400/400 in order | 0 |
| Gray-pointer FIFO | PASS, 400/400, **all 12 seeds** | 0 |
| direct bus crossing | **CAUGHT** | torn samples (7→15 etc.) |
| binary-pointer FIFO | **CAUGHT on 10/12 seeds** | data loss + underflow phantoms |

## The most important lesson: intermittency

The broken FIFO **passes 2 of 12 seeds**. That is not the testbench
being flaky — it is the defining property of CDC bugs: they need the
clock phase, the pointer value, and the bit-skew to align. On your bench
the chip passes all day; in the customer's machine it corrupts data once
an hour. This is why CDC review is a standard gate in chip sign-off, and
why interviewers ask about it.

Also worth knowing where the binary FIFO actually breaks: the
full-flag side is naturally *conservative* (pointer sync lag can only
make the FIFO look fuller than it is), but the empty-flag side can
authorise a read from an **empty** FIFO — the testbench catches the
phantom words this produces (reads #401+ after only 400 words were
written, returning stale data one depth behind).

## What this simulation can and cannot prove

CAN (and does): multi-bit coherency, protocol correctness, loss /
duplication / phantom detection, flag correctness under skew and jitter.

CANNOT: analog metastability. A digital simulator has no concept of a
voltage between 0 and 1, so the classic "2-flop vs 1-flop" metastability
argument cannot be demonstrated this way — it is a physics argument
(MTBF), documented here but not claimed as measured. Anyone who shows
you a digital simulation "proving" a 1-flop synchronizer fails is
showing you a model of their own assumptions, not silicon.

## Testbench engineering notes (the part that transfers to real work)

Getting trustworthy pass/fail out of two asynchronous clocks required
three disciplines, each learned from a real failure during development:

1. **Acceptance-aligned checking.** Testbench and DUT sample the same
   pre-edge values, so requests are combinational wires and every
   transfer the TB counts is exactly the transfer the DUT performs. An
   earlier registered-request version miscounted by one cycle and
   "found bugs" in the correct FIFO — the failure was in the TB.
2. **NBA-consistent resync.** After a detected mismatch the checker
   resynchronizes its expectation with a *single* nonblocking
   assignment (`expected <= rd_s + 1`); two NBAs to the same variable
   silently discard the first.
3. **Registered FIFO flags.** Computing `full` combinationally from
   `wbin_next` while `wbin_next` depends on `full` is a combinational
   loop — Verilator aborts with DIDNOTCONVERGE. Industry-style
   (Cummings) FIFOs register full/empty; this repo's FIFOs do too.

## References

- Clifford Cummings, *"Clock Domain Crossing (CDC) Design & Verification
  Techniques Using SystemVerilog"* (SNUG 2008) — the canonical paper.
- Cummings, *"Simulation and Synthesis Techniques for Asynchronous FIFO
  Design"* (SNUG 2002) — the Gray-pointer FIFO this repo follows.

# APB Register Block and SRAM Controller: Verification Project

[![Simulation](https://github.com/avanikumar/apb-uvm-verification/actions/workflows/sim.yml/badge.svg)](https://github.com/avanikumar/apb-uvm-verification/actions/workflows/sim.yml)

An AMBA APB3 slave (control/status registers plus a 1024 x 32 SRAM controller) built as a **design-verification project**. The design is deliberately small. The focus is how it is verified: a written specification, a directed testbench, a constrained-random testbench with an independent reference model, bug injection to measure the testbenches themselves, and gate-level checks. Everything runs automatically in CI on every push.

> **Status:** work in progress. Items under *Verification so far* run and pass in CI. Items under *Planned* do not exist yet and are not claimed anywhere in this repository.

## Results at a glance

| Check | Result |
|---|---|
| Directed testbench | Passes, with self-checking on every register and corner case |
| Constrained-random regression | 200 seeds x 3000 transfers = 600,000 APB transfers, all passing against the reference model |
| Bug injection, directed testbench | 22 of 22 injected bugs detected |
| Bug injection, random testbench | 22 of 22 injected bugs detected |
| Gate-level simulation | Both testbenches pass on the Yosys gate netlist of the register block |
| Gate fault injection | Every single-gate substitution in the netlist is detected (about 200) |
| Formal properties | Rules that depend only on state and inputs are proven for every state and input; timing rules are checked exhaustively up to 25 cycles from reset |
| Bug injection, formal properties alone | 18 of 22 injected bugs detected |

## Design

| File | Description |
|---|---|
| `rtl/apb_regs.sv` | APB3 register block with write-1-to-clear status bits and PSLVERR on illegal accesses |
| `rtl/sram_ctrl.sv` | 1024 x 32 memory with a fixed 3-cycle operation latency and BUSY/DONE handshake |
| `rtl/apb_top.sv` | Top level connecting the two |

**Register map** (the full rules are in [`docs/spec.md`](docs/spec.md)):

| Offset | Name | Access | Fields |
|---|---|---|---|
| 0x00 | CTRL | RW | bit 0 EN, bit 1 START (write 1, self-clearing, reads 0), bit 2 WR |
| 0x04 | STATUS | RO / W1C | bit 0 BUSY (RO), bit 1 DONE (W1C), bit 2 ERR (W1C) |
| 0x08 | ADDR | RW | bits [9:0] memory address, upper bits read 0 |
| 0x0C | WDATA | RW | write data |
| 0x10 | RDATA | RO | data read from memory |
| 0x14 | ID | RO | 0xAB1E0001 |

Key behaviour: PREADY is always 1; PSLVERR is signalled for offsets above 0x14 and for writes to RDATA or ID; START with EN=0 or BUSY=1 sets ERR and starts nothing; BUSY lasts exactly 3 cycles.

## Verification so far

1. **Directed self-checking testbench** (`tb/apb_tb.sv`). Reset values, read/write of every register, exact BUSY duration, START refused when EN=0 or BUSY=1, writes ignored while BUSY, write-1-to-clear behaviour, DONE set winning over a same-cycle clear, PSLVERR and zero read data on illegal or aliased addresses, 60 random write operations read back twice against a software model, and reset in the middle of an operation.

2. **Constrained-random testbench with a reference model** (`tb/apb_rand_tb.sv`). Weighted random APB traffic with asynchronous reset pulses and START bursts. A cycle-accurate reference model, written from the specification rather than the RTL, predicts PREADY, PSLVERR and PRDATA on every transfer. Outputs are also checked for X. Runs are repeatable by seed (`+seed=N`), and `scripts/run_random.py` runs many seeds.

3. **Bug injection** (`scripts/break_apb.sh`). The RTL is broken in 22 different ways, one at a time, and each testbench must fail every time. Both the directed and the random testbench detect all 22.

4. **Gate-level checks** (`scripts/gls.py`). The register block is synthesised with Yosys to generic gates; the SRAM controller stays behavioural, as a memory macro would. The script checks that synthesis infers no latches, re-runs both testbenches on the netlist, and then runs **gate fault injection**: each two-input gate is replaced by a different gate type, one at a time, and the testbenches must fail.

5. **Formal properties** (`formal/apb_formal.sv`, `scripts/formal.sh`). Specification rules written as assertions and checked with the SAT engine built into Yosys, with the SRAM array abstracted away. Rules that depend only on the current state and inputs (PREADY, PSLVERR, PRDATA for every register, illegal addresses, no START while BUSY) are **proven for every state and every input**. Rules over time (BUSY lasts exactly three cycles, START leads to BUSY, ADDR/WDATA/WR frozen while BUSY, EN/DONE/ERR behaviour against a small shadow model) are checked **exhaustively over all input sequences up to 25 cycles from reset**. `scripts/break_formal.sh` runs the same 22 injected bugs against the formal properties alone and detects **18 of 22**. The four it does not detect (read data taken from the wrong source, a write to the wrong word, a memory write during a read operation, RDATA not being reset) involve the data stored in or read from the memory, which the formal setup deliberately abstracts; the simulation testbenches cover them.

6. **Continuous integration** (`.github/workflows/sim.yml`). Every step above runs on each push in GitHub Actions.

## What the verification found in my own testbenches

Bug injection exposed gaps in my first directed testbench. Six injected bugs initially went undetected, because the testbench never checked that:

- the BUSY bit reads 1 right after START
- DONE set and cleared in the same cycle behaves correctly
- START written together with EN behaves correctly
- ERR can be cleared alone, leaving DONE set
- high addresses alias onto lower registers
- a read operation does not overwrite memory (invisible when each address is read only once)

A test was added for each. Gate fault injection then found one more hole: a gate in the read-select logic could be swapped without any test failing, because nothing checked that PRDATA stays 0 outside a read transfer. That check is now part of the random testbench and is rule 11 of the specification.

Two further candidate bugs are not counted: they have no observable effect on the design's behaviour, because both the register block and the SRAM controller already refuse a second START while busy.

## How to run

Requires Icarus Verilog 12 and Python 3. The gate-level and formal steps also need Yosys.

    mkdir -p sim

    # directed testbench (prints ALL TESTS PASSED)
    iverilog -g2012 -o sim/apb_tb.vvp rtl/*.sv tb/apb_tb.sv && vvp sim/apb_tb.vvp

    # constrained-random regression (200 seeds)
    python3 scripts/run_random.py --seeds 200

    # bug injection
    bash scripts/break_apb.sh directed
    bash scripts/break_apb.sh random

    # synthesis, gate-level simulation and gate fault injection
    python3 scripts/gls.py

    # formal properties, and bug injection against the formal properties alone
    bash scripts/formal.sh
    bash scripts/break_formal.sh

## Repository layout

    rtl/        design sources
    tb/         directed and constrained-random testbenches
    formal/     formal property wrapper
    scripts/    bug injection, random regression runner, gate-level and formal checks
    docs/       specification (register map and behaviour rules)
    .github/    CI workflow

## Planned (not yet implemented)

Nothing below exists in this repository yet. It will be added, and results reported, only once it runs and passes.

- Concurrent SystemVerilog assertions (SVA) and unbounded formal proofs of the timing rules, which need SymbiYosys or a commercial formal tool
- A Python register-spec generator
- A UVM environment with functional and code coverage

## Limitations

- Simulated with Icarus Verilog only; no commercial simulator.
- The testbenches zero-initialise the memory through a backdoor, because the memory has no reset.
- No code or functional coverage is measured yet, so "all bugs detected" is evidence about the injected bugs only, not a coverage claim.
- Gate-level simulation is zero-delay and functional: no timing, no place-and-route, no FPGA run. The SRAM controller is not synthesised.
- The formal timing rules are bounded to 25 cycles from reset, not unbounded proofs, and the formal setup abstracts the memory contents.
- PREADY is always 1 (no wait states); APB3 only, no PSTRB.
- The testbenches are plain SystemVerilog, not UVM.

## Author

Avani Kumar, B.Tech Electronics and Communication Engineering, Gujarat Technological University.

## License

MIT

#!/usr/bin/env bash
# Formal checks with Yosys' built-in SAT engine (no extra tools needed).
#   1. State-independent properties: proven for EVERY state and input (single-step SAT proof).
#   2. Temporal properties: exhaustive over all input sequences up to DEPTH clock cycles
#      starting from reset (bounded model checking).
# Usage: bash scripts/formal.sh [rtl_dir]      (default rtl)
RTL=${1:-rtl}
DEPTH=${DEPTH:-25}
mkdir -p sim

prep() {   # $1 = extra define
  echo "read_verilog -sv -formal $1 $RTL/apb_regs.sv $RTL/sram_ctrl.sv formal/apb_formal.sv;" \
       "hierarchy -top apb_formal; proc; flatten; opt_clean;" \
       "delete t:\$mem*; memory_collect; delete t:\$mem*; opt_clean;" \
       "setundef -anyseq; async2sync; dffunmap; opt_clean"
}

echo "== Unbounded proof of state-independent properties"
if yosys -p "$(prep ''); sat -verify -prove-asserts -seq 1" > sim/formal_comb.log 2>&1 \
   && grep -q "SUCCESS" sim/formal_comb.log; then
  echo "PROVED for all states and inputs"
else
  echo "FAILED (see sim/formal_comb.log)"; exit 1
fi

echo "== Bounded model checking of temporal properties, $DEPTH cycles from reset"
if yosys -p "$(prep '-DTEMPORAL'); sat -verify -prove-asserts -seq $DEPTH -set-init-zero -set-at 1 presetn 0" \
   > sim/formal_bmc.log 2>&1 && grep -q "SUCCESS" sim/formal_bmc.log; then
  echo "NO COUNTEREXAMPLE in any input sequence up to $DEPTH cycles"
else
  echo "FAILED (see sim/formal_bmc.log)"; exit 1
fi
echo "FORMAL CHECKS PASSED"

#!/usr/bin/env python3
"""Synthesis and gate-level checks for the APB register block.

Steps (all run by default):
  1. synthesise rtl/apb_regs.sv with Yosys to a netlist of generic gates (sim/apb_regs_gl.v)
  2. run the directed testbench on the netlist
  3. run the random testbench on the netlist for several seeds
  4. gate fault injection: replace each combinational gate by a different gate type, one at a
     time; the testbenches must fail for every one

The SRAM controller stays behavioural, as a memory macro would. Needs yosys and iverilog.
Usage: python3 scripts/gls.py [--seeds 50]
"""
import argparse
import os
import re
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SIM = os.path.join(ROOT, "sim")
NETLIST = os.path.join(SIM, "apb_regs_gl.v")
GATE_SWAP = {"AND": "OR", "OR": "AND", "NAND": "NOR", "NOR": "NAND",
             "ANDNOT": "ORNOT", "ORNOT": "ANDNOT", "XOR": "XNOR", "XNOR": "XOR"}


def simcells():
    y = shutil.which("yosys")
    cands = ["/usr/share/yosys/simcells.v", "/usr/local/share/yosys/simcells.v"]
    if y:
        base = os.path.dirname(os.path.dirname(os.path.realpath(y)))
        cands.insert(0, os.path.join(base, "share", "yosys", "simcells.v"))
    for c in cands:
        if os.path.exists(c):
            return c
    sys.exit("cannot find yosys simcells.v")


def synth():
    os.makedirs(SIM, exist_ok=True)
    log = os.path.join(SIM, "synth.log")
    rel = lambda path: os.path.relpath(path, ROOT)      # yosys runs with cwd=ROOT
    # Written to a script file: newer Yosys versions split a -p string at the commas in "abc -g".
    script = os.path.join(SIM, "synth.ys")
    with open(script, "w") as f:
        f.write("read_verilog -sv rtl/apb_regs.sv\n"
                "synth -top apb_regs -flatten\n"
                "abc -g AND,NAND,OR,NOR,XOR,XNOR,ANDNOT,ORNOT,MUX\n"
                "opt_clean\n"
                "check -assert\n"
                "stat\n"
                "write_verilog -noattr -noexpr " + rel(NETLIST) + "\n")
    r = subprocess.run(["yosys", "-q", "-l", rel(log), "-s", rel(script)], cwd=ROOT,
                       capture_output=True, text=True)
    if r.returncode != 0:
        print(r.stdout + r.stderr)
        return False
    text = open(log).read()
    final = text.split("Printing statistics.")[-1]      # statistics of the final netlist
    cells = re.findall(r"Number of cells:\s+(\d+)", final)
    ffs = sum(int(n) for n in re.findall(r"\$_DFF\w*_\s+(\d+)", final))
    print("synthesis ok: %s gates and flip-flops, %d of them flip-flops" %
          (cells[-1] if cells else "?", ffs))
    if "Latch inferred" in text or "DLATCH_" in final:
        print("FAIL: latches inferred")
        return False
    return True


def build_and_run(tb, netlist, args, tag):
    out = os.path.join(SIM, "gls_%s_%d.vvp" % (tag, os.getpid()))
    files = [netlist, simcells(), os.path.join(ROOT, "rtl", "sram_ctrl.sv"),
             os.path.join(ROOT, "rtl", "apb_top.sv"), os.path.join(ROOT, "tb", tb)]
    c = subprocess.run(["iverilog", "-g2012", "-o", out] + files, capture_output=True, text=True)
    if c.returncode != 0:
        return None
    try:
        r = subprocess.run(["vvp", out] + args, capture_output=True, text=True, timeout=300)
    finally:
        os.remove(out)
    return r.stdout


def passed(text):
    return text is not None and ("ALL TESTS PASSED" in text or "RESULT: PASS" in text)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seeds", type=int, default=50)
    args = ap.parse_args()

    if not synth():
        return 1

    ok = passed(build_and_run("apb_tb.sv", NETLIST, [], "d"))
    print("gate-level directed testbench: %s" % ("PASS" if ok else "FAIL"))
    if not ok:
        return 1

    n_pass = 0
    for seed in range(1, args.seeds + 1):
        if passed(build_and_run("apb_rand_tb.sv", NETLIST, ["+seed=%d" % seed], "r")):
            n_pass += 1
    print("gate-level random testbench: %d of %d seeds pass" % (n_pass, args.seeds))
    if n_pass != args.seeds:
        return 1

    net = open(NETLIST).read()
    pat = re.compile(r"\\\$_(AND|OR|NAND|NOR|ANDNOT|ORNOT|XOR|XNOR)_(\s+_\d+_ \()")
    gates = list(pat.finditer(net))
    caught = 0
    survivors = []
    for m in gates:
        mutated = net[:m.start()] + "\\$_" + GATE_SWAP[m.group(1)] + "_" + m.group(2) + net[m.end():]
        mpath = os.path.join(SIM, "gl_mutant_%d.v" % os.getpid())
        open(mpath, "w").write(mutated)
        d = build_and_run("apb_tb.sv", mpath, [], "m")
        if passed(d):
            r = build_and_run("apb_rand_tb.sv", mpath, ["+seed=1"], "m")
            if passed(r):
                survivors.append(m.group(2).split()[0])
                continue
        caught += 1
        os.remove(mpath)
    if os.path.exists(os.path.join(SIM, "gl_mutant_%d.v" % os.getpid())):
        os.remove(os.path.join(SIM, "gl_mutant_%d.v" % os.getpid()))
    print("gate fault injection: %d of %d gate substitutions detected" % (caught, len(gates)))
    if survivors:
        print("SURVIVORS: " + ", ".join(survivors))
        return 1
    print("GATE-LEVEL CHECKS PASSED")
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Does the core decode every one of the 2^32 instruction words correctly?

The decoder is combinational and its only input is the instruction, so all of them can be tried: legal or illegal,
exception and cause, MRET. Tests with chosen encodings always leave some out, for example CSR numbers next to a real one.

The decoder is a part of cpu.v and not a module. This script copies the lines between two comments of cpu.v into a module,
puts 128 of them side by side, one per opcode, and builds that with decode_check.cpp, which has the expected answers.

It checks what the decoder says, not what the core does with it: that is the job of Test 47 in tb_cpu.v.

--mutants: also on every mutant in dv/mutation/mutants.py that changes these lines.
"""

import argparse
import os
import re
import shutil
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "dv" / "mutation"))
import run_mutants as rm  # noqa: E402
from mutants import MUTANTS, NOT_ALONE, ONLY_DECODE  # noqa: E402

WORK = ROOT / "build" / "decode"
FIRST, LAST = "    // Instruction decode\n", "    // Immediate generation"

WRAPPER = """module decoder (
    input  logic [31:0] if_id_instruction,
    output logic        illegal, exception, is_mret,
    output logic  [3:0] cause
);
{opcodes}
    logic [6:0] opcode, funct7;
    logic [4:0] rd_addr, rs1_addr, rs2_addr;
    logic [2:0] funct3;
    logic       uses_rs1, uses_rs2, is_csr, is_ecall, is_ebreak;

{body}
endmodule

module decode_all (
    input  logic [24:0]       high,
    output logic [127:0]      illegal, exception, is_mret,
    output logic [127:0][3:0] cause
);
    for (genvar i = 0; i < 128; i++) begin : g
        decoder d (.if_id_instruction({{high, 7'(i)}}), .illegal(illegal[i]), .exception(exception[i]),
                   .is_mret(is_mret[i]), .cause(cause[i]));
    end
endmodule
"""


def decoder_module(rtl_dir):
    text = (rtl_dir / "cpu.v").read_text()
    if text.count(FIRST) != 1 or text.count(LAST) != 1:
        raise ValueError(f"cpu.v: the comments {FIRST.strip()!r} and {LAST.strip()!r} must occur once each")
    body = text[text.index(FIRST):text.index(LAST)]
    opcodes = "\n".join(re.findall(r"^ *parameter OPCODE_.*", text, re.M))
    return WRAPPER.format(opcodes=opcodes, body=body)


class BuildError(Exception):
    pass


def check(work, module, *options):
    """Returns (everything right, output of the check)"""
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    (work / "decode_all.sv").write_text(module)
    build = subprocess.run(["verilator", "--cc", "--exe", "--build", "-O3", "-Wno-lint", "-CFLAGS", "-O3 -std=c++17",
                            "--top-module", "decode_all", "-Mdir", str(work / "obj"), "-o", "check",
                            str(work / "decode_all.sv"), str(ROOT / "dv" / "decode" / "decode_check.cpp")],
                           capture_output=True, text=True)
    if build.returncode:
        raise BuildError(f"verilator failed:\n{build.stdout}{build.stderr}")
    p = subprocess.run([work / "obj" / "check", *options], capture_output=True, text=True)
    if "instruction words checked" not in p.stdout:
        raise ValueError(f"the check stopped early, exit code {p.returncode}:\n{p.stdout}{p.stderr}")
    return p.returncode == 0, p.stdout.strip()


def run_mutants(original, jobs):
    rm.check_list(MUTANTS)

    def run_one(m):
        """None: does not change the decoder"""
        work = WORK / m["id"]
        shutil.rmtree(work, ignore_errors=True)
        work.mkdir(parents=True)
        try:
            shutil.copytree(ROOT / "rtl", work / "rtl")
            rm.apply_edits(work, m["edits"])
            module = decoder_module(work / "rtl")
            return None if module == original else check(work, module, "1", "stop")
        except BuildError as e:
            # NOT_ALONE: expected
            return (True, "") if m.get("misses", {}).get("decode") == NOT_ALONE else (False, f"ERROR: {e}")
        except (ValueError, OSError) as e:
            return False, f"ERROR: {e}"
        finally:
            shutil.rmtree(work, ignore_errors=True)

    with ThreadPoolExecutor(max_workers=jobs) as pool:
        outcomes = list(pool.map(run_one, MUTANTS))

    count, tried, bad = 0, 0, []
    for m, outcome in zip(MUTANTS, outcomes):
        reason = m.get("misses", {}).get("decode")
        if outcome is None:
            if reason or m.get("note") == ONLY_DECODE:
                bad.append(m["id"])
                print(f"{m['id']:<28}does not change the decoder, but mutants.py says that it does")
            continue
        passed, text = outcome
        found = not passed and not text.startswith("ERROR")
        tried, count = tried + 1, count + found
        if passed:
            text = f"NOT FOUND: {reason or m['desc']}"
        if found == bool(reason) or text.startswith("ERROR"):
            bad.append(m["id"])
        print(f"{m['id']:<28}{text.splitlines()[0]}")
    print(f"\n{count}/{tried} mutants of the decoder found")
    if bad:
        print(f"not as listed in mutants.py: {', '.join(bad)}")
    return not bad


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--mutants", action="store_true", help="also check the mutants that change the decoder")
    ap.add_argument("-j", "--jobs", type=int, default=os.cpu_count() or 1)
    args = ap.parse_args()
    try:
        original = decoder_module(ROOT / "rtl")
        ok, text = check(WORK / "original", original, str(args.jobs))
    except (ValueError, BuildError) as e:
        sys.exit(str(e))
    print(text)
    if ok and args.mutants:
        ok = run_mutants(original, args.jobs)
    sys.exit(not ok)


if __name__ == "__main__":
    main()

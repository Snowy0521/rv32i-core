"""Which mutants does a comparison with Spike find? Shared by dv/arch_test and dv/random (--mutants).

run_mutants.py asks the same about the directed testbenches. The mutant list is the same.
"""

import shutil
from concurrent.futures import ThreadPoolExecutor

import cosim
import run_mutants as rm
from mutants import MUTANTS


def run(suite, name, find, work_dir, mem_addr_bits, jobs, sim_name):
    """Build the core with each mutant and call find(sim, work), which runs the programs and yields
    where each one goes wrong. Prints the table.

    suite: key in the `misses` field of a mutant. name: what the programs are called in the summary.
    sim_name: tb_firmware.vvp or tb_firmware.sva, see cosim.build_tb. With assertions, a mutant with an `sva` field must be
    caught by that assertion.
    Returns True if exactly the mutants with a known reason are missed.
    """
    rm.check_list(MUTANTS)

    def must_fire(m):
        return sim_name.endswith(".sva") and "sva" in m

    def run_one(m):
        work = work_dir / m["id"]
        if work.exists():
            shutil.rmtree(work)
        work.mkdir(parents=True)
        shutil.copytree(cosim.ROOT / "rtl", work / "rtl")
        try:
            rm.apply_edits(work, m["edits"])
            cosim.build_tb(work / sim_name, mem_addr_bits, work / "rtl")
            found = None
            for where in find(work / sim_name, work):
                found = found or where
                # An assertion may need another program: a wrong address can stop the simulation one cycle before it
                if not must_fire(m):
                    break
            return found, None
        except cosim.AssertionFired as e:
            return str(e), None
        except (cosim.RunError, ValueError, OSError) as e:
            return None, str(e)

    with ThreadPoolExecutor(max_workers=jobs) as pool:
        outcomes = list(pool.map(run_one, MUTANTS))

    print(f"\n{'mutant':<28}found by")
    count, errors, unexplained, stale, silent = 0, [], [], [], []
    for m, (found, error) in zip(MUTANTS, outcomes):
        reason = m.get("misses", {}).get(suite) or (m["note"] if m["expect"] == "survives" else None)
        if must_fire(m):
            reason = None  # `misses` is about the comparison with Spike; an assertion also sees time (m37)
        if error:
            errors.append(m["id"])
            text = f"ERROR: {error}"
        elif found:
            count += 1
            text = found
            if reason:
                stale.append(m["id"])
        else:
            text = f"NOT FOUND: {reason or m['desc']}"
            if not reason:
                unexplained.append(m["id"])
        if must_fire(m) and not any(f"assertion {a}:" in text for a in m["sva"].split()):
            silent.append(m["id"])
        print(f"{m['id']:<28}{text}")

    print(f"\n{count}/{len(MUTANTS)} mutants found by {name}")
    for ids, what in ((errors, "not run because of an error"),
                      (unexplained, "missed without a reason in mutants.py"),
                      (stale, "found, but listed as missed in mutants.py"),
                      (silent, "not caught by the assertion named in mutants.py")):
        if ids:
            print(f"{what}: {', '.join(ids)}")
    return not (errors or unexplained or stale or silent)

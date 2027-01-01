"""Do the assertions catch the mutants they were written for? Used by dv/random (--mutants), which is `make sva-mutants`.

A mutant without an `sva` field must be found too, by the comparison with Spike or by any assertion.
"""

import shutil
from concurrent.futures import ThreadPoolExecutor

import cosim
import run_mutants as rm
from mutants import MUTANTS


def run(name, find, work_dir, mem_addr_bits, jobs, sim_name):
    """Build the core with each mutant and call find(sim, work), which runs the programs and yields
    where each one goes wrong. Prints the table.

    name: what the programs are called in the summary.
    sim_name: the simulation with the assertions, see cosim.build_tb. A mutant with an `sva` field must be caught by
    that assertion.
    Returns True if exactly the mutants with a known reason are missed.
    """
    rm.check_list(MUTANTS)

    def must_fire(m):
        return "sva" in m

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
        reason = m["note"] if m["expect"] == "survives" else None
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
        if must_fire(m) and not f"assertion {m['sva']}:" in text:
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

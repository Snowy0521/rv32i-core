# Verification plan

What has to be verified on this core, how it is checked, and what shows that the tests really got there. The last column is the state at the moment, gaps included.

## How to read it

**Checked by** names what decides pass or fail:

- *Test n*: a directed test in [`tb_cpu.v`](../dv/tb/tb_cpu.v), with expected values worked out by hand from the ISA manual.
- *Spike*: every retired instruction (PC, encoding, register write, memory address, store data) is compared with Spike, in `make compare`, `make arch-test` and `make random`. arch-test also compares the signature, and random the final memory.
- `a_...`: an assertion in [`cpu_sva.sv`](../dv/sva/cpu_sva.sv).

**Coverage** names the bins in [`cpu_cov.sv`](../dv/cov/cpu_cov.sv) that show the situation occurred.

**Mutants** are the injected bugs in [`mutants.py`](../dv/mutation/mutants.py) that show the check works. `make mutate` fails if one is no longer caught.

| Status | Meaning |
|---|---|
| Closed | Checked, the mutants are caught, all listed bins are hit |
| No bin | Checked and the mutants are caught, but coverage does not measure whether the situation occurs |
| Open | Something is missing, see the row |
| Not supported | The core does not implement it |
| Planned | Written down before the RTL. Neither the feature nor its checks exist yet |

## Done when

`make check` and `make sva-mutants` pass. That means:

- all directed tests, arch-test and random programs pass, with no assertion failure
- every mutant is caught by the directed check written for it, or is listed with a reason why it survives
- every assertion still catches its mutants (`make sva-mutants`; `make check` alone would not notice an assertion that no longer works)
- every bin is hit, and each suite hits all its bins except those listed with a reason in [`report.py`](../dv/cov/report.py)

In addition, no row below is *No bin* or *Open* without a decision to leave it so.

## Pipeline: forwarding

| ID | Feature | Checked by | Coverage | Mutants | Status |
|---|---|---|---|---|---|
| FWD-1 | rs1, rs2 and store data are forwarded from EX/MEM and MEM/WB | Tests 2, 3, 11, 12; Spike | `cg_forward`; `cg_depend`: `alu_1`, `alu_2`, `load_2` | m3, m18, m21a, m21b | Closed |
| FWD-2 | If both stages write the register, the newer value (EX/MEM) wins | Test 16; Spike | `cg_priority` | m15, m16 | Closed |
| FWD-3 | Both operands can be forwarded in the same cycle | Test 26; Spike | `cg_forward`: `rs1_x_rs2` | m51 | Closed |
| FWD-4 | x0 is never forwarded and always reads 0 | Test 14; `a_x0_rs1`, `a_x0_rs2`; Spike | `cg_x0` | m4, m7, m8, m9 | Closed |
| FWD-5 | A register written in WB can be read in ID in the same cycle | `tb_register_file`; Spike | `cg_depend`: `alu_3`, `load_3`, `link_3` | m1 | Closed |

## Pipeline: load-use stall

| ID | Feature | Checked by | Coverage | Mutants | Status |
|---|---|---|---|---|---|
| HAZ-1 | An instruction that reads a loaded register right behind the load waits, whatever it uses the value for | Tests 4, 10, 29; `a_load_use`; Spike | `cg_depend`: `load_stall` | m14, m55, m56, m57, m58 | Closed |
| HAZ-2 | During the stall PC and IF/ID hold, and EX gets a bubble | `a_stall_holds`; Spike | `cg_control`: `stall` | m44, m45, m59 | Closed |
| HAZ-3 | No stall if the loaded register is not really read (unused field, x0). Only costs a cycle, so Spike cannot see it | Test 23; `a_stall_needed` | `cg_no_stall` | m37, m62, m63 | Closed |
| HAZ-4 | Stall and taken branch in the same cycle: the flush wins | Test 25; `a_branch_flushes`; Spike | `cg_control`: `stall_branch` | m42, m43 | Closed |

m20 (stall condition without `id_ex_valid`) survives: it does not change the behavior of the core.

## Pipeline: flush

| ID | Feature | Checked by | Coverage | Mutants | Status |
|---|---|---|---|---|---|
| FLU-1 | A taken branch removes the three instructions behind it, whatever they are | Tests 7, 31; `a_branch_flushes`; Spike | `cg_flush`: `branch_1` to `branch_3` | m17, m46, m47, m60 | Closed |
| FLU-2 | A jump removes the two instructions behind it, but not itself | Tests 8, 31; `a_jump_flushes`; Spike | `cg_flush`: `jump_1`, `jump_2` | m19, m48, m49, m50, m61 | Closed |
| FLU-3 | Taken branch in MEM and jump in EX in the same cycle: the branch wins, the jump does not write rd | Tests 13, 22; Spike | `cg_control`: `branch_jump` | m2, m36 | Closed |
| FLU-4 | A store on the wrong path does not write memory. It does not retire, so the trace cannot show it | Tests 20, 24; final memory against Spike; `a_store_retires` | `cg_flush`: `store` | m39, m40, m41 | Closed |

## Pipeline: cycles

A core that is too slow gives the right results, so Spike cannot see it.

| ID | Feature | Checked by | Coverage | Mutants | Status |
|---|---|---|---|---|---|
| PERF-1 | A taken branch loses 3 cycles, a jump 2, not more (FLU-1 and FLU-2: not fewer) | Test 32; `a_redirect_cost` | `cg_control`: `branch`, `jump` | m64 | Closed |
| PERF-2 | Nothing else loses a cycle, except a load-use stall (HAZ-1, HAZ-3). A forwarded result never waits | Test 32; `a_bubble_reason` | `cg_depend`: `alu_1`, `alu_2` | m65 | Closed |

## Instructions

| ID | Feature | Checked by | Coverage | Mutants | Status |
|---|---|---|---|---|---|
| ALU-1 | Arithmetic, logic, shifts, compares | `tb_alu`; Tests 1, 9, 19, 20, 28; Spike | `cg_instruction`: each executed. Operand values (sign, shift amount 0 and 31) are not measured | m5, m24, m25, m26, m30, m53 | No bin |
| ALU-2 | Immediates: sign extension (I-type), LUI, AUIPC. Load and store offsets are in LS-3 | Tests 15, 17, 18; Spike | `cg_instruction`: each executed. The sign of the immediate is not measured | m22, m23 | No bin |
| BR-1 | The six branch conditions: less, equal, greater, and signed against unsigned | Tests 6, 7, 20, 27; Spike | `cg_branch` | m27, m28, m29, m31, m32, m52 | Closed |
| JMP-1 | Branch and JAL targets, forward and backward, near and 2 KB away or more | Tests 7, 8, 35 (forward only); Spike. Only Test 35 and arch-test have far targets | none for direction and distance | m12, m13, m68, m69 | No bin |
| JMP-2 | JALR clears bit 0 of the target | Test 12; Spike | `cg_jalr` | m11 | Closed |
| JMP-3 | JAL and JALR write PC + 4, usable by the first instruction at the target. Also if JALR has rd = rs1 | Tests 8, 12, 30, 34; `a_jump_flushes`; Spike | `cg_depend`: `link_3`; none for rd = rs1 | m50, m70 | No bin |
| LS-1 | LB, LBU, LH, LHU pick the right bytes and extend them | Test 21; Spike | none for the byte position and the sign | m33, m38 | No bin |
| LS-2 | SB, SH change only the addressed bytes | Test 21; `tb_memory`; arch-test signature; final memory | none for the byte position | m6, m34, m35 | No bin |
| LS-3 | LW, SW; the address is rs1 + signed offset | Tests 5, 33; Spike | `cg_instruction`: `LW`, `SW`; none for the sign of the offset | m71, m72 | No bin |
| REG-1 | All 32 registers can be written and read, x0 cannot be written | `tb_register_file`; Test 34; Spike | none | m73 | No bin |
| SYS-1 | FENCE does nothing and does not write rd | Test 28; Spike (arch-test) | `cg_instruction`: `FENCE` | m54 | Closed |

## CSRs and exceptions

Machine mode only, no interrupts. Two design decisions are behind these rows:

- **An exception takes effect in MEM.** Earlier, a branch in front of it may not be decided yet. Later, a store behind it has already written memory. The stage that finds the problem only marks the instruction; the mark is dropped if the instruction is flushed.
- **CSRs are read and written in MEM**, one instruction at a time, so CSR instructions need no forwarding between them.

The CSR instructions are in the core, the exceptions are not. In a planned row the columns say how it will be checked, which situations the coverage has to show, and which mistakes to inject. The random programs contain no CSR instructions yet, so the CSR rows rest on the directed tests, and the assertions see no CSR instruction in `make sva`.

| ID | Feature | Checked by | Coverage | Mutants | Status |
|---|---|---|---|---|---|
| CSR-1 | CSRRW, CSRRS, CSRRC and the immediate forms write the old value to rd and the new one to the CSR: replace, set bits, clear bits | Test 36 | none yet: instruction x CSR | m74, m75, m76, m78 | No bin |
| CSR-2 | CSRRS and CSRRC with rs1 = x0 (or immediate 0) only read | directed; Spike | each form with x0 and with another register | `mhartid` read with x0 reported as a write | Planned. Writing the old value back looks the same, so it can only be seen on `mhartid`, with CSR-4 |
| CSR-3 | `mstatus` (MIE, MPIE; MPP is always 3), `mtvec` (direct mode only), `mepc` (bits 1:0 are 0), `mcause`, `mtval`, `mscratch`, `mhartid` (0) | Test 38: after reset, write all ones, then a different value in each | none yet: each CSR written and read | m77, m82, m83, m84 | No bin |
| CSR-4 | A CSR that does not exist, or a write to the read-only `mhartid`, is an illegal instruction | directed; Spike | both cases | either one is ignored | Planned |
| CSR-5 | A CSR instruction or MRET directly behind a write to the same CSR gets the new value, without a stall | Test 39, counting cycles | none yet: CSR instruction or MRET x distance 1, 2 | m81 | No bin. MRET: planned |
| CSR-6 | rd of a CSR instruction used by the next instruction: one stall, as behind a load | Test 39, counting cycles; also rs1 of a CSR instruction behind a load. `a_load_use`, `a_stall_needed` | none yet: reader x distance, as in `cg_depend` | m79, m85 | No bin |
| TRAP-1 | An exception goes to `mtvec` and sets `mepc` (address of the instruction itself), `mcause` and `mtval`, see the table below | directed; Spike | each of the six causes | `mepc` is PC + 4; causes 4 and 6 swapped; `mtval` not written | Planned |
| TRAP-2 | An exception moves MIE to MPIE and clears MIE. MRET moves it back and goes to `mepc` | directed with MIE 0 and 1; Spike | MIE 0 and 1 at entry | MRET leaves MIE at 0 | Planned |
| TRAP-3 | Precise: everything older completes. The instruction itself and everything younger changes no register, memory or CSR | directed; assertion; Spike and final memory | cause x what is in EX, ID, IF, as in `cg_flush` | a misaligned load writes rd; a misaligned store or a store behind the exception writes memory | Planned |
| TRAP-4 | On the wrong path of a branch or jump, an illegal instruction, ECALL, MRET or CSR write has no effect | CSR write: Test 40. The rest: directed; assertion; Spike | position x kind, as in `cg_flush` | m80 (CSR write); an illegal instruction traps in ID | Planned. CSR write: No bin |
| TRAP-5 | Two instructions with an exception: the older one is reported, even if the younger one is found first (misaligned LW, then an illegal instruction) | directed; Spike | younger one in EX, ID | the exception found first wins | Planned |
| TRAP-6 | Exception or MRET in MEM together with a jump in EX, or with a stall: MEM wins | directed; Spike | exception, MRET x jump, stall | the jump wins; the stall wins | Planned |
| TRAP-7 | A branch to a misaligned target traps only if it is taken. A jump that traps does not write rd | directed; Spike | taken and not taken | traps although not taken | Planned |
| PERF-3 | MRET loses 3 cycles like a taken branch. An exception leaves 4 empty: its own, because it does not retire, and 3 behind it | directed, counting cycles; assertion | in TRAP-1 and TRAP-2 | one stall too many | Planned |

| Exception | `mcause` | `mtval` |
|---|---|---|
| Misaligned jump or branch target | 0 | the target |
| Illegal instruction | 2 | its encoding |
| EBREAK | 3 | its address |
| Misaligned load | 4 | the address of the access |
| Misaligned store | 6 | the address of the access |
| ECALL | 11 | 0 |

The ISA leaves some of this open, for example `mtval` may be 0. These are the values that Spike writes, checked with a small program (`--isa=rv32i_zicsr --priv=m`), so that every retired instruction can still be compared.

Existing checks that have to change with the exceptions: `a_bubble_reason`, and the testbench check in LIM-1, which now rejects what will be an exception. `cg_depend` has no bins for CSR instructions yet.

## Reset and limits

| ID | Feature | Checked by | Coverage | Mutants | Status |
|---|---|---|---|---|---|
| RST-1 | After reset the core starts at `RESET_PC` with an empty pipeline | All tests; Spike: the first PC is compared. `tb_cpu` leaves `RESET_PC` at its default 0, so only the Spike runs (0x80000000) show that the parameter is used | every run starts with a reset | m66, m67 | Closed |
| RST-2 | Reset while a program runs | nothing | none | none | Open: no test |
| RST-3 | Reset does not clear the registers. The ISA leaves their value open, a program has to write them first | nothing | none | none | Not supported |
| LIM-1 | An encoding outside RV32I and the CSR instructions above is never executed silently. The core does not detect it, the testbench does | `is_supported` in [`tb_firmware.v`](../dv/tb/tb_firmware.v), at retirement | none | none | Open: no automatic test that the check fires |
| LIM-2 | Misaligned loads, stores and jump targets | nothing | none | none | Not supported, will be TRAP-1 |
| LIM-3 | Interrupts, WFI, counters, vectored `mtvec`, S and U mode | nothing (LIM-1 rejects the encodings) | none | none | Not supported |
| LIM-4 | A program must not run or access data outside the memory, where addresses would wrap around | `in_mem` in [`tb_firmware.v`](../dv/tb/tb_firmware.v) | none | none | Open: no automatic test that the check fires |
| LIM-5 | A program that changes its own code, FENCE.I. Instructions and data are separate memories, a store never reaches the instructions | nothing (LIM-1 rejects FENCE.I) | none | none | Not supported |

## Next

1. Bins for LS-1 and LS-2 (instruction, byte position, sign), LS-3 (sign of the offset), ALU-1 and ALU-2 (operand values), JMP-1 (direction, distance), JMP-3 (rd = rs1), and REG-1.
2. RST-2, LIM-1 and LIM-4.
3. CSR instructions in the random programs, with bins. Then the exceptions, with CSR-2 and CSR-4.

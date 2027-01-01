# Verification plan

What has to be verified on this core, how it is checked, and what shows that the tests really got there. The last column is the state at the moment, gaps included.

## How to read it

**Checked by** names what decides pass or fail:

- *Test n*: a directed test in [`tb_cpu.v`](../dv/tb/tb_cpu.v), with expected values worked out by hand from the ISA manual.
- *Spike*: every retired instruction (PC, encoding, register write, CSR write, memory address, store data) is compared with Spike, in `make compare`, `make arch-test` and `make random`. arch-test also compares the signature, and random the final memory.
- *Decode*: [`make decode`](../dv/decode/run_decode.py) gives the decoder all 2^32 instruction words. The expected answers are a table of the legal instructions in [`decode_check.cpp`](../dv/decode/decode_check.cpp), written from the ISA manual.
- `a_...`: an assertion in [`cpu_sva.sv`](../dv/sva/cpu_sva.sv).

**Coverage** names the bins in [`cpu_cov.sv`](../dv/cov/cpu_cov.sv) that show the situation occurred.

**Mutants** are the injected bugs in [`mutants.py`](../dv/mutation/mutants.py) that show the check works. `make mutate` fails if one is no longer caught, `make decode-mutants` if it changes the decoder.

| Status | Meaning |
|---|---|
| Closed | Checked, the mutants are caught, all listed bins are hit |
| No bin | Checked and the mutants are caught, but coverage does not measure whether the situation occurs |
| Open | Something is missing, see the row |
| Not supported | The core does not implement it |
| Planned | Written down before the RTL. Neither the feature nor its checks exist yet |

## Done when

`make check`, `make sva-mutants` and `make decode-mutants` pass. That means:

- all directed tests, arch-test and random programs pass, with no assertion failure
- all 2^32 instruction words are decoded right
- every mutant is caught by the directed check written for it or by *Decode*, or is listed with a reason why it survives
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

The rows were written before the RTL: how to check it, which situations the coverage has to show, and which mistakes to inject.

| ID | Feature | Checked by | Coverage | Mutants | Status |
|---|---|---|---|---|---|
| CSR-1 | CSRRW, CSRRS, CSRRC and the immediate forms write the old value to rd and the new one to the CSR: replace, set bits, clear bits | Test 36; Test 56: rd = rs1 swaps the two; Spike | `cg_csr`: `form_x_csr` | m74, m75, m76, m78, m134 | Closed |
| CSR-2 | CSRRS and CSRRC with rs1 = x0 (or immediate 0) only read | Test 41; Spike. The old value written back changes nothing, so both look at the write itself: the trace shows which instructions write a CSR | `cg_csr`: `no_write`, `zero_in_register` | m86, m87 | Closed |
| CSR-3 | `mstatus` (MIE, MPIE; MPP is always 3), `mtvec` (direct mode only), `mepc` (bits 1:0 are 0), `mcause`, `mtval`, `mscratch`, `mhartid` (0) | Test 38: after reset, write all ones, then a different value in each; Spike, except for vectored `mtvec` | `cg_csr`: `csr`, `mhartid` | m77, m82, m83, m84 | Closed |
| CSR-4 | A CSR that does not exist, or a write to the read-only `mhartid`, is an illegal instruction. Reading `mhartid` is not. CSRRS and CSRRC write if rs1 is not x0, even if it holds 0 | Decode; Tests 47, 48; Spike | `cg_illegal`: `no_csr`, `read_only`, `zero_in_register` | m111, m112, m113, m114, m115, m120, m135, m136, m137 | Closed |
| CSR-5 | A CSR instruction or MRET directly behind a write to the same CSR gets the new value, without a stall | Tests 39, 41, 42, counting cycles; Spike | `cg_csr`: `behind_write`; `cg_trap`: `csr_age` | m81 | Closed |
| CSR-6 | rd of a CSR instruction used by the next instruction: one stall, as behind a load | Test 39, counting cycles; also rs1 of a CSR instruction behind a load. `a_load_use`, `a_stall_needed`; Spike | `cg_depend`: reader `csr`; writers `csr_stall`, `csr_2`, `csr_3` | m79, m85 | Closed |
| TRAP-1 | An exception goes to `mtvec` and sets `mepc` (address of the instruction itself), `mcause` and `mtval`, see the table below | ECALL, EBREAK: Tests 42, 43; illegal instruction: Test 47; misaligned load, store: Test 50, every width and position; misaligned target: Test 57, JAL, JALR and every branch, JAL and BEQ also backward; Spike | `cg_trap`: `what`; `cg_misaligned`: `access`; `cg_target` | m88, m89, m90, m116, m117, m121, m122, m123, m124, m125, m126, m142, m143, m144, m148, m149 | Closed |
| ILL-1 | Every encoding outside RV32I, Zicsr and MRET is an illegal instruction: unknown opcode, funct3, funct7, other SYSTEM encodings, 16-bit instructions. It does not write rd, memory or a CSR and does not jump | Decode: which ones are illegal. Test 47: 30 encodings, what happens then; `is_supported` in [`tb_firmware.v`](../dv/tb/tb_firmware.v): none may retire; `a_store_retires`, `a_csr_write_retires`, `a_redirect_cost`; Spike, except for FENCE.I, which Spike executes, and WFI, which stops it | `cg_illegal`: `reason` | m101 to m110, m118, m119, m138 to m141 | Closed |
| TRAP-2 | An exception moves MIE to MPIE and clears MIE. MRET moves it back and goes to `mepc` | Test 42 with MIE 1, Test 43 with MIE 0; Tests 54, 55: the bit is written by the instruction directly in front; Spike | `cg_trap`: `what_x_enable`, `enable_changed` | m91, m92, m132, m133 | Closed |
| TRAP-3 | Precise: everything older completes. The instruction itself and everything younger changes no register, memory or CSR | Tests 42, 43, 47, 50; `a_trap_flushes`, `a_mret_flushes`, `a_store_retires`; Spike and final memory | `cg_flush`: `trap_1`, `trap_2`, `trap_3` | m93, m94, m95, m96, m127, m128, m129 | Closed |
| TRAP-4 | On the wrong path of a branch or jump, an illegal instruction, misaligned load, store or target, ECALL, MRET or CSR write has no effect | Tests 40, 46, 49, 52, 59; `a_csr_write_retires`; Spike | `cg_flush`: `csr`, `trap`, `illegal_insn`; `cg_misaligned_flushed`, `cg_target_flushed` | m80, m99, m100, m131 | Closed |
| TRAP-5 | Two instructions with an exception: the older one is reported, even if the younger one is found first (misaligned LW, then an illegal instruction), or both in the same cycle (taken branch with a misaligned target, found in MEM, then a misaligned LW or JAL, found in EX) | Tests 51, 60; `a_trap_flushes`; Spike | `cg_misaligned`: `younger_in_ex`, `younger_in_id`; `cg_misaligned_flushed`, `cg_target_flushed`: `branch_trap` | m130, m151 | Closed |
| TRAP-6 | Exception or MRET in MEM together with a jump in EX, or with a stall: MEM wins | Tests 44, 45, 60; Spike | `cg_trap`: `what_x_against` | m97, m98 | Closed |
| TRAP-7 | A branch to a misaligned target traps only if it is taken. A jump that traps does not write rd, and the PC never goes to the target. JALR clears bit 0 first, so only bit 1 counts | Tests 57, 58; `a_pc_aligned`; Spike, except for the PC | `cg_target`: `branch`; `cg_jalr`: `misaligned` | m145, m146, m147, m150 | Closed |
| PERF-3 | MRET loses 3 cycles like a taken branch. An exception leaves 4 empty: its own, because it does not retire, and 3 behind it | Tests 42, 43, counting cycles; `a_redirect_cost`, `a_bubble_reason` | in TRAP-1 and TRAP-2 | m64 | Closed |

| Exception | `mcause` | `mtval` |
|---|---|---|
| Misaligned jump or branch target | 0 | the target |
| Illegal instruction | 2 | its encoding |
| EBREAK | 3 | its address |
| Misaligned load | 4 | the address of the access |
| Misaligned store | 6 | the address of the access |
| ECALL | 11 | 0 |

The ISA leaves some of this open, for example `mtval` may be 0. These are the values that Spike writes, checked with a small program (`--isa=rv32i_zicsr --priv=m`), so that every retired instruction can still be compared.

## Reset and limits

| ID | Feature | Checked by | Coverage | Mutants | Status |
|---|---|---|---|---|---|
| RST-1 | After reset the core starts at `RESET_PC` with an empty pipeline | All tests; Spike: the first PC is compared. `tb_cpu` leaves `RESET_PC` at its default 0, so only the Spike runs (0x80000000) show that the parameter is used | every run starts with a reset | m66, m67 | Closed |
| RST-2 | Reset while a program runs | nothing | none | none | Open: no test |
| RST-3 | Reset does not clear the registers. The ISA leaves their value open, a program has to write them first | nothing | none | none | Not supported |
| LIM-3 | Interrupts, WFI, all CSRs that are not in CSR-3 (the privileged specification requires some, such as `misa`, `mie`, `mip`, `mcycle`), vectored `mtvec`, S and U mode | ILL-1, CSR-4: illegal instructions. Vectored `mtvec`: nothing | none | none | Not supported |
| LIM-4 | A program must not run or access data outside the memory, where addresses would wrap around | `in_mem` in [`tb_firmware.v`](../dv/tb/tb_firmware.v) | none | none | Open: no automatic test that the check fires |
| LIM-5 | A program that changes its own code, FENCE.I. Instructions and data are separate memories, a store never reaches the instructions | ILL-1: FENCE.I is an illegal instruction | none | none | Not supported |

## Next

1. Bins for LS-1 and LS-2 (instruction, byte position, sign), LS-3 (sign of the offset), ALU-1 and ALU-2 (operand values), JMP-1 (direction, distance), JMP-3 (rd = rs1), and REG-1.
2. RST-2 and LIM-4.
3. The CSRs `misa`, `mie` and `mip`, then the exception tests of riscv-arch-test, whose handler needs them.

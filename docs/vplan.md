# Verification plan

What has to be verified on this core, how it is checked, and what shows that the tests really got there. The last column is the state at the moment, gaps included.

## How to read it

**Checked by** names what decides pass or fail:

- *Bug n*, *Gap n*: a directed test in [`tb_cpu.v`](../dv/tb/tb_cpu.v), with expected values worked out by hand from the ISA manual. There is one for each bug that the core really had, and one for each situation that riscv-arch-test and the random programs do not reach.
- *Spike*: every retired instruction (PC, encoding, register write, CSR write, memory address, store data) is compared with Spike, in `make compare`, `make arch-test` and `make random`. arch-test also compares the signature, and random the final memory.
- *Decode*: [`make decode`](../dv/decode/run_decode.py) gives the decoder all 2^32 instruction words. The expected answers are a table of the legal instructions in [`decode_check.cpp`](../dv/decode/decode_check.cpp), written from the ISA manual.
- `a_...`: an assertion in [`cpu_sva.sv`](../dv/sva/cpu_sva.sv).

**Coverage** names the bins in [`cpu_cov.sv`](../dv/cov/cpu_cov.sv) that show the situation occurred.

**Mutants** are the injected bugs in [`mutants.py`](../dv/mutation/mutants.py) that show the check works. There is one for each mechanism and each assertion, not one for each row. `make sva-mutants` runs all of them.

| Status | Meaning |
|---|---|
| Closed | Checked, all listed bins are hit, the mutants in the row, if any, are caught |
| No bin | Checked, and the mutants in the row, if any, are caught, but coverage does not measure whether the situation occurs |
| Open | Something is missing, see the row |
| Not supported | The core does not implement it |
| Planned | Written down before the RTL. Neither the feature nor its checks exist yet |

## Done when

`make check`, `make sva-mutants` and `make decode-mutants` pass. That means:

- all directed tests, arch-test and random programs pass, with no assertion failure
- all 2^32 instruction words are decoded right
- every mutant is caught by the random programs with Spike and the assertions, or by *Decode*, or is listed with a reason why it survives. The regression tests catch the bugs that the core once had (`make mutate`)
- every assertion still catches its mutants (`make sva-mutants`; `make check` alone would not notice an assertion that no longer works)
- every bin is hit by at least one suite

In addition, no row below is *No bin* or *Open* without a decision to leave it so.

## Pipeline: forwarding

| ID | Feature | Checked by | Coverage | Mutants | Status |
|---|---|---|---|---|---|
| FWD-1 | rs1, rs2 and store data are forwarded from EX/MEM and MEM/WB | *Bug 2*; Spike | `cg_forward`; `cg_depend`: `alu_1`, `alu_2`, `load_2` | m18 | Closed |
| FWD-2 | If both stages write the register, the newer value (EX/MEM) wins | Spike | `cg_priority` | m15 | Closed |
| FWD-3 | Both operands can be forwarded in the same cycle | Spike | `cg_forward`: `rs1_x_rs2` | none | Closed |
| FWD-4 | x0 is never forwarded and always reads 0 | `a_x0_rs1`, `a_x0_rs2`; Spike | `cg_x0` | m4, m8 | Closed |
| FWD-5 | A register written in WB can be read in ID in the same cycle | `tb_register_file`; Spike | `cg_depend`: `alu_3`, `load_3`, `link_3` | m1 | Closed |

## Pipeline: load-use stall

| ID | Feature | Checked by | Coverage | Mutants | Status |
|---|---|---|---|---|---|
| HAZ-1 | An instruction that reads a loaded register right behind the load waits, whatever it uses the value for | `a_load_use`; Spike | `cg_depend`: `load_stall` | m14 | Closed |
| HAZ-2 | During the stall PC and IF/ID hold, and EX gets a bubble | `a_stall_holds`; Spike | `cg_control`: `stall` | m44 | Closed |
| HAZ-3 | No stall if the loaded register is not really read (unused field, x0). Only costs a cycle, so Spike cannot see it | `a_stall_needed` | `cg_no_stall` | m37 | Closed |
| HAZ-4 | Stall and taken branch in the same cycle: the flush wins | `a_branch_flushes`; Spike | `cg_control`: `stall_branch` | m43 | Closed |

m20 (stall condition without `id_ex_valid`) survives: it does not change the behavior of the core.

## Pipeline: flush

| ID | Feature | Checked by | Coverage | Mutants | Status |
|---|---|---|---|---|---|
| FLU-1 | A taken branch removes the three instructions behind it, whatever they are | *Bug 1*; `a_branch_flushes`; Spike | `cg_flush`: `branch_1` to `branch_3` | m17 | Closed |
| FLU-2 | A jump removes the two instructions behind it, but not itself | `a_jump_flushes`; Spike | `cg_flush`: `jump_1`, `jump_2` | m19 | Closed |
| FLU-3 | Taken branch in MEM and jump in EX in the same cycle: the branch wins, the jump does not write rd | Spike | `cg_control`: `branch_jump` | m2 | Closed |
| FLU-4 | A store on the wrong path does not write memory. It does not retire, so the trace cannot show it | final memory against Spike; `a_store_retires` | `cg_flush`: `store` | m39 | Closed |

## Pipeline: cycles

A core that is too slow gives the right results, so Spike cannot see it.

| ID | Feature | Checked by | Coverage | Mutants | Status |
|---|---|---|---|---|---|
| PERF-1 | A taken branch loses 3 cycles, a jump 2, not more (FLU-1 and FLU-2: not fewer) | `a_redirect_cost` | `cg_control`: `branch`, `jump` | m64 | Closed |
| PERF-2 | Nothing else loses a cycle, except a load-use stall (HAZ-1, HAZ-3). A forwarded result never waits | `a_bubble_reason` | `cg_depend`: `alu_1`, `alu_2` | m65 | Closed |

## Instructions

| ID | Feature | Checked by | Coverage | Mutants | Status |
|---|---|---|---|---|---|
| ALU-1 | Arithmetic, logic, shifts, compares | `tb_alu`; *Bug 5*; Spike | `cg_instruction`: each executed. Operand values (sign, shift amount 0 and 31) are not measured | m5, m26 | No bin |
| ALU-2 | Immediates: sign extension (I-type), LUI, AUIPC. Load and store offsets are in LS-3 | *Bugs 3, 4*; Spike | `cg_instruction`: each executed. The sign of the immediate is not measured | m22, m25 | No bin |
| BR-1 | The six branch conditions: less, equal, greater, and signed against unsigned | *Bug 5*; Spike | `cg_branch` | none | Closed |
| JMP-1 | Branch and JAL targets, forward and backward, near and 2 KB away or more | Spike. Only arch-test has far targets | none for direction and distance | none | No bin |
| JMP-2 | JALR clears bit 0 of the target | `a_pc_aligned`; Spike | `cg_jalr` | m11 | Closed |
| JMP-3 | JAL and JALR write PC + 4, usable by the first instruction at the target. Also if JALR has rd = rs1 | *Gap 1*; `a_jump_flushes`; Spike | `cg_depend`: `link_3`; none for rd = rs1 | none | No bin |
| LS-1 | LB, LBU, LH, LHU pick the right bytes and extend them | Spike | none for the byte position and the sign | none | No bin |
| LS-2 | SB, SH change only the addressed bytes | `tb_memory`; arch-test signature; final memory | none for the byte position | m6 | No bin |
| LS-3 | LW, SW; the address is rs1 + signed offset | Spike | `cg_instruction`: `LW`, `SW`; none for the sign of the offset | none | No bin |
| REG-1 | All 32 registers can be written and read, x0 cannot be written | `tb_register_file`; Spike | none | none | No bin |
| SYS-1 | FENCE does nothing and does not write rd | Spike (arch-test) | `cg_instruction`: `FENCE` | none | Closed |

## CSRs and exceptions

Machine mode only, no interrupts. Two design decisions are behind these rows:

- **An exception takes effect in MEM.** Earlier, a branch in front of it may not be decided yet. Later, a store behind it has already written memory. The stage that finds the problem only marks the instruction; the mark is dropped if the instruction is flushed.
- **CSRs are read and written in MEM**, one instruction at a time, so CSR instructions need no forwarding between them.

Four rows are *No bin* on purpose: CSR-5, TRAP-2, TRAP-4 and TRAP-5. The fixed random programs create these situations, measured once with extra bins.

The rows were written before the RTL: how to check it, which situations the coverage has to show, and which mistakes to inject.

| ID | Feature | Checked by | Coverage | Mutants | Status |
|---|---|---|---|---|---|
| CSR-1 | CSRRW, CSRRS, CSRRC and the immediate forms write the old value to rd and the new one to the CSR: replace, set bits, clear bits | Spike | `cg_csr`: `form_x_csr` | m74 | Closed |
| CSR-2 | CSRRS and CSRRC with rs1 = x0 (or immediate 0) only read | Spike. The old value written back changes nothing, so the trace shows which instructions write a CSR | `cg_csr`: `no_write` | none | Closed |
| CSR-3 | `mstatus` (MIE, MPIE; MPP is always 3), `mtvec` (direct mode only), `mepc` (bits 1:0 are 0), `mcause`, `mtval`, `mscratch`, `mhartid` (0) | Spike, except for vectored `mtvec` | `cg_csr`: `csr`, `mhartid` | none | Closed |
| CSR-4 | A CSR that does not exist, or a write to the read-only `mhartid`, is an illegal instruction. Reading `mhartid` is not. CSRRS and CSRRC write if rs1 is not x0, even if it holds 0 | Decode; Spike | `cg_illegal`: `reason` | m137 | Closed |
| CSR-5 | A CSR instruction or MRET directly behind a write to the same CSR gets the new value, without a stall | Spike; no stall: `a_stall_needed` | `cg_csr`: `behind_write`; none for MRET | m81 | No bin |
| CSR-6 | rd of a CSR instruction used by the next instruction: one stall, as behind a load | `a_load_use`, `a_stall_needed`; Spike | `cg_depend`: reader `csr`; writers `csr_stall`, `csr_2`, `csr_3` | none | Closed |
| TRAP-1 | An exception goes to `mtvec` and sets `mepc` (address of the instruction itself), `mcause` and `mtval`, see the table below | Spike; *Gap 2* for an illegal branch | `cg_trap`: `what`; `cg_misaligned`: `access`; `cg_target` | m88, m124, m144 | Closed |
| ILL-1 | Every encoding outside RV32I, Zicsr and MRET is an illegal instruction: unknown opcode, funct3, funct7, other SYSTEM encodings, 16-bit instructions. It does not write rd, memory or a CSR and does not jump | Decode: which ones are illegal. What happens then: *Gap 2*; `is_supported` in [`tb_firmware.v`](../dv/tb/tb_firmware.v): none may retire; `a_store_retires`, `a_csr_write_retires`, `a_redirect_cost`; Spike, except for FENCE.I, which Spike executes, and WFI, which stops it | `cg_illegal`: `reason` | m101 | Closed |
| TRAP-2 | An exception moves MIE to MPIE and clears MIE. MRET moves it back and goes to `mepc` | Spike | none for the value of the bit | m91 | No bin |
| TRAP-3 | Precise: everything older completes. The instruction itself and everything younger changes no register, memory or CSR | `a_trap_flushes`, `a_mret_flushes`, `a_store_retires`; Spike and final memory | `cg_flush`: `trap_1`, `trap_2`, `trap_3` | m93, m95 | Closed |
| TRAP-4 | On the wrong path of a branch or jump, an illegal instruction, misaligned load, store or target, ECALL, MRET or CSR write has no effect | `a_csr_write_retires`; Spike | `cg_flush`: `csr`, `trap`, `illegal_insn`; none for misaligned addresses | m80 | No bin |
| TRAP-5 | Two instructions with an exception: the older one is reported, even if the younger one is found first (misaligned LW, then an illegal instruction), or both in the same cycle (taken branch with a misaligned target, found in MEM, then a misaligned LW or JAL, found in EX) | `a_trap_flushes`; Spike | `cg_misaligned`: `younger_in_ex`; none for two found in the same cycle | m130 | No bin |
| TRAP-6 | Exception or MRET in MEM together with a jump in EX, or with a stall: MEM wins | Spike | `cg_trap`: `what_x_against` | m97 | Closed |
| TRAP-7 | A branch to a misaligned target traps only if it is taken. A jump that traps does not write rd, and the PC never goes to the target. JALR clears bit 0 first, so only bit 1 counts | `a_pc_aligned`; Spike, except for the PC | `cg_target`: `branch` | none | Closed |
| PERF-3 | MRET loses 3 cycles like a taken branch. An exception leaves 4 empty: its own, because it does not retire, and 3 behind it | `a_redirect_cost`, `a_bubble_reason` | in TRAP-1 and TRAP-2 | m64 | Closed |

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
| RST-1 | After reset the core starts at `RESET_PC` with an empty pipeline | All tests; Spike: the first PC is compared. `tb_cpu` leaves `RESET_PC` at its default 0, so only the Spike runs (0x80000000) show that the parameter is used | every run starts with a reset | none | Closed |
| RST-2 | Reset while a program runs | nothing | none | none | Open: no test |
| RST-3 | Reset does not clear the registers. The ISA leaves their value open, a program has to write them first | nothing | none | none | Not supported |
| LIM-3 | Interrupts, WFI, all CSRs that are not in CSR-3 (the privileged specification requires some, such as `misa`, `mie`, `mip`, `mcycle`), vectored `mtvec`, S and U mode | ILL-1, CSR-4: illegal instructions. Vectored `mtvec`: nothing | none | none | Not supported |
| LIM-4 | A program must not run or access data outside the memory, where addresses would wrap around | `in_mem` in [`tb_firmware.v`](../dv/tb/tb_firmware.v) | none | none | Open: no automatic test that the check fires |
| LIM-5 | A program that changes its own code, FENCE.I. Instructions and data are separate memories, a store never reaches the instructions | ILL-1: FENCE.I is an illegal instruction | none | none | Not supported |

## Next

1. Bins for LS-1 and LS-2 (instruction, byte position, sign), LS-3 (sign of the offset), ALU-1 and ALU-2 (operand values), JMP-1 (direction, distance), JMP-3 (rd = rs1), and REG-1.
2. RST-2 and LIM-4.
3. The CSRs `misa`, `mie` and `mip`, then the exception tests of riscv-arch-test, whose handler needs them.

# RISC-V 5-Stage Pipelined Core

[![CI](https://github.com/Snowy0521/rv32i-core/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/Snowy0521/rv32i-core/actions/workflows/ci.yml)

A 5-stage pipelined RV32I core in Verilog, written from scratch, and its verification environment. [Spike](https://github.com/riscv-software-src/riscv-isa-sim) is the reference model: every retired instruction is compared.

![5-stage pipelined core](docs/schematics/cpu.svg)

- Forwarding from EX/MEM and MEM/WB, including store data; one-cycle stall on load-use
- Jumps resolved in EX, branches in MEM; wrong-path instructions flushed
- CSR instructions (Zicsr), `ECALL`, `EBREAK`, `MRET`, and exceptions for illegal instructions and misaligned loads, stores, jumps and branches, in machine mode; exceptions take effect in MEM and are precise
- Runs C and assembly programs compiled with the RISC-V GNU toolchain

## Results

| Check | Result |
|---|---|
| Directed tests, full core | 17 of 17 checks pass: smoke, the bugs that this core once had, and coverage gaps |
| [riscv-arch-test](https://github.com/riscv-non-isa/riscv-arch-test), RV32I | 61 of 61 tests match Spike |
| Random programs ([riscv-dv](https://github.com/chipsalliance/riscv-dv), UVM) | 8 of 8 programs match Spike (trace and final memory), about 39,000 instructions; `NEW=20` runs 20 new ones |
| [Decoder](dv/decode/run_decode.py), every possible instruction word | all 2^32 decoded right: legal or illegal, exception and cause, `MRET` |

**Mutation testing** measures how good the tests are: 35 bugs are injected into the RTL, one at a time. Five of them are bugs that this core really had, the others stand for one mechanism or one assertion each.

The random programs, compared with Spike and with the assertions on (`make sva-mutants`), catch 33 of the 35, and each assertion catches the bug that it was written for. Each of the five real bugs also has a directed regression test, and `make mutate` checks that it still catches the bug.

Of the two that are left, one does not change the behavior of the core (equivalent mutant). The other accepts CSR `0x714` as `mhartid` (`0xF14`): no program tries that encoding, so `make decode` tries all 2^32 and catches it.

riscv-dv never placed a jump, a store or a load-use pair directly behind a taken branch, and never used a loaded value as an address or jump target. I added four instruction streams:

- [any instruction in the three places behind a branch or jump](dv/random/user_extension/wrong_path_stream.sv), where it must be flushed
- [a loaded pointer, jump target or branch operand](dv/random/user_extension/loaded_value_stream.sv), used 0 to 2 instructions after the load
- [CSR instructions](dv/random/user_extension/csr_stream.sv) of every form, and pointers that go through a CSR
- [exceptions with a handler](dv/random/user_extension/trap_stream.sv): `ECALL`, `EBREAK`, illegal instructions, misaligned addresses, and `MRET`

## Run

`make test` and `make mutate` need `iverilog` and Python 3. For the others, see [docs/setup.md](docs/setup.md).

```bash
make test          # directed tests
make mutate        # would the regression tests catch the old bugs again?
make compare       # C firmware on the core and on Spike
make arch-test     # riscv-arch-test on the core and on Spike
make random        # random programs on the core and on Spike; NEW=20 for 20 new seeds
make decode        # all 2^32 instruction words through the decoder
make sva           # the same tests on Verilator, with SystemVerilog assertions
make cov           # make sva, then functional coverage: which pipeline situations did the tests create?
make check         # everything except make decode, before a commit
```

`make help` lists all targets. GitHub runs `make test` and `make mutate` on every push.

## Layout

| Path | Contents |
|---|---|
| [`rtl/`](rtl/) | The core |
| [`dv/`](dv/) | Verification: testbenches, Spike comparison, riscv-arch-test, random and mutation testing, exhaustive decoder check, assertions, functional coverage |
| [`sw/`](sw/) | Firmware |
| [`docs/`](docs/) | [Verification plan](docs/vplan.md), setup, schematics, reference |

## Limitations

- No interrupts
- Misaligned loads and stores are not carried out, they cause an exception
- Only seven CSRs. Others that the privileged specification requires, such as `misa`, `mie`, `mip` and `mcycle`, do not exist: reading one is an illegal instruction. So is `WFI`

## Next

- More [functional coverage](dv/cov/cpu_cov.sv); so far every instruction, stalls, jumps and taken branches in the same cycle, forwarding sources, what each branch compares, JALR targets with bit 0 set, register dependencies (who reads, what wrote it, how far apart), CSR instructions, exceptions, and what is flushed at each place behind a branch, jump or exception
- More [assertions](dv/sva/cpu_sva.sv) for the pipeline control logic; so far on stores, CSR writes, the load-use stall, taken branches, jumps, exceptions, the PC, x0 and lost cycles

## License

[MIT](LICENSE)

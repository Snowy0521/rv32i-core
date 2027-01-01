# RISC-V 5-Stage Pipelined Core

[![CI](https://github.com/Snowy0521/rv32i-core/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/Snowy0521/rv32i-core/actions/workflows/ci.yml)

A 5-stage pipelined RV32I core in Verilog, written from scratch, and its verification environment. [Spike](https://github.com/riscv-software-src/riscv-isa-sim) is the reference model: every retired instruction is compared.

![5-stage pipelined core](docs/schematics/cpu.svg)

- Forwarding from EX/MEM and MEM/WB, including store data; one-cycle stall on load-use
- Jumps resolved in EX, branches in MEM; wrong-path instructions flushed
- CSR instructions (Zicsr), `ECALL`, `EBREAK`, `MRET`, and exceptions for illegal instructions and misaligned loads and stores, in machine mode; exceptions take effect in MEM and are precise
- Runs C and assembly programs compiled with the RISC-V GNU toolchain

## Results

| Check | Result |
|---|---|
| Directed tests, full core | 270 of 270 checks pass |
| [riscv-arch-test](https://github.com/riscv-non-isa/riscv-arch-test), RV32I | 61 of 61 tests match Spike |
| Random programs ([riscv-dv](https://github.com/chipsalliance/riscv-dv), UVM) | 64 of 64 programs match Spike (trace and final memory), about 280,000 instructions |
| [Decoder](dv/decode/run_decode.py), every possible instruction word | all 2^32 decoded right: legal or illegal, exception and cause, `MRET` |

**Mutation testing** measures how good the tests are: 141 bugs are injected into the RTL, one at a time.

| Tests | Injected bugs caught |
|---|---|
| Directed (`make mutate`) | 133 of 141 |
| riscv-arch-test (`make arch-mutants`) | 51 of 141 |
| Random programs (`make random-mutants`) | 121 of 141 |

Of the eight bugs that the directed tests miss, seven accept an illegal encoding right next to a legal one, for example CSR `0x714` as `mhartid` (`0xF14`). None of the three suites tries those encodings, so `make decode` tries all 2^32. It catches the seven. The eighth does not change the behavior of the core (equivalent mutant). riscv-arch-test misses pipeline hazards such as a missing load-use stall. The directed and random tests catch these. 68 of the bugs are in the CSR instructions, exceptions and the detection of illegal instructions and misaligned addresses, which the RV32I tests of riscv-arch-test do not contain.

riscv-dv never placed a jump, a store or a load-use pair directly behind a taken branch, and never used a loaded value as an address or jump target. I added six instruction streams: a [jump behind a branch](dv/random/user_extension/branch_then_jump_stream.sv), where both compete for the PC; a [memory access behind a branch or jump](dv/random/user_extension/redirect_then_mem_stream.sv), where a store must be flushed before it writes memory and a flush must win over a load-use stall; a [loaded pointer, jump target or branch operand](dv/random/user_extension/loaded_value_stream.sv) used 0 to 2 instructions after the load; [CSR instructions](dv/random/user_extension/csr_stream.sv) of every form, and pointers that go through a CSR; [exceptions with a handler](dv/random/user_extension/trap_stream.sv), with any instruction behind `ECALL`, `EBREAK`, `MRET`, [illegal encodings](dv/random/user_extension/illegal_word.sv) and misaligned loads and stores; and [any instruction in each of the three places behind a branch or jump](dv/random/user_extension/wrong_path_stream.sv), after a review found that a `ret` in the second place was never tested.

## Run

`make test` and `make mutate` need `iverilog` and Python 3. For the others, see [docs/setup.md](docs/setup.md).

```bash
make test          # directed tests
make mutate        # do the directed tests catch the injected bugs?
make compare       # C firmware on the core and on Spike
make arch-test     # riscv-arch-test on the core and on Spike
make random        # random programs on the core and on Spike; NEW=20 for 20 new seeds
make decode        # all 2^32 instruction words through the decoder
make sva           # the same tests on Verilator, with SystemVerilog assertions
make cov           # make sva, then functional coverage: which pipeline situations did the tests create?
make check         # everything, before a commit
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
- Misaligned loads and stores are not carried out, they cause an exception. Misaligned jump and branch targets are not detected
- Only seven CSRs. Others that the privileged specification requires, such as `misa`, `mie`, `mip` and `mcycle`, do not exist: reading one is an illegal instruction. So is `WFI`

## Next

- More [functional coverage](dv/cov/cpu_cov.sv); so far every instruction, stalls, jumps and taken branches in the same cycle, forwarding sources, what each branch compares, JALR targets with bit 0 set, register dependencies (who reads, what wrote it, how far apart), CSR instructions, exceptions, and what is flushed at each place behind a branch, jump or exception
- More [assertions](dv/sva/cpu_sva.sv) for the pipeline control logic; so far on stores, CSR writes, the load-use stall, taken branches, jumps, exceptions, x0 and lost cycles

## License

[MIT](LICENSE)

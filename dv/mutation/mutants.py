"""Injected bugs: do the tests catch them?

Each mutant changes the RTL in one place. A mutant is "killed" when `make test` fails on it.

What belongs here: bugs that this core really had (m17, m18, m26), one mutant for each mechanism of the pipeline
and each assertion, and one that shows what only `make decode` can find (m137). A new check gets at most one mutant,
none if an existing one already shows that it works. The numbers have gaps because the list was longer.

Fields:
  id      short name, used as the work directory name
  desc    what the mutant breaks
  edits   list of (file, find, replace); `find` must occur exactly once in `file`
  expect  "killed" or "survives"
  killer  for killed mutants: text that must appear in the test output, so that the mutant
          is caught by the check written for it, not by accident
  note    for surviving mutants: why it is allowed to survive. ONLY_DECODE: make decode-mutants must find it
  misses  for mutants that `make test` kills but another suite does not: {suite: why}. suite is "random"
          (make random-mutants) or "decode" (make decode-mutants, only for mutants that change the decoder)
  sva     the assertion in dv/sva that must catch it in `make sva-mutants`

Expected values come from the spec, worked out by hand, never from RTL output: a test and a
design that share one wrong idea pass together.
"""

ONLY_DECODE = "only make decode finds it: it tries every encoding, the programs only some"
REG_NUMBER = "only the number of a register that is read, which make decode does not look at"
ONLY_CYCLES = "only costs cycles, the results are right; a comparison with Spike does not see time"
CPU = "rtl/cpu.v"
ALU = "rtl/alu.v"
CSR_FILE = "rtl/csr_file.v"

# Forwarding unit conditions, used by m15
EXMEM_HIT_RS1 = "(ex_mem_valid && ex_mem_reg_write_enable && (ex_mem_rd_addr != 0) && (ex_mem_rd_addr == id_ex_rs1_addr))"
MEMWB_HIT_RS1 = "(mem_wb_valid && mem_wb_reg_write_enable && (mem_wb_rd_addr != 0) && (mem_wb_rd_addr == id_ex_rs1_addr))"

MUTANTS = [
    # Each testbench of one module
    dict(
        id="m1_no_writethrough",
        desc="register file: remove same-cycle write-through",
        edits=[("rtl/register_file.v",
                "(we && waddr == raddr1) ? wdata :", "")],
        expect="killed", killer="Write-through failed",
    ),
    dict(
        id="m5_alu_or",
        desc="ALU: OR computes AND",
        edits=[("rtl/alu.v", "result = a | b;", "result = a & b;")],
        expect="killed", killer="ALU tests failed",
    ),
    dict(
        id="m6_mem_read",
        desc="memory: read data inverted",
        edits=[("rtl/memory.v", "? mem[word] :", "? ~mem[word] :")],
        expect="killed", killer="Test Failed: Expected 0xDEAD_BEEF",
    ),
    # Forwarding
    dict(
        id="m4_x0_exmem_rs2",
        desc="x0 forwarded from EX/MEM to rs2",
        edits=[(CPU,
                "if (ex_mem_valid && ex_mem_reg_write_enable && (ex_mem_rd_addr != 0) && (ex_mem_rd_addr == id_ex_rs2_addr)) begin",
                "if (ex_mem_valid && ex_mem_reg_write_enable && (ex_mem_rd_addr == id_ex_rs2_addr)) begin")],
        expect="killed", killer="[FAIL] mem[0x20] x0 never forwarded (EX/MEM)",
        sva="a_x0_rs2",
    ),
    dict(
        id="m8_x0_exmem_rs1",
        desc="x0 forwarded from EX/MEM to rs1",
        edits=[(CPU,
                "if (ex_mem_valid && ex_mem_reg_write_enable && (ex_mem_rd_addr != 0) && (ex_mem_rd_addr == id_ex_rs1_addr)) begin",
                "if (ex_mem_valid && ex_mem_reg_write_enable && (ex_mem_rd_addr == id_ex_rs1_addr)) begin")],
        expect="killed", killer="[FAIL] mem[0x20] x0 never forwarded (EX/MEM)",
        sva="a_x0_rs1",
    ),
    dict(
        id="m15_fwd_priority_rs1",
        desc="forwarding: MEM/WB wins over EX/MEM for rs1",
        edits=[
            (CPU,
             "if " + EXMEM_HIT_RS1 + " begin",
             "if (" + EXMEM_HIT_RS1 + " && !" + MEMWB_HIT_RS1 + ") begin"),
            (CPU,
             " &&\n        !" + EXMEM_HIT_RS1 + ") begin\n            forward_a = 2'b01;",
             ") begin\n            forward_a = 2'b01;"),
        ],
        expect="killed", killer="[FAIL] mem[0x30] forwarding priority rs1",
    ),
    dict(
        id="m18_no_store_data_fwd",
        desc="store data is not forwarded (a real bug, fixed)",
        edits=[(CPU,
                "ex_mem_rs2_data <= alu_b_fwd;",
                "ex_mem_rs2_data <= id_ex_rs2_data;")],
        expect="killed", killer="[FAIL] mem[0x10] store data forward",
    ),
    # Load-use stall
    dict(
        id="m14_no_load_use_stall",
        desc="hazard unit: never stall on load-use",
        edits=[(CPU,
                "assign stall = id_ex_valid && id_ex_mem_to_reg &&",
                "assign stall = 1'b0 && id_ex_valid && id_ex_mem_to_reg &&")],
        expect="killed", killer="[FAIL] x10 load-use stall",
        sva="a_load_use",
    ),
    dict(
        id="m20_stall_no_valid",
        desc="hazard unit: drop id_ex_valid from the load-use stall condition",
        edits=[(CPU,
                "assign stall = id_ex_valid && id_ex_mem_to_reg &&",
                "assign stall = id_ex_mem_to_reg &&")],
        expect="survives", note="equivalent mutant: id_ex_valid == 0 implies id_ex_mem_to_reg == 0, so the condition is unchanged",
    ),
    dict(
        id="m37_rs2_not_gated",
        desc="rs2 not gated by uses_rs2: I-type immediate bits [24:20] cause false load-use stalls",
        edits=[(CPU,
                "assign rs2_addr = uses_rs2 ? if_id_instruction[24:20] : 5'd0;",
                "assign rs2_addr = if_id_instruction[24:20];")],
        expect="killed", killer="[FAIL] stalls: addi imm[4:0] = lw rd",
        misses={"decode": REG_NUMBER, "random": ONLY_CYCLES},
        sva="a_stall_needed",
    ),
    dict(
        id="m44_stall_pc_moves",
        desc="PC select: the PC is not held in a load-use stall, so the instruction in IF is lost",
        edits=[(CPU, "        end else if (stall) begin\n            pc_next = pc; // Hold the PC value during stall\n", "")],
        expect="killed", killer="[FAIL] mem[0x8] sw",
        sva="a_stall_holds",
    ),
    # Flush, and who sets the PC
    dict(
        id="m2_jump_over_branch",
        desc="PC select: EX-stage jump wins over MEM-stage branch",
        edits=[(CPU,
                "if (branch_condition_met) begin\n"
                "            pc_next = ex_mem_pc_branch;\n"
                "        end else if (jump_taken_ex) begin\n"
                "            pc_next = jump_target_ex;\n",
                "if (jump_taken_ex) begin\n"
                "            pc_next = jump_target_ex;\n"
                "        end else if (branch_condition_met) begin\n"
                "            pc_next = ex_mem_pc_branch;\n")],
        expect="killed", killer="[FAIL] x31 branch target over jalr",
    ),
    dict(
        id="m17_no_branch_bubble",
        desc="taken branch does not turn the instruction in EX into a bubble (a real bug, fixed)",
        edits=[(CPU,
                "end else if (branch_condition_met || trap_mem || mret_mem) begin\n"
                "            // Taken branch, exception or MRET in MEM",
                "end else if (trap_mem || mret_mem) begin\n"
                "            // Taken branch, exception or MRET in MEM")],
        expect="killed", killer="[FAIL] x14 skipped by branch",
        sva="a_branch_flushes",
    ),
    dict(
        id="m19_no_jump_flush",
        desc="JAL/JALR do not flush IF/ID and ID/EX",
        edits=[(CPU,
                "assign flush = jump_taken_ex || branch_condition_met || trap_mem || mret_mem;",
                "assign flush = branch_condition_met || trap_mem || mret_mem;")],
        expect="killed", killer="PC went backwards",
        sva="a_jump_flushes",
    ),
    dict(
        id="m39_wrong_path_store",
        desc="taken branch only clears valid in EX/MEM, and the memory write ignores valid: a wrong-path "
             "store writes memory without retiring, so the trace stays right",
        edits=[(CPU,
                "        end else if (branch_condition_met || trap_mem || mret_mem) begin\n"
                "            // Taken branch, exception or MRET in MEM: the instruction in EX is on the wrong path, insert a bubble\n"
                "            ex_mem_valid <= 1'b0;\n"
                "            ex_mem_branch <= 1'b0;\n"
                "            ex_mem_is_csr <= 1'b0;\n"
                "            ex_mem_is_mret <= 1'b0;\n"
                "            ex_mem_exception <= 1'b0;\n"
                "            ex_mem_mem_read_enable <= 1'b0;\n"
                "            ex_mem_mem_write_enable <= 1'b0;\n"
                "            ex_mem_reg_write_enable <= 1'b0;\n", ""),
               (CPU, "ex_mem_valid <= id_ex_valid;", "ex_mem_valid <= id_ex_valid && !(branch_condition_met || trap_mem || mret_mem);"),
               (CPU, ".mem_write(ex_mem_valid && ex_mem_mem_write_enable)", ".mem_write(ex_mem_mem_write_enable)")],
        expect="killed", killer="[FAIL] mem[0x64] blt taken",
        sva="a_store_retires",
    ),
    dict(
        id="m43_stall_over_flush",
        desc="IF/ID: a load-use stall wins over the flush, so a wrong-path instruction survives",
        edits=[(CPU, "if (reset || flush) begin", "if (reset || (flush && !stall)) begin")],
        expect="killed", killer="[FAIL] mem[0xd4] load-use behind taken branch",
    ),
    # Lost cycles: the results are right
    dict(
        id="m64_slow_redirect",
        desc="one stall too many after every jump and taken branch",
        edits=[(CPU, "assign pc_plus4 = pc + 32'd4;",
                "assign pc_plus4 = pc + 32'd4;\n"
                "    logic flush_q; always_ff @(posedge clk) flush_q <= !reset && flush;"),
               (CPU, "assign stall = id_ex_valid && id_ex_mem_to_reg &&",
                "assign stall = flush_q || id_ex_valid && id_ex_mem_to_reg &&")],
        expect="killed", killer="[FAIL] cycles: branch taken",
        misses={"random": ONLY_CYCLES},
        sva="a_redirect_cost",
    ),
    dict(
        # Without !jump_taken_ex a JAL would stall too and hit the illegal bin stall_jump, which is not the point
        id="m65_stall_for_alu",
        desc="hazard unit: stalls for every result, not only for loads, so forwarding from EX/MEM saves nothing",
        edits=[(CPU, "id_ex_valid && id_ex_mem_to_reg &&",
                "id_ex_valid && id_ex_reg_write_enable && !jump_taken_ex &&")],
        expect="killed", killer="[FAIL] cycles: two forwarded operands",
        misses={"random": ONLY_CYCLES},
        sva="a_bubble_reason",
    ),
    # Single instructions
    dict(
        id="m11_jalr_lsb",
        desc="JALR target keeps bit 0",
        edits=[(CPU,
                "jump_target_ex = (alu_a + id_ex_imm) & ~32'b1;",
                "jump_target_ex = (alu_a + id_ex_imm);")],
        expect="killed", killer="misaligned retired PC",
    ),
    dict(
        id="m26_slt_unsigned",
        desc="ALU: SLT compares unsigned (the original SLT/SLTI bug)",
        edits=[(ALU, "($signed(a) < $signed(b))", "(a < b)")],
        expect="killed", killer="[FAIL] mem[0x78] slt",
    ),
    dict(
        id="m28_blt_always",
        desc="branch: BLT is always taken",
        edits=[(CPU, "3'b100: branch_condition_met = ex_mem_alu_result[0];", "3'b100: branch_condition_met = 1'b1;")],
        expect="killed", killer="[FAIL] mem[0x88] blt equal not taken",
    ),
    dict(
        id="m33_lb_zero_extend",
        desc="MEM: LB zero-extends instead of sign-extending",
        edits=[(CPU, "load_data = {{24{load_shifted[7]}},  load_shifted[7:0]};  // LB",
                     "load_data = {24'b0, load_shifted[7:0]};  // LB")],
        expect="killed", killer="[FAIL] mem[0xa4] lb sign 1",
    ),
    dict(
        id="m34_sb_no_shift",
        desc="MEM: SB wstrb ignores addr[1:0] and always writes byte 0",
        edits=[(CPU, "store_wstrb = 4'b0001 << ex_mem_alu_result[1:0];", "store_wstrb = 4'b0001;")],
        expect="killed", killer="[FAIL] mem[0xc0] sb byte 1",
    ),
    # CSR instructions
    dict(
        id="m74_csr_set_clear",
        desc="CSRRS clears bits and CSRRC sets them",
        edits=[(CPU, "2'b10:   csr_wdata",
                "2'b11:   csr_wdata"),
               (CPU, "2'b11:   csr_wdata = csr_rdata & ~",
                "2'b10:   csr_wdata = csr_rdata & ~")],
        expect="killed", killer="[FAIL] mem[0x18c] csrrs, new value",
    ),
    dict(
        id="m80_wrong_path_csr",
        desc="like m39 for CSRs: a CSR instruction behind a taken branch writes the CSR without retiring",
        edits=[(CPU, "        end else if (branch_condition_met || trap_mem || mret_mem) begin\n            // Taken branch, exception or MRET in MEM: the instruction in EX is on the wrong path, insert a bubble\n            ex_mem_valid <= 1'b0;\n            ex_mem_branch <= 1'b0;\n            ex_mem_is_csr <= 1'b0;\n            ex_mem_is_mret <= 1'b0;\n            ex_mem_exception <= 1'b0;\n            ex_mem_mem_read_enable <= 1'b0;\n            ex_mem_mem_write_enable <= 1'b0;\n            ex_mem_reg_write_enable <= 1'b0;\n",
                ''),
               (CPU, 'ex_mem_valid <= id_ex_valid;',
                'ex_mem_valid <= id_ex_valid && !(branch_condition_met || trap_mem || mret_mem);'),
               (CPU, 'assign csr_we = ex_mem_valid && ',
                'assign csr_we = ')],
        expect="killed", killer="[FAIL] mem[0x1f0] csr write behind taken branch",
        sva="a_csr_write_retires",
    ),
    dict(
        id="m81_csr_write_late",
        desc="CSRs are written in WB, one cycle late: the next CSR instruction reads the old value",
        edits=[(CSR_FILE, 'input         we,',
                'input         we_mem,'),
               (CSR_FILE, 'input  [31:0] wdata,',
                'input  [31:0] wdata_mem,'),
               (CSR_FILE, '    logic        mie, mpie;',
                '    logic we; logic [11:0] waddr; logic [31:0] wdata;\n    always_ff @(posedge clk) begin we <= we_mem && !reset; waddr <= addr; wdata <= wdata_mem; end\n    logic        mie, mpie;'),
               (CSR_FILE, 'else if (we) begin\n            case (addr)',
                'else if (we) begin\n            case (waddr)'),
               (CPU, '.we(csr_we)',
                '.we_mem(csr_we)'),
               (CPU, '.wdata(csr_wdata)',
                '.wdata_mem(csr_wdata)')],
        expect="killed", killer="[FAIL] mem[0x1e8] csr read behind csr write",
    ),
    # Exceptions and MRET
    dict(
        id="m88_mepc_plus4",
        desc="exception: mepc is the next instruction, not the one with the exception",
        edits=[(CPU, '.trap_pc(ex_mem_pc),',
                '.trap_pc(ex_mem_pc_plus4),')],
        expect="killed", killer="[FAIL] mem[0x208] ecall: mepc is its own address",
    ),
    dict(
        id="m91_mie_stays_on",
        desc="exception: interrupts stay on in the handler",
        edits=[(CSR_FILE, "mie    <= 1'b0; // no interrupts in the handler",
                'mie    <= mie;')],
        expect="killed", killer="[FAIL] mem[0x214] ecall: mstatus, mie to mpie",
    ),
    dict(
        id="m93_trap_keeps_ex",
        desc="exception: the instruction in EX is not flushed",
        edits=[(CPU, 'end else if (branch_condition_met || trap_mem || mret_mem) begin',
                'end else if (branch_condition_met || mret_mem) begin')],
        expect="killed", killer="[FAIL] mem[0x200] ecall, mret: stores behind them do nothing",
        sva="a_trap_flushes",
    ),
    dict(
        id="m95_mret_keeps_ex",
        desc="MRET: the instruction in EX is not flushed",
        edits=[(CPU, 'end else if (branch_condition_met || trap_mem || mret_mem) begin',
                'end else if (branch_condition_met || trap_mem) begin')],
        expect="killed", killer="[FAIL] mem[0x200] ecall, mret: stores behind them do nothing",
        sva="a_mret_flushes",
    ),
    dict(
        id="m97_jump_over_trap",
        desc="PC select: a jump in EX wins over an exception in MEM",
        edits=[(CPU, 'if (trap_mem) begin\n            pc_next = mtvec;',
                'if (trap_mem && !jump_taken_ex) begin\n            pc_next = mtvec;')],
        expect="killed", killer="[FAIL] mem[0x248] jump behind ecall",
    ),
    dict(
        id="m130_younger_cause",
        desc="two exceptions: mcause is that of the younger instruction in EX, which was found first",
        edits=[(CPU, '.trap_cause(trap_cause),',
                '.trap_cause(id_ex_exception ? id_ex_cause : ex_mem_cause),')],
        expect="killed", killer="[FAIL] mem[0x3f0] three exceptions: mcause of the oldest",
    ),
    # Illegal instructions
    dict(
        id="m101_mul_is_add",
        desc="MUL and DIV are not illegal and run as ADD and so on",
        edits=[(CPU, "OPCODE_R_TYPE: illegal = (funct7 != 7'b0000000) &&",
                "OPCODE_R_TYPE: illegal = (funct7 != 7'b0000000) && (funct7 != 7'b0000001) &&")],
        expect="killed", killer="[FAIL] mem[0x270] mtval: mul",
    ),
    dict(
        id="m137_csr_top_bit",
        desc="the top bit of the CSR number is ignored for mhartid: 0x714 is accepted",
        edits=[(CPU, "12'hF14: csr_exists = 1'b1;",
                "12'h714, 12'hF14: csr_exists = 1'b1;")],
        expect="survives", note=ONLY_DECODE,
    ),
    # Misaligned addresses
    dict(
        id="m124_store_not_checked",
        desc="misaligned stores are not checked",
        edits=[(CPU, '(id_ex_mem_read_enable || id_ex_mem_write_enable) && misaligned;',
                'id_ex_mem_read_enable && misaligned;')],
        expect="killed", killer="[FAIL] mem[0x39c] mtval: sh, address + 1",
    ),
    dict(
        id="m144_branch_target",
        desc="a misaligned branch target is not detected",
        edits=[(CPU, 'assign branch_misaligned = branch_condition_met && target_misaligned;',
                "assign branch_misaligned = 1'b0 && target_misaligned;")],
        expect="killed", killer="[FAIL] misaligned retired PC",
        sva="a_pc_aligned",
    ),
]

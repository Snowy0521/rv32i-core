"""Mutant list for run_mutants.py.

Each mutant changes the RTL in one place. A mutant is "killed" when `make test` fails on it.

Fields:
  id      short name, used as the work directory name
  desc    what the mutant breaks
  edits   list of (file, find, replace); `find` must occur exactly once in `file`
  expect  "killed" or "survives"
  killer  for killed mutants: text that must appear in the test output, so that the mutant
          is caught by the check written for it, not by accident
  note    for surviving mutants: why it is allowed to survive
  misses  for mutants that `make test` kills but another suite does not: {suite: why}.
          suite is "arch" (make arch-mutants) or "random" (make random-mutants)
  sva     the assertion in dv/sva that must catch it in `make sva-mutants`
  kind    bug category from KINDS below; required for new mutants (number > KIND_REQUIRED_AFTER)

When a known gap is closed by a new test, change its expect to "killed" and add a killer.

Checklist for a new instruction or condition: go through every kind in KINDS, and for each one
either add a mutant or say why it does not apply. Mutants picked only from "the mistake I just
made" miss the mistakes nobody made yet (DA2 r9 §3). Each kind also says what the test needs,
because a test that never creates that situation cannot kill the mutant.

Expected values come from the spec, worked out by hand, never from RTL output: a test and a
design that share one wrong idea pass together (AUIPC PC+4 in both, r9).
"""

# kind: (what the bug looks like, what the test must do to kill it)
KINDS = {
    "stuck":    ("a condition stuck at 0 or 1: branch always/never taken, write enable always 0",
                 "exercise both outcomes (taken and not taken, write and no write)"),
    "boundary": ("an off-by-one compare or range: < written as <=, shift amount 0 or 31",
                 "use equal operands and the extreme values"),
    "sign":     ("signed/unsigned mixed up: $signed missing or extra, SLT vs SLTU, LB vs LBU",
                 "use operands whose top bit is 1; with top bit 0 both readings agree"),
    "operand":  ("the wrong operand: a/b swapped, A = rs1/PC/0 mixed up, PC instead of PC + 4",
                 "make the right and wrong operand differ (e.g. a register that is not 0)"),
    "decode":   ("an opcode/funct3/funct7 condition missing or extra: ADDI decoded as SUB",
                 "use an encoding where the extra or missing bit is set (addi 1024 has imm[11:5] = 0100000)"),
    "priority": ("two sources both active and the wrong one wins: forwarding EX/MEM vs MEM/WB, branch vs jump",
                 "make both sources active in the same cycle with different values, and do not let a "
                 "later instruction hide the result (NOPs in Test 16)"),
    "lane":     ("the wrong byte lane or address bits: wstrb not shifted, wrong byte selected",
                 "use addr[1:0] != 0 and a non-zero background (0xDEADBEEF) around the written bytes"),
    "pipeline": ("a missing stall, flush, bubble or forwarding path",
                 "build the hazard: the dependent instruction right after the producer"),
}

KIND_REQUIRED_AFTER = 38  # m1..m38 predate the kind field; add kind when touching them

NO_CSR = "no CSR instructions in the programs"
CSR_FILE = "rtl/csr_file.v"
CPU = "rtl/cpu.v"
ALU = "rtl/alu.v"

# Forwarding unit conditions, used by the x0 and priority mutants
EXMEM_HIT_RS1 = "(ex_mem_valid && ex_mem_reg_write_enable && (ex_mem_rd_addr != 0) && (ex_mem_rd_addr == id_ex_rs1_addr))"
MEMWB_HIT_RS1 = "(mem_wb_valid && mem_wb_reg_write_enable && (mem_wb_rd_addr != 0) && (mem_wb_rd_addr == id_ex_rs1_addr))"
EXMEM_HIT_RS2 = EXMEM_HIT_RS1.replace("rs1", "rs2")
MEMWB_HIT_RS2 = MEMWB_HIT_RS1.replace("rs1", "rs2")

ONLY_CYCLES = "only costs cycles, the results are right; a comparison with Spike does not see time"

MUTANTS = [
    dict(
        id="m1_no_writethrough",
        desc="register file: remove same-cycle write-through",
        edits=[("rtl/register_file.v",
                "(we && waddr == raddr1) ? wdata :", "")],
        expect="killed", killer="Write-through failed",
    ),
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
        misses={"arch": "no jump directly behind a taken branch"},
    ),
    dict(
        id="m3_jalr_no_fwd",
        desc="JALR target uses rs1 without forwarding",
        edits=[(CPU,
                "jump_target_ex = (alu_a + id_ex_imm) & ~32'b1;",
                "jump_target_ex = (id_ex_rs1_data + id_ex_imm) & ~32'b1;")],
        expect="killed", killer="[FAIL] x28 jalr target",
        misses={"arch": "the JALR base is never written by one of the two instructions before"},
    ),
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
    dict(
        id="m7_x0_memwb_rs2",
        desc="x0 forwarded from MEM/WB to rs2",
        edits=[(CPU,
                "else if (mem_wb_valid && mem_wb_reg_write_enable && (mem_wb_rd_addr != 0) && (mem_wb_rd_addr == id_ex_rs2_addr)",
                "else if (mem_wb_valid && mem_wb_reg_write_enable && (mem_wb_rd_addr == id_ex_rs2_addr)")],
        expect="killed", killer="[FAIL] mem[0x2c] x0 never forwarded (MEM/WB)",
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
        id="m9_x0_memwb_rs1",
        desc="x0 forwarded from MEM/WB to rs1",
        edits=[(CPU,
                "else if (mem_wb_valid && mem_wb_reg_write_enable && (mem_wb_rd_addr != 0) && (mem_wb_rd_addr == id_ex_rs1_addr)",
                "else if (mem_wb_valid && mem_wb_reg_write_enable && (mem_wb_rd_addr == id_ex_rs1_addr)")],
        expect="killed", killer="[FAIL] mem[0x2c] x0 never forwarded (MEM/WB)",
        sva="a_x0_rs1",
    ),
    dict(
        id="m11_jalr_lsb",
        desc="JALR target keeps bit 0",
        edits=[(CPU,
                "jump_target_ex = (alu_a + id_ex_imm) & ~32'b1;",
                "jump_target_ex = (alu_a + id_ex_imm);")],
        expect="killed", killer="misaligned retired PC",
    ),
    dict(
        id="m12_jal_backward",
        desc="JAL target is pc - imm",
        edits=[(CPU,
                "jump_target_ex = id_ex_pc + id_ex_imm;",
                "jump_target_ex = id_ex_pc - id_ex_imm;")],
        expect="killed", killer="PC went backwards",
    ),
    dict(
        id="m13_jal_to_zero",
        desc="JAL target is 0 (program reruns from the start)",
        edits=[(CPU,
                "jump_target_ex = id_ex_pc + id_ex_imm;",
                "jump_target_ex = 32'b0;")],
        expect="killed", killer="PC went backwards",
    ),
    dict(
        id="m14_no_load_use_stall",
        desc="hazard unit: never stall on load-use",
        edits=[(CPU,
                "assign stall = id_ex_valid && id_ex_mem_to_reg &&",
                "assign stall = 1'b0 && id_ex_valid && id_ex_mem_to_reg &&")],
        expect="killed", killer="[FAIL] x10 load-use stall",
        misses={"arch": "no load is followed directly by an instruction that uses it"},
        sva="a_load_use",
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
        id="m16_fwd_priority_rs2",
        desc="forwarding: MEM/WB wins over EX/MEM for rs2",
        edits=[
            (CPU,
             "if " + EXMEM_HIT_RS2 + " begin",
             "if (" + EXMEM_HIT_RS2 + " && !" + MEMWB_HIT_RS2 + ") begin"),
            (CPU,
             " &&\n        !" + EXMEM_HIT_RS2 + ") begin\n            forward_b = 2'b01;",
             ") begin\n            forward_b = 2'b01;"),
        ],
        expect="killed", killer="[FAIL] mem[0x34] forwarding priority rs2",
    ),
    dict(
        id="m17_no_branch_bubble",
        desc="taken branch does not turn the instruction in EX into a bubble (a real bug, fixed)",
        edits=[(CPU,
                "end else if (branch_condition_met) begin\n"
                "            // Taken branch in MEM",
                "end else if (1'b0) begin\n"
                "            // Taken branch in MEM")],
        expect="killed", killer="[FAIL] x14 skipped by branch",
        sva="a_branch_flushes",
    ),
    dict(
        id="m18_no_store_data_fwd",
        desc="store data is not forwarded (a real bug, fixed)",
        edits=[(CPU,
                "ex_mem_rs2_data <= alu_b_fwd;",
                "ex_mem_rs2_data <= id_ex_rs2_data;")],
        expect="killed", killer="[FAIL] mem[0x10] store data forward",
    ),
    dict(
        id="m19_no_jump_flush",
        desc="JAL/JALR do not flush IF/ID and ID/EX",
        edits=[(CPU,
                "assign flush = jump_taken_ex || branch_condition_met;",
                "assign flush = branch_condition_met;")],
        expect="killed", killer="PC went backwards",
        sva="a_jump_flushes",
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
        id="m21a_no_memwb_fwd_rs1",
        desc="forwarding: MEM/WB forwarding never selected for rs1",
        edits=[(CPU, "forward_a = 2'b01;", "forward_a = 2'b00;")],
        expect="killed", killer="[FAIL] x10 load-use stall",
    ),
    dict(
        id="m21b_no_memwb_fwd_rs2",
        desc="forwarding: MEM/WB forwarding never selected for rs2",
        edits=[(CPU, "forward_b = 2'b01;", "forward_b = 2'b00;")],
        expect="killed", killer="[FAIL] x8 MEM/WB forward",
    ),
    dict(
        id="m22_utype_reads_rs1",
        desc="rs1 not gated by uses_rs1: U-type (LUI/AUIPC) and JAL read their immediate bits as rs1",
        edits=[(CPU,
                "assign rs1_addr = uses_rs1 ? if_id_instruction[19:15] : 5'd0;",
                "assign rs1_addr = if_id_instruction[19:15];")],
        expect="killed", killer="[FAIL] mem[0x38] lui",
    ),
    dict(
        id="m23_auipc_pc_plus4",
        desc="AUIPC adds PC+4 instead of its own PC",
        edits=[(CPU,
                "assign alu_a = (id_ex_opcode == OPCODE_AUIPC) ? id_ex_pc : alu_a_fwd;",
                "assign alu_a = (id_ex_opcode == OPCODE_AUIPC) ? id_ex_pc_plus4 : alu_a_fwd;")],
        expect="killed", killer="[FAIL] mem[0x3c] auipc",
    ),
    dict(
        id="m24_sra_unsigned",
        desc="ALU: SRA computes SRL (arithmetic shift becomes logical)",
        edits=[(ALU, "result = $signed(a) >>> b[4:0];", "result = a >>> b[4:0];")],
        expect="killed", killer="[FAIL] mem[0x48] sra",
    ),
    dict(
        id="m25_addi_as_sub",
        desc="ALU control: ADDI with imm[11:5] = 0100000 decodes as SUB",
        edits=[(CPU, " && (id_ex_opcode == OPCODE_R_TYPE)", "")],
        expect="killed", killer="[FAIL] mem[0x60] addi 1024",
    ),
    dict(
        id="m26_slt_unsigned",
        desc="ALU: SLT compares unsigned (the original SLT/SLTI bug)",
        edits=[(ALU, "($signed(a) < $signed(b))", "(a < b)")],
        expect="killed", killer="[FAIL] mem[0x78] slt",
    ),
    dict(
        id="m27_branch_uses_sub",
        desc="ALU control: BLT/BGE compute SUB instead of SLT, so the branch tests bit 0 of a - b",
        edits=[(CPU, "3'b100, 3'b101: alu_control = 4'b0111;", "3'b100, 3'b101: alu_control = 4'b0110;")],
        expect="killed", killer="[FAIL] mem[0x64] blt taken",
    ),
    dict(
        id="m28_blt_always",
        desc="branch: BLT is always taken",
        edits=[(CPU, "3'b100: branch_condition_met = ex_mem_alu_result[0];", "3'b100: branch_condition_met = 1'b1;")],
        expect="killed", killer="[FAIL] mem[0x88] blt equal not taken",
    ),
    dict(
        id="m29_bge_never",
        desc="branch: BGE is never taken",
        edits=[(CPU, "3'b101: branch_condition_met = ~ex_mem_alu_result[0];", "3'b101: branch_condition_met = 1'b0;")],
        expect="killed", killer="[FAIL] mem[0x8c] bge equal taken",
    ),
    dict(
        id="m30_slt_le",
        desc="ALU: SLT computes <= instead of <",
        edits=[(ALU, "$signed(a) < $signed(b)", "$signed(a) <= $signed(b)")],
        expect="killed", killer="[FAIL] mem[0x88] blt equal not taken",
    ),
    dict(
        id="m31_sltu_le",
        desc="ALU: SLTU computes <= instead of <",
        edits=[(ALU, "ALU_SLTU: result = (a < b)", "ALU_SLTU: result = (a <= b)")],
        expect="killed", killer="[FAIL] mem[0x98] bgeu equal taken",
    ),
    dict(
        id="m32_bltu_signed",
        desc="ALU control: BLTU/BGEU use the signed compare (SLT) instead of SLTU",
        edits=[(CPU, "3'b110, 3'b111: alu_control = 4'b0101;", "3'b110, 3'b111: alu_control = 4'b0111;")],
        expect="killed", killer="[FAIL] mem[0x6c] bltu not taken",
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
    dict(
        id="m35_sh_no_shift",
        desc="MEM: SH wstrb ignores addr[1:0] and always writes bytes 1:0",
        edits=[(CPU, "store_wstrb = 4'b0011 << ex_mem_alu_result[1:0];", "store_wstrb = 4'b0011;")],
        expect="killed", killer="[FAIL] mem[0xc4] sh bytes 3:2",
    ),
    dict(
        id="m36_jal_over_branch",
        desc="PC select: a JAL in EX wins over a taken branch in MEM (JALR still loses)",
        edits=[(CPU,
                "if (branch_condition_met) begin\n"
                "            pc_next = ex_mem_pc_branch;\n",
                "if (jump_taken_ex && id_ex_opcode == OPCODE_JAL) begin\n"
                "            pc_next = jump_target_ex;\n"
                "        end else if (branch_condition_met) begin\n"
                "            pc_next = ex_mem_pc_branch;\n")],
        expect="killed", killer="[FAIL] mem[0xb8] branch target over jal",
        misses={"arch": "no jump directly behind a taken branch"},
    ),
    dict(
        id="m37_rs2_not_gated",
        desc="rs2 not gated by uses_rs2: I-type immediate bits [24:20] cause false load-use stalls",
        edits=[(CPU,
                "assign rs2_addr = uses_rs2 ? if_id_instruction[24:20] : 5'd0;",
                "assign rs2_addr = if_id_instruction[24:20];")],
        expect="killed", killer="[FAIL] stalls: addi imm[4:0] = lw rd",
        misses={"arch": ONLY_CYCLES, "random": ONLY_CYCLES},
        sva="a_stall_needed",
    ),
    dict(
        id="m38_lhu_sign_extend",
        desc="MEM: LHU sign-extends instead of zero-extending",
        edits=[(CPU, "3'b101:  load_data = {16'b0, load_shifted[15:0]};",
                     "3'b101:  load_data = {{16{load_shifted[15]}}, load_shifted[15:0]};")],
        expect="killed", killer="[FAIL] mem[0xc8] lhu sign 1",
    ),
    dict(
        id="m39_wrong_path_store",
        desc="taken branch only clears valid in EX/MEM, and the memory write ignores valid: a wrong-path "
             "store writes memory without retiring, so the trace stays right",
        edits=[(CPU,
                "        end else if (branch_condition_met) begin\n"
                "            // Taken branch in MEM: the instruction in EX is on the wrong path, insert a bubble\n"
                "            ex_mem_valid <= 1'b0;\n"
                "            ex_mem_branch <= 1'b0;\n"
                "            ex_mem_is_csr <= 1'b0;\n"
                "            ex_mem_mem_read_enable <= 1'b0;\n"
                "            ex_mem_mem_write_enable <= 1'b0;\n"
                "            ex_mem_reg_write_enable <= 1'b0;\n", ""),
               (CPU, "ex_mem_valid <= id_ex_valid;", "ex_mem_valid <= id_ex_valid && !branch_condition_met;"),
               (CPU, ".mem_write(ex_mem_valid && ex_mem_mem_write_enable)", ".mem_write(ex_mem_mem_write_enable)")],
        expect="killed", killer="[FAIL] mem[0x64] blt taken", kind="pipeline",
        misses={"arch": "no store directly behind a taken branch"},
        sva="a_store_retires",
    ),
    dict(
        id="m40_wrong_path_store_jump",
        desc="like m39 for a jump: it only clears valid in ID/EX, and the memory write ignores valid",
        edits=[(CPU, "end else if (stall || flush) begin", "end else if (stall || branch_condition_met) begin"),
               (CPU, "id_ex_valid <= if_id_valid;", "id_ex_valid <= if_id_valid && !jump_taken_ex;"),
               (CPU, ".mem_write(ex_mem_valid && ex_mem_mem_write_enable)", ".mem_write(ex_mem_mem_write_enable)")],
        expect="killed", killer="[FAIL] mem[0xcc] wrong-path store behind jal", kind="pipeline",
        misses={"arch": "no store directly behind a jump"},
        sva="a_store_retires",
    ),
    dict(
        id="m41_wrong_path_store_second",
        desc="like m39 for the second instruction behind a taken branch: only valid is cleared in ID/EX",
        edits=[(CPU, "end else if (stall || flush) begin", "end else if (stall || jump_taken_ex) begin"),
               (CPU, "id_ex_valid <= if_id_valid;", "id_ex_valid <= if_id_valid && !branch_condition_met;"),
               (CPU, ".mem_write(ex_mem_valid && ex_mem_mem_write_enable)", ".mem_write(ex_mem_mem_write_enable)")],
        expect="killed", killer="[FAIL] mem[0xd0] wrong-path store, second", kind="pipeline",
        misses={"arch": "no store as the second instruction behind a taken branch"},
        sva="a_store_retires",
    ),
    dict(
        id="m42_stall_over_branch_pc",
        desc="PC select: a load-use stall wins over a taken branch, so the branch target is lost",
        edits=[(CPU, "if (branch_condition_met) begin\n            pc_next = ex_mem_pc_branch;",
                     "if (stall) begin\n            pc_next = pc;\n"
                     "        end else if (branch_condition_met) begin\n            pc_next = ex_mem_pc_branch;")],
        expect="killed", killer="[FAIL] mem[0xd4] load-use behind taken branch", kind="priority",
        misses={"arch": "no load-use pair directly behind a taken branch"},
    ),
    dict(
        id="m43_stall_over_flush",
        desc="IF/ID: a load-use stall wins over the flush, so a wrong-path instruction survives",
        edits=[(CPU, "if (reset || flush) begin", "if (reset || (flush && !stall)) begin")],
        expect="killed", killer="[FAIL] mem[0xd4] load-use behind taken branch", kind="priority",
        misses={"arch": "no load-use pair directly behind a taken branch"},
        sva="a_branch_flushes",
    ),
    dict(
        id="m44_stall_pc_moves",
        desc="PC select: the PC is not held in a load-use stall, so the instruction in IF is lost",
        edits=[(CPU, "        end else if (stall) begin\n            pc_next = pc; // Hold the PC value during stall\n", "")],
        expect="killed", killer="[FAIL] mem[0x8] sw", kind="pipeline",
        misses={"arch": "no load is followed directly by an instruction that uses it"},
        sva="a_stall_holds",
    ),
    dict(
        id="m45_stall_if_id_moves",
        desc="IF/ID is not held in a load-use stall, so the instruction waiting in ID is lost",
        edits=[(CPU, "end else if (!stall) begin", "end else begin")],
        expect="killed", killer="PC went backwards: retired pc=0x0000002c after pc=0x0000002c", kind="pipeline",
        misses={"arch": "no load is followed directly by an instruction that uses it"},
        sva="a_stall_holds",
    ),
    dict(
        id="m46_branch_keeps_id",
        desc="a taken branch does not clear ID/EX, so the second instruction behind it is executed",
        edits=[(CPU, "end else if (stall || flush) begin", "end else if (stall || jump_taken_ex) begin")],
        expect="killed", killer="PC went backwards: retired pc=0x00000044 after pc=0x00000044", kind="pipeline",
        sva="a_branch_flushes",
    ),
    dict(
        id="m47_branch_keeps_if",
        desc="a taken branch does not clear IF/ID, so the third instruction behind it is executed",
        edits=[(CPU, "if (reset || flush) begin", "if (reset || jump_taken_ex) begin")],
        expect="killed", killer="PC went backwards: retired pc=0x00000160 after pc=0x00000164", kind="pipeline",
        sva="a_branch_flushes",
    ),
    dict(
        id="m48_jump_keeps_id",
        desc="a jump does not clear ID/EX, so the instruction directly behind it is executed",
        edits=[(CPU, "end else if (stall || flush) begin", "end else if (stall || branch_condition_met) begin")],
        expect="killed", killer="[FAIL] x17 skipped by jal", kind="pipeline",
        sva="a_jump_flushes",
    ),
    dict(
        id="m49_jump_keeps_if",
        desc="a jump does not clear IF/ID, so the second instruction behind it is executed",
        edits=[(CPU, "if (reset || flush) begin", "if (reset || branch_condition_met) begin")],
        expect="killed", killer="PC went backwards: retired pc=0x00000050 after pc=0x00000050", kind="pipeline",
        sva="a_jump_flushes",
    ),
    dict(
        id="m50_jump_clears_itself",
        desc="a jump also clears EX/MEM, so it does not retire and rd does not get PC + 4",
        edits=[(CPU,
                "end else if (branch_condition_met) begin\n"
                "            // Taken branch in MEM",
                "end else if (flush) begin\n"
                "            // Taken branch in MEM")],
        expect="killed", killer="[FAIL] x16 jal return address", kind="pipeline",
        sva="a_jump_flushes",
    ),
    dict(
        id="m51_one_forward_only",
        desc="rs2 is not forwarded in a cycle in which rs1 is, so an instruction gets at most one new operand",
        edits=[(CPU, "case (forward_b)", "case (forward_a != 2'b00 ? 2'b00 : forward_b)")],
        expect="killed", killer="[FAIL] mem[0xd8] forward EX/MEM + EX/MEM", kind="pipeline",
    ),
    dict(
        id="m52_bne_as_beq",
        desc="branch: BNE is taken if the operands are equal, like BEQ",
        edits=[(CPU, "3'b001: branch_condition_met = ~ex_mem_zero;", "3'b001: branch_condition_met = ex_mem_zero;")],
        expect="killed", killer="[FAIL] mem[0xe8] bne equal not taken", kind="decode",
    ),
    dict(
        id="m53_ori_as_xori",
        desc="ALU control: ORI computes XOR, OR is right",
        edits=[(CPU, "3'b110: alu_control = 4'b0001; // OR",
                     "3'b110: alu_control = (id_ex_opcode == OPCODE_ARITH) ? 4'b0011 : 4'b0001; // OR")],
        expect="killed", killer="[FAIL] mem[0x104] ori", kind="decode",
    ),
    dict(
        id="m54_fence_writes_rd",
        desc="decoder: FENCE writes the reserved rd field instead of ignoring it",
        edits=[(CPU, "                default: begin\n                end\n",
                     "                default: begin\n                    reg_write_enable = 1'b1;\n                end\n")],
        expect="killed", killer="[FAIL] mem[0x10c] fence does not write rd", kind="decode",
        misses={"arch": "every fence has rd = x0", "random": "riscv-dv runs with +no_fence=1"},
    ),
    dict(
        id="m55_no_stall_load",
        desc="hazard unit: no stall if the instruction that needs the loaded value is a load (its base address)",
        edits=[(CPU, "assign stall = id_ex_valid && id_ex_mem_to_reg &&",
                "assign stall = id_ex_valid && id_ex_mem_to_reg && (opcode != OPCODE_LOAD) &&")],
        expect="killed", killer="[FAIL] mem[0x118] load from a loaded address", kind="pipeline",
        misses={"arch": "no load is followed directly by an instruction that uses it"},
        sva="a_load_use",
    ),
    dict(
        id="m56_no_stall_store_base",
        desc="hazard unit: no stall if a store needs the loaded value as its base address; store data is right",
        edits=[(CPU, "((id_ex_rd_addr == rs1_addr) ||",
                "((id_ex_rd_addr == rs1_addr && opcode != OPCODE_STORE) ||")],
        expect="killed", killer="[FAIL] mem[0x120] store to a loaded address", kind="pipeline",
        misses={"arch": "no load is followed directly by an instruction that uses it"},
        sva="a_load_use",
    ),
    dict(
        id="m57_no_stall_branch",
        desc="hazard unit: no stall if the instruction that needs the loaded value is a branch",
        edits=[(CPU, "assign stall = id_ex_valid && id_ex_mem_to_reg &&",
                "assign stall = id_ex_valid && id_ex_mem_to_reg && (opcode != OPCODE_BRANCH) &&")],
        expect="killed", killer="[FAIL] mem[0x128] branch on a loaded rs1", kind="pipeline",
        misses={"arch": "no load is followed directly by an instruction that uses it"},
        sva="a_load_use",
    ),
    dict(
        id="m58_no_stall_jalr",
        desc="hazard unit: no stall if the instruction that needs the loaded value is a JALR (its target)",
        edits=[(CPU, "assign stall = id_ex_valid && id_ex_mem_to_reg &&",
                "assign stall = id_ex_valid && id_ex_mem_to_reg && (opcode != OPCODE_JALR) &&")],
        expect="killed", killer="[FAIL] mem[0x130] jalr to a loaded address", kind="pipeline",
        misses={"arch": "no load is followed directly by an instruction that uses it"},
        sva="a_load_use",
    ),
    dict(
        id="m59_stall_no_bubble",
        desc="ID/EX gets no bubble in a load-use stall, so the waiting instruction executes twice",
        edits=[(CPU, "end else if (stall || flush) begin", "end else if (flush) begin")],
        expect="killed", killer="PC went backwards", kind="pipeline",
        misses={"arch": "no load is followed directly by an instruction that uses it"},
        sva="a_stall_holds",
    ),
    dict(
        id="m60_jalr_behind_branch",
        desc="ID/EX is not cleared for a JALR in ID when a branch is taken, so a wrong-path ret still jumps",
        edits=[(CPU, "end else if (stall || flush) begin",
                "end else if (stall || jump_taken_ex || (branch_condition_met && opcode != OPCODE_JALR)) begin")],
        expect="killed", killer="[FAIL] mem[0x14c] branch target over a jalr in ID", kind="pipeline",
        misses={"arch": "no JALR is the second instruction behind a taken branch"},
        sva="a_branch_flushes",
    ),
    dict(
        id="m61_jalr_behind_jump",
        desc="like m60 for a jump: a JALR directly behind it still jumps",
        edits=[(CPU, "end else if (stall || flush) begin",
                "end else if (stall || branch_condition_met || (jump_taken_ex && opcode != OPCODE_JALR)) begin")],
        expect="killed", killer="[FAIL] mem[0x150] jump target over a jalr in ID", kind="pipeline",
        misses={"arch": "no JALR directly behind a jump"},
        sva="a_jump_flushes",
    ),
    dict(
        id="m62_x0_stalls",
        desc="hazard unit: a load to x0 stalls the next instruction if it reads x0 or has an unused rs field",
        edits=[(CPU, "(id_ex_rd_addr == rs2_addr)) && (id_ex_rd_addr != 0);", "(id_ex_rd_addr == rs2_addr));")],
        expect="killed", killer="[FAIL] stalls: x0 behind lw x0", kind="pipeline",
        misses={"arch": ONLY_CYCLES, "random": ONLY_CYCLES},
        sva="a_stall_needed",
    ),
    dict(
        id="m63_rs1_field_stalls",
        desc="hazard unit: compares the rs1 field even if it is immediate bits (LUI, AUIPC, JAL): false load-use stalls",
        edits=[(CPU, "((id_ex_rd_addr == rs1_addr) ||", "((id_ex_rd_addr == if_id_instruction[19:15]) ||")],
        expect="killed", killer="[FAIL] stalls: lui imm[7:3] = lw rd", kind="pipeline",
        misses={"arch": ONLY_CYCLES, "random": ONLY_CYCLES},
        sva="a_stall_needed",
    ),
    dict(
        id="m64_slow_redirect",
        desc="one stall too many after every jump and taken branch",
        edits=[(CPU, "assign pc_plus4 = pc + 32'd4;",
                "assign pc_plus4 = pc + 32'd4;\n"
                "    logic flush_q; always_ff @(posedge clk) flush_q <= !reset && flush;"),
               (CPU, "assign stall = id_ex_valid && id_ex_mem_to_reg &&",
                "assign stall = flush_q || id_ex_valid && id_ex_mem_to_reg &&")],
        expect="killed", killer="[FAIL] cycles: branch taken", kind="pipeline",
        misses={"arch": ONLY_CYCLES, "random": ONLY_CYCLES},
        sva="a_redirect_cost",
    ),
    dict(
        # Without !jump_taken_ex a JAL would stall too and hit the illegal bin stall_jump, which is not the point
        id="m65_stall_for_alu",
        desc="hazard unit: stalls for every result, not only for loads, so forwarding from EX/MEM saves nothing",
        edits=[(CPU, "id_ex_valid && id_ex_mem_to_reg &&",
                "id_ex_valid && id_ex_reg_write_enable && !jump_taken_ex &&")],
        expect="killed", killer="[FAIL] cycles: two forwarded operands", kind="pipeline",
        misses={"arch": ONLY_CYCLES, "random": ONLY_CYCLES},
        sva="a_bubble_reason",
    ),
    dict(
        id="m66_reset_pc",
        desc="reset: the first instruction is skipped",
        edits=[(CPU, "pc <= RESET_PC;",
                "pc <= RESET_PC + 4;")],
        expect="killed", killer="[FAIL] x1 addi", kind="operand",
    ),
    dict(
        id="m67_reset_keeps_if",
        desc="reset does not clear IF/ID, so an instruction is executed that was fetched during reset",
        edits=[(CPU, "if (reset || flush) begin",
                "if (flush) begin")],
        expect="killed", killer="PC went backwards", kind="pipeline",
    ),
    dict(
        id="m68_branch_imm11",
        desc="branch: bit 11 of the offset is the sign bit, wrong for targets 2 KB away or more",
        edits=[(CPU, "if_id_instruction[7], if_id",
                "if_id_instruction[31], if_id")],
        expect="killed", killer="[FAIL] mem[0x16c] branch target 2 KB away", kind="decode",
        misses={"random": "no branch or jump target in the programs is 2 KB away"},
    ),
    dict(
        id="m69_jal_imm11",
        desc="JAL: like m68",
        edits=[(CPU, "if_id_instruction[20], if_id",
                "if_id_instruction[31], if_id")],
        expect="killed", killer="[FAIL] mem[0x170] jal target 2 KB away", kind="decode",
        misses={"random": "no branch or jump target in the programs is 2 KB away"},
    ),
    dict(
        id="m70_jalr_same_reg",
        desc="JALR writes the target instead of PC + 4 if rd = rs1",
        edits=[(CPU, "            OPCODE_JAL, OPCODE_JALR: rd_data_wb = mem_wb_pc_plus4;",
                "            OPCODE_JAL: rd_data_wb = mem_wb_pc_plus4;\n            OPCODE_JALR: rd_data_wb = (mem_wb_instruction[11:7] == mem_wb_instruction[19:15]) ? mem_wb_alu_result : mem_wb_pc_plus4;")],
        expect="killed", killer="[FAIL] mem[0x164] jalr with rd = rs1", kind="operand",
    ),
    dict(
        id="m71_store_offset_unsigned",
        desc="store: the offset is not sign-extended",
        edits=[(CPU, 'imm = {{21{if_id_instruction[31]}}, if_id_instruction[30:25], if_id_instruction[11:7]};',
                "imm = {20'b0, if_id_instruction[31:25], if_id_instruction[11:7]};")],
        expect="killed", killer="[FAIL] mem[0x154] store with a negative offset", kind="sign",
    ),
    dict(
        id="m72_load_offset_unsigned",
        desc="load: the offset is not sign-extended (ADDI and JALR are right)",
        edits=[(CPU, "imm = {{21{if_id_instruction[31]}}, if_id_instruction[30:20]};",
                "imm = {{21{if_id_instruction[31] && opcode != OPCODE_LOAD}}, if_id_instruction[30:20]};")],
        expect="killed", killer="[FAIL] mem[0x158] load with a negative offset", kind="sign",
    ),
    dict(
        id="m73_rs2_number",
        desc="the top bit of the rs2 number is lost: x16 to x31 read x0 to x15",
        edits=[(CPU, "uses_rs2 ? if_id_instruction[24:20] : 5'd0;",
                "uses_rs2 ? {1'b0, if_id_instruction[23:20]} : 5'd0;")],
        expect="killed", killer="[FAIL] mem[0x168] rs2 = x31", kind="decode",
    ),
    dict(
        id="m74_csr_set_clear",
        desc="CSRRS clears bits and CSRRC sets them",
        edits=[(CPU, "2'b10:   csr_wdata",
                "2'b11:   csr_wdata"),
               (CPU, "2'b11:   csr_wdata = csr_rdata & ~",
                "2'b10:   csr_wdata = csr_rdata & ~")],
        expect="killed", killer="[FAIL] mem[0x18c] csrrs, new value", kind="decode",
        misses={"arch": NO_CSR},
    ),
    dict(
        id="m75_csr_rd_new",
        desc="CSR instructions write the new value of the CSR to rd, not the old one",
        edits=[(CPU, 'ex_mem_is_csr ? csr_rdata',
                'ex_mem_is_csr ? csr_wdata')],
        expect="killed", killer="[FAIL] mem[0x180] csrrw, old value to rd", kind="operand",
        misses={"arch": NO_CSR},
    ),
    dict(
        id="m76_csrrw_x0",
        desc="CSRRW with x0 does not write, as if it were CSRRS",
        edits=[(CPU, "(ex_mem_funct3[1:0] == 2'b01 || rs1_field != 5'd0)",
                "(rs1_field != 5'd0)")],
        expect="killed", killer="[FAIL] mem[0x1b0] csrrw with x0 writes", kind="decode",
        misses={"arch": NO_CSR},
    ),
    dict(
        id="m77_mepc_low_bits",
        desc="mepc: the two lowest bits can be written",
        edits=[(CSR_FILE, 'logic [31:2] mepc;',
                'logic [31:0] mepc;'),
               (CSR_FILE, "mepc     <= 30'b0;",
                "mepc     <= 32'b0;"),
               (CSR_FILE, "{mepc, 2'b0}",
                'mepc'),
               (CSR_FILE, 'mepc     <= wdata[31:2];',
                'mepc     <= wdata;')],
        expect="killed", killer="[FAIL] mem[0x1c0] mepc, all ones", kind="decode",
        misses={"arch": NO_CSR},
    ),
    dict(
        id="m78_csr_imm_is_reg",
        desc="CSRRWI, CSRRSI and CSRRCI take the 5 bits as a register number",
        edits=[(CPU, '(is_csr && !funct3[2])',
                'is_csr'),
               (CPU, "imm = funct3[2] ? {27'b0, if_id_instruction[19:15]} : 32'b0;",
                "imm = 32'b0;")],
        expect="killed", killer="[FAIL] mem[0x19c] csrrwi, new value", kind="operand",
        misses={"arch": NO_CSR},
    ),
    dict(
        id="m79_no_stall_csr_rd",
        desc="hazard unit: no stall if the next instruction needs rd of a CSR instruction",
        edits=[(CPU, 'assign stall = id_ex_valid && id_ex_mem_to_reg &&',
                'assign stall = id_ex_valid && id_ex_mem_read_enable &&')],
        expect="killed", killer="[FAIL] cycles: rd of a csr instruction, used at once", kind="pipeline",
        misses={"arch": NO_CSR},
        sva="a_load_use",
    ),
    dict(
        id="m80_wrong_path_csr",
        desc="like m39 for CSRs: a CSR instruction behind a taken branch writes the CSR without retiring",
        edits=[(CPU, "        end else if (branch_condition_met) begin\n            // Taken branch in MEM: the instruction in EX is on the wrong path, insert a bubble\n            ex_mem_valid <= 1'b0;\n            ex_mem_branch <= 1'b0;\n            ex_mem_is_csr <= 1'b0;\n            ex_mem_mem_read_enable <= 1'b0;\n            ex_mem_mem_write_enable <= 1'b0;\n            ex_mem_reg_write_enable <= 1'b0;\n",
                ''),
               (CPU, 'ex_mem_valid <= id_ex_valid;',
                'ex_mem_valid <= id_ex_valid && !branch_condition_met;'),
               (CPU, 'assign csr_we = ex_mem_valid && ',
                'assign csr_we = ')],
        expect="killed", killer="[FAIL] mem[0x1f0] csr write behind taken branch", kind="pipeline",
        misses={"arch": NO_CSR},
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
        expect="killed", killer="[FAIL] mem[0x1e8] csr read behind csr write", kind="pipeline",
        misses={"arch": NO_CSR},
    ),
    dict(
        id="m82_mpp_zero",
        desc="mstatus: the field for the previous mode reads 0 (user mode), not 3",
        edits=[(CSR_FILE, "{19'b0, 2'b11, 3'b0,",
                "{19'b0, 2'b00, 3'b0,")],
        expect="killed", killer="[FAIL] mem[0x1b4] mstatus, all ones", kind="stuck",
        misses={"arch": NO_CSR},
    ),
    dict(
        id="m83_mtval_writes_mcause",
        desc="a write to mtval also changes mcause",
        edits=[(CSR_FILE, 'MTVAL:    mtval    <= wdata;',
                'MTVAL: begin mtval <= wdata; mcause <= wdata; end')],
        expect="killed", killer="[FAIL] mem[0x1e0] mcause", kind="decode",
        misses={"arch": NO_CSR},
    ),
    dict(
        id="m84_reset_mie",
        desc="reset: interrupts are on",
        edits=[(CSR_FILE, "mie      <= 1'b0;",
                "mie      <= 1'b1;")],
        expect="killed", killer="[FAIL] mem[0x1f8] mstatus after reset", kind="stuck",
        misses={"arch": NO_CSR},
    ),
    dict(
        id="m85_no_stall_csr_rs1",
        desc="hazard unit: no stall if the instruction that needs the loaded value is a CSR instruction",
        edits=[(CPU, 'assign stall = id_ex_valid && id_ex_mem_to_reg &&',
                'assign stall = id_ex_valid && id_ex_mem_to_reg && (opcode != OPCODE_SYSTEM) &&')],
        expect="killed", killer="[FAIL] mem[0x1ec] csr write of a loaded value", kind="pipeline",
        misses={"arch": NO_CSR},
        sva="a_load_use",
    ),
    dict(
        id="m86_csrrs_x0_writes",
        desc="CSRRS and CSRRC also write if rs1 is x0: the old value, so only the write itself can be seen",
        edits=[(CPU, "(ex_mem_funct3[1:0] == 2'b01 || rs1_field != 5'd0)",
                "(ex_mem_funct3[1:0] == 2'b01 || rs1_field == rs1_field)")],
        expect="killed", killer="[FAIL] csrrs with x0 only reads", kind="decode",
        misses={"arch": NO_CSR},
    ),
    dict(
        id="m87_csrrs_zero_value",
        desc="CSRRS and CSRRC do not write if rs1 holds 0: looks at the value, not at the number of the register",
        edits=[(CPU, "(ex_mem_funct3[1:0] == 2'b01 || rs1_field != 5'd0)",
                "(ex_mem_funct3[1:0] == 2'b01 || csr_operand != 32'd0)")],
        expect="killed", killer="[FAIL] csrrs with a register that is 0 writes", kind="decode",
        misses={"arch": NO_CSR},
    ),
]

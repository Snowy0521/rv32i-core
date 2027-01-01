// Functional coverage of cpu.v, bound like the assertions in dv/sva: did the tests create the situations
// that are hard for the pipeline? `make cov` runs all tests with it and prints the bins.
//
// In a cross, Verilator 5.053 ignores ignore_bins (only a COVERIGN warning) and counts impossible
// combinations as holes. So a combination is one coverpoint over all its signals, with a bin for each case.
module cpu_cov (
    input logic clk,
    input logic reset,
    input logic stall,                // load-use: the instruction in ID has to wait one cycle
    input logic jump_taken_ex,        // there is a jump in EX
    input logic branch_condition_met, // the branch in MEM is taken
    input logic trap_mem,             // the instruction in MEM has an exception
    input logic mret_mem,             // there is an MRET in MEM
    input logic ex_mem_valid,         // there is an instruction in MEM, not a bubble
    input logic [31:0] ex_mem_instruction,
    input logic [31:0] ex_mem_alu_result, // load, store: the address; illegal CSR instruction: rs1
    input logic [31:0] alu_result,        // the same in EX
    input logic [31:0] id_ex_instruction,
    input logic [31:0] if_id_instruction,
    input logic id_ex_valid,          // there is an instruction in EX, not a bubble
    input logic [1:0] forward_a,      // where EX takes rs1 and rs2 from
    input logic [1:0] forward_b,
    input logic id_ex_branch,         // the instruction in EX is a conditional branch
    input logic [2:0] id_ex_funct3,   // which one
    input logic [31:0] alu_a_fwd,     // rs1 and rs2 in EX, after forwarding
    input logic [31:0] alu_b_fwd,
    input logic [31:0] id_ex_imm,     // the immediate of the instruction in EX
    input logic if_id_valid,          // there is an instruction in ID
    input logic [6:0] id_ex_opcode,   // the instruction in EX
    input logic [31:0] instruction,   // the instruction in IF
    input logic mem_wb_valid,         // the instruction in WB retires
    input logic [31:0] mem_wb_instruction,
    input logic [31:0] rd_data_wb,    // the value it writes to rd
    input logic [31:0] mem_wb_alu_result, // for a CSR instruction: rs1 or the immediate
    input logic csr_mie,              // in mstatus, connected by hand below
    input logic csr_mpie
);
    localparam logic [6:0] OP = 7'h33, OP_IMM = 7'h13, LOAD = 7'h03, STORE = 7'h23, BRANCH = 7'h63,
                           JALR = 7'h67, JAL = 7'h6F, LUI = 7'h37, AUIPC = 7'h17, FENCE = 7'h0F, SYSTEM = 7'h73,
                           // no opcodes, see kind()
                           TRAP = 7'h7F,    // ECALL, EBREAK and MRET
                           ILLEGAL = 7'h7E;

    // Why an encoding is illegal. Written from the ISA manual, not from the decoder in cpu.v.
    typedef enum logic [3:0] {
        LEGAL,
        OTHER_OPCODE,   // also 16-bit instructions
        LOAD_FUNCT3, STORE_FUNCT3, BRANCH_FUNCT3, JALR_FUNCT3, FENCE_FUNCT3,
        SHIFT_FUNCT7,   // SLLI, SRLI, SRAI
        OP_FUNCT7,      // register-register, mostly MUL and DIV
        OTHER_SYSTEM,   // WFI, SRET, funct3 = 4 and so on
        NO_CSR,         // the CSR does not exist
        READ_ONLY_CSR   // a write to mhartid
    } reason_t;

    function automatic reason_t why_illegal(logic [31:0] insn);
        logic [2:0] f3;
        logic [6:0] f7;
        f3 = insn[14:12];
        f7 = insn[31:25];
        case (insn[6:0])
            LUI, AUIPC, JAL: return LEGAL;
            JALR:    return f3 == 3'd0 ? LEGAL : JALR_FUNCT3;
            FENCE:   return f3 == 3'd0 ? LEGAL : FENCE_FUNCT3;
            BRANCH:  return f3 inside {3'd2, 3'd3} ? BRANCH_FUNCT3 : LEGAL;
            LOAD:    return f3 inside {3'd3, 3'd6, 3'd7} ? LOAD_FUNCT3 : LEGAL;
            STORE:   return f3 inside {3'd0, 3'd1, 3'd2} ? LEGAL : STORE_FUNCT3;
            OP_IMM:  return f3 inside {3'd1, 3'd5} && f7 != 7'h00 && !(f3 == 3'd5 && f7 == 7'h20) ? SHIFT_FUNCT7 : LEGAL;
            OP:      return f7 == 7'h00 || (f7 == 7'h20 && f3 inside {3'd0, 3'd5}) ? LEGAL : OP_FUNCT7;
            SYSTEM: begin
                if (f3[1:0] == 2'd0)
                    return insn inside {32'h0000_0073, 32'h0010_0073, 32'h3020_0073} ? LEGAL : OTHER_SYSTEM;
                if (insn[31:20] inside {12'h300, 12'h305, 12'h340, 12'h341, 12'h342, 12'h343}) return LEGAL;
                if (insn[31:20] != 12'hF14) return NO_CSR;
                return f3[1:0] == 2'd1 || insn[19:15] != 5'd0 ? READ_ONLY_CSR : LEGAL;
            end
            default: return OTHER_OPCODE;
        endcase
    endfunction

    // What wants to change the normal flow in this cycle. When two do, one must win.
    covergroup cg_control;
        control: coverpoint {stall, branch_condition_met, jump_taken_ex} {
            bins none         = {3'b000};
            bins jump         = {3'b001};
            bins branch       = {3'b010};
            bins branch_jump  = {3'b011}; // the jump is on the wrong path
            bins stall        = {3'b100};
            bins stall_branch = {3'b110}; // the load-use pair is on the wrong path
            // Impossible: a stall needs a load or CSR instruction in EX, a jump needs JAL or JALR there. Stops the simulation.
            illegal_bins stall_jump = {3'b101, 3'b111};
        }
    endgroup

    // Where EX really took the two operands from: the choice of the core, right or wrong. A missing forward counts
    // as no_fwd here; which dependencies the programs contain is in cg_depend. Only instructions whose result counts: a
    // bubble keeps old register numbers that can still match, and a taken branch, exception or MRET in MEM flushes EX.
    covergroup cg_forward;
        rs1: coverpoint forward_a {
            bins no_fwd = {2'b00};
            bins mem_wb = {2'b01};
            bins ex_mem = {2'b10};
            illegal_bins unused = {2'b11};
        }
        rs2: coverpoint forward_b {
            bins no_fwd = {2'b00};
            bins mem_wb = {2'b01};
            bins ex_mem = {2'b10};
            illegal_bins unused = {2'b11};
        }
        rs1_x_rs2: cross rs1, rs2;
    endgroup

    // What each branch compares. Taken or not taken is not enough: a BGE that is really "greater than" is
    // wrong only for equal operands, and a BLT that is really BLTU only if the two comparisons disagree.
    logic less_signed, less_unsigned;
    logic [1:0] order; // as the branch itself sees it: BLTU and BGEU have funct3[1] = 1
    assign less_signed   = $signed(alu_a_fwd) < $signed(alu_b_fwd);
    assign less_unsigned = alu_a_fwd < alu_b_fwd;
    assign order = {alu_a_fwd == alu_b_fwd, id_ex_funct3[1] ? less_unsigned : less_signed};

    covergroup cg_branch;
        branch: coverpoint id_ex_funct3 {
            bins beq  = {3'b000};
            bins bne  = {3'b001};
            bins blt  = {3'b100};
            bins bge  = {3'b101};
            bins bltu = {3'b110};
            bins bgeu = {3'b111};
        }
        order: coverpoint order {
            bins greater = {2'b00};
            bins less    = {2'b01};
            bins equal   = {2'b10};
        }
        branch_x_order: cross branch, order;
        // Signed and unsigned give different answers: the top bits of rs1 and rs2 differ
        signs_differ: coverpoint id_ex_funct3 iff (less_signed != less_unsigned) {
            bins blt  = {3'b100};
            bins bge  = {3'b101};
            bins bltu = {3'b110};
            bins bgeu = {3'b111};
        }
    endgroup

    // JALR must clear bit 0 of rs1 + immediate. With an even sum a core that forgets it is right anyway (m11).
    // Added up here again: in jump_target_ex the bit is already cleared.
    logic [31:0] jalr_sum;
    assign jalr_sum = alu_a_fwd + id_ex_imm;

    covergroup cg_jalr;
        sum: coverpoint jalr_sum[0] {
            bins even = {1'b0};
            bins odd  = {1'b1};
        }
        // Bit 1 decides whether the target is misaligned, with and without bit 0
        misaligned: coverpoint jalr_sum[1:0] {
            bins even = {2'b10};
            bins odd  = {2'b11};
        }
    endgroup

    // Every instruction of RV32I that the core supports (all but ECALL and EBREAK, which are in
    // cg_trap with MRET). CSR instructions are in cg_csr. Sampled in WB, because an
    // instruction that gets there retires; in an earlier stage it may still be flushed.
    // {instruction[30], funct3, opcode}. Bit 30 separates ADD/SUB and SRL/SRA; elsewhere it can be immediate.
    // Bin names are in capitals because `and`, `or` and `xor` are keywords.
    covergroup cg_instruction;
        instruction: coverpoint {mem_wb_instruction[30], mem_wb_instruction[14:12], mem_wb_instruction[6:0]} {
            wildcard bins LUI   = {11'b?_???_0110111};
            wildcard bins AUIPC = {11'b?_???_0010111};
            wildcard bins JAL   = {11'b?_???_1101111};
            wildcard bins JALR  = {11'b?_000_1100111};
            wildcard bins BEQ   = {11'b?_000_1100011};
            wildcard bins BNE   = {11'b?_001_1100011};
            wildcard bins BLT   = {11'b?_100_1100011};
            wildcard bins BGE   = {11'b?_101_1100011};
            wildcard bins BLTU  = {11'b?_110_1100011};
            wildcard bins BGEU  = {11'b?_111_1100011};
            wildcard bins LB    = {11'b?_000_0000011};
            wildcard bins LH    = {11'b?_001_0000011};
            wildcard bins LW    = {11'b?_010_0000011};
            wildcard bins LBU   = {11'b?_100_0000011};
            wildcard bins LHU   = {11'b?_101_0000011};
            wildcard bins SB    = {11'b?_000_0100011};
            wildcard bins SH    = {11'b?_001_0100011};
            wildcard bins SW    = {11'b?_010_0100011};
            wildcard bins ADDI  = {11'b?_000_0010011};
            wildcard bins SLTI  = {11'b?_010_0010011};
            wildcard bins SLTIU = {11'b?_011_0010011};
            wildcard bins XORI  = {11'b?_100_0010011};
            wildcard bins ORI   = {11'b?_110_0010011};
            wildcard bins ANDI  = {11'b?_111_0010011};
            wildcard bins SLLI  = {11'b0_001_0010011};
            wildcard bins SRLI  = {11'b0_101_0010011};
            wildcard bins SRAI  = {11'b1_101_0010011};
            wildcard bins ADD   = {11'b0_000_0110011};
            wildcard bins SUB   = {11'b1_000_0110011};
            wildcard bins SLL   = {11'b0_001_0110011};
            wildcard bins SLT   = {11'b0_010_0110011};
            wildcard bins SLTU  = {11'b0_011_0110011};
            wildcard bins XOR   = {11'b0_100_0110011};
            wildcard bins SRL   = {11'b0_101_0110011};
            wildcard bins SRA   = {11'b1_101_0110011};
            wildcard bins OR    = {11'b0_110_0110011};
            wildcard bins AND   = {11'b0_111_0110011};
            wildcard bins FENCE = {11'b?_000_0001111};
        }
    endgroup

    // What is on the wrong path when a branch or a jump is taken, by position: a flush that misses one kind of
    // instruction in one stage is a bug of its own. A wrong-path ret in ID was never tested, only in EX.
    // These never retire, so this one has to look at the pipeline. Sampled once for each position.
    typedef enum logic [3:0] {
        BRANCH_1, BRANCH_2, BRANCH_3, // behind a taken branch in MEM: EX, ID, IF
        JUMP_1, JUMP_2,               // behind a jump in EX: ID, IF
        TRAP_1, TRAP_2, TRAP_3        // behind an exception or MRET in MEM: EX, ID, IF
    } position_t;
    // The opcode, but ECALL, EBREAK and MRET have the one of the CSR instructions, and an illegal instruction any
    function automatic logic [6:0] kind(logic [31:0] insn);
        if (why_illegal(insn) != LEGAL) return ILLEGAL;
        return insn[6:0] == SYSTEM && insn[14:12] == 3'b000 ? TRAP : insn[6:0];
    endfunction

    position_t  flush_position;
    logic [6:0] flush_opcode;

    covergroup cg_flush;
        position: coverpoint flush_position {
            bins branch_1 = {BRANCH_1}; bins branch_2 = {BRANCH_2}; bins branch_3 = {BRANCH_3};
            bins jump_1 = {JUMP_1}; bins jump_2 = {JUMP_2};
            bins trap_1 = {TRAP_1}; bins trap_2 = {TRAP_2}; bins trap_3 = {TRAP_3};
        }
        flushed: coverpoint flush_opcode {
            bins alu    = {OP, OP_IMM};
            bins upper  = {LUI, AUIPC};
            bins load   = {LOAD};
            bins store  = {STORE};
            bins branch = {BRANCH};
            bins jal    = {JAL};
            bins jalr   = {JALR};
            bins csr    = {SYSTEM};
            bins trap   = {TRAP};
            bins illegal_insn = {ILLEGAL};
        }
        position_x_flushed: cross position, flushed;
    endgroup

    // Which dependencies the programs contain: who reads a register, what wrote it, how many cycles apart.
    // Worked out from the retired instructions alone, not from forward_a/b or stall, so a wrong core cannot
    // hide a dependency. A cross without the reader hid that no loaded value was ever used as an address.
    // The last three cycles of WB, [1] is the cycle before this one. They hold what the three stages in
    // front of the reader (EX/MEM, MEM/WB, register file) held when it was in EX.
    logic [3:1]      past_valid;  // an instruction retired, not a bubble
    logic [3:1][6:0] past_opcode;
    logic [3:1][4:0] past_rd;     // x0: writes nothing
    logic [6:0] wb_opcode;
    logic [4:0] wb_rd;
    assign wb_opcode = mem_wb_instruction[6:0];
    assign wb_rd = wb_opcode inside {STORE, BRANCH, FENCE} ? 5'd0 : mem_wb_instruction[11:7];

    always_ff @(posedge clk) begin
        if (reset) begin
            past_valid <= '0;
        end else begin
            past_valid  <= {past_valid[2:1], mem_wb_valid};
            past_opcode <= {past_opcode[2:1], wb_opcode};
            past_rd     <= {past_rd[2:1], wb_rd};
        end
    end

    typedef enum logic [3:0] {
        NONE,                     // x0, or written longer ago
        ALU_1, ALU_2, ALU_3,      // the number is the distance in cycles; ALU includes LUI and AUIPC
        LOAD_STALL,               // distance 2 with a bubble in between: the reader was right behind the load
        LOAD_2, LOAD_3,           // the same distances without a stall
        CSR_STALL, CSR_2, CSR_3,  // the same for rd of a CSR instruction, which also comes from MEM
        LINK_3                    // return address of a jump, read by the instruction at its target
    } writer_t;
    // No bins for a load or CSR instruction at distance 1 (a_load_use forbids it) and a link at 1 or 2 (a_jump_flushes: two bubbles)

    // Who wrote register r last. The nearest one counts, an older value is dead.
    function automatic writer_t writer_of(logic [4:0] r);
        for (int d = 1; d <= 3; d++) begin
            if (r != 5'd0 && past_valid[d] && past_rd[d] == r) begin
                if (past_opcode[d] == LOAD) begin
                    if (d == 2) return past_valid[1] ? LOAD_2 : LOAD_STALL;
                    return d == 3 ? LOAD_3 : NONE;
                end
                if (past_opcode[d] == SYSTEM) begin
                    if (d == 2) return past_valid[1] ? CSR_2 : CSR_STALL;
                    return d == 3 ? CSR_3 : NONE;
                end
                if (past_opcode[d] inside {JAL, JALR}) return d == 3 ? LINK_3 : NONE;
                return d == 1 ? ALU_1 : d == 2 ? ALU_2 : ALU_3;
            end
        end
        return NONE;
    endfunction

    writer_t rs1_writer, rs2_writer;
    always_comb begin
        rs1_writer = writer_of(mem_wb_instruction[19:15]);
        rs2_writer = writer_of(mem_wb_instruction[24:20]);
    end

    // Does the instruction in WB have an rs1 / rs2? In the others these bits are immediate.
    logic reads_rs1, reads_rs2;
    assign reads_rs1 = wb_opcode inside {OP, OP_IMM, LOAD, STORE, BRANCH, JALR} ||
                       (wb_opcode == SYSTEM && mem_wb_instruction[14:12] inside {3'b001, 3'b010, 3'b011}); // CSRRW, CSRRS, CSRRC
    assign reads_rs2 = wb_opcode inside {OP, STORE, BRANCH};

    covergroup cg_depend;
        // The instructions that read rs1 / rs2; the others have no bin
        rs1_reader: coverpoint wb_opcode iff (reads_rs1) {
            bins op         = {OP};
            bins op_imm     = {OP_IMM};
            bins load_base  = {LOAD};
            bins store_base = {STORE};
            bins branch     = {BRANCH};
            bins jalr       = {JALR};
            bins csr        = {SYSTEM}; // not the immediate forms, not MRET
        }
        rs2_reader: coverpoint wb_opcode {
            bins op         = {OP};
            bins store_data = {STORE};
            bins branch     = {BRANCH};
        }
        rs1_writer: coverpoint rs1_writer {
            bins alu_1 = {ALU_1}; bins alu_2 = {ALU_2}; bins alu_3 = {ALU_3};
            bins load_stall = {LOAD_STALL}; bins load_2 = {LOAD_2}; bins load_3 = {LOAD_3};
            bins csr_stall = {CSR_STALL}; bins csr_2 = {CSR_2}; bins csr_3 = {CSR_3};
            bins link_3 = {LINK_3};
        }
        rs2_writer: coverpoint rs2_writer {
            bins alu_1 = {ALU_1}; bins alu_2 = {ALU_2}; bins alu_3 = {ALU_3};
            bins load_stall = {LOAD_STALL}; bins load_2 = {LOAD_2}; bins load_3 = {LOAD_3};
            bins csr_stall = {CSR_STALL}; bins csr_2 = {CSR_2}; bins csr_3 = {CSR_3};
            bins link_3 = {LINK_3};
        }
        rs1: cross rs1_reader, rs1_writer;
        rs2: cross rs2_reader, rs2_writer;
    endgroup

    // Both of the last two instructions wrote the register that this one reads, so EX/MEM and MEM/WB both match
    // and the newer value must win. cg_depend only shows the nearest writer. x0 is never written.
    function automatic logic written_twice(logic [4:0] r);
        return r != 5'd0 && past_valid[1] && past_rd[1] == r && past_valid[2] && past_rd[2] == r;
    endfunction

    logic rs1_twice, rs2_twice;
    always_comb begin
        rs1_twice = reads_rs1 && written_twice(mem_wb_instruction[19:15]);
        rs2_twice = reads_rs2 && written_twice(mem_wb_instruction[24:20]);
    end

    covergroup cg_priority;
        rs1: coverpoint rs1_twice { bins both_stages = {1'b1}; }
        rs2: coverpoint rs2_twice { bins both_stages = {1'b1}; }
    endgroup

    // One of the last two instructions had rd = x0 and this one reads x0: the discarded value must not be forwarded.
    // Only counts if that value is not 0. Behind a NOP (addi x0, x0, 0) a wrong forward gives 0 too, and nobody sees it.
    // past_rd == 0 is no use here: it also stands for a store or a branch, which have no rd.
    logic [2:1] past_x0_write;
    always_ff @(posedge clk) begin
        if (reset) past_x0_write <= '0;
        else past_x0_write <= {past_x0_write[1], mem_wb_valid && !(wb_opcode inside {STORE, BRANCH, FENCE}) &&
                               mem_wb_instruction[11:7] == 5'd0 && rd_data_wb != 32'd0};
    end

    logic reads_x0_rs1, reads_x0_rs2;
    assign reads_x0_rs1 = reads_rs1 && mem_wb_instruction[19:15] == 5'd0;
    assign reads_x0_rs2 = reads_rs2 && mem_wb_instruction[24:20] == 5'd0;

    covergroup cg_x0;
        rs1: coverpoint past_x0_write iff (reads_x0_rs1) {
            wildcard bins ex_mem = {2'b?1}; // written by the instruction before
            wildcard bins mem_wb = {2'b1?}; // written by the one before that
        }
        rs2: coverpoint past_x0_write iff (reads_x0_rs2) {
            wildcard bins ex_mem = {2'b?1};
            wildcard bins mem_wb = {2'b1?};
        }
    endgroup

    // Directly behind a load, with no bubble in between, and it only looks as if this instruction needs the loaded
    // register: a stall here is one too many (a_stall_needed). It only costs a cycle, so Spike does not see it.
    logic behind_load;
    assign behind_load = past_valid[1] && past_opcode[1] == LOAD;

    covergroup cg_no_stall;
        // Immediate bits that happen to be the number of the loaded register
        rs1_field: coverpoint behind_load && past_rd[1] != 5'd0 && !reads_rs1 && mem_wb_instruction[19:15] == past_rd[1] {
            bins hit = {1'b1};
        }
        rs2_field: coverpoint behind_load && past_rd[1] != 5'd0 && !reads_rs2 && mem_wb_instruction[24:20] == past_rd[1] {
            bins hit = {1'b1};
        }
        // A load to x0, then an instruction that reads x0
        x0: coverpoint behind_load && past_rd[1] == 5'd0 && (reads_x0_rs1 || reads_x0_rs2) {
            bins hit = {1'b1};
        }
    endgroup

    // CSR instructions. rs1_field is the number of rs1 or the 5-bit immediate.
    logic [2:0]  wb_funct3;
    logic [11:0] wb_csr;
    logic        csr_reads_only; // CSRRS, CSRRC with x0 or 0
    logic        wb_csr_write;
    assign wb_funct3 = mem_wb_instruction[14:12];
    assign wb_csr = mem_wb_instruction[31:20];
    assign csr_reads_only = wb_funct3[1] && mem_wb_instruction[19:15] == 5'd0;
    assign wb_csr_write = mem_wb_valid && wb_opcode == SYSTEM && wb_funct3 != 3'b000 && !csr_reads_only;

    // The last two cycles: did a CSR instruction write, and which CSR?
    logic [2:1]       past_csr_write;
    logic [2:1][11:0] past_csr;
    always_ff @(posedge clk) begin
        if (reset) past_csr_write <= '0;
        else past_csr_write <= {past_csr_write[1], wb_csr_write};
        past_csr <= {past_csr[1], wb_csr};
    end

    covergroup cg_csr;
        form: coverpoint wb_funct3 {
            bins csrrw  = {3'b001}; bins csrrs  = {3'b010}; bins csrrc  = {3'b011};
            bins csrrwi = {3'b101}; bins csrrsi = {3'b110}; bins csrrci = {3'b111};
        }
        csr: coverpoint wb_csr {
            bins mstatus = {12'h300}; bins mtvec = {12'h305}; bins mscratch = {12'h340};
            bins mepc = {12'h341}; bins mcause = {12'h342}; bins mtval = {12'h343};
        }
        form_x_csr: cross form, csr;
        mhartid: coverpoint wb_csr { bins read = {12'hF14}; } // read-only, so not in the cross
        // Whether CSRRS and CSRRC write depends on the number of rs1, not on its value
        no_write: coverpoint wb_funct3 iff (csr_reads_only) {
            bins csrrs  = {3'b010}; bins csrrc  = {3'b011};
            bins csrrsi = {3'b110}; bins csrrci = {3'b111};
        }
        zero_in_register: coverpoint wb_funct3 iff (mem_wb_instruction[19:15] != 5'd0 && mem_wb_alu_result == 32'd0) {
            bins csrrs = {3'b010}; bins csrrc = {3'b011};
        }
        // The same CSR was written 1 or 2 cycles ago: must read the new value, without forwarding or a stall
        behind_write: coverpoint {past_csr_write[2] && past_csr[2] == wb_csr, past_csr_write[1] && past_csr[1] == wb_csr} {
            wildcard bins distance_1 = {2'b?1};
            bins distance_2 = {2'b10};
        }
    endgroup

    // Exceptions and MRET, when they take effect in MEM
    logic [1:0] trap_csr_age; // the CSR they take the PC from (mtvec, mepc) was written by the instruction 1 or 2 in front
    logic [11:0] target_csr;
    assign target_csr = mret_mem ? 12'h341 : 12'h305;
    assign trap_csr_age = wb_csr_write && wb_csr == target_csr ? 2'd1
                        : past_csr_write[1] && past_csr[1] == target_csr ? 2'd2 : 2'd0;

    reason_t reason;
    logic [2:0] trap_what;
    assign reason = why_illegal(ex_mem_instruction);
    always_comb begin
        if (reason != LEGAL)                         trap_what = 3'd3;
        else if (ex_mem_instruction[6:0] == LOAD)    trap_what = 3'd4;
        else if (ex_mem_instruction[6:0] == STORE)   trap_what = 3'd5;
        else if (ex_mem_instruction[6:0] inside {JAL, JALR}) trap_what = 3'd6;
        else if (ex_mem_instruction[6:0] == BRANCH)  trap_what = 3'd7;
        else if (mret_mem)                           trap_what = 3'd2;
        else trap_what = ex_mem_instruction[20] ? 3'd1 : 3'd0;
    end

    // The instruction directly in front changed the bit that moves, so a value that is one cycle old is wrong
    logic past_mie, past_mpie, bit_changed;
    always_ff @(posedge clk) begin
        past_mie  <= csr_mie;
        past_mpie <= csr_mpie;
    end
    assign bit_changed = mret_mem ? csr_mpie != past_mpie : csr_mie != past_mie;

    covergroup cg_trap;
        what: coverpoint trap_what {
            bins ecall = {3'd0}; bins ebreak = {3'd1}; bins mret = {3'd2}; bins illegal_insn = {3'd3};
            bins misaligned_load = {3'd4}; bins misaligned_store = {3'd5};
            bins misaligned_jump = {3'd6}; // found in EX
            bins misaligned_branch = {3'd7}; // found in MEM
        }
        // What the younger instruction in EX wants. MEM must win
        against: coverpoint {stall, jump_taken_ex} {
            bins none = {2'b00}; bins jump = {2'b01}; bins stall = {2'b10};
        }
        // The bit that moves: mie to mpie, for MRET mpie to mie
        enable: coverpoint (mret_mem ? csr_mpie : csr_mie) { bins off = {1'b0}; bins on = {1'b1}; }
        what_x_against: cross what, against;
        what_x_enable: cross what, enable;
        csr_age: coverpoint {mret_mem, trap_csr_age} {
            bins mtvec_1 = {3'b001}; bins mtvec_2 = {3'b010}; bins mepc_1 = {3'b101}; bins mepc_2 = {3'b110};
        }
        enable_changed: coverpoint mret_mem iff (bit_changed) { bins mie = {1'b0}; bins mpie = {1'b1}; }
    endgroup

    // Illegal instructions, when their exception takes effect in MEM
    logic [2:0] ex_mem_f3;
    logic [4:0] ex_mem_rs1;
    assign ex_mem_f3 = ex_mem_instruction[14:12];
    assign ex_mem_rs1 = ex_mem_instruction[19:15];

    covergroup cg_illegal;
        reason: coverpoint reason {
            bins opcode = {OTHER_OPCODE};
            bins load = {LOAD_FUNCT3}; bins store = {STORE_FUNCT3}; bins branch = {BRANCH_FUNCT3};
            bins jalr = {JALR_FUNCT3}; bins fence = {FENCE_FUNCT3};
            bins shift = {SHIFT_FUNCT7}; bins op = {OP_FUNCT7};
            bins system = {OTHER_SYSTEM}; bins no_csr = {NO_CSR}; bins read_only_csr = {READ_ONLY_CSR};
        }
        // A CSR that does not exist cannot even be read
        no_csr: coverpoint ex_mem_f3[1] && ex_mem_rs1 == 5'd0 iff (reason == NO_CSR) {
            bins write = {1'b0}; bins read = {1'b1};
        }
        // A read-only CSR can, so here the form decides
        read_only: coverpoint ex_mem_f3 iff (reason == READ_ONLY_CSR) {
            bins csrrw  = {3'b001}; bins csrrs  = {3'b010}; bins csrrc  = {3'b011};
            bins csrrwi = {3'b101}; bins csrrsi = {3'b110}; bins csrrci = {3'b111};
        }
        // rs1 is not x0 but holds 0: still a write
        zero_in_register: coverpoint ex_mem_f3 iff (reason == READ_ONLY_CSR && ex_mem_rs1 != 5'd0 && ex_mem_alu_result == 32'd0) {
            bins csrrs = {3'b010}; bins csrrc = {3'b011};
        }
        // Directly behind a load, with a stall in between: it seemed to need the loaded register
        behind_load: coverpoint !mem_wb_valid && past_valid[1] && past_opcode[1] == LOAD { bins stall = {1'b1}; }
    endgroup

    // Misaligned loads and stores, when their exception takes effect in MEM
    function automatic logic is_misaligned(logic [31:0] insn, logic [1:0] addr);
        if (why_illegal(insn) != LEGAL || !(insn[6:0] inside {LOAD, STORE})) return 1'b0;
        return insn[13:12] == 2'd1 ? addr[0] : insn[13:12] == 2'd2 ? addr != 2'd0 : 1'b0;
    endfunction
    function automatic logic exception_in_id(logic [31:0] insn); // found in ID: illegal, ECALL, EBREAK
        return why_illegal(insn) != LEGAL || insn inside {32'h0000_0073, 32'h0010_0073};
    endfunction

    covergroup cg_misaligned;
        // {store, funct3, address[1:0]}
        access: coverpoint {ex_mem_instruction[5], ex_mem_f3, ex_mem_alu_result[1:0]} {
            bins lh_1  = {6'b0_001_01}; bins lh_3  = {6'b0_001_11};
            bins lhu_1 = {6'b0_101_01}; bins lhu_3 = {6'b0_101_11};
            bins lw_1  = {6'b0_010_01}; bins lw_2  = {6'b0_010_10}; bins lw_3 = {6'b0_010_11};
            bins sh_1  = {6'b1_001_01}; bins sh_3  = {6'b1_001_11};
            bins sw_1  = {6'b1_010_01}; bins sw_2  = {6'b1_010_10}; bins sw_3 = {6'b1_010_11};
        }
        // A younger instruction has an exception too. It was found in ID, so not later than this one. The older one counts
        younger_in_ex: coverpoint id_ex_valid && exception_in_id(id_ex_instruction) { bins hit = {1'b1}; }
        younger_in_id: coverpoint if_id_valid && exception_in_id(if_id_instruction) { bins hit = {1'b1}; }
    endgroup

    // In EX and already found to be misaligned, but on the wrong path of the branch, exception or MRET in MEM
    covergroup cg_misaligned_flushed;
        behind: coverpoint {branch_condition_met, trap_mem, mret_mem} {
            bins branch = {3'b100}; bins trap = {3'b010}; bins mret = {3'b001};
            bins branch_trap = {3'b110}; // the branch has a misaligned target: two exceptions found in the same cycle
        }
    endgroup

    // Jump or branch to a misaligned target. The offset of a branch and of JAL is even, so its bit 1 decides
    logic [1:0] target_in_mem; // a branch: 0 if its target is aligned
    assign target_in_mem = !ex_mem_valid || why_illegal(ex_mem_instruction) != LEGAL || ex_mem_instruction[6:0] != BRANCH ||
                           !ex_mem_instruction[8] ? 2'd0 : branch_condition_met ? 2'd1 : 2'd2;

    covergroup cg_target;
        // Bit 31 is the sign of the offset
        jump: coverpoint {ex_mem_instruction[31], ex_mem_instruction[6:0]} iff (trap_mem && reason == LEGAL) {
            bins jal_forward = {{1'b0, JAL}}; bins jal_backward = {{1'b1, JAL}};
            bins jalr = {{1'b0, JALR}, {1'b1, JALR}};
        }
        // Not taken: no exception
        branch: coverpoint {ex_mem_instruction[31], target_in_mem} {
            bins taken_forward     = {3'b001}; bins taken_backward     = {3'b101};
            bins not_taken_forward = {3'b010}; bins not_taken_backward = {3'b110};
        }
    endgroup

    // In EX, but on the wrong path of the branch, exception or MRET in MEM
    logic target_in_ex;
    assign target_in_ex = id_ex_valid && why_illegal(id_ex_instruction) == LEGAL &&
                          (id_ex_opcode == JALR ? jalr_sum[1] : id_ex_opcode inside {JAL, BRANCH} && id_ex_imm[1]);

    covergroup cg_target_flushed;
        behind: coverpoint {branch_condition_met, trap_mem, mret_mem} iff (target_in_ex) {
            bins branch = {3'b100}; bins trap = {3'b010}; bins mret = {3'b001}; bins branch_trap = {3'b110};
        }
    endgroup

    cg_control control_cov = new;
    cg_forward forward_cov = new;
    cg_branch  branch_cov  = new;
    cg_jalr    jalr_cov    = new;
    cg_instruction instruction_cov = new;
    cg_depend  depend_cov  = new;
    cg_priority priority_cov = new;
    cg_x0      x0_cov      = new;
    cg_no_stall no_stall_cov = new;
    cg_csr     csr_cov     = new;
    cg_trap    trap_cov    = new;
    cg_illegal illegal_cov = new;
    cg_misaligned misaligned_cov = new;
    cg_misaligned_flushed misaligned_flushed_cov = new;
    cg_target  target_cov  = new;
    cg_target_flushed target_flushed_cov = new;
    cg_flush   flush_cov   = new;

    task automatic sample_flush(input position_t position, input logic [6:0] op);
        flush_position = position;
        flush_opcode = op;
        flush_cov.sample();
    endtask

    // Sampled by hand, not with `covergroup ... @(posedge clk)`: Verilator 5.053 then samples after the
    // registers have changed, and can mix new registers with old combinational values.
    // tb_firmware.v ends the simulation between two clock edges, so the store to tohost that ends a program is
    // in the trace but not counted here.
    always @(posedge clk) begin
        if (!reset) begin
            control_cov.sample();
            target_cov.sample();
            target_flushed_cov.sample();
            if (id_ex_valid && !(branch_condition_met || trap_mem || mret_mem)) begin
                forward_cov.sample();
                if (id_ex_branch) branch_cov.sample();
                if (id_ex_opcode == JALR) jalr_cov.sample();
            end
            if (mem_wb_valid) begin
                instruction_cov.sample();
                depend_cov.sample();
                priority_cov.sample();
                x0_cov.sample();
                no_stall_cov.sample();
                if (wb_opcode == SYSTEM && wb_funct3 != 3'b000) csr_cov.sample();
            end
            if ((branch_condition_met || trap_mem || mret_mem) && id_ex_valid && is_misaligned(id_ex_instruction, alu_result[1:0]))
                misaligned_flushed_cov.sample();
            if (trap_mem || mret_mem) begin
                trap_cov.sample();
                if (trap_mem && reason != LEGAL) illegal_cov.sample();
                if (trap_mem && is_misaligned(ex_mem_instruction, ex_mem_alu_result[1:0])) misaligned_cov.sample();
                if (id_ex_valid) sample_flush(TRAP_1, kind(id_ex_instruction));
                if (if_id_valid) sample_flush(TRAP_2, kind(if_id_instruction));
                sample_flush(TRAP_3, kind(instruction));
            end else if (branch_condition_met) begin
                if (id_ex_valid) sample_flush(BRANCH_1, kind(id_ex_instruction));
                if (if_id_valid) sample_flush(BRANCH_2, kind(if_id_instruction));
                sample_flush(BRANCH_3, kind(instruction));
            end else if (jump_taken_ex) begin
                if (if_id_valid) sample_flush(JUMP_1, kind(if_id_instruction));
                sample_flush(JUMP_2, kind(instruction));
            end
        end
    end
endmodule

bind cpu cpu_cov cov (
    .*,
    .csr_mie  (csr_file_inst.mie),
    .csr_mpie (csr_file_inst.mpie)
);

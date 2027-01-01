`timescale 1ns/1ns

// Directed tests for the 5-stage pipelined CPU.
// Optional plusargs:
//   +trace   print the full pipeline state every cycle
//   +events  print one line per forward / stall / flush
//   +vcd     dump waveforms to tb_cpu.vcd
module tb_cpu;
    localparam int MAX_CYCLES = 2000; // Timeout in case the halt loop is never reached

    logic clk = 0;
    logic reset = 1;

    int test_passed = 0;
    int test_failed = 0;
    int cycles = 0; // Cycles since reset was released

    // Instantiate CPU
    localparam int MEM_ADDR_BITS = 14; // 16 KB each for instructions and data
    localparam int MEM_WORDS = 1 << (MEM_ADDR_BITS - 2);
    cpu #(.MEM_ADDR_BITS(MEM_ADDR_BITS)) uut (
        .clk(clk),
        .reset(reset)
    );

    // Clock generation
    always #5 clk = ~clk;

    // ================================ Instruction Encoders ================================
    // Arguments follow assembly order, e.g. ADDI(rd, rs1, imm) for `addi rd, rs1, imm`
    function automatic logic [31:0] r_type(input logic [6:0] funct7, input logic [4:0] rs2, rs1,
                                           input logic [2:0] funct3, input logic [4:0] rd);
        return {funct7, rs2, rs1, funct3, rd, 7'b0110011};
    endfunction

    function automatic logic [31:0] ADD(input logic [4:0] rd, rs1, rs2); return r_type(7'b0000000, rs2, rs1, 3'b000, rd); endfunction
    function automatic logic [31:0] SUB(input logic [4:0] rd, rs1, rs2); return r_type(7'b0100000, rs2, rs1, 3'b000, rd); endfunction
    function automatic logic [31:0] AND(input logic [4:0] rd, rs1, rs2); return r_type(7'b0000000, rs2, rs1, 3'b111, rd); endfunction
    function automatic logic [31:0] OR (input logic [4:0] rd, rs1, rs2); return r_type(7'b0000000, rs2, rs1, 3'b110, rd); endfunction

    function automatic logic [31:0] ADDI(input logic [4:0] rd, rs1, input int imm);
        logic [31:0] i;
        i = imm;
        return {i[11:0], rs1, 3'b000, rd, 7'b0010011};
    endfunction

    function automatic logic [31:0] NOP(); return ADDI(0, 0, 0); endfunction

    // Loads differ only in funct3: rd = mem[rs1 + offset]
    function automatic logic [31:0] load(input logic [2:0] funct3, input logic [4:0] rd, input int offset, input logic [4:0] rs1);
        logic [31:0] i;
        i = offset;
        return {i[11:0], rs1, funct3, rd, 7'b0000011};
    endfunction
    function automatic logic [31:0] LB (input logic [4:0] rd, input int offset, input logic [4:0] rs1); return load(3'b000, rd, offset, rs1); endfunction
    function automatic logic [31:0] LH (input logic [4:0] rd, input int offset, input logic [4:0] rs1); return load(3'b001, rd, offset, rs1); endfunction
    function automatic logic [31:0] LW (input logic [4:0] rd, input int offset, input logic [4:0] rs1); return load(3'b010, rd, offset, rs1); endfunction
    function automatic logic [31:0] LBU(input logic [4:0] rd, input int offset, input logic [4:0] rs1); return load(3'b100, rd, offset, rs1); endfunction
    function automatic logic [31:0] LHU(input logic [4:0] rd, input int offset, input logic [4:0] rs1); return load(3'b101, rd, offset, rs1); endfunction

    // Stores differ only in funct3: mem[rs1 + offset] = rs2
    function automatic logic [31:0] store(input logic [2:0] funct3, input logic [4:0] rs2, input int offset, input logic [4:0] rs1);
        logic [31:0] i;
        i = offset;
        return {i[11:5], rs2, rs1, funct3, i[4:0], 7'b0100011};
    endfunction
    function automatic logic [31:0] SB(input logic [4:0] rs2, input int offset, input logic [4:0] rs1); return store(3'b000, rs2, offset, rs1); endfunction
    function automatic logic [31:0] SH(input logic [4:0] rs2, input int offset, input logic [4:0] rs1); return store(3'b001, rs2, offset, rs1); endfunction
    function automatic logic [31:0] SW(input logic [4:0] rs2, input int offset, input logic [4:0] rs1); return store(3'b010, rs2, offset, rs1); endfunction

    // beq rs1, rs2, offset (offset in bytes, relative to this instruction)
    function automatic logic [31:0] BEQ(input logic [4:0] rs1, rs2, input int offset);
        logic [31:0] i;
        i = offset;
        return {i[12], i[10:5], rs2, rs1, 3'b000, i[4:1], i[11], 7'b1100011};
    endfunction

    // jal rd, offset (offset in bytes, relative to this instruction)
    function automatic logic [31:0] JAL(input logic [4:0] rd, input int offset);
        logic [31:0] i;
        i = offset;
        return {i[20], i[10:1], i[11], i[19:12], rd, 7'b1101111};
    endfunction

    // jalr rd, offset(rs1)
    function automatic logic [31:0] JALR(input logic [4:0] rd, rs1, input int offset);
        logic [31:0] i;
        i = offset;
        return {i[11:0], rs1, 3'b000, rd, 7'b1100111};
    endfunction

    // csrrw rd, csr, rs1 and so on. src: number of rs1, or the value of the 5-bit immediate
    localparam logic [2:0] CSRRW = 3'b001, CSRRS = 3'b010, CSRRC = 3'b011, CSRRWI = 3'b101, CSRRSI = 3'b110, CSRRCI = 3'b111;
    localparam logic [11:0] MSTATUS = 12'h300, MTVEC = 12'h305, MSCRATCH = 12'h340, MEPC = 12'h341, MCAUSE = 12'h342,
                            MTVAL = 12'h343, MHARTID = 12'hF14;
    function automatic logic [31:0] CSR(input logic [2:0] form, input logic [4:0] rd, input logic [11:0] csr,
                                        input logic [4:0] src);
        return {csr, src, form, rd, 7'b1110011};
    endfunction

    localparam logic [31:0] ECALL = 32'h0000_0073, EBREAK = 32'h0010_0073, MRET = 32'h3020_0073;

    // The CSRs that can be written, numbered for the loops in Test 38
    function automatic logic [11:0] writable_csr(input int i);
        case (i)
            0:       return MSTATUS;
            1:       return MTVEC;
            2:       return MSCRATCH;
            3:       return MEPC;
            4:       return MCAUSE;
            default: return MTVAL;
        endcase
    endfunction

    // lui rd, imm
    function automatic logic [31:0] LUI(input logic [4:0] rd, input int imm);
        logic [31:0] i;
        i = imm;
        return {i[19:0], rd, 7'b0110111};
    endfunction

    // auipc rd, imm
    function automatic logic [31:0] AUIPC(input logic [4:0] rd, input int imm);
        logic [31:0] i;
        i = imm;
        return {i[19:0], rd, 7'b0010111};
    endfunction

    // sll rd, rs1, rs2
    function automatic logic [31:0] SLL(input logic [4:0] rd, rs1, rs2); return r_type(7'b0000000, rs2, rs1, 3'b001, rd); endfunction

    // srl rd, rs1, rs2
    function automatic logic [31:0] SRL(input logic [4:0] rd, rs1, rs2); return r_type(7'b0000000, rs2, rs1, 3'b101, rd); endfunction

    // sra rd, rs1, rs2
    function automatic logic [31:0] SRA(input logic [4:0] rd, rs1, rs2); return r_type(7'b0100000, rs2, rs1, 3'b101, rd); endfunction

    // xor rd, rs1, rs2
    function automatic logic [31:0] XOR(input logic [4:0] rd, rs1, rs2); return r_type(7'b0000000, rs2, rs1, 3'b100, rd); endfunction

    // xori rd, rs1, imm
    function automatic logic [31:0] XORI(input logic [4:0] rd, rs1, input int imm);
        logic [31:0] i;
        i = imm;
        return {i[11:0], rs1, 3'b100, rd, 7'b0010011};
    endfunction

    // slli rd, rs1, shamt
    function automatic logic [31:0] SLLI(input logic [4:0] rd, rs1, input int shamt);
        logic [31:0] i;
        i = shamt;
        return {7'b0000000, i[4:0], rs1, 3'b001, rd, 7'b0010011};
    endfunction

    // srli rd, rs1, shamt
    function automatic logic [31:0] SRLI(input logic [4:0] rd, rs1, input int shamt);
        logic [31:0] i;
        i = shamt;
        return {7'b0000000, i[4:0], rs1, 3'b101, rd, 7'b0010011};
    endfunction

    // srai rd, rs1, shamt
    function automatic logic [31:0] SRAI(input logic [4:0] rd, rs1, input int shamt);
        logic [31:0] i;
        i = shamt;
        return {7'b0100000, i[4:0], rs1, 3'b101, rd, 7'b0010011};
    endfunction

    // The other branches: same encoding as BEQ, different funct3
    function automatic logic [31:0] b_type(input logic [2:0] funct3, input logic [4:0] rs1, rs2, input int offset);
        logic [31:0] i;
        i = offset;
        return {i[12], i[10:5], rs2, rs1, funct3, i[4:1], i[11], 7'b1100011};
    endfunction
    function automatic logic [31:0] BNE (input logic [4:0] rs1, rs2, input int offset); return b_type(3'b001, rs1, rs2, offset); endfunction
    function automatic logic [31:0] BLT (input logic [4:0] rs1, rs2, input int offset); return b_type(3'b100, rs1, rs2, offset); endfunction
    function automatic logic [31:0] BGE (input logic [4:0] rs1, rs2, input int offset); return b_type(3'b101, rs1, rs2, offset); endfunction
    function automatic logic [31:0] BLTU(input logic [4:0] rs1, rs2, input int offset); return b_type(3'b110, rs1, rs2, offset); endfunction
    function automatic logic [31:0] BGEU(input logic [4:0] rs1, rs2, input int offset); return b_type(3'b111, rs1, rs2, offset); endfunction

    function automatic logic [31:0] SLT (input logic [4:0] rd, rs1, rs2); return r_type(7'b0000000, rs2, rs1, 3'b010, rd); endfunction
    function automatic logic [31:0] SLTU(input logic [4:0] rd, rs1, rs2); return r_type(7'b0000000, rs2, rs1, 3'b011, rd); endfunction

    // slti / sltiu / ori / andi rd, rs1, imm (the immediate is sign-extended for all of them)
    function automatic logic [31:0] i_alu(input logic [2:0] funct3, input logic [4:0] rd, rs1, input int imm);
        logic [31:0] i;
        i = imm;
        return {i[11:0], rs1, funct3, rd, 7'b0010011};
    endfunction
    function automatic logic [31:0] SLTI (input logic [4:0] rd, rs1, input int imm); return i_alu(3'b010, rd, rs1, imm); endfunction
    function automatic logic [31:0] SLTIU(input logic [4:0] rd, rs1, input int imm); return i_alu(3'b011, rd, rs1, imm); endfunction
    function automatic logic [31:0] ORI  (input logic [4:0] rd, rs1, input int imm); return i_alu(3'b110, rd, rs1, imm); endfunction
    function automatic logic [31:0] ANDI (input logic [4:0] rd, rs1, input int imm); return i_alu(3'b111, rd, rs1, imm); endfunction

    // fence iorw, iorw, with any value in the reserved rd field
    function automatic logic [31:0] FENCE(input logic [4:0] rd); return {12'h0FF, 5'd0, 3'b000, rd, 7'b0001111}; endfunction

    // ==================================== Helpers ====================================
    int n_inst = 0; // Number of instructions emitted so far

    // Append an instruction to instruction memory
    task automatic emit(input logic [31:0] inst);
        uut.instruction_memory.mem[n_inst] = inst;
        n_inst++;
    endtask

    // rd = address of an instruction behind this pair, with `distance` instructions in between
    task automatic emit_la(input logic [4:0] rd, input int distance);
        emit(AUIPC(rd, 0));
        emit(ADDI(rd, rd, 4 * (distance + 2)));
    endtask

    // Store a CSR
    task automatic emit_save(input logic [11:0] csr, input int addr);
        emit(CSR(CSRRS, 11, csr, 0));
        emit(SW(11, addr, 0));
    endtask

    // Tests 42 and 43: an exception and its handler. The handler is further down, so that no PC goes backwards.
    int trap_inst [0:1], mret_inst [0:1];
    task automatic emit_trap(input int n, input logic [31:0] inst, input int addr);
        emit(CSR(CSRRWI, 0, MSCRATCH, 5));
        emit_la(11, 7);
        emit(CSR(CSRRW, 0, MTVEC, 11));
        emit(ADDI(11, 0, 7));
        emit(ADDI(29, 0, 1));         // directly in front of it: must complete
        trap_inst[n] = n_inst;
        emit(inst);
        emit(SW(2, addr, 0));         // EX, ID and IF when the exception takes effect: must do nothing
        emit(CSR(CSRRWI, 0, MSCRATCH, 6));
        emit(ADDI(29, 29, 1));
        emit(SW(11, addr + 4, 0));    // handler, 4 instructions behind it
        emit_save(MEPC, addr + 8);
        emit_save(MCAUSE, addr + 12);
        emit_save(MTVAL, addr + 16);
        emit_save(MSTATUS, addr + 20);
        emit_la(11, 5);
        emit(CSR(CSRRW, 0, MEPC, 11)); // directly in front of MRET, which must see it
        mret_inst[n] = n_inst;
        emit(MRET);
        emit(SW(2, addr, 0));         // must do nothing either
        emit(CSR(CSRRWI, 0, MSCRATCH, 7));
        emit(ADDI(29, 29, 1));
        emit(NOP());                  // returns here
        emit_save(MSTATUS, addr + 24);
        emit_save(MSCRATCH, addr + 28);
        emit(SW(29, addr + 32, 0));
    endtask

    // Test 47: encodings that are not in RV32I or Zicsr. Every one that could write a register writes x29
    localparam int N_ILLEGAL = 30;
    function automatic logic [31:0] illegal_insn(input int i);
        case (i)
            0:       return 32'h0000_0000;
            1:       return 32'hFFFF_FFFF;
            2:       return 32'h1234_0001;                     // two lowest bits not 11: a 16-bit instruction
            3:       return 32'h0000_2E87;                     // flw x29, 0(x0)
            4:       return r_type(7'b0000001, 2, 2, 3'b000, 29); // mul
            5:       return r_type(7'b0100000, 2, 2, 3'b111, 29); // and with the funct7 of sub
            6:       return {7'b0100000, 5'd1, 5'd2, 3'b001, 5'd29, 7'b0010011}; // slli with the funct7 of srai
            7:       return {7'b0000001, 5'd1, 5'd2, 3'b101, 5'd29, 7'b0010011}; // srli by 33
            8:       return load(3'b011, 29, 0, 0);            // ld
            9:       return load(3'b110, 29, 0, 0);            // lwu
            10:      return load(3'b111, 29, 0, 0);
            11:      return store(3'b011, 2, 'h2DC, 0);        // sd
            12:      return store(3'b111, 2, 'h2DC, 0);
            13:      return b_type(3'b010, 0, 0, 8);
            14:      return b_type(3'b011, 0, 0, 8);
            15:      return {12'hFFC, 5'd0, 3'b001, 5'd29, 7'b1100111}; // jalr to -4 with funct3 = 1
            16:      return 32'h0000_100F;                     // fence.i
            17:      return CSR(3'b100, 29, MSCRATCH, 0);      // funct3 = 4, no CSR instruction
            18:      return 32'h1050_0073;                     // wfi
            19:      return 32'h1020_0073;                     // sret
            20:      return MRET | 32'h0000_0E80;              // mret with rd = x29
            21:      return ECALL | 32'h0000_0E80;             // ecall with rd = x29
            22:      return CSR(CSRRS, 29, 12'h123, 0);        // no such CSR, only read
            23:      return CSR(CSRRW, 29, 12'h123, 2);        // and written
            24:      return CSR(CSRRW, 29, MHARTID, 0);        // mhartid is read-only. CSRRW always writes
            25:      return CSR(CSRRS, 29, MHARTID, 27);       // CSRRS and CSRRC write if rs1 is not x0. x27 is 0:
            26:      return CSR(CSRRC, 29, MHARTID, 27);       // the number counts, not the value
            27:      return CSR(CSRRWI, 29, MHARTID, 0);
            28:      return CSR(CSRRSI, 29, MHARTID, 1);
            default: return CSR(CSRRCI, 29, MHARTID, 1);
        endcase
    endfunction
    function automatic string illegal_name(input int i);
        case (i)
            0: return "all zeros";            1: return "all ones";           2: return "16-bit instruction";
            3: return "flw";                  4: return "mul";                5: return "and, funct7";
            6: return "slli, funct7";         7: return "srli, funct7";       8: return "ld";
            9: return "lwu";                 10: return "load, funct3 7";    11: return "sd";
            12: return "store, funct3 7";    13: return "branch, funct3 2";  14: return "branch, funct3 3";
            15: return "jalr, funct3 1";     16: return "fence.i";           17: return "system, funct3 4";
            18: return "wfi";                19: return "sret";              20: return "mret with rd";
            21: return "ecall with rd";      22: return "no such csr, read"; 23: return "no such csr, write";
            24: return "csrrw mhartid, x0";  25: return "csrrs mhartid, x27 = 0";
            26: return "csrrc mhartid, x27 = 0"; 27: return "csrrwi mhartid, 0";
            28: return "csrrsi mhartid, 1";  default: return "csrrci mhartid, 1";
        endcase
    endfunction
    // Test 50: every misaligned load and store, at 0x3E0 to 0x3E7
    localparam int N_MISALIGNED = 12;
    function automatic logic [31:0] misaligned_addr(input int i);
        case (i)
            0, 2, 4, 7, 9:  return 'h3E1;
            5, 10:          return 'h3E2;
            default:        return 'h3E3;
        endcase
    endfunction
    function automatic logic [31:0] misaligned_insn(input int i);
        case (i)
            0, 1:    return LH (29, misaligned_addr(i), 0);
            2, 3:    return LHU(29, misaligned_addr(i), 0);
            4, 5, 6: return LW (29, misaligned_addr(i), 0);
            7, 8:    return SH (2, misaligned_addr(i), 0);
            default: return SW (2, misaligned_addr(i), 0);
        endcase
    endfunction
    function automatic string misaligned_name(input int i);
        case (i)
            0, 1:    return $sformatf("lh, address + %0d", misaligned_addr(i) % 4);
            2, 3:    return $sformatf("lhu, address + %0d", misaligned_addr(i) % 4);
            4, 5, 6: return $sformatf("lw, address + %0d", misaligned_addr(i) % 4);
            7, 8:    return $sformatf("sh, address + %0d", misaligned_addr(i) % 4);
            default: return $sformatf("sw, address + %0d", misaligned_addr(i) % 4);
        endcase
    endfunction
    // Test 57: jumps and taken branches to a misaligned target: 6 further down, where the instruction behind them is, or 6
    // back. x11 is 8 further down
    localparam int N_TARGETS = 13;
    function automatic logic [31:0] target_insn(input int i);
        case (i)
            0:       return JAL(29, 6);
            1:       return JALR(29, 11, -2);
            2:       return JALR(29, 11, -1); // bit 0 is cleared first
            3:       return BEQ(0, 0, 6);
            4:       return BNE(1, 2, 6);
            5:       return BLT(1, 2, 6);
            6:       return BGE(2, 1, 6);
            7:       return BLTU(1, 2, 6);
            8:       return BGEU(2, 1, 6);
            9:       return JAL(0, 6);
            10:      return JALR(0, 11, -2);
            11:      return JAL(29, -6);
            default: return BEQ(0, 0, -6);
        endcase
    endfunction
    function automatic string target_name(input int i);
        case (i)
            0: return "jal";      1: return "jalr";     2: return "jalr, odd sum";
            3: return "beq";      4: return "bne";      5: return "blt";
            6: return "bge";      7: return "bltu";     8: return "bgeu";
            9: return "jal x0";  10: return "jalr x0"; 11: return "jal, backward";
            default: return "beq, backward";
        endcase
    endfunction
    // Test 60: what is directly behind a taken branch with a misaligned target
    localparam int N_BEHIND = 4;
    function automatic logic [31:0] behind_insn(input int i);
        case (i)
            0:       return LW(29, 'h3E2, 0); // misaligned too, found in the same cycle as the target of the branch
            1:       return JAL(29, 6);       // the same
            2:       return JAL(29, 8);       // also wants to change the PC
            default: return LW(29, 0, 0);     // the next one uses x29: a stall, which wants to hold the PC
        endcase
    endfunction
    function automatic string behind_name(input int i);
        case (i)
            0: return "misaligned lw"; 1: return "misaligned jal"; 2: return "jal"; default: return "load-use";
        endcase
    endfunction
    int behind_inst [0:N_BEHIND-1];
    int targets_retired;
    int target_inst [0:N_TARGETS-1];
    int misaligned_fetches = 0; // cycles in which the PC was not a multiple of 4
    logic [31:0] alu_link;    // Test 53: a return address
    int misaligned_reads = 0; // cycles in which the memory was read at 0x3E0 to 0x3E7
    int older_inst;           // Test 51
    int illegal_inst [0:N_ILLEGAL-1];
    int illegal_causes; // how many of them had mcause 2
    int illegal_jumps = 0;     // cycles in which the PC was the target of the illegal jalr
    int lost_csr_writes = 0;   // CSR writes of an instruction that did not retire
    int mhartid_test; // number of the first instruction of Test 48

    task automatic check(input logic [31:0] actual, expected, input string name);
        if (actual === expected) begin
            $display("[PASS] %-36s 0x%h", name, actual);
            test_passed++;
        end else begin
            $display("[FAIL] %-36s 0x%h (expected 0x%h)", name, actual, expected);
            test_failed++;
        end
    endtask

    // Tests 32 and 39: the cycle in which each instruction retired, by its number in the program
    int          retire_cycle [0:MEM_WORDS-1];
    int          cost_test, csr_cost_test; // number of the first instruction of Tests 32 and 39

    // Test 41: did the instruction write a CSR? Not visible in a register: writing the old value back changes nothing.
    logic        wrote_csr [0:MEM_WORDS-1];
    int          csr_we_test;
    logic        wb_csr_we = 0;
    always @(posedge clk) wb_csr_we <= uut.csr_we; // written in MEM, so one cycle before it retires

    // Cycles from the retirement of instruction `from` to that of `to`, counted from instruction `first`
    task automatic check_cycles(input int first, from, to, expected, input string name);
        check(retire_cycle[first + to] - retire_cycle[first + from], expected, name);
    endtask

    task automatic check_reg(input logic [4:0] r, input logic [31:0] expected, input string name);
        check(uut.register_file_init.registers[r], expected, $sformatf("x%0d %s", r, name));
    endtask

    // addr is a byte address
    task automatic check_mem(input logic [31:0] addr, input logic [31:0] expected, input string name);
        check(uut.data_memory.mem[addr[MEM_ADDR_BITS-1:2]], expected, $sformatf("mem[0x%0h] %s", addr, name));
    endtask

    task automatic display_pipeline_state();
        $display("\n--- Cycle %0d ---", cycles);
        $display("IF : PC=0x%h inst=0x%h", uut.pc, uut.instruction);
        $display("ID : PC=0x%h inst=0x%h rs1=x%0d rs2=x%0d rd=x%0d",
                 uut.if_id_pc, uut.if_id_instruction, uut.rs1_addr, uut.rs2_addr, uut.rd_addr);
        $display("EX : opcode=0b%b A=0x%h B=0x%h result=0x%h",
                 uut.id_ex_opcode, uut.alu_a, uut.alu_b, uut.alu_result);
        $display("MEM: addr=0x%h wdata=0x%h rdata=0x%h rd=x%0d",
                 uut.ex_mem_alu_result, uut.ex_mem_rs2_data, uut.mem_rdata, uut.ex_mem_rd_addr);
        $display("WB : wdata=0x%h rd=x%0d we=%b",
                 uut.rd_data_wb, uut.mem_wb_rd_addr, uut.mem_wb_reg_write_enable);
        if (uut.stall)             $display("STALL");
        if (uut.flush)             $display("FLUSH");
        if (uut.forward_a != 2'b00) $display("Forward A: %0d", uut.forward_a);
        if (uut.forward_b != 2'b00) $display("Forward B: %0d", uut.forward_b);
    endtask

    function automatic string fwd_source(input logic [1:0] sel);
        return (sel == 2'b10) ? "EX/MEM" : "MEM/WB";
    endfunction

    // One line per hazard event, PCs are those of the instructions involved
    task automatic display_events();
        if (uut.forward_a != 2'b00)
            $display("[cyc %3d] FORWARD  EX  pc=0x%h rs1=x%0d <- %s",
                     cycles, uut.id_ex_pc, uut.id_ex_rs1_addr, fwd_source(uut.forward_a));
        if (uut.forward_b != 2'b00)
            $display("[cyc %3d] FORWARD  EX  pc=0x%h rs2=x%0d <- %s",
                     cycles, uut.id_ex_pc, uut.id_ex_rs2_addr, fwd_source(uut.forward_b));
        if (uut.stall)
            $display("[cyc %3d] STALL    ID  pc=0x%h waits for load x%0d in EX",
                     cycles, uut.if_id_pc, uut.id_ex_rd_addr);
        if (uut.branch_condition_met)
            $display("[cyc %3d] FLUSH    MEM pc=0x%h branch taken -> 0x%h",
                     cycles, uut.ex_mem_pc_plus4 - 4, uut.pc_next);
        else if (uut.jump_taken_ex)
            $display("[cyc %3d] FLUSH    EX  pc=0x%h jump -> 0x%h",
                     cycles, uut.id_ex_pc, uut.pc_next);
    endtask

    // ================================ Performance Counters ================================
    // The program ends with `jal x0, 0` at halt_pc; it is done once that jump reaches WB
    logic [31:0] halt_pc;
    logic [31:0] auipc_pc; // Address of the Test 18 AUIPC, for its result check
    logic [31:0] jalr_pc; // Address of the Test 12 JALR, for its return address check
    logic [31:0] saved_link; // Test 30: return address that the first instruction of a "function" stores
    logic [31:0] same_reg_link; // Test 34: return address of a JALR with rd = rs1
    logic [31:0] loaded_target; // Test 29: jump target that the JALR gets from a load
    logic        halted = 0;
    logic        pc_escaped = 0; // A PC past halt_pc or backwards retired: stop early, but still run check_results
    int          retired = 0; // Instructions that reached WB, excluding the halt jump
    // Every jump and branch in the test program goes forward, so retired PCs must strictly increase.
    // This catches a wrong jump backwards (e.g. to 0, which would silently rerun the program).
    // Replace it with an expected retired count if a test ever needs a backward jump (a loop).
    logic [31:0] last_retired_pc_plus4 = 0;
    int          stall_cycles = 0;
    int          flush_cycles = 0;
    // Test 23: stall cycles counted while one given instruction sits in ID
    logic [31:0] no_stall_pc = 32'hFFFF_FFFF, one_stall_pc = 32'hFFFF_FFFF, x0_stall_pc = 32'hFFFF_FFFF,
                 lui_stall_pc = 32'hFFFF_FFFF;
    int          stalls_at_no_stall_pc = 0, stalls_at_one_stall_pc = 0, stalls_at_x0_stall_pc = 0,
                 stalls_at_lui_stall_pc = 0;
    logic        trace;
    logic        events;

    initial begin
        trace  = $test$plusargs("trace");
        events = $test$plusargs("events");
        if ($test$plusargs("vcd")) begin
            $dumpfile("tb_cpu.vcd");
            $dumpvars(0, tb_cpu);
        end
    end

    // Sample on negedge so the pipeline registers have settled after posedge
    always @(negedge clk) begin
        if (!reset && !halted && !pc_escaped) begin
            cycles++;
            if (trace) display_pipeline_state();
            if (events) display_events();
            if (uut.stall) stall_cycles++;
            // A stall holds the dependent instruction in ID, so if_id_pc says which one is waiting
            if (uut.stall && uut.if_id_pc == no_stall_pc)  stalls_at_no_stall_pc++;
            if (uut.stall && uut.if_id_pc == one_stall_pc) stalls_at_one_stall_pc++;
            if (uut.stall && uut.if_id_pc == x0_stall_pc)  stalls_at_x0_stall_pc++;
            if (uut.stall && uut.if_id_pc == lui_stall_pc) stalls_at_lui_stall_pc++;
            if (uut.flush) flush_cycles++;
            if (uut.pc == 32'hFFFF_FFFC) illegal_jumps++;
            if (uut.pc[1:0] != 2'b00) misaligned_fetches++;
            if (wb_csr_we && !uut.mem_wb_valid) lost_csr_writes++;
            if (uut.data_memory.mem_read && uut.data_memory.addr[31:3] == 'h3E0 / 8) misaligned_reads++;
            if (uut.mem_wb_valid) begin
                // RV32I without C: every retired PC is 4-byte aligned
                if (uut.mem_wb_pc_plus4[1:0] != 2'b00) begin
                    $display("[FAIL] misaligned retired PC: 0x%h", uut.mem_wb_pc_plus4 - 4);
                    test_failed++;
                    pc_escaped = 1;
                // Every instruction was emitted at 0..halt_pc, so a larger PC means a wrong jump
                // into empty memory. Not $fatal: check_results must still run and print the
                // check written for that bug (e.g. a mutant's killer).
                end else if (uut.mem_wb_pc_plus4 - 4 > halt_pc) begin
                    $display("[FAIL] PC out of program: retired pc=0x%h > halt_pc=0x%h",
                             uut.mem_wb_pc_plus4 - 4, halt_pc);
                    test_failed++;
                    pc_escaped = 1;
                end else if (uut.mem_wb_pc_plus4 <= last_retired_pc_plus4) begin
                    $display("[FAIL] PC went backwards: retired pc=0x%h after pc=0x%h",
                             uut.mem_wb_pc_plus4 - 4, last_retired_pc_plus4 - 4);
                    test_failed++;
                    pc_escaped = 1;
                end else if (uut.mem_wb_pc_plus4 == halt_pc + 4) halted = 1;
                else begin
                    retired++;
                    retire_cycle[uut.mem_wb_pc_plus4[MEM_ADDR_BITS-1:2] - 1] = cycles;
                    wrote_csr[uut.mem_wb_pc_plus4[MEM_ADDR_BITS-1:2] - 1] = wb_csr_we;
                    last_retired_pc_plus4 = uut.mem_wb_pc_plus4;
                end
            end
        end
    end

    // ==================================== Test Program ====================================
    task automatic load_program();
        // Start from empty memories so bin/firmware.img doesn't leak into the test
        for (int i = 0; i < MEM_WORDS; i++) begin
            uut.instruction_memory.mem[i] = 32'b0;
            uut.data_memory.mem[i] = 32'b0;
        end

        // Test 1: Basic ALU operations (no hazards)
        emit(ADDI(1, 0, 1));          // x1 = 1
        emit(ADDI(2, 0, 2));          // x2 = 2
        emit(ADDI(3, 0, 3));          // x3 = 3
        emit(ADDI(4, 0, 4));          // x4 = 4

        // Test 2: EX/MEM -> EX forwarding
        emit(ADD(5, 1, 2));           // x5 = x1 + x2 = 3
        emit(ADD(6, 3, 5));           // x6 = x3 + x5 = 6, x5 forwarded from EX/MEM

        // Test 3: MEM/WB -> EX forwarding
        emit(ADD(7, 0, 4));           // x7 = x4 = 4
        emit(NOP());
        emit(ADD(8, 1, 7));           // x8 = x1 + x7 = 5, x7 forwarded from MEM/WB

        // Test 4: Load-use hazard (1 stall)
        emit(LW(9, 0, 0));            // x9 = mem[0x0] = 4
        emit(ADDI(10, 9, 0));         // x10 = x9 = 4

        // Test 5: Store
        emit(SW(5, 4, 10));           // mem[0x8] = x5 = 3

        // Test 6: Branch not taken
        emit(BEQ(1, 2, 8));           // x1 != x2, falls through
        emit(ADDI(12, 0, -5));        // x12 = -5, must execute

        // Test 7: Branch taken
        emit(ADDI(13, 1, 1));         // x13 = 2
        emit(BEQ(2, 13, 8));          // x2 == x13, skip next
        emit(ADDI(14, 0, -1));        // skipped
        emit(ADDI(15, 0, 6));         // branch target: x15 = 6

        // Test 8: JAL (at PC 0x48)
        emit(JAL(16, 8));             // x16 = 0x4C, skip next
        emit(ADDI(17, 0, -1));        // skipped
        emit(ADDI(18, 0, 7));         // jump target: x18 = 7

        // Test 9: More ALU operations
        emit(SUB(19, 1, 2));          // x19 = 1 - 2 = -1
        emit(AND(20, 1, 2));          // x20 = 1 & 2 = 0
        emit(OR(21, 1, 2));           // x21 = 1 | 2 = 3

        // Test 10: Two loads feeding one add
        emit(LW(22, 4, 20));          // x22 = mem[0x4] = 8
        emit(LW(23, 12, 20));         // x23 = mem[0xC] = 8
        emit(ADD(24, 22, 23));        // x24 = 16

        // Test 11: Store data forwarding (sw right after the write to rs2)
        emit(ADDI(25, 0, 'h77));      // x25 = 0x77
        emit(SW(25, 16, 0));          // mem[0x10] = 0x77

        // Test 12: JALR, rs1 forwarded from EX/MEM
        // x29 first holds a bad target, so a JALR that reads the stale x29 jumps into empty memory
        emit(ADDI(29, 0, 'h700));     // x29 = 0x700 (stale value)
        emit(NOP());
        emit(NOP());
        emit(NOP());
        jalr_pc = (n_inst + 1) * 4;
        emit(ADDI(29, 0, jalr_pc + 8)); // x29 = JALR target
        emit(JALR(26, 29, 1));        // x26 = jalr_pc + 4, jump to (x29 + 1) & ~1 = x29 (odd sum tests the LSB clear)
        emit(ADDI(27, 0, -1));        // skipped
        emit(ADDI(28, 0, 9));         // jump target: x28 = 9

        // Test 13: Taken branch in MEM wins over a wrong-path JALR in EX
        emit(BEQ(0, 0, 16));          // taken, skip next three
        emit(JALR(30, 0, 'h700));     // wrong path: must not redirect the PC or write x30
        emit(ADDI(27, 0, -1));        // skipped
        emit(ADDI(27, 0, -1));        // skipped
        emit(ADDI(31, 0, 13));        // branch target: x31 = 13

        // Test 14: x0 is never written and never forwarded
        emit(ADDI(0, 0, -1));         // discarded
        emit(SW(0, 'h20, 0));         // mem[0x20] = x0 = 0, x0 write in EX/MEM (rs1 and rs2 paths)
        emit(ADDI(0, 0, -1));         // discarded
        emit(NOP());
        emit(SW(0, 'h2C, 0));         // mem[0x2C] = x0 = 0, x0 write in MEM/WB (rs1 and rs2 paths)

        // Test 15: 12-bit immediate sign extension at the boundaries
        emit(ADDI(29, 0, 2047));      // x29 = 0x7FF
        emit(SW(29, 'h24, 0));        // mem[0x24] = 0x7FF
        emit(ADDI(29, 0, -2048));     // x29 = 0xFFFFF800
        emit(SW(29, 'h28, 0));        // mem[0x28] = 0xFFFFF800

        // Test 16: forwarding priority, EX/MEM over MEM/WB
        emit(ADDI(11, 0, 1));         // x11 = 1, older write, in MEM/WB
        emit(ADDI(11, 0, 2));         // x11 = 2, newer write, in EX/MEM
        emit(ADD(11, 11, 0));         // x11 in rs1: must get 2 (EX/MEM) not 1 (MEM/WB)
        emit(NOP());                  // for symmetry with the rs2 case below
        emit(SW(11, 'h30, 0));        // mem[0x30] = x11 = 2

        emit(ADDI(11, 0, 3));         // x11 = 3, older write, in MEM/WB
        emit(ADDI(11, 0, 4));         // x11 = 4, newer write, in EX/MEM
        emit(ADD(11, 0, 11));         // x11 in rs2: must get 4 (EX/MEM) not 3 (MEM/WB)
        emit(NOP());                  // nop keeps sw from seeing two writers of x11, which would redo the priority choice and mask a wrong add
        emit(SW(11, 'h34, 0));        // mem[0x34] = x11 = 4

        // Test 17: LUI instruction
        emit(ADDI(11, 0, 'h77));      // x11 = 0x77, read only if LUI wrongly treats [19:15] as rs1
        emit(LUI(11, 32'h12358));     // x11 = 0x12358000, imm[7:3] = 01011, so bits [19:15] = 01011 = x11, must not read x11 as rs1
        emit(SW(11, 'h38, 0));        // mem[0x38] = x11 = 0x12358000

        // Test 18: AUIPC instruction
        auipc_pc = n_inst * 4;
        emit(AUIPC(11, 'h12345));     // x11 = auipc_pc + 0x12345000
        emit(SW(11, 'h3C, 0));        // mem[0x3C] = x11 = auipc_pc + 0x12345000

        // Test 19: Shifts, XOR, ADDI with the SUB funct7 pattern in its immediate
        // Operands: x1 = 1, x3 = 3, x12 = -5 (x12[4:0] = 27, upper bits set to catch an unmasked shift amount)
        emit(LUI(11, 'h80000));       // x11 = 0x80000000, negative so that SRA differs from SRL
        emit(SLL(29, 1, 12));         // x29 = x1 << x12[4:0] = 1 << 27
        emit(SW(29, 'h40, 0));        // mem[0x40] = 0x08000000
        emit(SRL(29, 11, 12));        // x29 = x11 >> 27, zero fill
        emit(SW(29, 'h44, 0));        // mem[0x44] = 0x00000010
        emit(SRA(29, 11, 12));        // x29 = x11 >>> 27, sign fill
        emit(SW(29, 'h48, 0));        // mem[0x48] = 0xFFFFFFF0
        emit(XOR(29, 12, 3));         // x29 = x12 ^ x3 = -5 ^ 3
        emit(SW(29, 'h4C, 0));        // mem[0x4C] = 0xFFFFFFF8
        emit(SLLI(29, 3, 4));         // x29 = x3 << 4 = 3 * 16
        emit(SW(29, 'h50, 0));        // mem[0x50] = 0x00000030
        emit(SRLI(29, 11, 4));        // x29 = x11 >> 4, zero fill
        emit(SW(29, 'h54, 0));        // mem[0x54] = 0x08000000
        emit(SRAI(29, 11, 4));        // x29 = x11 >>> 4, sign fill
        emit(SW(29, 'h58, 0));        // mem[0x58] = 0xF8000000
        emit(XORI(29, 3, -1));        // x29 = ~x3
        emit(SW(29, 'h5C, 0));        // mem[0x5C] = 0xFFFFFFFC
        emit(ADDI(29, 0, 1024));      // imm[11:5] = 0100000 must not decode as SUB
        emit(SW(29, 'h60, 0));        // mem[0x60] = 0x00000400

        // Test 20a: signed vs unsigned compares
        // Operands: x1 = 1, x11 = 0x80000000, x12 = -5 (0xFFFFFFFB: smallest signed, largest unsigned)
        // Each branch jumps over a store of x29 = 1: memory stays 0 if taken, becomes 1 if not taken
        emit(ADDI(29, 0, 1));         // marker for the not-taken stores
        emit(BLT(12, 1, 8));          // -5 < 1 signed: taken
        emit(SW(29, 'h64, 0));        // mem[0x64] = 1 only if not taken
        emit(BGE(12, 1, 8));          // -5 >= 1 signed: not taken
        emit(SW(29, 'h68, 0));        // mem[0x68] = 1 only if not taken
        emit(BLTU(12, 1, 8));         // 0xFFFFFFFB < 1 unsigned: not taken
        emit(SW(29, 'h6C, 0));        // mem[0x6C] = 1 only if not taken
        emit(BGEU(12, 1, 8));         // 0xFFFFFFFB >= 1 unsigned: taken
        emit(SW(29, 'h70, 0));        // mem[0x70] = 1 only if not taken
        emit(BLT(11, 1, 8));          // -2^31 < 1: taken; a - b overflows to positive
        emit(SW(29, 'h74, 0));        // mem[0x74] = 1 only if not taken
        emit(SLT(29, 12, 1));         // x29 = (-5 < 1) signed = 1
        emit(SW(29, 'h78, 0));        // mem[0x78] = x29
        emit(SLTU(29, 12, 1));        // x29 = (0xFFFFFFFB < 1) unsigned = 0
        emit(SW(29, 'h7C, 0));        // mem[0x7C] = x29
        emit(SLTI(29, 12, 1));        // x29 = (-5 < 1) signed = 1
        emit(SW(29, 'h80, 0));        // mem[0x80] = x29
        emit(SLTIU(29, 12, -1));      // imm sign-extends to 0xFFFFFFFF: (0xFFFFFFFB < 0xFFFFFFFF) = 1
        emit(SW(29, 'h84, 0));        // mem[0x84] = x29

        // Test 20b: the other direction, and equal operands (a < b vs a <= b)
        emit(ADDI(29, 0, 1));         // marker again: the slt group above overwrote x29
        emit(BLT(1, 1, 8));           // 1 < 1: not taken
        emit(SW(29, 'h88, 0));        // mem[0x88] = 1 only if not taken
        emit(BGE(1, 1, 8));           // 1 >= 1: taken
        emit(SW(29, 'h8C, 0));        // mem[0x8C] = 1 only if not taken
        emit(BLTU(1, 12, 8));         // 1 < 0xFFFFFFFB unsigned: taken
        emit(SW(29, 'h90, 0));        // mem[0x90] = 1 only if not taken
        emit(BGEU(1, 12, 8));         // 1 >= 0xFFFFFFFB unsigned: not taken
        emit(SW(29, 'h94, 0));        // mem[0x94] = 1 only if not taken
        emit(BGEU(1, 1, 8));          // 1 >= 1 unsigned: taken
        emit(SW(29, 'h98, 0));        // mem[0x98] = 1 only if not taken

        // Test 21: byte/halfword loads and stores
        // mem[0xA0] = 0x80FF_7F01: byte 3 = 0x80 and halfword 2 = 0x80FF have the sign bit set,
        // byte 1 = 0x7F and halfword 0 = 0x7F01 do not. Every addr[1:0] is used once.
        // Each load is followed by a store of x29: load-use stall, then MEM/WB forwarding of the extended value
        emit(LB(29, 'hA3, 0));        // byte 3, sign 1
        emit(SW(29, 'hA4, 0));        // mem[0xA4] = 0xFFFFFF80
        emit(LBU(29, 'hA3, 0));       // same byte, zero-extended
        emit(SW(29, 'hA8, 0));        // mem[0xA8] = 0x00000080
        emit(LB(29, 'hA1, 0));        // byte 1, sign 0
        emit(SW(29, 'hAC, 0));        // mem[0xAC] = 0x0000007F
        emit(LH(29, 'hA2, 0));        // halfword at byte 2, sign 1
        emit(SW(29, 'hB0, 0));        // mem[0xB0] = 0xFFFF80FF
        emit(LHU(29, 'hA0, 0));       // halfword at byte 0, zero-extended
        emit(SW(29, 'hB4, 0));        // mem[0xB4] = 0x00007F01
        emit(LHU(29, 'hA2, 0));       // same halfword as the lh above (sign 1), zero-extended
        emit(SW(29, 'hC8, 0));        // mem[0xC8] = 0x000080FF
        // Stores over a 0xDEAD_BEEF background: the bytes outside wstrb must keep their old value,
        // which a zero background could not show. addr[1:0] != 0 so a missing shift is visible.
        emit(LUI(11, 'h1234B));       // x11 = 0x1234B000
        emit(ADDI(11, 11, -1075));    // x11 = 0x1234ABCD (-1075 = 0xBCD - 0x1000)
        emit(SB(11, 'hC1, 0));        // byte 1 of mem[0xC0] = 0xCD
        emit(SH(11, 'hC6, 0));        // bytes 3:2 of mem[0xC4] = 0xABCD

        // Test 22: Taken branch in MEM wins over a wrong-path JAL in EX (Test 13 covers JALR)
        // x29 is a scratch register, so the rd write is observed through memory.
        // The JAL offset must not land on the branch target, or a stolen PC would go unnoticed.
        emit(ADDI(29, 0, 0));         // x29 = 0
        emit(BEQ(0, 0, 16));          // taken, skip next three
        emit(JAL(29, 'h400));         // wrong path: must not redirect the PC or write x29 = PC + 4
        emit(ADDI(27, 0, -1));        // skipped
        emit(ADDI(27, 0, -1));        // skipped
        emit(SW(29, 'h9C, 0));        // branch target: mem[0x9C] = x29 = 0
        emit(ADDI(29, 0, 1));
        emit(SW(29, 'hB8, 0));        // mem[0xB8] = 1: the PC really reached the branch target

        // Test 23: load-use stalls only for registers the instruction really reads
        // addi x29, x0, 29 has imm[4:0] = 29 in the rs2 field [24:20]; I-type has no rs2, so no stall.
        // The real load-use pair is the positive control: it proves the per-PC count works
        // (an "expect 0" check alone would also pass if the count never matched).
        emit(LW(29, 0, 0));           // x29 = mem[0x0] = 4
        no_stall_pc = n_inst * 4;
        emit(ADDI(29, 0, 29));        // [24:20] = 29 = lw rd, but addi does not read rs2: 0 stalls
        emit(SW(29, 'hBC, 0));        // mem[0xBC] = 29: the addi result, not the loaded 4
        emit(LW(29, 0, 0));           // x29 = 4
        one_stall_pc = n_inst * 4;
        emit(ADD(29, 29, 0));         // reads x29 right after the load: exactly 1 stall
        emit(LW(0, 0, 0));            // the loaded value is thrown away
        x0_stall_pc = n_inst * 4;
        emit(ADD(29, 0, 0));          // reads x0, which does not come from the load: 0 stalls
        emit(LW(29, 0, 0));
        lui_stall_pc = n_inst * 4;
        emit(LUI(29, 'hE8));          // imm[7:3] = 29 is in the rs1 field [19:15], but lui reads no register: 0 stalls

        // Test 24: wrong-path stores must not write memory. They do not retire, so only memory shows them.
        // A store directly behind a taken branch is covered by Test 20.
        emit(ADDI(29, 0, 5));
        emit(JAL(0, 8));
        emit(SW(29, 'hCC, 0));        // wrong path: in ID when the jump is taken in EX
        emit(BEQ(0, 0, 12));
        emit(ADDI(27, 0, -1));        // skipped
        emit(SW(29, 'hD0, 0));        // wrong path: in ID when the branch is taken in MEM

        // Test 25: stall and flush in the same cycle, the flush must win
        // Branch in MEM, load in EX, its user in ID. If the stall wins for the PC, the target is lost
        // and x29 = 5 + 16; if it wins for IF/ID, the user is not flushed and x29 = 5 + 1.
        emit(BEQ(0, 0, 16));
        emit(LW(29, 0, 0));           // wrong path
        emit(ADDI(29, 29, 1));        // wrong path
        emit(ADDI(29, 29, 16));       // wrong path
        emit(SW(29, 'hD4, 0));        // branch target: mem[0xD4] = 5

        // Test 26: both operands forwarded at once, the four cases of cg_forward in dv/cov/cpu_cov.sv.
        // SUB, because ADD hides swapped operands. The last case reads one register twice (there is only one
        // instruction in MEM/WB), and there SUB would give 0 for any value.
        emit(ADDI(29, 0, 3));
        emit(ADD(29, 29, 29));        // rs1 and rs2 from EX/MEM
        emit(SW(29, 'hD8, 0));        // mem[0xD8] = 3 + 3 = 6
        emit(ADDI(29, 0, 3));
        emit(ADDI(11, 0, 10));
        emit(SUB(29, 11, 29));        // rs1 from EX/MEM, rs2 from MEM/WB
        emit(SW(29, 'hDC, 0));        // mem[0xDC] = 10 - 3 = 7
        emit(ADDI(29, 0, 4));
        emit(ADDI(11, 0, 12));
        emit(SUB(29, 29, 11));        // rs1 from MEM/WB, rs2 from EX/MEM
        emit(SW(29, 'hE0, 0));        // mem[0xE0] = 4 - 12 = -8
        emit(ADDI(29, 0, 8));
        emit(NOP());
        emit(ADD(29, 29, 29));        // rs1 and rs2 from MEM/WB
        emit(SW(29, 'hE4, 0));        // mem[0xE4] = 8 + 8 = 16

        // Test 27: the branches that cg_branch in dv/cov/cpu_cov.sv found missing (no BNE at all).
        // x1 = 1, x2 = 2. As in Test 20: memory stays 0 if taken, becomes 1 if not taken.
        emit(ADDI(29, 0, 1));
        emit(BNE(1, 1, 8));           // 1 != 1: not taken
        emit(SW(29, 'hE8, 0));        // mem[0xE8] = 1 only if not taken
        emit(BNE(1, 2, 8));           // 1 != 2: taken
        emit(SW(29, 'hEC, 0));        // mem[0xEC] = 1 only if not taken
        emit(BNE(2, 1, 8));           // 2 != 1: taken
        emit(SW(29, 'hF0, 0));        // mem[0xF0] = 1 only if not taken
        emit(BEQ(2, 1, 8));           // 2 == 1: not taken
        emit(SW(29, 'hF4, 0));        // mem[0xF4] = 1 only if not taken
        emit(BLT(2, 1, 8));           // 2 < 1: not taken
        emit(SW(29, 'hF8, 0));        // mem[0xF8] = 1 only if not taken
        emit(BGE(2, 1, 8));           // 2 >= 1: taken
        emit(SW(29, 'hFC, 0));        // mem[0xFC] = 1 only if not taken
        emit(BLTU(1, 1, 8));          // 1 < 1 unsigned: not taken
        emit(SW(29, 'h100, 0));       // mem[0x100] = 1 only if not taken

        // Test 28: the instructions that cg_instruction in dv/cov/cpu_cov.sv found missing
        // The immediate is sign-extended to 0xFFFFFFF0; OR, AND, XOR and ADD all give different results.
        emit(ADDI(29, 0, 'h5A));
        emit(ORI(11, 29, -16));
        emit(SW(11, 'h104, 0));       // mem[0x104] = 0x5A | 0xFFFFFFF0 = 0xFFFFFFFA
        emit(ANDI(11, 29, -16));
        emit(SW(11, 'h108, 0));       // mem[0x108] = 0x5A & 0xFFFFFFF0 = 0x50
        // The spec reserves the rd field of FENCE and says to ignore it: x29 must not be written
        emit(FENCE(29));
        emit(SW(29, 'h10C, 0));       // mem[0x10C] = x29 = 0x5A

        // Test 29: a loaded value used right away as a base address, branch operand or jump target (p->next->x,
        // a function pointer). Without the stall, EX gets the address of the load instead of its data, so the
        // two must give different results: a loaded 1 would not do for the branch, 1 != 0 and address != 0.
        emit(LW(29, 'h110, 0));       // x29 = 0x114, a pointer
        emit(LW(11, 0, 29));          // x11 = mem[0x114] = 29; without the stall mem[0x110]
        emit(SW(11, 'h118, 0));       // mem[0x118] = 29
        emit(LW(29, 'h11C, 0));       // x29 = 0x120, a pointer
        emit(SW(1, 0, 29));           // mem[0x120] = 1; without the stall mem[0x11C] is written
        emit(LW(29, 'h124, 0));       // x29 = 0
        emit(BEQ(29, 0, 8));          // taken; without the stall 0x124 != 0
        emit(SW(1, 'h128, 0));        // mem[0x128] = 1 only if not taken
        emit(LW(29, 'h124, 0));       // the same with the loaded value in rs2
        emit(BEQ(0, 29, 8));
        emit(SW(1, 'h12C, 0));        // mem[0x12C] = 1 only if not taken
        emit(ADDI(29, 0, 'h700));     // stale value, as in Test 12: 0x700 and 0x600 are both behind the program
        emit(NOP());
        emit(NOP());
        emit(NOP());
        emit(LW(29, 'h600, 0));       // x29 = loaded_target
        emit(JALR(0, 29, 0));
        emit(ADDI(27, 0, -1));        // skipped
        loaded_target = n_inst * 4;
        emit(SW(2, 'h130, 0));        // jump target: mem[0x130] = 2

        // Test 30: the return address of a jump, used by the first instruction at its target: distance 3, so the
        // register file reads x29 in the cycle in which it is written. Real code: an empty function (ret), and a
        // function that saves ra because it calls another one (sw ra). The other users are the rest of cg_depend.
        emit(ADDI(29, 0, 'h700));     // stale value, as in Test 12
        emit(JAL(29, 8));             // x29 = the next address
        emit(ADDI(27, 0, -1));        // skipped
        emit(JALR(0, 29, 12));        // like ret, but 12 further: returning would go backwards, which ends the test
        emit(ADDI(27, 0, -1));        // skipped
        emit(SW(2, 'h134, 0));        // jump target: mem[0x134] = 2
        saved_link = (n_inst + 1) * 4;
        emit(JAL(29, 8));
        emit(ADDI(27, 0, -1));        // skipped
        emit(SW(29, 'h138, 0));       // mem[0x138] = x29
        emit(JAL(29, 8));
        emit(ADDI(27, 0, -1));        // skipped
        emit(LW(11, 'h138 - (n_inst - 1) * 4, 29)); // x29 = (n_inst - 1) * 4, so x11 = mem[0x138]
        emit(SW(11, 'h13C, 0));       // mem[0x13C] = saved_link
        emit(JAL(29, 8));
        emit(ADDI(27, 0, -1));        // skipped
        emit(SW(2, 'h140 - (n_inst - 1) * 4, 29));  // mem[0x140] = 2
        emit(ADDI(11, 0, (n_inst + 2) * 4)); // x11 = what the next JAL writes
        emit(JAL(29, 8));
        emit(ADDI(27, 0, -1));        // skipped
        emit(BEQ(29, 11, 8));         // taken
        emit(SW(1, 'h144, 0));        // mem[0x144] = 1 only if not taken
        emit(ADDI(11, 0, (n_inst + 2) * 4)); // the same with x29 in rs2
        emit(JAL(29, 8));
        emit(ADDI(27, 0, -1));        // skipped
        emit(BEQ(11, 29, 8));         // taken
        emit(SW(1, 'h148, 0));        // mem[0x148] = 1 only if not taken

        // Test 31: a wrong-path JALR in ID when the branch or jump is taken, as in `if (!p) return -1;` where the
        // ret of the other path is the second instruction behind the branch. Tests 13 and 22 have the jump in EX.
        // If it survives, it goes to the instruction behind the store.
        emit(BEQ(0, 0, 16));          // taken
        emit(ADDI(27, 0, -1));        // skipped
        emit(JALR(0, 0, (n_inst + 3) * 4)); // wrong path, second behind the branch
        emit(ADDI(27, 0, -1));        // skipped
        emit(SW(2, 'h14C, 0));        // branch target: mem[0x14C] = 2
        emit(JAL(0, 12));
        emit(JALR(0, 0, (n_inst + 3) * 4)); // wrong path, first behind the jump
        emit(ADDI(27, 0, -1));        // skipped
        emit(SW(2, 'h150, 0));        // jump target: mem[0x150] = 2

        // Test 32: what each instruction costs. One that is too slow gives the right results, so only the cycles
        // show it. By hand: a taken branch is decided in MEM, so 3 slots behind it are lost; a jump in EX, so 2.
        cost_test = n_inst;
        emit(ADDI(29, 0, 1));         // 0
        emit(ADD(11, 29, 0));         // 1: x29 from EX/MEM, must not wait
        emit(ADD(11, 29, 0));         // 2: x29 from MEM/WB, must not wait
        emit(BEQ(1, 2, 8));           // 3: not taken, costs nothing extra
        emit(BEQ(0, 0, 8));           // 4: taken
        emit(ADDI(27, 0, -1));        // 5: skipped
        emit(JAL(0, 8));              // 6: branch target
        emit(ADDI(27, 0, -1));        // 7: skipped
        emit(ADDI(29, 0, (cost_test + 11) * 4)); // 8: jump target
        emit(JALR(0, 29, 0));         // 9
        emit(ADDI(27, 0, -1));        // 10: skipped
        emit(NOP());                  // 11: jalr target

        // Test 33: address = base + signed offset. A negative offset that is not sign-extended is about 4 KB off.
        emit(ADDI(29, 0, 'h160));
        emit(SW(2, -12, 29));         // mem[0x154] = 2
        emit(LW(11, -4, 29));         // x11 = mem[0x15C] = 0x33
        emit(SW(11, 'h158, 0));       // mem[0x158] = 0x33
        emit(NOP());                  // m44 loses the instruction behind a stall: not the address for Test 34, or it jumps back

        // Test 34: register numbers
        emit(ADDI(29, 0, (n_inst + 3) * 4));
        same_reg_link = (n_inst + 1) * 4;
        emit(JALR(29, 29, 0));        // jumps to the old x29 and writes the return address to the same register
        emit(ADDI(27, 0, -1));        // skipped
        emit(SW(29, 'h164, 0));       // jump target: mem[0x164] = return address
        emit(SW(31, 'h168, 0));       // mem[0x168] = x31 = 13; without the top bit of rs2 it would be x15 = 6

        // Test 36: CSRRW, CSRRS, CSRRC and their immediate forms. mscratch = 0xC, operand 0xA: replace, set bits and
        // clear bits give 0xA, 0xE and 0x4. For the immediate forms x10 = 4, so a register read by mistake shows.
        emit(ADDI(11, 0, 'hA));
        for (int i = 0; i < 6; i++) begin
            emit(CSR(CSRRWI, 0, MSCRATCH, 'hC));
            emit(CSR(i < 3 ? 3'(i + 1) : 3'(i + 2), 29, MSCRATCH, i < 3 ? 11 : 'hA)); // CSRRW ... CSRRCI
            emit(SW(29, 'h180 + 8 * i, 0));  // old value = 0xC
            emit(CSR(CSRRS, 29, MSCRATCH, 0));
            emit(SW(29, 'h184 + 8 * i, 0));  // new value
        end

        // Test 37: CSRRW writes even if rs1 is x0
        emit(CSR(CSRRWI, 0, MSCRATCH, 'hC));
        emit(CSR(CSRRW, 0, MSCRATCH, 0));
        emit(CSR(CSRRS, 29, MSCRATCH, 0));
        emit(SW(29, 'h1B0, 0));       // mem[0x1B0] = 0

        // Test 38: every CSR. All ones shows which bits can be written, different values show that none is another one.
        emit(CSR(CSRRS, 29, MSTATUS, 0));
        emit(SW(29, 'h1F8, 0));       // mem[0x1F8] = 0x1800, interrupts are off after reset
        emit(ADDI(11, 0, -1));
        for (int i = 0; i < 6; i++) begin
            emit(CSR(CSRRW, 0, writable_csr(i), 11));
            emit(CSR(CSRRS, 29, writable_csr(i), 0));
            emit(SW(29, 'h1B4 + 4 * i, 0));
        end
        emit(CSR(CSRRS, 29, MHARTID, 0));
        emit(SW(29, 'h1CC, 0));       // mem[0x1CC] = 0
        for (int i = 0; i < 6; i++) begin
            emit(ADDI(11, 0, 'h80 + 'h110 * i));
            emit(CSR(CSRRW, 0, writable_csr(i), 11));
        end
        for (int i = 0; i < 6; i++) begin
            emit(CSR(CSRRS, 29, writable_csr(i), 0));
            emit(SW(29, 'h1D0 + 4 * i, 0));
        end

        // Test 39: cycles. CSRs are read and written in MEM: nothing to wait for between two CSR instructions, but rd
        // comes as late as load data.
        csr_cost_test = n_inst;
        emit(CSR(CSRRWI, 0, MSCRATCH, 3)); // 0
        emit(CSR(CSRRS, 29, MSCRATCH, 0)); // 1: must get 3 without a stall
        emit(ADD(11, 29, 0));         // 2: one stall
        emit(SW(11, 'h1E8, 0));       // 3: mem[0x1E8] = 3
        emit(CSR(CSRRS, 29, MSCRATCH, 0)); // 4
        emit(NOP());                  // 5
        emit(ADD(11, 29, 0));         // 6: no stall, one instruction in between
        emit(LW(11, 'h15C, 0));       // 7: x11 = 0x33
        emit(CSR(CSRRW, 0, MSCRATCH, 11)); // 8: one stall, reads x11
        emit(CSR(CSRRS, 29, MSCRATCH, 0)); // 9
        emit(SW(29, 'h1EC, 0));       // 10: mem[0x1EC] = 0x33

        // Test 40: CSR instructions on the wrong path of a branch and a jump, in every position, write nothing
        emit(CSR(CSRRWI, 0, MSCRATCH, 5));
        emit(BEQ(0, 0, 16));
        emit(CSR(CSRRWI, 0, MSCRATCH, 1));
        emit(CSR(CSRRWI, 0, MSCRATCH, 2));
        emit(CSR(CSRRWI, 0, MSCRATCH, 3));
        emit(CSR(CSRRS, 29, MSCRATCH, 0));
        emit(SW(29, 'h1F0, 0));       // mem[0x1F0] = 5
        emit(JAL(0, 12));
        emit(CSR(CSRRWI, 0, MSCRATCH, 6));
        emit(CSR(CSRRWI, 0, MSCRATCH, 7));
        emit(CSR(CSRRS, 29, MSCRATCH, 0));
        emit(SW(29, 'h1F4, 0));       // mem[0x1F4] = 5

        // Test 41: CSRRS and CSRRC only read if rs1 is x0 or the immediate is 0. Another register that holds 0 writes:
        // the number decides, not the value.
        emit(ADDI(11, 0, 0));
        csr_we_test = n_inst;
        emit(CSR(CSRRS,  29, MSCRATCH, 0));  // 0
        emit(CSR(CSRRC,  29, MSCRATCH, 0));  // 1
        emit(CSR(CSRRSI, 29, MSCRATCH, 0));  // 2
        emit(CSR(CSRRCI, 29, MSCRATCH, 0));  // 3
        emit(CSR(CSRRS,  29, MSCRATCH, 11)); // 4: x11 = 0
        emit(CSR(CSRRC,  29, MSCRATCH, 11)); // 5
        emit(CSR(CSRRWI, 29, MSCRATCH, 0));  // 6
        emit(NOP());                         // 7
        emit(CSR(CSRRS,  29, MSCRATCH, 0));  // 8: two cycles behind the write of 0, the old value was 5
        emit(SW(29, 'h1FC, 0));              // mem[0x1FC] = 0

        // Tests 42 and 43: ECALL with interrupts on, EBREAK with interrupts off
        emit(CSR(CSRRWI, 0, MSTATUS, 8));
        emit_trap(0, ECALL, 'h200);
        emit(CSR(CSRRW, 0, MSTATUS, 0));
        emit_trap(1, EBREAK, 'h224);

        // Test 44: a jump directly behind an exception. Both want the PC, and the older one must win
        emit_la(11, 4);
        emit(CSR(CSRRW, 0, MTVEC, 11)); // directly in front of ECALL, which must see it
        emit(ECALL);
        emit(JAL(29, 12));            // must not go anywhere and not write x29
        emit(NOP());
        emit(SW(29, 'h248, 0));       // handler: x29 is still 1
        emit(NOP());
        emit(SW(2, 'h24C, 0));        // target of the jump, comes by anyway

        // Test 45: a load-use pair directly behind an exception. The stall must not hold the PC
        emit_la(11, 5);
        emit(CSR(CSRRW, 0, MTVEC, 11));
        emit(ECALL);
        emit(LW(29, 'h15C, 0));
        emit(ADD(29, 29, 29));
        emit(ADDI(29, 29, 1));        // in IF: a PC that is held stays here
        emit(SW(29, 'h250, 0));       // handler: x29 is still 1

        // Test 46: ECALL, EBREAK and MRET on the wrong path of a branch and a jump, in every position, do nothing
        emit_la(11, 15);
        emit(CSR(CSRRW, 0, MTVEC, 11));
        emit(CSR(CSRRW, 0, MEPC, 11));
        emit(BEQ(0, 0, 16));
        emit(ECALL);
        emit(MRET);
        emit(EBREAK);
        emit(ADDI(29, 29, 1));        // x29 = 2
        emit(BEQ(0, 0, 12));
        emit(MRET);
        emit(ECALL);
        emit(ADDI(29, 29, 1));        // x29 = 3
        emit(JAL(0, 12));
        emit(ECALL);
        emit(MRET);
        emit(ADDI(29, 29, 1));        // x29 = 4
        emit(NOP());                  // handler: whoever gets here too early has a smaller x29
        emit(SW(29, 'h254, 0));
        emit_save(MEPC, 'h258);

        // Test 47: illegal instructions. Each has its own handler, one instruction further down
        emit(CSR(CSRRWI, 0, MSCRATCH, 5));
        emit(ADDI(29, 0, 1));
        for (int i = 0; i < N_ILLEGAL; i++) begin
            emit_la(11, 3);
            emit(CSR(CSRRW, 0, MTVEC, 11));
            illegal_inst[i] = n_inst;
            emit(illegal_insn(i));
            emit(ADDI(29, 29, 1));    // must do nothing
            emit_save(MTVAL, 'h260 + 4 * i); // handler
            emit_save(MCAUSE, 'h300 + 4 * i);
        end
        emit_save(MEPC, 'h2E4);
        emit(SW(29, 'h2E8, 0));
        emit_save(MSCRATCH, 'h2EC);

        // Test 48: these only read mhartid, which is legal
        mhartid_test = n_inst;
        emit(CSR(CSRRS,  29, MHARTID, 0));
        emit(CSR(CSRRC,  29, MHARTID, 0));
        emit(CSR(CSRRSI, 29, MHARTID, 0));
        emit(CSR(CSRRCI, 29, MHARTID, 0));

        // Test 49: illegal instructions on the wrong path of a branch and a jump, in every position, do nothing
        emit(ADDI(29, 0, 1));
        emit_la(11, 10);
        emit(CSR(CSRRW, 0, MTVEC, 11));
        emit(BEQ(0, 0, 16));
        repeat (3) emit(CSR(CSRRW, 29, 12'h123, 2));
        emit(ADDI(29, 29, 1));        // x29 = 2
        emit(JAL(0, 12));
        repeat (2) emit(CSR(CSRRW, 29, 12'h123, 2));
        emit(ADDI(29, 29, 1));        // x29 = 3
        emit(SW(29, 'h2F0, 0));       // handler: whoever gets here too early has a smaller x29

        // Test 50: misaligned loads and stores. Each has its own handler, as in Test 47
        emit(ADDI(29, 0, 1));
        for (int i = 0; i < N_MISALIGNED; i++) begin
            emit_la(11, 3);
            emit(CSR(CSRRW, 0, MTVEC, 11));
            emit(misaligned_insn(i));
            emit(ADDI(29, 29, 1));    // must do nothing. Behind a load it also stalls
            emit_save(MTVAL, 'h380 + 4 * i); // handler
            emit_save(MCAUSE, 'h3B0 + 4 * i);
        end
        emit(SW(29, 'h3E8, 0));

        // Test 51: three exceptions in a row. The two younger ones are found in ID, as early as or earlier than that of
        // the load in EX, but the oldest one counts
        emit_la(11, 5);
        emit(CSR(CSRRW, 0, MTVEC, 11));
        older_inst = n_inst;
        emit(LW(29, 'h3E2, 0));
        emit(illegal_insn(4));
        emit(ECALL);
        emit(NOP());
        emit_save(MEPC, 'h3EC);       // handler
        emit_save(MCAUSE, 'h3F0);
        emit_save(MTVAL, 'h3F4);

        // Test 52: misaligned loads and stores on the wrong path of a branch and a jump do nothing
        emit(ADDI(29, 0, 1));
        emit_la(11, 10);
        emit(CSR(CSRRW, 0, MTVEC, 11));
        emit(BEQ(0, 0, 16));
        emit(LW(29, 'h3E1, 0));
        emit(SW(2, 'h3E1, 0));
        emit(LH(29, 'h3E1, 0));
        emit(ADDI(29, 29, 1));        // x29 = 2
        emit(JAL(0, 12));
        emit(SW(2, 'h3E1, 0));
        emit(LW(29, 'h3E1, 0));
        emit(ADDI(29, 29, 1));        // x29 = 3
        emit(SW(29, 'h3F8, 0));       // handler: whoever gets here too early has a smaller x29

        // Test 53: the first instruction at a jump target uses the return address as rs1 of an ALU instruction (the
        // other uses are in Test 30)
        alu_link = (n_inst + 1) * 4;
        emit(JAL(29, 8));
        emit(NOP());                  // skipped
        emit(SUB(29, 29, 1));
        emit(SW(29, 'h3FC, 0));       // return address - 1

        // Test 54: MIE is written directly in front of an exception, which must save the new value. It was 0 for
        // several cycles before, so a value that is one cycle old is wrong
        emit(CSR(CSRRW, 0, MSTATUS, 0));
        emit_la(11, 4);
        emit(CSR(CSRRW, 0, MTVEC, 11));
        emit(CSR(CSRRSI, 0, MSTATUS, 8));
        emit(ECALL);
        emit(NOP());
        emit_save(MSTATUS, 'h400);    // handler

        // Test 55: the same with MPIE and MRET
        emit(CSR(CSRRW, 0, MSTATUS, 0));
        emit_la(11, 5);
        emit(CSR(CSRRW, 0, MEPC, 11));
        emit(ADDI(29, 0, 'h80));
        emit(CSR(CSRRW, 0, MSTATUS, 29));
        emit(MRET);
        emit(NOP());
        emit_save(MSTATUS, 'h404);    // returns here

        // Test 56: csrrw with rd = rs1 swaps the register and the CSR, as a handler does with sp and mscratch
        emit(CSR(CSRRWI, 0, MSCRATCH, 5));
        emit(ADDI(29, 0, 7));
        emit(CSR(CSRRW, 29, MSCRATCH, 29));
        emit(SW(29, 'h408, 0));
        emit_save(MSCRATCH, 'h40C);

        // Test 57: misaligned jump and branch targets. Each has its own handler, as in Test 47
        emit(ADDI(29, 0, 1));
        for (int i = 0; i < N_TARGETS; i++) begin
            emit(CSR(CSRRWI, 0, MCAUSE, 31));
            emit_la(11, 3);
            emit(CSR(CSRRW, 0, MTVEC, 11));
            target_inst[i] = n_inst;
            emit(target_insn(i));
            emit(ADDI(29, 29, 1));    // must do nothing
            emit_save(MTVAL, 'h480 + 12 * i); // handler
            emit_save(MCAUSE, 'h484 + 12 * i);
            emit_save(MEPC, 'h488 + 12 * i);
        end
        emit(SW(29, 'h440, 0));

        // Test 58: the same target in a branch that is not taken does nothing
        emit(ADDI(29, 0, 1));
        emit_la(11, 5);
        emit(CSR(CSRRW, 0, MTVEC, 11));
        emit(BEQ(1, 2, 6));
        emit(BNE(0, 0, 6));
        emit(BNE(0, 0, -6));
        emit(ADDI(29, 29, 1));        // x29 = 2
        emit(SW(29, 'h444, 0));       // handler: whoever gets here too early has a smaller x29

        // Test 59: misaligned targets on the wrong path of a branch and a jump do nothing
        emit(ADDI(29, 0, 1));
        emit_la(11, 10);
        emit(CSR(CSRRW, 0, MTVEC, 11));
        emit(BEQ(0, 0, 16));
        emit(JAL(29, 6));
        emit(JALR(29, 11, 2));
        emit(BEQ(0, 0, 6));
        emit(ADDI(29, 29, 1));        // x29 = 2
        emit(JAL(0, 12));
        emit(JALR(29, 11, 2));
        emit(JAL(29, 6));
        emit(ADDI(29, 29, 1));        // x29 = 3
        emit(SW(29, 'h448, 0));       // handler: whoever gets here too early has a smaller x29

        // Test 60: a branch with a misaligned target, and the instruction behind it in EX wants something in the same cycle.
        // Unlike in Test 51 the exception of the older one is found in MEM, not before
        emit(ADDI(29, 0, 1));
        for (int i = 0; i < N_BEHIND; i++) begin
            emit(CSR(CSRRWI, 0, MCAUSE, 31));
            emit(CSR(CSRRSI, 0, MSTATUS, 8));
            emit_la(11, 5);
            emit(CSR(CSRRW, 0, MTVEC, 11));
            behind_inst[i] = n_inst;
            emit(BEQ(0, 0, 6));
            emit(behind_insn(i));
            emit(ADDI(29, 29, 1));    // these two must do nothing
            emit(ADDI(29, 29, 1));
            emit_save(MTVAL, 'h410 + 12 * i); // handler
            emit_save(MCAUSE, 'h414 + 12 * i);
            emit_save(MEPC, 'h418 + 12 * i);
        end
        emit(SW(29, 'h44C, 0));
        emit_save(MSTATUS, 'h450);

        // Test 35: targets more than 2 KB away, the only ones that set bit 11 of the immediate. The offset is
        // 0x808, so without bit 11 the jump goes to 0x8, where a store shows it. Has to be last: it leaves a gap of
        // zeros in the program, which do nothing if they are executed.
        emit(BEQ(0, 0, 'h808));
        emit(NOP());                  // skipped
        emit(SW(2, 'h16C, 0));        // wrong target
        n_inst += 511;
        emit(JAL(0, 'h808));          // branch target
        emit(NOP());                  // skipped
        emit(SW(2, 'h170, 0));        // wrong target
        n_inst += 511;
        emit(SW(2, 'h174, 0));        // jump target: mem[0x174] = 2

        // Halt: jump to self
        halt_pc = n_inst * 4;
        emit(JAL(0, 0));

        // Data memory
        uut.data_memory.mem[0] = 32'h4;
        uut.data_memory.mem[1] = 32'h8;
        uut.data_memory.mem[3] = 32'h8;
        uut.data_memory.mem[8]  = 32'hDEAD_BEEF; // Test 14 must overwrite both with 0
        uut.data_memory.mem[11] = 32'hDEAD_BEEF;
        uut.data_memory.mem['hA0/4] = 32'h80FF_7F01; // Test 21 load source
        uut.data_memory.mem['hC0/4] = 32'hDEAD_BEEF; // Test 21 store backgrounds
        uut.data_memory.mem['hC4/4] = 32'hDEAD_BEEF;
        uut.data_memory.mem['h9C/4] = 32'hDEAD_BEEF; // Test 22: expected 0, so the store must really happen
        uut.data_memory.mem['hCC/4] = 32'hDEAD_BEEF; // Test 24: must stay
        uut.data_memory.mem['hD0/4] = 32'hDEAD_BEEF;
        uut.data_memory.mem['h110/4] = 32'h114; // Test 29
        uut.data_memory.mem['h15C/4] = 32'h33; // Test 33
        uut.data_memory.mem['h114/4] = 32'd29;
        uut.data_memory.mem['h11C/4] = 32'h120;
        uut.data_memory.mem['h600/4] = loaded_target;
        uut.data_memory.mem['h2DC/4] = 32'hDEAD_BEEF; // Test 47: must stay
        uut.data_memory.mem['h3E0/4] = 32'hDEAD_BEEF; // Test 50: must stay
        uut.data_memory.mem['h3E4/4] = 32'hDEAD_BEEF;
    endtask

    task automatic check_results();
        // Test 1
        check_reg(1,  32'h1, "addi");
        check_reg(2,  32'h2, "addi");
        check_reg(3,  32'h3, "addi");
        check_reg(4,  32'h4, "addi");
        // Test 2
        check_reg(5,  32'h3, "add");
        check_reg(6,  32'h6, "EX/MEM forward");
        // Test 3
        check_reg(7,  32'h4, "add");
        check_reg(8,  32'h5, "MEM/WB forward");
        // Test 4
        check_reg(9,  32'h4, "lw");
        check_reg(10, 32'h4, "load-use stall");
        // Test 5
        check_mem(32'h8, 32'h3, "sw");
        // Test 6 & 7
        check_reg(12, 32'hFFFF_FFFB, "branch not taken");
        check_reg(13, 32'h2, "branch setup");
        check_reg(14, 32'h0, "skipped by branch");
        check_reg(15, 32'h6, "branch target");
        // Test 8
        check_reg(16, 32'h4C, "jal return address");
        check_reg(17, 32'h0, "skipped by jal");
        check_reg(18, 32'h7, "jal target");
        // Test 9
        check_reg(19, 32'hFFFF_FFFF, "sub");
        check_reg(20, 32'h0, "and");
        check_reg(21, 32'h3, "or");
        // Test 10
        check_reg(22, 32'h8, "lw");
        check_reg(23, 32'h8, "lw");
        check_reg(24, 32'h10, "add after two loads");
        // Test 11
        check_reg(25, 32'h77, "addi");
        check_mem(32'h10, 32'h77, "store data forward");
        // Test 12
        check_reg(26, jalr_pc + 4, "jalr return address");
        check_reg(28, 32'h9, "jalr target");
        // Test 12 & 13
        check_reg(27, 32'h0, "skipped by jalr / branch");
        // Test 13
        check_reg(30, 32'h0, "wrong-path jalr not executed");
        check_reg(31, 32'hD, "branch target over jalr");
        // Test 14
        check_reg(0, 32'h0, "x0 not writable");
        check_mem(32'h20, 32'h0, "x0 never forwarded (EX/MEM)");
        check_mem(32'h2C, 32'h0, "x0 never forwarded (MEM/WB)");
        // Test 15
        check_mem(32'h24, 32'h7FF, "imm 2047");
        check_mem(32'h28, 32'hFFFF_F800, "imm -2048");
        // Test 16
        check_mem(32'h30, 32'h2, "forwarding priority rs1");
        check_mem(32'h34, 32'h4, "forwarding priority rs2");
        // Test 17
        check_mem(32'h38, 32'h12358000, "lui");
        // Test 18
        check_mem(32'h3C, auipc_pc + 32'h12345000, "auipc");
        // Test 19
        check_mem(32'h40, 32'h0800_0000, "sll");
        check_mem(32'h44, 32'h0000_0010, "srl");
        check_mem(32'h48, 32'hFFFF_FFF0, "sra");
        check_mem(32'h4C, 32'hFFFF_FFF8, "xor");
        check_mem(32'h50, 32'h0000_0030, "slli");
        check_mem(32'h54, 32'h0800_0000, "srli");
        check_mem(32'h58, 32'hF800_0000, "srai");
        check_mem(32'h5C, 32'hFFFF_FFFC, "xori");
        check_mem(32'h60, 32'h0000_0400, "addi 1024");
        // Test 20a
        check_mem(32'h64, 32'h0, "blt taken");
        check_mem(32'h68, 32'h1, "bge not taken");
        check_mem(32'h6C, 32'h1, "bltu not taken");
        check_mem(32'h70, 32'h0, "bgeu taken");
        check_mem(32'h74, 32'h0, "blt overflow taken");
        check_mem(32'h78, 32'h1, "slt");
        check_mem(32'h7C, 32'h0, "sltu");
        check_mem(32'h80, 32'h1, "slti");
        check_mem(32'h84, 32'h1, "sltiu");
        // Test 20b
        check_mem(32'h88, 32'h1, "blt equal not taken");
        check_mem(32'h8C, 32'h0, "bge equal taken");
        check_mem(32'h90, 32'h0, "bltu taken");
        check_mem(32'h94, 32'h1, "bgeu not taken");
        check_mem(32'h98, 32'h0, "bgeu equal taken");
        // Test 21
        check_mem(32'hA4, 32'hFFFF_FF80, "lb sign 1");
        check_mem(32'hA8, 32'h0000_0080, "lbu");
        check_mem(32'hAC, 32'h0000_007F, "lb sign 0");
        check_mem(32'hB0, 32'hFFFF_80FF, "lh sign 1");
        check_mem(32'hB4, 32'h0000_7F01, "lhu");
        check_mem(32'hC8, 32'h0000_80FF, "lhu sign 1");
        check_mem(32'hC0, 32'hDEAD_CDEF, "sb byte 1");
        check_mem(32'hC4, 32'hABCD_BEEF, "sh bytes 3:2");
        // Test 22
        check_mem(32'h9C, 32'h0, "wrong-path jal no rd write");
        check_mem(32'hB8, 32'h1, "branch target over jal");
        // Test 23
        check_mem(32'hBC, 32'd29, "addi imm = lw rd");
        check(stalls_at_no_stall_pc,  0, "stalls: addi imm[4:0] = lw rd");
        check(stalls_at_one_stall_pc, 1, "stalls: real load-use");
        check(stalls_at_x0_stall_pc,  0, "stalls: x0 behind lw x0");
        check(stalls_at_lui_stall_pc, 0, "stalls: lui imm[7:3] = lw rd");
        // Test 24
        check_mem(32'hCC, 32'hDEAD_BEEF, "wrong-path store behind jal");
        check_mem(32'hD0, 32'hDEAD_BEEF, "wrong-path store, second");
        // Test 25
        check_mem(32'hD4, 32'h5, "load-use behind taken branch");
        // Test 26
        check_mem(32'hD8, 32'd6, "forward EX/MEM + EX/MEM");
        check_mem(32'hDC, 32'd7, "forward EX/MEM - MEM/WB");
        check_mem(32'hE0, -32'd8, "forward MEM/WB - EX/MEM");
        check_mem(32'hE4, 32'd16, "forward MEM/WB + MEM/WB");
        // Test 27
        check_mem(32'hE8, 32'h1, "bne equal not taken");
        check_mem(32'hEC, 32'h0, "bne less taken");
        check_mem(32'hF0, 32'h0, "bne greater taken");
        check_mem(32'hF4, 32'h1, "beq greater not taken");
        check_mem(32'hF8, 32'h1, "blt greater not taken");
        check_mem(32'hFC, 32'h0, "bge greater taken");
        check_mem(32'h100, 32'h1, "bltu equal not taken");
        // Test 28
        check_mem(32'h104, 32'hFFFF_FFFA, "ori");
        check_mem(32'h108, 32'h50, "andi");
        check_mem(32'h10C, 32'h5A, "fence does not write rd");
        // Test 29
        check_mem(32'h118, 32'd29, "load from a loaded address");
        check_mem(32'h120, 32'h1, "store to a loaded address");
        check_mem(32'h128, 32'h0, "branch on a loaded rs1");
        check_mem(32'h12C, 32'h0, "branch on a loaded rs2");
        check_mem(32'h130, 32'h2, "jalr to a loaded address");
        // Test 30
        check_mem(32'h134, 32'h2, "jalr on a return address");
        check_mem(32'h138, saved_link, "store a return address");
        check_mem(32'h13C, saved_link, "load base = return address");
        check_mem(32'h140, 32'h2, "store base = return address");
        check_mem(32'h144, 32'h0, "branch on a return address, rs1");
        check_mem(32'h148, 32'h0, "branch on a return address, rs2");
        // Test 31
        check_mem(32'h14C, 32'h2, "branch target over a jalr in ID");
        check_mem(32'h150, 32'h2, "jump target over a jalr in ID");
        // Test 32
        check_cycles(cost_test, 0, 2, 2, "cycles: two forwarded operands");
        check_cycles(cost_test, 3, 4, 1, "cycles: branch not taken");
        check_cycles(cost_test, 4, 6, 4, "cycles: branch taken");
        check_cycles(cost_test, 6, 8, 3, "cycles: jal");
        check_cycles(cost_test, 9, 11, 3, "cycles: jalr");
        // Test 33
        check_mem(32'h154, 32'h2, "store with a negative offset");
        check_mem(32'h158, 32'h33, "load with a negative offset");
        // Test 34
        check_mem(32'h164, same_reg_link, "jalr with rd = rs1");
        check_mem(32'h168, 32'd13, "rs2 = x31");
        // Test 36
        check_mem(32'h180, 32'hC, "csrrw, old value to rd");
        check_mem(32'h184, 32'hA, "csrrw, new value");
        check_mem(32'h188, 32'hC, "csrrs, old value to rd");
        check_mem(32'h18C, 32'hE, "csrrs, new value");
        check_mem(32'h190, 32'hC, "csrrc, old value to rd");
        check_mem(32'h194, 32'h4, "csrrc, new value");
        check_mem(32'h198, 32'hC, "csrrwi, old value to rd");
        check_mem(32'h19C, 32'hA, "csrrwi, new value");
        check_mem(32'h1A0, 32'hC, "csrrsi, old value to rd");
        check_mem(32'h1A4, 32'hE, "csrrsi, new value");
        check_mem(32'h1A8, 32'hC, "csrrci, old value to rd");
        check_mem(32'h1AC, 32'h4, "csrrci, new value");
        // Test 37
        check_mem(32'h1B0, 32'h0, "csrrw with x0 writes");
        // Test 38
        check_mem(32'h1F8, 32'h1800, "mstatus after reset");
        check_mem(32'h1B4, 32'h0000_1888, "mstatus, all ones");  // mpp = 3, mpie, mie
        check_mem(32'h1B8, 32'hFFFF_FFFC, "mtvec, all ones");
        check_mem(32'h1BC, 32'hFFFF_FFFF, "mscratch, all ones");
        check_mem(32'h1C0, 32'hFFFF_FFFC, "mepc, all ones");
        check_mem(32'h1C4, 32'hFFFF_FFFF, "mcause, all ones");
        check_mem(32'h1C8, 32'hFFFF_FFFF, "mtval, all ones");
        check_mem(32'h1CC, 32'h0, "mhartid");
        check_mem(32'h1D0, 32'h1880, "mstatus");
        check_mem(32'h1D4, 32'h190, "mtvec");
        check_mem(32'h1D8, 32'h2A0, "mscratch");
        check_mem(32'h1DC, 32'h3B0, "mepc");
        check_mem(32'h1E0, 32'h4C0, "mcause");
        check_mem(32'h1E4, 32'h5D0, "mtval");
        // Test 39
        check_mem(32'h1E8, 32'h3, "csr read behind csr write");
        check_mem(32'h1EC, 32'h33, "csr write of a loaded value");
        check_cycles(csr_cost_test, 0, 1, 1, "cycles: csr read behind csr write");
        check_cycles(csr_cost_test, 1, 2, 2, "cycles: rd of a csr instruction, used at once");
        check_cycles(csr_cost_test, 4, 6, 2, "cycles: rd of a csr instruction, one in between");
        check_cycles(csr_cost_test, 7, 8, 2, "cycles: csr instruction behind a load");
        // Test 40
        check_mem(32'h1F0, 32'h5, "csr write behind taken branch");
        check_mem(32'h1F4, 32'h5, "csr write behind jump");
        // Test 41
        check_mem(32'h1FC, 32'h0, "csr read two cycles behind a write");
        check(32'(wrote_csr[csr_we_test + 0]), 0, "csrrs with x0 only reads");
        check(32'(wrote_csr[csr_we_test + 1]), 0, "csrrc with x0 only reads");
        check(32'(wrote_csr[csr_we_test + 2]), 0, "csrrsi with 0 only reads");
        check(32'(wrote_csr[csr_we_test + 3]), 0, "csrrci with 0 only reads");
        check(32'(wrote_csr[csr_we_test + 4]), 1, "csrrs with a register that is 0 writes");
        check(32'(wrote_csr[csr_we_test + 5]), 1, "csrrc with a register that is 0 writes");
        check(32'(wrote_csr[csr_we_test + 6]), 1, "csrrwi with 0 writes");
        check(32'(wrote_csr[csr_we_test + 7]), 0, "nop writes no csr");
        // Tests 42 and 43
        for (int i = 0; i < 2; i++) begin
            string name;
            name = i == 0 ? "ecall" : "ebreak";
            check_mem('h200 + 36 * i, 32'h0, {name, ", mret: stores behind them do nothing"});
            check_mem('h204 + 36 * i, 32'h7, {name, " goes to mtvec"});
            check_mem('h208 + 36 * i, trap_inst[i] * 4, {name, ": mepc is its own address"});
            check_mem('h20C + 36 * i, i == 0 ? 11 : 3, {name, ": mcause"});
            check_mem('h210 + 36 * i, i == 0 ? 0 : trap_inst[i] * 4, {name, ": mtval"});
            check_mem('h214 + 36 * i, i == 0 ? 32'h1880 : 32'h1800, {name, ": mstatus, mie to mpie"});
            check_mem('h218 + 36 * i, i == 0 ? 32'h1888 : 32'h1880, {name, ": mstatus behind mret, mpie to mie"});
            check_mem('h21C + 36 * i, 32'h5, {name, ", mret: csr writes behind them do nothing"});
            check_mem('h220 + 36 * i, 32'h1, {name, ", mret: older completes, younger does nothing"});
            check(retire_cycle[trap_inst[i]], 0, {name, " does not retire"});
            check_cycles(trap_inst[i], -1, 4, 5, {"cycles: ", name, ", 4 empty"});
            check_cycles(mret_inst[i], 0, 4, 4, "cycles: mret, 3 empty");
        end
        // Tests 44 to 46
        check_mem(32'h248, 32'h1, "jump behind ecall");
        check_mem(32'h250, 32'h1, "load-use stall behind ecall");
        check_mem(32'h254, 32'h4, "ecall, ebreak, mret on the wrong path");
        // Test 47
        illegal_causes = 0;
        for (int i = 0; i < N_ILLEGAL; i++) begin
            check_mem('h260 + 4 * i, illegal_insn(i), {"mtval: ", illegal_name(i)});
            if (uut.data_memory.mem['h300/4 + i] === 32'd2) illegal_causes++;
        end
        check(illegal_causes, N_ILLEGAL, "illegal instructions with mcause 2");
        check_mem(32'h2DC, 32'hDEAD_BEEF, "illegal store writes nothing");
        check_mem(32'h2E4, illegal_inst[N_ILLEGAL-1] * 4, "illegal instruction: mepc is its own address");
        check_mem(32'h2E8, 32'h1, "illegal instructions write no rd, younger does nothing");
        check_mem(32'h2EC, 32'h5, "illegal instructions write no csr");
        check(illegal_jumps, 0, "illegal jalr does not change the pc");
        check(lost_csr_writes, 0, "csr writes without a retiring instruction");
        // Test 48
        for (int i = 0; i < 4; i++)
            check(32'(retire_cycle[mhartid_test + i] != 0), 1, "mhartid, only read: legal");
        // Test 49
        check_mem(32'h2F0, 32'h3, "illegal instructions on the wrong path");
        // Test 50
        for (int i = 0; i < N_MISALIGNED; i++) begin
            check_mem('h380 + 4 * i, misaligned_addr(i), {"mtval: ", misaligned_name(i)});
            check_mem('h3B0 + 4 * i, i < 7 ? 4 : 6, {"mcause: ", misaligned_name(i)});
        end
        check_mem(32'h3E0, 32'hDEAD_BEEF, "misaligned stores write nothing");
        check_mem(32'h3E4, 32'hDEAD_BEEF, "misaligned stores write nothing, next word");
        check_mem(32'h3E8, 32'h1, "misaligned loads write no rd, younger does nothing");
        check(misaligned_reads, 0, "misaligned loads do not read memory");
        // Test 51
        check_mem(32'h3EC, older_inst * 4, "three exceptions: mepc of the oldest");
        check_mem(32'h3F0, 32'h4, "three exceptions: mcause of the oldest");
        check_mem(32'h3F4, 32'h3E2, "three exceptions: mtval of the oldest");
        // Test 52
        check_mem(32'h3F8, 32'h3, "misaligned accesses on the wrong path");
        // Test 53
        check_mem(32'h3FC, alu_link - 1, "sub on a return address");
        // Tests 54 and 55
        check_mem(32'h400, 32'h1880, "ecall behind a write of mie");
        check_mem(32'h404, 32'h1888, "mret behind a write of mpie");
        // Test 56
        check_mem(32'h408, 32'h5, "csrrw with rd = rs1, register");
        check_mem(32'h40C, 32'h7, "csrrw with rd = rs1, csr");
        // Test 57
        for (int i = 0; i < N_TARGETS; i++) begin
            check_mem('h480 + 12 * i, target_inst[i] * 4 + (i < 11 ? 6 : -6), {"mtval, target: ", target_name(i)});
            check_mem('h484 + 12 * i, 32'h0, {"mcause, target: ", target_name(i)});
            check_mem('h488 + 12 * i, target_inst[i] * 4, {"mepc, target: ", target_name(i)});
        end
        targets_retired = 0;
        for (int i = 0; i < N_TARGETS; i++) if (retire_cycle[target_inst[i]] != 0) targets_retired++;
        check(targets_retired, 0, "jumps and branches to misaligned targets do not retire");
        check_mem(32'h440, 32'h1, "misaligned targets: no rd written, younger does nothing");
        check(misaligned_fetches, 0, "misaligned targets are not fetched");
        // Test 58
        check_mem(32'h444, 32'h2, "misaligned target, branch not taken");
        // Test 59
        check_mem(32'h448, 32'h3, "misaligned targets on the wrong path");
        // Test 60
        for (int i = 0; i < N_BEHIND; i++) begin
            check_mem('h410 + 12 * i, behind_inst[i] * 4 + 6, {"mtval of the branch in front of: ", behind_name(i)});
            check_mem('h414 + 12 * i, 32'h0, {"mcause of the branch in front of: ", behind_name(i)});
            check_mem('h418 + 12 * i, behind_inst[i] * 4, {"mepc of the branch in front of: ", behind_name(i)});
        end
        check_mem(32'h44C, 32'h1, "behind a misaligned branch: nothing executes");
        check_mem(32'h450, 32'h1880, "misaligned branch: mstatus, mie to mpie");
        // Test 35
        check_mem(32'h16C, 32'h0, "branch target 2 KB away");
        check_mem(32'h170, 32'h0, "jal target 2 KB away");
        check_mem(32'h174, 32'h2, "far targets reached");
    endtask

    // ==================================== Main ====================================
    initial begin
        $display("================= 5-Stage Pipelined CPU Testbench ==================");

        // Hold reset for a few cycles, then load after the memories' own initial blocks
        repeat (2) @(posedge clk);
        load_program();
        $display("[INFO] Loaded %0d instructions, halt at PC 0x%h", n_inst, halt_pc);

        // One more cycle of reset with the program in memory: the first instruction is fetched but must not be executed
        @(posedge clk);
        @(negedge clk);
        reset = 0;

        wait (halted || pc_escaped || cycles >= MAX_CYCLES);
        if (!halted && !pc_escaped) begin
            $display("[FAIL] Timeout: halt not reached after %0d cycles", MAX_CYCLES);
            test_failed++;
        end

        $display("\n=== Results ===");
        check_results();

        $display("\n=== Performance ===");
        $display("Cycles       : %0d (includes 4-cycle pipeline fill)", cycles);
        $display("Retired      : %0d", retired);
        $display("CPI          : %0.2f", real'(cycles) / retired);
        $display("Stall cycles : %0d", stall_cycles);
        $display("Flush cycles : %0d", flush_cycles);

        $display("\n=== Summary: %0d passed, %0d failed ===", test_passed, test_failed);
        if (test_failed != 0) $fatal(1, "Pipelined CPU tests failed");
        $display("ALL TESTS PASSED");
        $finish;
    end

endmodule

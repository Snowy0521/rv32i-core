`timescale 1ns/1ns

// Directed tests for the 5-stage pipelined CPU. Only three kinds belong here:
//   smoke       does the core run at all? Needs nothing but Icarus Verilog, so it also runs on GitHub
//   regression  one test for each bug that this core really had and that was fixed
//   gap         situations that riscv-arch-test and the random programs do not reach (found with `make cov`)
// Everything else is the job of riscv-arch-test and the random programs, compared with Spike.
//
// Optional plusargs:
//   +trace   print the full pipeline state every cycle
//   +events  print one line per forward / stall / flush
//   +vcd     dump waveforms to tb_cpu.vcd
module tb_cpu;
    localparam int MAX_CYCLES = 500; // Timeout in case the halt loop is never reached

    logic clk = 0;
    logic reset = 1;

    int test_passed = 0;
    int test_failed = 0;
    int cycles = 0; // Cycles since reset was released

    localparam int MEM_ADDR_BITS = 12; // 4 KB each for instructions and data
    localparam int MEM_WORDS = 1 << (MEM_ADDR_BITS - 2);
    cpu #(.MEM_ADDR_BITS(MEM_ADDR_BITS)) uut (
        .clk(clk),
        .reset(reset)
    );

    always #5 clk = ~clk;

    // ================================ Instruction Encoders ================================
    // Arguments follow assembly order, e.g. ADDI(rd, rs1, imm) for `addi rd, rs1, imm`.
    // Offsets of branches and jumps are in bytes, relative to the instruction.
    function automatic logic [31:0] ADD(input logic [4:0] rd, rs1, rs2); return {7'd0, rs2, rs1, 3'b000, rd, 7'h33}; endfunction
    function automatic logic [31:0] SLT(input logic [4:0] rd, rs1, rs2); return {7'd0, rs2, rs1, 3'b010, rd, 7'h33}; endfunction
    function automatic logic [31:0] ADDI(input logic [4:0] rd, rs1, input logic [11:0] imm); return {imm, rs1, 3'b000, rd, 7'h13}; endfunction
    function automatic logic [31:0] NOP(); return ADDI(0, 0, 0); endfunction
    function automatic logic [31:0] LUI(input logic [4:0] rd, input logic [19:0] imm); return {imm, rd, 7'h37}; endfunction
    function automatic logic [31:0] AUIPC(input logic [4:0] rd, input logic [19:0] imm); return {imm, rd, 7'h17}; endfunction
    function automatic logic [31:0] LW(input logic [4:0] rd, input logic [11:0] offset, input logic [4:0] rs1);
        return {offset, rs1, 3'b010, rd, 7'h03};
    endfunction
    function automatic logic [31:0] SW(input logic [4:0] rs2, input logic [11:0] offset, input logic [4:0] rs1);
        return {offset[11:5], rs2, rs1, 3'b010, offset[4:0], 7'h23};
    endfunction
    function automatic logic [31:0] branch(input logic [2:0] funct3, input logic [4:0] rs1, rs2, input logic [12:0] offset);
        return {offset[12], offset[10:5], rs2, rs1, funct3, offset[4:1], offset[11], 7'h63};
    endfunction
    function automatic logic [31:0] BEQ(input logic [4:0] rs1, rs2, input logic [12:0] offset); return branch(3'b000, rs1, rs2, offset); endfunction
    function automatic logic [31:0] BLT(input logic [4:0] rs1, rs2, input logic [12:0] offset); return branch(3'b100, rs1, rs2, offset); endfunction
    function automatic logic [31:0] JAL(input logic [4:0] rd, input logic [20:0] offset);
        return {offset[20], offset[10:1], offset[11], offset[19:12], rd, 7'h6F};
    endfunction
    function automatic logic [31:0] JALR(input logic [4:0] rd, rs1, input logic [11:0] offset); return {offset, rs1, 3'b000, rd, 7'h67}; endfunction
    function automatic logic [31:0] CSRRW(input logic [4:0] rd, input logic [11:0] csr, input logic [4:0] rs1); return {csr, rs1, 3'b001, rd, 7'h73}; endfunction
    function automatic logic [31:0] CSRRS(input logic [4:0] rd, input logic [11:0] csr, input logic [4:0] rs1); return {csr, rs1, 3'b010, rd, 7'h73}; endfunction
    localparam logic [11:0] MTVEC = 12'h305, MCAUSE = 12'h342, MTVAL = 12'h343;

    localparam logic [31:0] ILLEGAL_BRANCH = {7'd0, 5'd0, 5'd0, 3'b010, 5'b01000, 7'h63}; // funct3 = 2, offset 8

    // ==================================== Test Program ====================================
    int n_inst = 0; // Number of instructions emitted so far

    task automatic emit(input logic [31:0] inst);
        uut.instruction_memory.mem[n_inst] = inst;
        n_inst++;
    endtask

    logic [31:0] halt_pc;    // the program ends with `jal x0, 0` here
    logic [31:0] saved_link;

    // x27 stays 0: every instruction that must be skipped writes it
    task automatic load_program();
        for (int i = 0; i < MEM_WORDS; i++) begin
            uut.instruction_memory.mem[i] = 32'b0;
            uut.data_memory.mem[i] = 32'b0;
        end
        uut.data_memory.mem[0] = 32'h4;
        emit(ADDI(27, 0, 0));

        // ---------------- Smoke ----------------
        emit(ADDI(1, 0, 1));
        emit(ADDI(2, 0, 2));
        emit(ADD(5, 1, 2));           // x5 = 3
        emit(ADD(6, 5, 1));           // x6 = 4: x5 from EX/MEM
        emit(ADD(7, 1, 5));           // x7 = 4: x5 from MEM/WB
        emit(LW(9, 0, 0));            // x9 = mem[0] = 4
        emit(ADD(10, 9, 1));          // x10 = 5: one stall
        emit(BEQ(1, 2, 8));           // not taken
        emit(ADDI(12, 0, -5));        // x12 = -5
        emit(JAL(16, 8));             // x16 = address of the next instruction
        emit(ADDI(27, 0, -1));        // skipped
        emit(SW(10, 'h8, 0));         // mem[0x8] = 5

        // ---------------- Regression: bugs that this core really had ----------------
        // 1. A taken branch did not turn the instruction in EX into a bubble
        emit(BEQ(0, 0, 8));           // taken
        emit(ADDI(27, 0, -1));        // skipped: it wrote its register
        // 2. Store data was not forwarded
        emit(ADDI(25, 0, 'h77));
        emit(SW(25, 'h10, 0));        // mem[0x10] = 0x77, was the old x25
        // 3. LUI read bits of its immediate as rs1 and added that register
        emit(ADDI(11, 0, 'h77));
        emit(LUI(11, 'h12358));       // bits [19:15] are 11
        emit(SW(11, 'h14, 0));        // mem[0x14] = 0x12358000
        // 4. ADDI was decoded as SUB if bit 30, a bit of the immediate, is 1
        emit(ADDI(13, 0, 1024));      // x13 = 1024, was -1024
        // 5. SLT and BLT compared unsigned
        emit(SLT(14, 12, 1));         // x14 = (-5 < 1) = 1
        emit(BLT(12, 1, 8));          // taken
        emit(ADDI(27, 0, -1));        // skipped

        // ---------------- Gap 1: a return address, used by the first instruction at the jump target ----------------
        // Real code: an empty function (ret), or a function that saves ra first (sw ra). Three cycles behind the jump,
        // so the register file reads x29 in the cycle in which it is written.
        emit(JAL(29, 8));             // x29 = address of the next instruction
        emit(ADDI(27, 0, -1));        // skipped
        emit(JALR(0, 29, 12));        // like ret, but 12 further, because the program only goes forward
        emit(ADDI(27, 0, -1));        // skipped
        saved_link = (n_inst + 1) * 4;
        emit(JAL(29, 8));
        emit(ADDI(27, 0, -1));        // skipped
        emit(SW(29, 'h18, 0));        // store data: mem[0x18] = x29
        emit(JAL(29, 8));
        emit(ADDI(27, 0, -1));        // skipped
        emit(LW(15, 'h18 - (n_inst - 1) * 4, 29)); // load address: x29 = (n_inst - 1) * 4, so x15 = mem[0x18]
        emit(JAL(29, 8));
        emit(ADDI(27, 0, -1));        // skipped
        emit(SW(2, 'h1C - (n_inst - 1) * 4, 29));  // store address: mem[0x1C] = 2
        emit(ADDI(11, 0, (n_inst + 2) * 4)); // what the next JAL writes to x29
        emit(JAL(29, 8));
        emit(ADDI(27, 0, -1));        // skipped
        emit(BEQ(29, 11, 8));         // branch, rs1: taken
        emit(ADDI(27, 0, -1));        // skipped
        emit(ADDI(11, 0, (n_inst + 2) * 4));
        emit(JAL(29, 8));
        emit(ADDI(27, 0, -1));        // skipped
        emit(BEQ(11, 29, 8));         // branch, rs2: taken
        emit(ADDI(27, 0, -1));        // skipped

        // ---------------- Gap 2: a branch with an illegal funct3 ----------------
        emit(AUIPC(11, 0));
        emit(ADDI(11, 11, 20));       // address of the handler, 5 behind the AUIPC
        emit(CSRRW(0, MTVEC, 11));
        emit(ILLEGAL_BRANCH);         // exception: goes to the handler
        emit(ADDI(27, 0, -1));        // skipped
        emit(CSRRS(17, MCAUSE, 0));   // handler: x17 = 2
        emit(CSRRS(18, MTVAL, 0));    // x18 = the illegal instruction

        halt_pc = n_inst * 4;
        emit(JAL(0, 0));
    endtask

    // ==================================== Checks ====================================
    task automatic check(input logic [31:0] actual, expected, input string name);
        if (actual === expected) begin
            $display("[PASS] %-40s 0x%h", name, actual);
            test_passed++;
        end else begin
            $display("[FAIL] %-40s 0x%h (expected 0x%h)", name, actual, expected);
            test_failed++;
        end
    endtask

    function automatic logic [31:0] x(input int r); return uut.register_file_init.registers[r]; endfunction
    function automatic logic [31:0] mem(input int addr); return uut.data_memory.mem[addr / 4]; endfunction

    task automatic check_results();
        check(x(5),  32'd3, "smoke: add");
        check(x(6),  32'd4, "smoke: forward from EX/MEM");
        check(x(7),  32'd4, "smoke: forward from MEM/WB");
        check(x(10), 32'd5, "smoke: load-use");
        check(x(12), -32'd5, "smoke: branch not taken");
        check(x(16), 32'd44, "smoke: jal return address");
        check(mem('h8), 32'd5, "smoke: store");
        check(mem('h10), 32'h77, "bug 2: store data forwarded");
        check(mem('h14), 32'h1235_8000, "bug 3: lui reads no register");
        check(x(13), 32'd1024, "bug 4: addi 1024 is no sub");
        check(x(14), 32'd1, "bug 5: slt is signed");
        check(mem('h18), saved_link, "gap 1: store a return address");
        check(x(15), saved_link, "gap 1: load, address from x29");
        check(mem('h1C), 32'd2, "gap 1: store, address from x29");
        check(x(17), 32'd2, "gap 2: illegal branch, mcause");
        check(x(18), ILLEGAL_BRANCH, "gap 2: illegal branch, mtval");
        check(x(27), 32'd0, "bug 1 and all others: nothing skipped ran");
    endtask

    // ==================================== Debug output ====================================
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
            $display("[cyc %3d] STALL    ID  pc=0x%h waits for x%0d in EX", cycles, uut.if_id_pc, uut.id_ex_rd_addr);
        if (uut.trap_mem)
            $display("[cyc %3d] TRAP     MEM pc=0x%h -> 0x%h", cycles, uut.ex_mem_pc, uut.pc_next);
        else if (uut.branch_condition_met)
            $display("[cyc %3d] FLUSH    MEM pc=0x%h branch taken -> 0x%h", cycles, uut.ex_mem_pc, uut.pc_next);
        else if (uut.jump_taken_ex)
            $display("[cyc %3d] FLUSH    EX  pc=0x%h jump -> 0x%h", cycles, uut.id_ex_pc, uut.pc_next);
    endtask

    // ==================================== Main ====================================
    logic        halted = 0;
    logic        wrong_pc = 0;
    logic [31:0] retired_pc, last_pc = -32'd4;
    assign retired_pc = uut.mem_wb_pc_plus4 - 4;

    // Sample on negedge so the pipeline registers have settled after posedge
    always @(negedge clk) begin
        if (!reset && !halted && !wrong_pc) begin
            cycles++;
            if ($test$plusargs("trace"))  display_pipeline_state();
            if ($test$plusargs("events")) display_events();
            if (uut.mem_wb_valid) begin
                // The program only goes forward. A wrong jump back to 0 would run it again and hide itself.
                if (retired_pc > halt_pc || $signed(retired_pc) <= $signed(last_pc)) begin
                    $display("[FAIL] wrong PC retired: 0x%h after 0x%h", retired_pc, last_pc);
                    test_failed++;
                    wrong_pc = 1;
                end
                if (retired_pc == halt_pc) halted = 1;
                last_pc = retired_pc;
            end
        end
    end

    initial begin
        if ($test$plusargs("vcd")) begin
            $dumpfile("tb_cpu.vcd");
            $dumpvars(0, tb_cpu);
        end
        // Hold reset for a few cycles, then load after the memories' own initial blocks
        repeat (2) @(posedge clk);
        load_program();
        // One more cycle of reset with the program in memory: the first instruction is fetched but must not be executed
        @(posedge clk);
        @(negedge clk);
        reset = 0;

        wait (halted || wrong_pc || cycles >= MAX_CYCLES);
        if (!halted && !wrong_pc) begin
            $display("[FAIL] Timeout: halt not reached after %0d cycles", MAX_CYCLES);
            test_failed++;
        end
        check_results();
        $display("\n=== Summary: %0d passed, %0d failed ===", test_passed, test_failed);
        if (test_failed != 0) $fatal(1, "Pipelined CPU tests failed");
        $display("ALL TESTS PASSED");
        $finish;
    end

endmodule

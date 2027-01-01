// Assertions on the pipeline control of cpu.v, bound to every instance of the core. The RTL is not
// changed. Icarus has no concurrent assertions, so only the Verilator runs include this file (make sva).
//
// The module sees the core only through its ports, so a formal tool can use it as it is. A port has the
// name of the signal in cpu.v, and .* in the bind connects it: a new signal needs only a new port.
module cpu_sva (
    input logic        clk,
    input logic        reset,

    // Pipeline control
    input logic        stall,                   // the instruction in ID needs the load or CSR instruction in EX and waits
    input logic        flush,                   // a jump, taken branch, exception or MRET throws IF and ID away
    input logic        jump_taken_ex,           // there is a jump in EX
    input logic        branch_condition_met,    // the branch in MEM is taken
    input logic        trap_mem,                // the instruction in MEM has an exception
    input logic        mret_mem,                // there is an MRET in MEM

    // Pipeline registers. valid: a real instruction, not a bubble
    input logic [31:0] pc,
    input logic        if_id_valid,
    input logic [31:0] if_id_pc,
    input logic [31:0] if_id_pc_plus4,
    input logic [31:0] if_id_instruction,
    input logic        id_ex_valid,
    input logic  [4:0] id_ex_rs1_addr,          // x0 if the instruction does not read rs1 / rs2
    input logic  [4:0] id_ex_rs2_addr,
    input logic        ex_mem_valid,
    input logic        mem_wb_valid,            // the instruction in WB retires
    input logic        mem_wb_mem_write_enable, // it is a store
    input logic [31:0] mem_wb_instruction,

    input logic        csr_we,                  // the instruction in MEM writes a CSR
    input logic [31:0] ex_mem_instruction,

    // Operands in EX, after forwarding
    input logic [31:0] alu_a_fwd,               // rs1
    input logic [31:0] alu_b_fwd,               // rs2

    // Not signals of cpu.v itself, connected by hand below
    input logic        dmem_write,              // write enable at the data memory itself, after all gating
    input logic [31:0] dmem_addr
);
    // The instruction in WB, decoded here from the ISA manual and not taken from the decoder of the core.
    // wb_rs1 / wb_rs2 are x0 if the instruction does not read rs1 / rs2: those bits are then something else.
    logic [6:0] wb_opcode;
    logic [4:0] wb_rd, wb_rs1, wb_rs2;
    logic       wb_is_csr, wb_is_late, wb_is_jump;
    assign wb_opcode  = mem_wb_instruction[6:0];
    assign wb_is_csr  = wb_opcode == 7'b1110011 && mem_wb_instruction[13:12] != 2'b00;
    assign wb_is_late = mem_wb_valid && (wb_opcode == 7'b0000011 || wb_is_csr); // load or CSR: rd is known in MEM, not in EX
    assign wb_is_jump = mem_wb_valid && wb_opcode inside {7'b1101111, 7'b1100111}; // JAL, JALR
    assign wb_rd      = mem_wb_instruction[11:7]; // only used for loads and CSR instructions
    assign wb_rs1     = wb_opcode inside {7'b0110011, 7'b0010011, 7'b0000011, 7'b0100011, 7'b1100011, 7'b1100111}
                        || (wb_is_csr && !mem_wb_instruction[14]) // not the immediate forms
                        ? mem_wb_instruction[19:15] : 5'd0; // R-type, I-type, load, store, branch, JALR, CSR
    assign wb_rs2     = wb_opcode inside {7'b0110011, 7'b0100011, 7'b1100011}
                        ? mem_wb_instruction[24:20] : 5'd0; // R-type, store, branch

    // Whatever writes data memory in MEM must be a store that retires from WB in the next cycle.
    // Broken by a wrong-path store that is flushed too late: it does not retire, so the trace looks right.
    a_store_retires: assert property (@(posedge clk) disable iff (reset)
        dmem_write |=> mem_wb_valid && mem_wb_mem_write_enable)
        else $error("memory write to 0x%h, but no store retires", $past(dmem_addr));

    // The same for CSRs: whatever writes one in MEM must be a CSR instruction that retires in the next cycle.
    // Without it a wrong-path write is only found when the program reads that CSR later.
    a_csr_write_retires: assert property (@(posedge clk) disable iff (reset)
        csr_we |=> mem_wb_valid && wb_is_csr)
        else $error("write to CSR 0x%h, but no CSR instruction retires", $past(ex_mem_instruction[31:20]));

    // The instruction in ID waits for the load or CSR instruction in EX, so IF and ID must not move, or an instruction is
    // lost. EX gets a bubble, or the waiting instruction is in ID and EX and executes twice.
    // A flush wins over the stall: then both are on the wrong path and must not be kept.
    a_stall_holds: assert property (@(posedge clk) disable iff (reset)
        stall && !flush |=> $stable(pc) && !id_ex_valid &&
        $stable({if_id_valid, if_id_pc, if_id_pc_plus4, if_id_instruction}))
        else $error("stall, but PC or IF/ID moved or EX got no bubble: pc 0x%h -> 0x%h, valid in EX = %b",
                    $past(pc), pc, id_ex_valid);

    // The other half of a_stall_holds: was there a stall when one was needed? An instruction that reads the
    // result of the load or CSR instruction in front of it has to wait one cycle, so it cannot retire in the very next cycle.
    // Looks only at what reaches WB: neither `stall` nor the values, which can be right by chance. Also at an instruction
    // with an exception, which is not valid there: a store with the wrong base often has a misaligned address.
    a_load_use: assert property (@(posedge clk) disable iff (reset)
        wb_is_late && wb_rd != 5'd0 |=>
        !((mem_wb_valid || $past(trap_mem)) && (wb_rs1 == $past(wb_rd) || wb_rs2 == $past(wb_rd))))
        else $error("0x%h reads x%0d right behind the load or CSR read of it: no stall", mem_wb_instruction, $past(wb_rd));

    // The other direction of a_load_use: no stall that nobody needs. It only costs a cycle, so the results are
    // right and the comparison with Spike passes. An empty cycle in WB directly behind a load or CSR instruction can only be a
    // stall (a flush is at least one instruction further back) or an exception, which does not retire. Behind a stall
    // the next one must read its rd, also if it has an exception and does not retire.
    // Do not put an || at the top of the right side of |=>, not even in parentheses: Verilator 5.053 then never reports a
    // failure. !(!b && !c) works, and so does |->.
    a_stall_needed: assert property (@(posedge clk) disable iff (reset)
        $past(wb_is_late) && !mem_wb_valid && !$past(trap_mem) |=>
        (mem_wb_valid || $past(trap_mem)) && $past(wb_rd, 2) != 5'd0 &&
        (wb_rs1 == $past(wb_rd, 2) || wb_rs2 == $past(wb_rd, 2)))
        else $error("stall behind a load or CSR read of x%0d, but 0x%h does not read it", $past(wb_rd, 2), mem_wb_instruction);

    // A branch is decided in MEM, so the three instructions behind it (IF, ID, EX) are on the wrong path
    // and become bubbles. The branch itself is on the right path and retires, unless its target is misaligned: then it
    // has an exception, see a_trap_flushes.
    a_branch_flushes: assert property (@(posedge clk) disable iff (reset)
        branch_condition_met && !trap_mem |=> !if_id_valid && !id_ex_valid && !ex_mem_valid && mem_wb_valid)
        else $error("taken branch, then valid in ID EX MEM WB = %b%b%b%b, not 0001",
                    if_id_valid, id_ex_valid, ex_mem_valid, mem_wb_valid);

    // An exception also takes effect in MEM and throws away the three instructions behind it. Unlike a branch it does
    // not complete itself, so WB is empty too.
    a_trap_flushes: assert property (@(posedge clk) disable iff (reset)
        trap_mem |=> !if_id_valid && !id_ex_valid && !ex_mem_valid && !mem_wb_valid)
        else $error("exception, then valid in ID EX MEM WB = %b%b%b%b, not 0000",
                    if_id_valid, id_ex_valid, ex_mem_valid, mem_wb_valid);

    // MRET has no exception: it retires, like a taken branch.
    a_mret_flushes: assert property (@(posedge clk) disable iff (reset)
        mret_mem |=> !if_id_valid && !id_ex_valid && !ex_mem_valid && mem_wb_valid)
        else $error("mret, then valid in ID EX MEM WB = %b%b%b%b, not 0001",
                    if_id_valid, id_ex_valid, ex_mem_valid, mem_wb_valid);

    // A jump is decided in EX, so only the two instructions behind it (IF, ID) become bubbles; the jump goes
    // on to MEM. Not if MEM changes the PC too: then the jump itself is on the wrong path. Nothing is said
    // about WB: the instruction in front of the jump may be a bubble or not.
    a_jump_flushes: assert property (@(posedge clk) disable iff (reset)
        jump_taken_ex && !(branch_condition_met || trap_mem || mret_mem) |=> !if_id_valid && !id_ex_valid && ex_mem_valid)
        else $error("jump, then valid in ID EX MEM = %b%b%b, not 001",
                    if_id_valid, id_ex_valid, ex_mem_valid);

    // The four above say which cycles must be lost, the next two that no others are. A cycle too many gives the right
    // results, so the comparison with Spike passes.
    // The instruction at the target of a jump or taken branch is fetched one cycle after the flush and retires
    // four cycles later: a jump loses 2 cycles, a taken branch 3, not more. MRET is like a branch, and an exception too,
    // but its own cycle is empty as well. Unless the instruction at the target has an exception itself.
    a_redirect_cost: assert property (@(posedge clk) disable iff (reset)
        $past(flush, 5) |-> mem_wb_valid || $past(trap_mem))
        else $error("jump, taken branch, exception or MRET, but nothing retires 5 cycles later: too many cycles lost");

    // An empty cycle in WB needs a reason: directly before it a load, CSR instruction, jump, taken branch or
    // MRET retired, or the cycle belongs to an instruction with an exception. Every other
    // instruction must be followed by the next one at once, forwarding makes that possible.
    // branch_condition_met, trap_mem and mret_mem are from MEM, one cycle before the instruction would be in WB.
    a_bubble_reason: assert property (@(posedge clk) disable iff (reset)
        $past(mem_wb_valid) && !mem_wb_valid |->
        $past(wb_is_late) || $past(wb_is_jump) || $past(branch_condition_met || mret_mem, 2) ||
        $past(trap_mem))
        else $error("empty cycle in WB behind 0x%h, which is no load, CSR instruction, jump, taken branch or MRET", $past(mem_wb_instruction));

    // Always true, in every cycle, so there is no implication. A jump to a misaligned target has an exception and must not
    // move the PC there. If it does, the exception corrects that one cycle later, and every result is right.
    a_pc_aligned: assert property (@(posedge clk) disable iff (reset)
        pc[1:0] == 2'b00)
        else $error("PC 0x%h is not a multiple of 4", pc);

    // x0 always reads 0, also right behind an instruction with rd = x0, whose result must not be forwarded.
    // Checked after forwarding: id_ex_rs1_data comes from the register file and is 0 even if forwarding is wrong.
    a_x0_rs1: assert property (@(posedge clk) disable iff (reset)
        id_ex_rs1_addr == 5'd0 |-> alu_a_fwd == 32'd0)
        else $error("rs1 is x0, but EX gets 0x%h", alu_a_fwd);

    a_x0_rs2: assert property (@(posedge clk) disable iff (reset)
        id_ex_rs2_addr == 5'd0 |-> alu_b_fwd == 32'd0)
        else $error("rs2 is x0, but EX gets 0x%h", alu_b_fwd);
endmodule

bind cpu cpu_sva sva (
    .*,
    .dmem_write (data_memory.mem_write),
    .dmem_addr  (data_memory.addr)
);

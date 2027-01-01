module cpu #(
    parameter logic [31:0] RESET_PC      = 32'h0, // first instruction fetched after reset
    parameter int          MEM_ADDR_BITS = 13     // each memory holds 2^MEM_ADDR_BITS bytes
)(
    input clk,
    input reset
);
    // Parameter for opcodes
    parameter OPCODE_LOAD   = 7'b0000011; // Load instructions
    parameter OPCODE_STORE  = 7'b0100011; // Store instructions
    parameter OPCODE_ARITH  = 7'b0010011; // Arithmetic instructions
    parameter OPCODE_BRANCH = 7'b1100011; // Branch instructions
    parameter OPCODE_JAL    = 7'b1101111; // JAL instruction
    parameter OPCODE_JALR   = 7'b1100111; // JALR instruction
    parameter OPCODE_LUI    = 7'b0110111; // Less Immediate Upper Immediate
    parameter OPCODE_AUIPC  = 7'b0010111; // Add Upper Immediate to pc_jalr
    parameter OPCODE_R_TYPE = 7'b0110011; // R-type instructions
    parameter OPCODE_SYSTEM = 7'b1110011; // CSR instructions, ECALL, EBREAK, MRET
    parameter OPCODE_FENCE  = 7'b0001111; // FENCE, does nothing

    // Signals used before the stage that drives them (declared first for strict SV tools)
    logic        trap_mem;      // the instruction in MEM has an exception
    logic        mret_mem;      // there is an MRET in MEM
    logic [31:0] mtvec, mepc;   // where they go
    logic        stall; // Stall signal (hazard detection unit)
    logic [31:0] alu_a, alu_b; // ALU inputs
    logic [1:0]  forward_a, forward_b; // Forwarding control signals
    logic [31:0] alu_a_fwd, alu_b_fwd; // Forwarded ALU inputs
    logic [31:0] rd_data_wb; // Data to write back to register

    // ==================================== Pipeline Registers ====================================
    // IF/ID Pipeline Register
    logic [31:0] if_id_pc;
    logic [31:0] if_id_instruction;
    logic [31:0] if_id_pc_plus4;
    logic        if_id_valid;

    // ID/EX Pipeline Register
    logic [31:0] id_ex_pc;
    logic [31:0] id_ex_instruction;
    logic [31:0] id_ex_rs1_data;
    logic [31:0] id_ex_rs2_data;
    logic [31:0] id_ex_imm;
    logic [31:0] id_ex_pc_plus4;
    logic        id_ex_valid;

    logic        id_ex_alu_src;
    logic        id_ex_mem_to_reg;
    logic        id_ex_mem_read_enable;
    logic        id_ex_mem_write_enable;
    logic  [1:0] id_ex_alu_op;
    logic        id_ex_branch;
    logic        id_ex_is_csr;
    logic        id_ex_is_mret;
    logic        id_ex_exception; // found in an earlier stage, takes effect in MEM
    logic  [3:0] id_ex_cause;     // which one, as in mcause
    logic  [2:0] id_ex_funct3;
    logic  [6:0] id_ex_funct7; // For distinguishing ADD/SUB
    logic  [6:0] id_ex_opcode;
    logic  [4:0] id_ex_rs1_addr;
    logic  [4:0] id_ex_rs2_addr;
    logic  [4:0] id_ex_rd_addr;
    logic        id_ex_reg_write_enable;

    // EX/MEM Pipeline Register
    logic [31:0] ex_mem_pc_branch; // target of a branch; of a jump only for mtval
    logic [31:0] ex_mem_alu_result;
    logic [31:0] ex_mem_rs2_data; // For store instruction
    logic [31:0] ex_mem_pc_plus4;
    logic [31:0] ex_mem_instruction;
    logic        ex_mem_valid;

    logic        ex_mem_zero;
    logic        ex_mem_branch;
    logic        ex_mem_is_csr;
    logic        ex_mem_is_mret;
    logic        ex_mem_exception;
    logic  [3:0] ex_mem_cause;
    logic [31:0] ex_mem_pc;
    logic        ex_mem_mem_read_enable;
    logic        ex_mem_mem_write_enable;
    logic        ex_mem_mem_to_reg;
    logic [6:0]  ex_mem_opcode;
    logic [4:0]  ex_mem_rd_addr;
    logic        ex_mem_reg_write_enable;
    logic [2:0]  ex_mem_funct3;

    // MEM/WB Pipeline Register
    logic [31:0] mem_wb_alu_result;
    logic [31:0] mem_wb_mem_rdata; // load data, or the old value of a CSR
    logic [6:0]  mem_wb_opcode;
    logic        mem_wb_mem_to_reg;
    logic [4:0]  mem_wb_rd_addr;
    logic        mem_wb_reg_write_enable;
    logic [31:0] mem_wb_pc_plus4;
    // Retirement trace only: read by the testbench, not by the pipeline
    /* verilator lint_off UNUSEDSIGNAL */
    logic [31:0] mem_wb_instruction;
    logic [31:0] mem_wb_rs2_data;          // store data
    logic        mem_wb_mem_write_enable;  // the retiring instruction is a store
    /* verilator lint_on UNUSEDSIGNAL */
    logic        mem_wb_valid;

    // ==================================== IF Stage ====================================
    logic [31:0] pc; // Program counter
    logic [31:0] pc_plus4; // PC + 4 for next instruction fetch
    logic [31:0] pc_next; // Next program counter
    logic [31:0] instruction; // Current instruction
    logic        flush; // Flush signal

    assign pc_plus4 = pc + 32'd4;

    // Jump in EX Stage
    logic        jump_ex;         // there is a jump in EX
    logic [31:0] jump_target_ex;
    logic        jump_misaligned; // its target is not a multiple of 4: the jump has an exception and does not jump
    logic        jump_taken_ex;

    always_comb begin
        jump_ex = 1'b0;
        jump_target_ex = 32'b0;

        if (id_ex_valid && !id_ex_exception) begin // an illegal JALR must not jump
            if(id_ex_opcode == OPCODE_JAL) begin
                jump_ex = 1'b1;
                jump_target_ex = id_ex_pc + id_ex_imm;
            end else if (id_ex_opcode == OPCODE_JALR) begin
                jump_ex = 1'b1;
                jump_target_ex = (alu_a + id_ex_imm) & ~32'b1;
            end
        end
    end

    assign jump_misaligned = jump_ex && jump_target_ex[1]; // bit 0 is always 0
    assign jump_taken_ex   = jump_ex && !jump_misaligned;

    // Branch logic in MEM stage
    logic branch_condition_met;
    always_comb begin
        branch_condition_met = 1'b0;
        if (ex_mem_valid && ex_mem_branch) begin
            case (ex_mem_funct3)
                3'b000: branch_condition_met = ex_mem_zero; // BEQ: branch if equal
                3'b001: branch_condition_met = ~ex_mem_zero; // BNE: branch if not equal
                3'b100: branch_condition_met = ex_mem_alu_result[0]; // BLT: branch if less than
                3'b101: branch_condition_met = ~ex_mem_alu_result[0]; // BGE: branch if greater or equal
                3'b110: branch_condition_met = ex_mem_alu_result[0]; // BLTU: branch if less than unsigned
                3'b111: branch_condition_met = ~ex_mem_alu_result[0]; // BGEU: branch if greater or equal unsigned
                default: branch_condition_met = 1'b0;
            endcase
        end
    end

    // The target of a branch only counts if the branch is taken, so this exception is found here and not in EX
    logic target_misaligned;
    logic branch_misaligned;
    assign target_misaligned = ex_mem_pc_branch[1];
    assign branch_misaligned = branch_condition_met && target_misaligned;

    assign flush = jump_taken_ex || branch_condition_met || trap_mem || mret_mem;

    // PC logic
    // A taken branch in MEM is older than a jump in EX, so it wins (the jump is on the wrong path)
    always_comb begin
        if (trap_mem) begin
            pc_next = mtvec;
        end else if (mret_mem) begin
            pc_next = mepc;
        end else if (branch_condition_met) begin
            pc_next = ex_mem_pc_branch;
        end else if (jump_taken_ex) begin
            pc_next = jump_target_ex;
        end else if (stall) begin
            pc_next = pc; // Hold the PC value during stall
        end else begin
            pc_next = pc_plus4; // Default: PC + 4
        end
    end

    // PC update
    always_ff @(posedge clk) begin
        if (reset) begin
            pc <= RESET_PC;
        end else begin
            pc <= pc_next; // Update PC
        end
    end

    // Instantiate the instruction memory
    memory #(.ADDR_BITS(MEM_ADDR_BITS)) instruction_memory(
        .clk(clk),
        .mem_read(1'b1), // Instruction memory is read-only
        .mem_write(1'b0), // No write operation for instruction memory
        .addr(pc),
        .wdata(32'b0), // No write data for instruction memory
        .wstrb(4'b0000), // No write strobe for instruction memory
        .rdata(instruction) // Read instruction
    );

    // IF/ID Pipeline Register Update
    always_ff @(posedge clk) begin
        if (reset || flush) begin
            if_id_pc <= 32'b0;
            if_id_instruction <= 32'b0;
            if_id_pc_plus4 <= 32'b0;
            if_id_valid <= 1'b0;
        end else if (!stall) begin
            if_id_pc <= pc;
            if_id_instruction <= instruction;
            if_id_pc_plus4 <= pc_plus4;
            if_id_valid <= 1'b1;
        end
        // If stall, hold the values (do not update)
    end

    // ==================================== ID Stage ====================================

    logic [4:0]  rs1_addr, rs2_addr, rd_addr; // Register addresses
    logic        uses_rs1, uses_rs2; // Whether the instruction really reads rs1 / rs2
    logic [31:0] rs1_data, rs2_data; // Register file data
    logic [31:0] imm; // Immediate values
    logic [6:0]  opcode;
    logic [2:0]  funct3;
    logic [6:0]  funct7; // Instruction funct7

    // Control signals
    logic        alu_src; // ALU source 2 select (0: register, 1: immediate)
    logic        mem_to_reg; // Memory to register signal (0: ALU result, 1: Memory data)
    logic        reg_write_enable; // Register write enable, control signal
    logic        mem_read_enable; // Data memory read enable, control signal
    logic        mem_write_enable; // Data memory write enable, control signal
    logic        branch;  // Branch signal
    logic        is_csr;  // CSRRW, CSRRS, CSRRC or an immediate form
    logic        is_ecall, is_ebreak, is_mret;
    logic        illegal;     // not an instruction of this core
    logic        exception;   // the instruction in ID has an exception
    logic  [3:0] cause;
    logic  [1:0] alu_op; // ALU operation type

    // Instruction decode
    assign opcode = if_id_instruction[6:0];
    assign rd_addr = if_id_instruction[11:7];
    assign funct3 = if_id_instruction[14:12];
    // Only R/S/B have an rs2 field, and U-type and JAL have no rs1 field: in those instructions the bits
    // are immediate. Forcing an unused address to x0 keeps it out of the load-use stall, forwarding
    // and the register read in one place (x0 never stalls, is never forwarded, and reads 0).
    assign uses_rs1 = (opcode == OPCODE_R_TYPE) || (opcode == OPCODE_ARITH) || (opcode == OPCODE_LOAD) ||
                      (opcode == OPCODE_STORE)  || (opcode == OPCODE_BRANCH) || (opcode == OPCODE_JALR) ||
                      (is_csr && !funct3[2]); // the immediate forms have a number there, not a register
    assign uses_rs2 = (opcode == OPCODE_R_TYPE) || (opcode == OPCODE_STORE) || (opcode == OPCODE_BRANCH);
    assign rs1_addr = uses_rs1 ? if_id_instruction[19:15] : 5'd0;
    assign rs2_addr = uses_rs2 ? if_id_instruction[24:20] : 5'd0;
    assign funct7 = if_id_instruction[31:25];
    assign is_csr = (opcode == OPCODE_SYSTEM) && (funct3[1:0] != 2'b00);
    assign is_ecall  = (if_id_instruction == 32'h0000_0073);
    assign is_ebreak = (if_id_instruction == 32'h0010_0073);
    assign is_mret   = (if_id_instruction == 32'h3020_0073);
    assign exception = illegal || is_ecall || is_ebreak;
    assign cause     = illegal ? 4'd2 : is_ebreak ? 4'd3 : 4'd11;

    // CSR access: illegal if the CSR does not exist, or if the instruction writes a read-only one
    logic csr_exists, csr_read_only, csr_writes, csr_illegal;
    always_comb begin
        case (if_id_instruction[31:20])
            12'h300, 12'h305, 12'h340, 12'h341, 12'h342, 12'h343, 12'hF14: csr_exists = 1'b1; // see csr_file.v
            default: csr_exists = 1'b0;
        endcase
    end
    assign csr_read_only = (if_id_instruction[31:30] == 2'b11); // the ISA puts this into the number of the CSR
    assign csr_writes    = (funct3[1:0] == 2'b01) || (if_id_instruction[19:15] != 5'd0); // the number of rs1, as in csr_we
    assign csr_illegal   = is_csr && (!csr_exists || (csr_read_only && csr_writes));

    // Everything that is not in RV32I or Zicsr and is not MRET. Also 16-bit instructions: their two lowest bits are
    // not 11, so they match no opcode. The bits of a bubble are 0, which is illegal too, but it is not valid.
    always_comb begin
        case (opcode)
            OPCODE_LUI, OPCODE_AUIPC, OPCODE_JAL: illegal = 1'b0;
            OPCODE_JALR, OPCODE_FENCE:            illegal = (funct3 != 3'b000);
            OPCODE_BRANCH: illegal = (funct3[2:1] == 2'b01);
            OPCODE_LOAD:   illegal = (funct3 == 3'b011) || (funct3 == 3'b110) || (funct3 == 3'b111);
            OPCODE_STORE:  illegal = (funct3 > 3'b010);
            OPCODE_ARITH:  illegal = (funct3 == 3'b001 && funct7 != 7'b0000000) ||                           // SLLI
                                     (funct3 == 3'b101 && funct7 != 7'b0000000 && funct7 != 7'b0100000);     // SRLI, SRAI
            OPCODE_R_TYPE: illegal = (funct7 != 7'b0000000) &&
                                     !(funct7 == 7'b0100000 && (funct3 == 3'b000 || funct3 == 3'b101));      // SUB, SRA
            OPCODE_SYSTEM: illegal = is_csr ? csr_illegal : !(is_ecall || is_ebreak || is_mret);
            default:       illegal = 1'b1;
        endcase
    end

    // Immediate generation (I-type, S-type, B-type, U-type, J-type)
    always_comb begin
        case (opcode)
            OPCODE_LOAD, OPCODE_ARITH, OPCODE_JALR: // I-type (load, arithmetic, JALR)
                imm = {{21{if_id_instruction[31]}}, if_id_instruction[30:20]};
            OPCODE_STORE: // S-type (store)
                imm = {{21{if_id_instruction[31]}}, if_id_instruction[30:25], if_id_instruction[11:7]};
            OPCODE_BRANCH: // B-type (branch)
                imm = {{20{if_id_instruction[31]}}, if_id_instruction[7], if_id_instruction[30:25], if_id_instruction[11:8], 1'b0};
            OPCODE_LUI, OPCODE_AUIPC: // U-type (LUI, AUIPC)
                imm = {if_id_instruction[31:12], 12'b0};
            OPCODE_JAL: // J-type (JAL)
                imm = {{12{if_id_instruction[31]}}, if_id_instruction[19:12], if_id_instruction[20], if_id_instruction[30:21], 1'b0};
            OPCODE_SYSTEM: // CSR operand = rs1 + imm: rs1 + 0, or x0 + the 5-bit immediate
                imm = funct3[2] ? {27'b0, if_id_instruction[19:15]} : 32'b0;
            default:
                imm = 32'b0;
        endcase
    end

    // Control unit
    always_comb begin
        // Default values
        alu_src = 1'b0;
        mem_to_reg = 1'b0;
        reg_write_enable = 1'b0;
        mem_read_enable = 1'b0;
        mem_write_enable = 1'b0;
        branch = 1'b0;
        alu_op = 2'b00;

        if(if_id_valid && !illegal) begin // an illegal instruction only carries its exception to MEM
            case(opcode)
                OPCODE_LOAD: begin // Load instructions
                    alu_src = 1'b1; // Immediate
                    mem_to_reg = 1'b1; // Memory data to register
                    reg_write_enable = 1'b1; // Enable register write
                    mem_read_enable = 1'b1; // Enable memory read
                    alu_op = 2'b00; // ADD operation
                end
                OPCODE_STORE: begin // Store instructions
                    alu_src = 1'b1; // Immediate
                    mem_write_enable = 1'b1; // Enable memory write
                    alu_op = 2'b00; // ADD operation
                end
                OPCODE_ARITH: begin // I-type arithmetic instructions
                    alu_src = 1'b1; // Immediate
                    reg_write_enable = 1'b1; // Enable register write
                    alu_op = 2'b10; // R-type arithmetic
                end
                OPCODE_R_TYPE: begin // R-type arithmetic instructions
                    reg_write_enable = 1'b1; // Enable register write
                    alu_op = 2'b10; // R-type arithmetic
                end
                OPCODE_BRANCH: begin // Branch instructions
                    branch = 1'b1; // Enable branch
                    alu_op = 2'b01; // SUB operation
                end
                OPCODE_JAL: begin // JAL instruction
                    reg_write_enable = 1'b1; // Enable register write
                end
                OPCODE_JALR: begin // JALR instruction
                    alu_src = 1'b1; // Immediate
                    reg_write_enable = 1'b1; // Enable register write
                    alu_op = 2'b00; // ADD operation
                end
                OPCODE_LUI: begin // LUI instruction
                    alu_src = 1'b1; // Immediate
                    reg_write_enable = 1'b1; // Enable register write
                    alu_op = 2'b00; // ADD operation (to pass immediate)
                end
                OPCODE_AUIPC: begin // AUIPC instruction
                    alu_src = 1'b1; // Immediate
                    reg_write_enable = 1'b1; // Enable register write
                    alu_op = 2'b00; // ADD operation (to add immediate to PC)
                end
                OPCODE_SYSTEM: begin // CSR instructions: the ALU passes the operand, MEM reads the CSR
                    alu_src = 1'b1; // Immediate
                    mem_to_reg = is_csr; // The old value comes from MEM, like load data
                    reg_write_enable = is_csr;
                    alu_op = 2'b00; // ADD operation
                end
                default: begin
                end
            endcase
        end
    end

    // Instantiate the register file
    register_file register_file_init(
        .clk(clk),
        .we(mem_wb_valid && mem_wb_reg_write_enable), // Write enable from WB stage
        .raddr1(rs1_addr),
        .raddr2(rs2_addr),
        .waddr(mem_wb_rd_addr),
        .wdata(rd_data_wb), // Data to write back to register
        .rdata1(rs1_data),
        .rdata2(rs2_data)
    );

    // ID/EX Pipeline Register Update
    always_ff @(posedge clk) begin
        if (reset) begin
            id_ex_pc <= 32'b0;
            id_ex_instruction <= 32'b0;
            id_ex_rs1_data <= 32'b0;
            id_ex_rs2_data <= 32'b0;
            id_ex_imm <= 32'b0;
            id_ex_rs1_addr <= 5'b0;
            id_ex_rs2_addr <= 5'b0;
            id_ex_rd_addr <= 5'b0;
            id_ex_pc_plus4 <= 32'b0;
            id_ex_funct3 <= 3'b000;
            id_ex_funct7 <= 7'b0000000;
            id_ex_opcode <= 7'b0000000;

            // Control signals reset
            id_ex_valid <= 1'b0;
            id_ex_alu_src <= 1'b0;
            id_ex_mem_to_reg <= 1'b0;
            id_ex_mem_read_enable <= 1'b0;
            id_ex_mem_write_enable <= 1'b0;
            id_ex_alu_op <= 2'b00;
            id_ex_branch <= 1'b0;
            id_ex_is_csr <= 1'b0;
            id_ex_is_mret <= 1'b0;
            id_ex_exception <= 1'b0;
            id_ex_reg_write_enable <= 1'b0;
        end else if (stall || flush) begin
            id_ex_valid <= 1'b0;
            id_ex_alu_src <= 1'b0;
            id_ex_mem_to_reg <= 1'b0;
            id_ex_mem_read_enable <= 1'b0;
            id_ex_mem_write_enable <= 1'b0;
            id_ex_alu_op <= 2'b00;
            id_ex_branch <= 1'b0;
            id_ex_is_csr <= 1'b0;
            id_ex_is_mret <= 1'b0;
            id_ex_exception <= 1'b0;
            id_ex_reg_write_enable <= 1'b0;
        end else begin
            id_ex_pc <= if_id_pc;
            id_ex_instruction <= if_id_instruction;
            id_ex_rs1_data <= rs1_data;
            id_ex_rs2_data <= rs2_data;
            id_ex_imm <= imm;
            id_ex_rs1_addr <= rs1_addr;
            id_ex_rs2_addr <= rs2_addr;
            id_ex_rd_addr <= rd_addr;
            id_ex_pc_plus4 <= if_id_pc_plus4;
            id_ex_funct3 <= funct3;
            id_ex_funct7 <= funct7;
            id_ex_opcode <= opcode;

            // Control signals update
            id_ex_valid <= if_id_valid;
            id_ex_alu_src <= alu_src;
            id_ex_mem_to_reg <= mem_to_reg;
            id_ex_mem_read_enable <= mem_read_enable;
            id_ex_mem_write_enable <= mem_write_enable;
            id_ex_alu_op <= alu_op;
            id_ex_branch <= branch;
            id_ex_is_csr <= is_csr && !illegal && if_id_valid;
            id_ex_is_mret <= is_mret && if_id_valid;
            id_ex_exception <= exception && if_id_valid;
            id_ex_cause <= cause;
            id_ex_reg_write_enable <= reg_write_enable;
        end
    end

    // -------------------------------- Hazard Detection Unit --------------------------------
    // mem_to_reg: the result is only known in MEM (loads and CSR instructions)
    assign stall = id_ex_valid && id_ex_mem_to_reg &&
                   ((id_ex_rd_addr == rs1_addr) || (id_ex_rd_addr == rs2_addr)) && (id_ex_rd_addr != 0);

    // ==================================== EX Stage ====================================
    assign alu_a = (id_ex_opcode == OPCODE_AUIPC) ? id_ex_pc : alu_a_fwd; // AUIPC own PC, otherwise forwarded rs1
    assign alu_b = id_ex_alu_src ? id_ex_imm : alu_b_fwd; // After forwarding

    logic [3:0]  alu_control; // ALU control signal
    logic [31:0] alu_result; // ALU result
    logic        alu_zero; // ALU zero flag

    logic [31:0] pc_branch; // Branch target address
    assign pc_branch = id_ex_pc + id_ex_imm;

    // ALU control logic
    always_comb begin
        case (id_ex_alu_op)
            2'b00: alu_control = 4'b0010; // ADD for load/store
            2'b01: begin // Branch: compare in the ALU
                case (id_ex_funct3)
                    3'b100, 3'b101: alu_control = 4'b0111; // BLT/BGE: SLT
                    3'b110, 3'b111: alu_control = 4'b0101; // BLTU/BGEU: SLTU
                    default:        alu_control = 4'b0110; // BEQ/BNE: SUB, use zero
                endcase
            end
            2'b10: begin // R-type or I-type arithmetic
                case (id_ex_funct3)
                    3'b000: alu_control = (id_ex_funct7 == 7'b0100000) && (id_ex_opcode == OPCODE_R_TYPE) ? 4'b0110 : 4'b0010; // ADD/SUB
                    3'b001: alu_control = 4'b1000; // SLL
                    3'b111: alu_control = 4'b0000; // AND
                    3'b110: alu_control = 4'b0001; // OR
                    3'b010: alu_control = 4'b0111; // SLT
                    3'b011: alu_control = 4'b0101; // SLTU
                    3'b100: alu_control = 4'b0011; // XOR
                    3'b101: alu_control = (id_ex_funct7 == 7'b0100000) ? 4'b1010 : 4'b1001; // SRL/SRA
                    default: alu_control = 4'b0000; // Unreachable: all 8 funct3 values are listed
                endcase
            end
            default: alu_control = 4'b0000; // Unreachable: the decoder never sets alu_op = 2'b11
        endcase
    end

    // Instantiate the ALU
    alu alu_inst(
        .a(alu_a),
        .b(alu_b),
        .alu_control(alu_control),
        .result(alu_result),
        .zero(alu_zero)
    );

    // Loads and stores: the address must be a multiple of the width. Known here, in EX, at the earliest. An illegal
    // instruction has no memory enable and is no jump, so an instruction never has two exceptions.
    logic       misaligned;    // for this width
    logic       misaligned_ex; // there is a load or store with such an address in EX
    logic       exception_ex;
    logic [3:0] cause_ex;
    always_comb begin
        case (id_ex_funct3[1:0])
            2'b01:   misaligned = alu_result[0];            // LH, LHU, SH
            2'b10:   misaligned = alu_result[1:0] != 2'b00; // LW, SW
            default: misaligned = 1'b0;                     // LB, LBU, SB
        endcase
    end
    assign misaligned_ex = (id_ex_mem_read_enable || id_ex_mem_write_enable) && misaligned;
    assign exception_ex  = id_ex_exception || misaligned_ex || jump_misaligned;
    always_comb begin
        if (jump_misaligned)    cause_ex = 4'd0;
        else if (misaligned_ex) cause_ex = id_ex_mem_write_enable ? 4'd6 : 4'd4;
        else                    cause_ex = id_ex_cause;
    end

    // EX/MEM Pipeline Register Update
    always_ff @(posedge clk) begin
        if (reset) begin
            ex_mem_pc_branch <= 32'b0;
            ex_mem_alu_result <= 32'b0;
            ex_mem_rs2_data <= 32'b0;
            ex_mem_zero <= 1'b0;
            ex_mem_rd_addr <= 5'b0;
            ex_mem_pc_plus4 <= 32'b0;
            ex_mem_instruction <= 32'b0;

            ex_mem_valid <= 1'b0;
            ex_mem_branch <= 1'b0;
            ex_mem_is_csr <= 1'b0;
            ex_mem_is_mret <= 1'b0;
            ex_mem_exception <= 1'b0;
            ex_mem_mem_read_enable <= 1'b0;
            ex_mem_mem_write_enable <= 1'b0;
            ex_mem_mem_to_reg <= 1'b0;
            ex_mem_opcode <= 7'b0000000;
            ex_mem_reg_write_enable <= 1'b0;
        end else if (branch_condition_met || trap_mem || mret_mem) begin
            // Taken branch, exception or MRET in MEM: the instruction in EX is on the wrong path, insert a bubble
            ex_mem_valid <= 1'b0;
            ex_mem_branch <= 1'b0;
            ex_mem_is_csr <= 1'b0;
            ex_mem_is_mret <= 1'b0;
            ex_mem_exception <= 1'b0;
            ex_mem_mem_read_enable <= 1'b0;
            ex_mem_mem_write_enable <= 1'b0;
            ex_mem_reg_write_enable <= 1'b0;
        end else begin
            ex_mem_pc_branch <= jump_ex ? jump_target_ex : pc_branch;
            ex_mem_alu_result <= alu_result;
            ex_mem_rs2_data <= alu_b_fwd; // Store data must be the forwarded rs2
            ex_mem_zero <= alu_zero;
            ex_mem_rd_addr <= id_ex_rd_addr;
            ex_mem_pc_plus4 <= id_ex_pc_plus4;
            ex_mem_instruction <= id_ex_instruction;

            ex_mem_valid <= id_ex_valid;
            ex_mem_branch <= id_ex_branch;
            ex_mem_is_csr <= id_ex_is_csr;
            ex_mem_is_mret <= id_ex_is_mret;
            ex_mem_exception <= exception_ex;
            ex_mem_cause <= cause_ex;
            ex_mem_pc <= id_ex_pc;
            ex_mem_mem_read_enable <= id_ex_mem_read_enable && !misaligned_ex;
            ex_mem_mem_write_enable <= id_ex_mem_write_enable && !misaligned_ex;
            ex_mem_mem_to_reg <= id_ex_mem_to_reg;
            ex_mem_opcode <= id_ex_opcode;
            ex_mem_reg_write_enable <= id_ex_reg_write_enable;
            ex_mem_funct3 <= id_ex_funct3;
        end
    end

    // -------------------------------- Forwarding Unit --------------------------------
    // Forwarding logic for ALU operand A
    always_comb begin
        if (ex_mem_valid && ex_mem_reg_write_enable && (ex_mem_rd_addr != 0) && (ex_mem_rd_addr == id_ex_rs1_addr)) begin
            forward_a = 2'b10; // Forward from EX/MEM
        end else if (mem_wb_valid && mem_wb_reg_write_enable && (mem_wb_rd_addr != 0) && (mem_wb_rd_addr == id_ex_rs1_addr) &&
        !(ex_mem_valid && ex_mem_reg_write_enable && (ex_mem_rd_addr != 0) && (ex_mem_rd_addr == id_ex_rs1_addr))) begin
            forward_a = 2'b01; // Forward from MEM/WB
        end else begin
            forward_a = 2'b00; // No forwarding
        end
    end

    // Forwarding logic for ALU operand B
    always_comb begin
        if (ex_mem_valid && ex_mem_reg_write_enable && (ex_mem_rd_addr != 0) && (ex_mem_rd_addr == id_ex_rs2_addr)) begin
            forward_b = 2'b10; // Forward from EX/MEM
        end else if (mem_wb_valid && mem_wb_reg_write_enable && (mem_wb_rd_addr != 0) && (mem_wb_rd_addr == id_ex_rs2_addr) &&
        !(ex_mem_valid && ex_mem_reg_write_enable && (ex_mem_rd_addr != 0) && (ex_mem_rd_addr == id_ex_rs2_addr))) begin
            forward_b = 2'b01; // Forward from MEM/WB
        end else begin
            forward_b = 2'b00; // No forwarding
        end
    end

    // Mux for ALU operand A
    always_comb begin
        case (forward_a)
            2'b00: alu_a_fwd = id_ex_rs1_data; // No forwarding
            2'b01: alu_a_fwd = rd_data_wb; // Forward from MEM/WB
            2'b10: alu_a_fwd = ex_mem_alu_result; // Forward from EX/MEM
            default: alu_a_fwd = id_ex_rs1_data; // Default case
        endcase
    end

    // Mux for ALU operand B
    always_comb begin
        case (forward_b)
            2'b00: alu_b_fwd = id_ex_rs2_data; // No forwarding
            2'b01: alu_b_fwd = rd_data_wb; // Forward from MEM/WB
            2'b10: alu_b_fwd = ex_mem_alu_result; // Forward from EX/MEM
            default: alu_b_fwd = id_ex_rs2_data; // Default case
        endcase
    end

    // ==================================== MEM Stage ====================================
    logic [31:0] mem_rdata;   // Whole word read from memory
    logic [31:0] store_wdata; // rs2 copied onto every byte lane
    logic [3:0]  store_wstrb; // Which byte lanes the store writes
    logic [15:0] load_shifted; // Addressed byte/halfword moved down to bit 0
    logic [31:0] load_data;   // Sign/zero-extended load result

    // Store: funct3[1:0] gives the width (00 byte, 01 half, 10 word).
    // Copy the low byte/halfword onto every lane, then enable only the
    // addressed lane(s). A misaligned access has an exception and does not get here.
    always_comb begin
        case (ex_mem_funct3[1:0])
            2'b00: begin // SB
                store_wdata = {4{ex_mem_rs2_data[7:0]}};
                store_wstrb = 4'b0001 << ex_mem_alu_result[1:0];
            end
            2'b01: begin // SH
                store_wdata = {2{ex_mem_rs2_data[15:0]}};
                store_wstrb = 4'b0011 << ex_mem_alu_result[1:0];
            end
            default: begin // SW
                store_wdata = ex_mem_rs2_data;
                store_wstrb = 4'b1111;
            end
        endcase
    end

    // Instantiate the data memory
    memory #(.ADDR_BITS(MEM_ADDR_BITS)) data_memory(
        .clk(clk),
        .mem_read(ex_mem_valid && ex_mem_mem_read_enable),
        .mem_write(ex_mem_valid && ex_mem_mem_write_enable), // wstrb only matters when this is 1
        .addr(ex_mem_alu_result),
        .wdata(store_wdata),
        .wstrb(store_wstrb),
        .rdata(mem_rdata)
    );

    // Load: shift the addressed byte/halfword down to bit 0, then extend.
    // Same as (mem_rdata >> 8*addr[1:0]), keeping only the low 16 bits LB/LH need.
    always_comb begin
        case (ex_mem_alu_result[1:0])
            2'b00:   load_shifted = mem_rdata[15:0];
            2'b01:   load_shifted = mem_rdata[23:8];
            2'b10:   load_shifted = mem_rdata[31:16];
            default: load_shifted = {8'b0, mem_rdata[31:24]}; // Only a byte fits here
        endcase
    end

    always_comb begin
        case (ex_mem_funct3)
            3'b000:  load_data = {{24{load_shifted[7]}},  load_shifted[7:0]};  // LB
            3'b001:  load_data = {{16{load_shifted[15]}}, load_shifted[15:0]}; // LH
            3'b100:  load_data = {24'b0, load_shifted[7:0]};                   // LBU
            3'b101:  load_data = {16'b0, load_shifted[15:0]};                  // LHU
            default: load_data = mem_rdata;                                    // LW
        endcase
    end

    // -------------------------------- CSRs --------------------------------
    logic [31:0] csr_operand; // value of rs1, or the 5-bit immediate
    logic [31:0] csr_rdata;   // old value, goes to rd
    logic [31:0] csr_wdata;
    logic        csr_we;
    logic [4:0]  rs1_field;   // number of rs1, or the 5-bit immediate

    assign csr_operand = ex_mem_alu_result;
    assign rs1_field   = ex_mem_instruction[19:15];

    always_comb begin
        case (ex_mem_funct3[1:0])
            2'b01:   csr_wdata = csr_operand;              // CSRRW: replace
            2'b10:   csr_wdata = csr_rdata | csr_operand;  // CSRRS: set bits
            2'b11:   csr_wdata = csr_rdata & ~csr_operand; // CSRRC: clear bits
            default: csr_wdata = csr_rdata;                // not a CSR instruction
        endcase
    end

    // CSRRS and CSRRC with x0 (or immediate 0) only read. The number counts, not the value: with another
    // register that holds 0 they still write, which is illegal for a read-only CSR.
    assign csr_we = ex_mem_valid && ex_mem_is_csr && (ex_mem_funct3[1:0] == 2'b01 || rs1_field != 5'd0);

    logic [3:0]  trap_cause; // for mcause
    logic [31:0] trap_value; // for mtval
    assign trap_cause = branch_misaligned ? 4'd0 : ex_mem_cause;
    always_comb begin
        case (trap_cause)
            4'd0:    trap_value = ex_mem_pc_branch;   // misaligned jump or branch target: the target
            4'd2:    trap_value = ex_mem_instruction; // illegal instruction: its encoding
            4'd3:    trap_value = ex_mem_pc;          // EBREAK: its address
            4'd4, 4'd6: trap_value = ex_mem_alu_result; // misaligned load, store: the address of the access
            default: trap_value = 32'b0;              // ECALL
        endcase
    end

    csr_file csr_file_inst(
        .clk(clk),
        .reset(reset),
        .addr(ex_mem_instruction[31:20]),
        .we(csr_we),
        .wdata(csr_wdata),
        .rdata(csr_rdata),
        .trap(trap_mem),
        .trap_pc(ex_mem_pc),
        .trap_cause(trap_cause),
        .trap_value(trap_value),
        .mret(mret_mem),
        .trap_target(mtvec),
        .return_pc(mepc)
    );

    // Exceptions take effect in MEM: every branch in front is decided by now, and nothing behind it has written
    // memory or a CSR yet. The marks came with the instruction and are gone if it was flushed.
    assign trap_mem = ex_mem_valid && (ex_mem_exception || branch_misaligned);
    assign mret_mem = ex_mem_valid && ex_mem_is_mret;

    // MEM/WB Pipeline Register Update
    always_ff @(posedge clk) begin
        if (reset) begin
            mem_wb_alu_result <= 32'b0;
            mem_wb_mem_rdata <= 32'b0;
            mem_wb_opcode <= 7'b0000000;
            mem_wb_mem_to_reg <= 1'b0;
            mem_wb_rd_addr <= 5'b0;
            mem_wb_reg_write_enable <= 1'b0;
            mem_wb_pc_plus4 <= 32'b0;
            mem_wb_instruction <= 32'b0;
            mem_wb_rs2_data <= 32'b0;
            mem_wb_mem_write_enable <= 1'b0;
            mem_wb_valid <= 1'b0;
        end else begin
            mem_wb_alu_result <= ex_mem_alu_result;
            mem_wb_mem_rdata <= ex_mem_is_csr ? csr_rdata : load_data; // Already extended, so WB and MEM/WB forwarding see the final value
            mem_wb_opcode <= ex_mem_opcode;
            mem_wb_mem_to_reg <= ex_mem_mem_to_reg;
            mem_wb_rd_addr <= ex_mem_rd_addr;
            mem_wb_reg_write_enable <= ex_mem_reg_write_enable;
            mem_wb_pc_plus4 <= ex_mem_pc_plus4;
            mem_wb_instruction <= ex_mem_instruction;
            mem_wb_rs2_data <= ex_mem_rs2_data;
            mem_wb_mem_write_enable <= ex_mem_mem_write_enable;
            mem_wb_valid <= ex_mem_valid && !trap_mem; // an instruction with an exception does not retire
        end
    end

    // ==================================== WB Stage ====================================
    always_comb begin
        case (mem_wb_opcode)
            OPCODE_JAL, OPCODE_JALR: rd_data_wb = mem_wb_pc_plus4; // For JAL and JALR, write PC + 4 to rd
            default: rd_data_wb = mem_wb_mem_to_reg ? mem_wb_mem_rdata : mem_wb_alu_result;
        endcase
    end


endmodule

// Machine-mode CSRs. Read and written by the instruction in MEM, so two CSR instructions in a row
// need no forwarding: the first has written before the second one reads.
module csr_file(
    input         clk,
    input         reset,
    input  [11:0] addr,
    input         we,
    input  [31:0] wdata,
    output logic [31:0] rdata, // the value before this write

    // Written by the hardware. Also from MEM, and an exception wins over a CSR write of the same instruction.
    input         trap,        // the instruction in MEM has an exception
    /* verilator lint_off UNUSEDSIGNAL */
    input  [31:0] trap_pc,     // its address, the two lowest bits are always 0
    /* verilator lint_on UNUSEDSIGNAL */
    input   [3:0] trap_cause,
    input  [31:0] trap_value,
    input         mret,        // there is an MRET in MEM
    output [31:0] trap_target, // mtvec: where an exception goes
    output [31:0] return_pc    // mepc: where MRET goes
);
    localparam logic [11:0] MSTATUS  = 12'h300, MTVEC  = 12'h305, MSCRATCH = 12'h340, MEPC = 12'h341,
                            MCAUSE   = 12'h342, MTVAL  = 12'h343, MHARTID  = 12'hF14;

    logic        mie, mpie;  // mstatus: interrupts on, and the value of mie before the exception
    logic [31:2] mtvec;      // direct mode only, so the two mode bits are always 0
    logic [31:2] mepc;       // instructions are 4-byte aligned
    logic [31:0] mscratch, mcause, mtval;

    assign trap_target = {mtvec, 2'b0};
    assign return_pc   = {mepc, 2'b0};

    always_comb begin
        case (addr)
            MSTATUS:  rdata = {19'b0, 2'b11, 3'b0, mpie, 3'b0, mie, 3'b0}; // mpp is always 3, machine mode
            MTVEC:    rdata = {mtvec, 2'b0};
            MSCRATCH: rdata = mscratch;
            MEPC:     rdata = {mepc, 2'b0};
            MCAUSE:   rdata = mcause;
            MTVAL:    rdata = mtval;
            MHARTID:  rdata = 32'b0;
            default:  rdata = 32'b0; // does not exist: cpu.v makes it an illegal instruction, rd is not written
        endcase
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            mie      <= 1'b0;
            mpie     <= 1'b0;
            mtvec    <= 30'b0;
            mscratch <= 32'b0;
            mepc     <= 30'b0;
            mcause   <= 32'b0;
            mtval    <= 32'b0;
        end else if (trap) begin
            mepc   <= trap_pc[31:2];
            mcause <= {28'b0, trap_cause};
            mtval  <= trap_value;
            mpie   <= mie;  // keep the interrupt enable for MRET
            mie    <= 1'b0; // no interrupts in the handler
        end else if (mret) begin
            mie    <= mpie;
            mpie   <= 1'b1; // the ISA says 1
        end else if (we) begin
            case (addr)
                MSTATUS: begin
                    mie  <= wdata[3];
                    mpie <= wdata[7];
                end
                MTVEC:    mtvec    <= wdata[31:2];
                MSCRATCH: mscratch <= wdata;
                MEPC:     mepc     <= wdata[31:2];
                MCAUSE:   mcause   <= wdata;
                MTVAL:    mtval    <= wdata;
                default: ;
            endcase
        end
    end
endmodule

// Machine-mode CSRs. Read and written by the instruction in MEM, so two CSR instructions in a row
// need no forwarding: the first has written before the second one reads.
module csr_file(
    input         clk,
    input         reset,
    input  [11:0] addr,
    input         we,
    input  [31:0] wdata,
    output logic [31:0] rdata // the value before this write
);
    localparam logic [11:0] MSTATUS  = 12'h300, MTVEC  = 12'h305, MSCRATCH = 12'h340, MEPC = 12'h341,
                            MCAUSE   = 12'h342, MTVAL  = 12'h343, MHARTID  = 12'hF14;

    logic        mie, mpie;  // mstatus: interrupts on, and the value of mie before the exception
    logic [31:2] mtvec;      // direct mode only, so the two mode bits are always 0
    logic [31:2] mepc;       // instructions are 4-byte aligned
    logic [31:0] mscratch, mcause, mtval;

    always_comb begin
        case (addr)
            MSTATUS:  rdata = {19'b0, 2'b11, 3'b0, mpie, 3'b0, mie, 3'b0}; // mpp is always 3, machine mode
            MTVEC:    rdata = {mtvec, 2'b0};
            MSCRATCH: rdata = mscratch;
            MEPC:     rdata = {mepc, 2'b0};
            MCAUSE:   rdata = mcause;
            MTVAL:    rdata = mtval;
            MHARTID:  rdata = 32'b0;
            default:  rdata = 32'b0; // does not exist: has to become an illegal instruction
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

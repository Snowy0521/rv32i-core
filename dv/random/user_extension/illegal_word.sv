// A random encoding that is not in RV32I or Zicsr, written into the program as a .word.
//
// It must be illegal in Spike too. So no FENCE.I and no WFI, which Spike executes, and the number of a CSR that does
// not exist comes from a range in which Spike has none either (Spike has for example misa and the counters).
class illegal_word extends riscv_instr;

  bit [31:0] word;

  `uvm_object_utils(illegal_word)

  function new(string name = "");
    super.new(name);
    process_load_store = 0;
    format = I_FORMAT;
  endfunction

  // The kinds take turns, from a random one on: with a random kind, 8 programs left some out
  localparam int KINDS = 23, ANY = -1, STORE = 10, JALR_FUNCT3 = 12, MHARTID_WRITE = 19;
  static int next_kind = -1;

  // a: number in the rs1 field, if the instruction that it looks like has one
  // kind: STORE, JALR_FUNCT3, MHARTID_WRITE, or ANY for the next one
  function void pick(bit [4:0] a, int kind = ANY);
    bit [31:0] r = $urandom();
    bit [4:0] rd = r[4:0], rs2 = r[9:5];
    bit [2:0] f3 = r[12:10];
    bit [6:0] f7 = r[19:13];
    bit [11:0] csr;
    bit [6:0] opcodes[10] = '{7'h07, 7'h0B, 7'h1B, 7'h27, 7'h2B, 7'h2F, 7'h3B, 7'h43, 7'h53, 7'h7B};
    bit [2:0] csr_forms[6] = '{1, 2, 3, 5, 6, 7};
    if (next_kind < 0) next_kind = $urandom_range(0, KINDS - 1);
    if (kind == ANY) begin
      next_kind = (next_kind + 1) % KINDS;
      kind = next_kind;
    end
    case (kind)
      0: word = {$urandom(), opcodes[$urandom_range(0, 9)]};           // float, atomic, RV64, custom
      1: word = {r[31:20], a, 3'd0, rd, 5'b00100, 2'($urandom_range(0, 2))};  // ADDI, but the last two bits say 16-bit instruction
      2: word = {7'h01, rs2, a, f3, rd, 7'h33};                        // MUL, DIV
      3: word = {7'h20, rs2, a, (f3 == 0 || f3 == 5) ? 3'd7 : f3, rd, 7'h33};  // funct7 of SUB and SRA
      4: word = {f7 inside {7'h00, 7'h20} ? 7'h40 : f7, rs2, a, f3, rd, 7'h33};
      5: word = {f7 == 7'h00 ? 7'h20 : f7, rs2, a, 3'd1, rd, 7'h13};   // SLLI
      6: word = {f7 inside {7'h00, 7'h20} ? 7'h01 : f7, rs2, a, 3'd5, rd, 7'h13};  // SRLI, SRAI
      7: word = {r[31:20], a, 3'd3, rd, 7'h03};                        // LD
      8: word = {r[31:20], a, 3'd6, rd, 7'h03};                        // LWU
      9: word = {r[31:20], a, 3'd7, rd, 7'h03};
      STORE: word = {f7, rs2, a, 3'($urandom_range(3, 7)), rd, 7'h23};
      11: word = {f7, rs2, a, r[10] ? 3'd2 : 3'd3, rd, 7'h63};         // branch
      JALR_FUNCT3: word = {r[31:20], a, 3'($urandom_range(1, 7)), rd, 7'h67};
      13: word = {r[31:20], a, 3'($urandom_range(2, 7)), rd, 7'h0F};   // FENCE
      14: word = {r[31:20], a, 3'd4, rd, 7'h73};                       // SYSTEM
      15: word = 32'h1020_0073;                                        // SRET
      16: word = {12'h302, 5'd0, 3'd0, 5'($urandom_range(1, 31)), 7'h73};  // MRET with rd
      17, 18: begin                                                    // a CSR that does not exist, 18: only read
        case ($urandom_range(0, 3))
          0: csr = $urandom_range('h000, 'h2FF);
          1: csr = $urandom_range('h400, 'h79F);
          2: csr = $urandom_range('h800, 'hAFF);
          3: csr = $urandom_range('hC00, 'hF10);
        endcase
        f3 = csr_forms[$urandom_range(0, 5)];
        if (kind == 18) word = {csr, 5'd0, f3 | 3'd2, rd, 7'h73};
        else word = {csr, a, f3, rd, 7'h73};
      end
      MHARTID_WRITE: begin                                             // mhartid is read-only
        f3 = csr_forms[$urandom_range(0, 5)];
        if (a == 0 && f3[1]) a = 5'd1;  // CSRRS and CSRRC with x0 or 0 are legal
        word = {12'hF14, a, f3, rd, 7'h73};
      end
      20: word = {12'hF14, 5'd0, r[10] ? 3'd1 : 3'd5, rd, 7'h73};      // CSRRW and CSRRWI write with x0 or 0 too
      21: word = {12'h000, 5'd0, 3'd0, 5'($urandom_range(1, 31)), 7'h73};  // ECALL with rd
      22: word = {12'h001, 5'd0, 3'd0, 5'($urandom_range(1, 31)), 7'h73};  // EBREAK with rd
    endcase
  endfunction

  virtual function string convert2asm(string prefix = "");
    return $sformatf(".word 0x%08h", word);
  endfunction

endclass

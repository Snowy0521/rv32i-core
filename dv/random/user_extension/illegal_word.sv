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

  // a: number in the rs1 field, if the instruction that it looks like has one
  // mhartid: 1 for a write to mhartid, 0 for any illegal instruction
  function void pick(bit [4:0] a, bit mhartid = 0);
    bit [31:0] r = $urandom();
    bit [4:0] rd = r[4:0], rs2 = r[9:5];
    bit [2:0] f3 = r[12:10];
    bit [6:0] f7 = r[19:13];
    bit [11:0] csr;
    bit [6:0] opcodes[10] = '{7'h07, 7'h0B, 7'h1B, 7'h27, 7'h2B, 7'h2F, 7'h3B, 7'h43, 7'h53, 7'h7B};
    bit [2:0] csr_forms[6] = '{1, 2, 3, 5, 6, 7};
    case (mhartid ? 11 : $urandom_range(0, 11))
      0: word = {$urandom(), opcodes[$urandom_range(0, 9)]};                   // float, atomic, RV64, custom
      1: word = {r[31:2], 2'($urandom_range(0, 2))};                           // a 16-bit instruction
      2: word = {7'h01, rs2, a, f3, rd, 7'h33};                                // MUL, DIV
      3: begin                                                                 // another funct7
        if (r[20]) f7 = 7'h20;                                                 // the one of SUB and SRA
        if (f7 == 7'h00 || (f7 == 7'h20 && (f3 == 0 || f3 == 5))) f7 = 7'h40;
        word = {f7, rs2, a, f3, rd, 7'h33};
      end
      4: begin                                                                 // shift by an immediate
        if (f7 == 7'h00 || f7 == 7'h20) f7 = 7'h01;
        word = {f7, rs2, a, r[10] ? 3'd1 : 3'd5, rd, 7'h13};
      end
      5: word = {r[31:20], a, r[10] ? 3'd3 : r[11] ? 3'd6 : 3'd7, rd, 7'h03};  // load
      6: word = {f7, rs2, a, 3'($urandom_range(3, 7)), rd, 7'h23};             // store
      7: word = {f7, rs2, a, r[10] ? 3'd2 : 3'd3, rd, 7'h63};                  // branch
      8: word = {r[31:20], a, 3'($urandom_range(1, 7)), rd, 7'h67};            // JALR
      9: case ($urandom_range(0, 3))
        0: word = {r[31:20], a, 3'($urandom_range(2, 7)), rd, 7'h0F};          // FENCE
        1: word = {r[31:20], a, 3'd4, rd, 7'h73};                              // SYSTEM
        2: word = 32'h1020_0073;                                               // SRET
        3: word = {r[10] ? 12'h302 : {11'b0, r[11]}, 5'd0, 3'd0, 5'($urandom_range(1, 31)), 7'h73}; // MRET, ECALL, EBREAK with rd
      endcase
      10: begin                                                                // a CSR that does not exist
        case ($urandom_range(0, 3))
          0: csr = $urandom_range('h000, 'h2FF);
          1: csr = $urandom_range('h400, 'h79F);
          2: csr = $urandom_range('h800, 'hAFF);
          3: csr = $urandom_range('hC00, 'hF10);
        endcase
        word = {csr, r[20] ? 5'd0 : a, csr_forms[$urandom_range(0, 5)], rd, 7'h73};
      end
      default: begin                                                           // mhartid is read-only
        f3 = csr_forms[$urandom_range(0, 5)];
        if (!mhartid && r[20]) a = 0;
        if (a == 0 && f3[1]) a = 5'd1;  // CSRRS and CSRRC with x0 or 0 are legal
        word = {12'hF14, a, f3, rd, 7'h73};
      end
    endcase
  endfunction

  virtual function string convert2asm(string prefix = "");
    return $sformatf(".word 0x%08h", word);
  endfunction

endclass

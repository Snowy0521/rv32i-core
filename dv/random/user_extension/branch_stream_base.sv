// Shared by the streams in this directory.
class branch_stream_base extends riscv_rand_instr_stream;

  `uvm_object_utils(branch_stream_base)

  // Set by add_region_la
  int region_size;
  int base_offset;        // the register holds the start of the region + base_offset

  function new(string name = "");
    super.new(name);
  endfunction

  function void add_random(int unsigned n);
    riscv_instr instr;
    repeat (n) begin
      randomize_instr(instr);
      instr_list.push_back(instr);
    end
  endfunction

  // always_taken = 1: the branch is taken whatever the registers hold. 0: a random compare.
  function void add_branch(string target, bit always_taken);
    riscv_instr_name_t taken_if_equal[$] = {BEQ, BGE, BGEU};
    riscv_instr_name_t any_branch[$] = {BEQ, BNE, BLT, BGE, BLTU, BGEU};
    riscv_instr branch;
    if (always_taken) begin
      branch = riscv_instr::get_rand_instr(.include_instr(taken_if_equal));
      `DV_CHECK_RANDOMIZE_WITH_FATAL(branch, rs1 == rs2;)
    end else begin
      branch = riscv_instr::get_rand_instr(.include_instr(any_branch));
      `DV_CHECK_RANDOMIZE_FATAL(branch)
    end
    branch.imm_str = target;
    branch.branch_assigned = 1'b1;  // keep this target, riscv-dv would pick a random one
    branch.comment = $sformatf("start %0s", get_name());
    instr_list.push_back(branch);
  endfunction

  // la <new register>, <symbol>. The random instructions after it do not overwrite the register.
  function riscv_reg_t add_la(string symbol);
    riscv_pseudo_instr la = riscv_pseudo_instr::type_id::create("la");
    `DV_CHECK_RANDOMIZE_WITH_FATAL(la,
      pseudo_instr_name == LA;
      !(rd inside {cfg.reserved_regs, reserved_rd, ZERO});
    )
    la.imm_str = symbol;
    instr_list.push_back(la);
    reserved_rd = {reserved_rd, la.rd};
    return la.rd;
  endfunction

  // la <new register>, <random address in a random data region>, not aligned
  function riscv_reg_t add_region_la();
    int region = $urandom_range(0, cfg.mem_region.size() - 1);
    region_size = cfg.mem_region[region].size_in_bytes;
    base_offset = $urandom_range(0, region_size - 1);
    return add_la($sformatf("%0s+%0d", cfg.mem_region[region].name, base_offset));
  endfunction

  // The offset of an aligned address inside the region, near the register of the last add_region_la
  function string rand_offset(int width_log2);
    int addr = base_offset + $urandom_range(0, 2047) - 1024;
    if (addr < 0) addr = 0;
    if (addr > region_size - 4) addr = region_size - 4;
    addr = (addr >> width_log2) << width_log2;
    return $sformatf("%0d", addr - base_offset);
  endfunction

  // A jump does not overwrite the registers of add_la either: a wrong-path store behind it would then go
  // outside the memory. rd == rs1 of a JALR is fine, it is a case of its own.
  function void add_jal(string target);
    riscv_instr jal = riscv_instr::get_instr(JAL);
    `DV_CHECK_RANDOMIZE_WITH_FATAL(jal, !(rd inside {cfg.reserved_regs, reserved_rd});)
    jal.imm_str = target;
    instr_list.push_back(jal);
  endfunction

  function void add_jalr(riscv_reg_t base, int offset);
    riscv_instr jalr = riscv_instr::get_instr(JALR);
    `DV_CHECK_RANDOMIZE_WITH_FATAL(jalr,
      rs1 == base;
      !(rd inside {cfg.reserved_regs});
      rd == rs1 || !(rd inside {reserved_rd});
    )
    jalr.imm_str = $sformatf("%0d", offset);
    instr_list.push_back(jalr);
  endfunction

  // store <data>, <offset>(<base>)
  function void add_store(riscv_instr_name_t name, riscv_reg_t base, string offset, riscv_reg_t data);
    riscv_instr store = riscv_instr::get_instr(name);
    `DV_CHECK_RANDOMIZE_WITH_FATAL(store, rs1 == base; rs2 == data;)
    push_mem(store, offset);
  endfunction

  // load <new register>, <offset>(<base>)
  function riscv_reg_t add_load(riscv_instr_name_t name, riscv_reg_t base, string offset);
    riscv_instr load = riscv_instr::get_instr(name);
    `DV_CHECK_RANDOMIZE_WITH_FATAL(load,
      rs1 == base;
      !(rd inside {cfg.reserved_regs, reserved_rd, ZERO});
    )
    push_mem(load, offset);
    return load.rd;
  endfunction

  // Random width, and a random aligned address near the register of the last add_region_la.
  // Returns the loaded register.
  function riscv_reg_t add_rand_load(riscv_reg_t base);
    riscv_instr_name_t names[5] = '{LB, LH, LW, LBU, LHU};
    int i = $urandom_range(0, 4);
    return add_load(names[i], base, rand_offset(i % 3));  // LBU, LHU: 3, 4 -> 0, 1
  endfunction

  function void add_rand_store(riscv_reg_t base);
    riscv_instr_name_t names[3] = '{SB, SH, SW};
    int width_log2 = $urandom_range(0, 2);
    riscv_instr store = riscv_instr::get_instr(names[width_log2]);
    `DV_CHECK_RANDOMIZE_WITH_FATAL(store, rs1 == base;)
    push_mem(store, rand_offset(width_log2));
  endfunction

  function void push_mem(riscv_instr instr, string offset);
    instr.imm_str = offset;
    instr.process_load_store = 0;  // keep this offset
    instr_list.push_back(instr);
  endfunction

  // A random branch that compares a and b, in either order
  function void add_compare(riscv_reg_t a, riscv_reg_t b, string target);
    riscv_instr_name_t names[$] = {BEQ, BNE, BLT, BGE, BLTU, BGEU};
    riscv_instr branch = riscv_instr::get_rand_instr(.include_instr(names));
    bit swap = $urandom_range(0, 1);
    `DV_CHECK_RANDOMIZE_WITH_FATAL(branch, rs1 == (swap ? b : a); rs2 == (swap ? a : b);)
    branch.imm_str = target;
    branch.branch_assigned = 1'b1;  // keep this target, riscv-dv would pick a random one
    instr_list.push_back(branch);
  endfunction

  // A random register-register instruction that reads a as rs1 or rs2
  function void add_alu(riscv_reg_t a);
    riscv_instr_name_t names[$] = {ADD, SUB, XOR, OR, AND, SLT, SLTU, SLL, SRL, SRA};
    riscv_instr instr = riscv_instr::get_rand_instr(.include_instr(names));
    bit swap = $urandom_range(0, 1);
    `DV_CHECK_RANDOMIZE_WITH_FATAL(instr,
      if (swap) rs2 == a; else rs1 == a;
      !(rd inside {cfg.reserved_regs, reserved_rd});
    )
    instr_list.push_back(instr);
  endfunction

  // ECALL, EBREAK, MRET
  function void add_plain(riscv_instr_name_t name);
    riscv_instr instr = riscv_instr::get_instr(name);
    instr_list.push_back(instr);
  endfunction

  // a: the register in the rs1 field
  function void add_illegal(riscv_reg_t a, int kind = illegal_word::ANY);
    illegal_word instr = illegal_word::type_id::create("illegal_word");
    instr.pick(a, kind);
    instr_list.push_back(instr);
  endfunction

  // A load or store whose address is not a multiple of its width, near the register of the last add_region_la
  function void add_misaligned(riscv_reg_t base);
    riscv_instr_name_t names[5] = '{LH, LHU, LW, SH, SW};
    riscv_instr_name_t name = names[$urandom_range(0, 4)];
    bit word = name inside {LW, SW};
    riscv_instr instr = riscv_instr::get_instr(name);
    string offset = $sformatf("%0s+%0d", rand_offset(word ? 2 : 1), word ? $urandom_range(1, 3) : 1);
    if (name inside {SH, SW}) begin
      `DV_CHECK_RANDOMIZE_WITH_FATAL(instr, rs1 == base;)
    end else begin
      `DV_CHECK_RANDOMIZE_WITH_FATAL(instr, rs1 == base; !(rd inside {cfg.reserved_regs, reserved_rd});)
    end
    push_mem(instr, offset);
  endfunction

  // An address that is not a multiple of 4: 2 behind the label, or backward from the instruction itself (.). Nobody goes
  // there, so no label is needed
  function string misaligned_target(string label_name);
    if ($urandom_range(0, 1)) return $sformatf(".-%0d", 4 * $urandom_range(0, 100) + 2);
    return {label_name, "+2"};
  endfunction

  // A jump or taken branch to a misaligned target. The kinds take turns: each has to be checked on its own.
  // base: from add_region_la. JALR goes near it, often with an odd sum
  static int next_jump = 0;
  function void add_misaligned_jump(riscv_reg_t base, string label_name);
    riscv_instr_name_t names[10] = '{JAL, JALR, BEQ, BNE, BLT, BGE, BLTU, BGEU, JAL, JALR};
    riscv_instr_name_t name = names[next_jump];
    bit link = next_jump < 8;  // the last two: rd = x0
    riscv_instr instr = riscv_instr::get_instr(name);
    riscv_reg_t a = riscv_reg_t'($urandom_range(0, 31)), b = a;
    next_jump = (next_jump + 1) % 10;
    case (name)
      JAL: begin
        `DV_CHECK_RANDOMIZE_WITH_FATAL(instr, if (link) !(rd inside {cfg.reserved_regs, reserved_rd, ZERO}); else rd == ZERO;)
      end
      JALR: begin
        `DV_CHECK_RANDOMIZE_WITH_FATAL(instr,
          rs1 == base;
          if (link) !(rd inside {cfg.reserved_regs, reserved_rd, ZERO}); else rd == ZERO;
        )
      end
      default: begin
        // BEQ, BGE, BGEU: equal. The others: base is an address, 0x8..., so it is above 0 unsigned and below 0 signed
        if (name inside {BNE, BLTU}) begin a = ZERO; b = base; end
        if (name == BLT) begin a = base; b = ZERO; end
        `DV_CHECK_RANDOMIZE_WITH_FATAL(instr, rs1 == a; rs2 == b;)
        instr.branch_assigned = 1'b1;  // keep this target, riscv-dv would pick a random one
      end
    endcase
    instr.imm_str = name == JALR ? $sformatf("%0s+%0d", rand_offset(2), $urandom_range(2, 3)) : misaligned_target(label_name);
    instr_list.push_back(instr);
  endfunction

  // Needs a valid mtvec and mepc if it can be executed. base: from add_region_la. target: a label near by
  function void add_trap(riscv_reg_t base, string target);
    riscv_instr_name_t names[3] = '{ECALL, EBREAK, MRET};
    case ($urandom_range(0, 11))
      0, 1, 2, 3: add_plain(names[$urandom_range(0, 2)]);
      4, 5, 6: add_illegal(riscv_reg_t'($urandom_range(0, 31)));
      7, 8, 9: add_misaligned(base);
      10: add_misaligned_jump(base, target);
      11: add_branch(misaligned_target(target), .always_taken(0));
    endcase
  endfunction

  // <form> <random rd>, <csr>, <rs1>
  function void add_csr_reg(riscv_instr_name_t form, riscv_csr_t csr, riscv_reg_t a);
    riscv_instr instr = riscv_instr::get_instr(form);
    `DV_CHECK_RANDOMIZE_WITH_FATAL(instr,
      rs1 == a;
      !(rd inside {cfg.reserved_regs, reserved_rd});
    )
    instr.csr = csr;  // after randomize: riscv-dv only allows mscratch
    instr_list.push_back(instr);
  endfunction

  function riscv_instr_name_t rand_csr_form();
    riscv_instr_name_t names[3] = '{CSRRW, CSRRS, CSRRC};
    return names[$urandom_range(0, 2)];
  endfunction

  // A CSR that takes any value. Not mtvec: bit 0 would select the vectored mode, which Spike has and the core has not.
  function riscv_csr_t rand_csr();
    riscv_csr_t csrs[5] = '{MSTATUS, MSCRATCH, MEPC, MCAUSE, MTVAL};
    return csrs[$urandom_range(0, 4)];
  endfunction

  // Any form and any CSR, random rs1 or immediate. Often x0 or 0: then CSRRS and CSRRC only read.
  function void add_rand_csr();
    riscv_instr_name_t names[3] = '{CSRRWI, CSRRSI, CSRRCI};
    riscv_instr instr;
    bit zero = $urandom_range(0, 3) == 0;
    case ($urandom_range(0, 8))
      0: add_csr_reg($urandom_range(0, 1) ? CSRRS : CSRRC, MHARTID, ZERO);  // read-only
      1, 2, 3, 4: add_csr_reg(rand_csr_form(), rand_csr(), zero ? ZERO : riscv_reg_t'($urandom_range(0, 31)));
      default: begin
        instr = riscv_instr::get_instr(names[$urandom_range(0, 2)]);
        `DV_CHECK_RANDOMIZE_WITH_FATAL(instr, !(rd inside {cfg.reserved_regs, reserved_rd});)
        instr.csr = rand_csr();
        instr.imm_str = zero ? "0" : $sformatf("%0d", $urandom_range(0, 31));
        if ($urandom_range(0, 4) == 0) begin
          instr.csr = MTVEC;
          instr.imm_str = $sformatf("%0d", 4 * $urandom_range(0, 7));
        end
        instr_list.push_back(instr);
      end
    endcase
  endfunction

  // Call before set_label. atomic: riscv-dv must not insert anything between these instructions.
  function void make_atomic();
    foreach (instr_list[i]) begin
      instr_list[i].atomic = 1'b1;
      instr_list[i].has_label = 1'b0;
    end
    set_label(0, label);
  endfunction

  function void set_label(int idx, string name);
    instr_list[idx].label = name;
    instr_list[idx].has_label = 1'b1;
  endfunction

endclass

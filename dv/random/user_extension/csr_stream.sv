// CSR instructions, and registers that go through them, 0 to 2 instructions apart.
//
//           la    base, region + n
//           la    p, region + m              JALR: la p, target - k
//           <2-5 CSR instructions>           any form, any CSR, random rs1 and rd
//           lw    s, x(base)                 or: jal s, L with CSR instructions on the wrong path; or a random
//           <0-2 random instructions>            instruction that writes s (L: no random instructions)
//     L:    csrrw r, csr, s                  any register form: rs1 comes from a load, a jump or the ALU
//           csrrw r, slot, p                 slot: a CSR that keeps all 32 bits
//           <0-2 random instructions>        0, 1: the next one must get the new value without a stall
//           csrrs d, slot, x0                d = p
//           <0-2 random instructions>        0: one stall, as behind a load
//           lw    r, k(d)                    or: a store to or of d, a branch that compares d with p, jalr r, k(d),
//           <0-2 random instructions>            an ALU or a CSR instruction that reads d
//   target:
//
// Like loaded_value_stream, with a CSR in place of the memory: a wrong value of d gives a wrong address.
// mtvec never gets bit 0 set: Spike supports the vectored mode, this core does not.
class csr_stream extends branch_stream_base;

  `uvm_object_utils(csr_stream)

  function new(string name = "");
    super.new(name);
  endfunction

  function void post_randomize();
    string target = {label, "_target"};
    string link_target = {label, "_link"};
    riscv_csr_t slots[3] = '{MSCRATCH, MCAUSE, MTVAL};
    riscv_csr_t slot = slots[$urandom_range(0, 2)];
    int user = $urandom_range(0, 6);
    int k = $urandom_range(0, 2047) - 1024;
    int link_idx = -1;
    riscv_reg_t base, pointer, source, d;

    instr_list.delete();
    reserved_rd.delete();
    setup_allowed_instr(.no_branch(1), .no_load_store(1));

    base = add_region_la();
    repeat ($urandom_range(2, 5)) begin
      if ($urandom_range(0, 4) == 0) add_mtvec();
      else add_rand_csr();
      add_random($urandom_range(0, 1));
    end

    case ($urandom_range(0, 2))
      0: begin
        source = add_rand_load(base);
        reserved_rd = {reserved_rd, source};
        add_random($urandom_range(0, 2));
      end
      1: begin
        add_jal(link_target);
        source = instr_list[$].rd;
        repeat ($urandom_range(1, 2)) add_rand_csr();  // on the wrong path, must write nothing
        link_idx = instr_list.size();
      end
      2: begin
        add_random(1);
        source = instr_list[$].rd;
        reserved_rd = {reserved_rd, source};
        add_random($urandom_range(0, 2));
      end
    endcase
    add_csr_reg(rand_csr_form(), rand_csr(), source);

    if (user == 3) pointer = add_la($sformatf("%0s-(%0d)", target, k));
    else pointer = add_region_la();
    add_csr_reg(CSRRW, slot, pointer);
    add_random($urandom_range(0, 2));
    d = add_csr_read(slot);
    reserved_rd = {reserved_rd, d};
    add_random($urandom_range(0, 2));

    case (user)
      0: void'(add_rand_load(d));
      1: add_rand_store(d);
      2: add_compare(d, pointer, target);
      3: add_jalr(d, k + $urandom_range(0, 1));  // the hardware must clear bit 0
      4: add_store(SW, pointer, rand_offset(2), d);
      5: add_alu(d);
      6: add_csr_reg(rand_csr_form(), rand_csr(), d);
    endcase
    add_random($urandom_range(0, 2));
    add_random(1);

    make_atomic();
    if (link_idx >= 0) set_label(link_idx, link_target);
    set_label(instr_list.size() - 1, target);
  endfunction

  // andi t, <random register>, -4, then a CSR instruction that reads t
  function void add_mtvec();
    riscv_instr andi = riscv_instr::get_instr(ANDI);
    `DV_CHECK_RANDOMIZE_WITH_FATAL(andi, !(rd inside {cfg.reserved_regs, reserved_rd, ZERO});)
    andi.imm_str = "-4";
    instr_list.push_back(andi);
    add_csr_reg(rand_csr_form(), MTVEC, andi.rd);
  endfunction

  // csrrs <new register>, <csr>, x0
  function riscv_reg_t add_csr_read(riscv_csr_t csr);
    riscv_instr instr = riscv_instr::get_instr(CSRRS);
    `DV_CHECK_RANDOMIZE_WITH_FATAL(instr,
      rs1 == ZERO;
      !(rd inside {cfg.reserved_regs, reserved_rd, ZERO});
    )
    instr.csr = csr;
    instr_list.push_back(instr);
    return instr.rd;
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

endclass

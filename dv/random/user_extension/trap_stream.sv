// An exception, its handler, and MRET back to the program.
//
//           la    base, region + n
//           csrr. mstatus                    random interrupt enable
//           la    h, handler
//           csrrw r, mtvec, h
//           <0-2 random instructions>        0: the exception must see the new mtvec
//           csrrw x0, mstatus, r             sometimes, any form: the exception must save the new MIE
//           ecall                            or: ebreak, an illegal instruction, or a load and an illegal
//                                            instruction with the loaded register in its rs1 field, or a
//                                            write to mhartid, often with a register that holds 0, or a
//                                            misaligned load or store, often with another exception behind it, or a
//                                            jump or taken branch to a misaligned target, often with another
//                                            one, a misaligned access, a jump or a load-use pair behind it, or such a branch that may
//                                            not be taken and ecall or ebreak
//           <3 instructions>                 anything, see add_wrong_path; sometimes a load-use pair first
//   handler:
//           <1-3 random instructions>
//           csrrs r, csr, x0                 mepc, mcause, mtval and mstatus, so that the trace shows them
//           la    p, return
//           csrrw r, mepc, p
//           <0-2 random instructions>
//           csrrw x0, mstatus, r             sometimes: mret must use the new MPIE
//           mret
//           <3 instructions>                 as above
//   return:
//           <random instruction>
//
// The handler is not a separate routine, so every exception can have its own and nothing has to be saved.
// The instructions behind the exception and mret never execute: one that does writes a register, memory or a CSR, or jumps away.
class trap_stream extends branch_stream_base;

  `uvm_object_utils(trap_stream)

  function new(string name = "");
    super.new(name);
  endfunction

  function void post_randomize();
    string handler = {label, "_handler"};
    string return_to = {label, "_return"};
    riscv_csr_t saved[4] = '{MEPC, MCAUSE, MTVAL, MSTATUS};
    riscv_reg_t base, h, p;
    riscv_instr andi;
    int handler_idx;

    instr_list.delete();
    reserved_rd.delete();
    setup_allowed_instr(.no_branch(1), .no_load_store(1));

    base = add_region_la();
    add_csr_reg(rand_csr_form(), MSTATUS, riscv_reg_t'($urandom_range(0, 31)));
    h = add_la(handler);
    add_csr_reg(CSRRW, MTVEC, h);
    add_random($urandom_range(0, 2));
    if ($urandom_range(0, 2) == 0) add_csr_reg(rand_csr_form(), MSTATUS, riscv_reg_t'($urandom_range(0, 31)));
    case ($urandom_range(0, 14))
      0: add_plain(ECALL);
      1: add_plain(EBREAK);
      2: add_illegal(riscv_reg_t'($urandom_range(0, 31)));
      3: begin  // would write memory, or have a misaligned target
        int kinds[3] = '{illegal_word::STORE, illegal_word::JALR_FUNCT3, illegal_word::ANY};
        add_illegal(base, kinds[$urandom_range(0, 2)]);
      end
      4: add_illegal(add_rand_load(base));
      5, 6: begin
        andi = riscv_instr::get_instr(ANDI);
        `DV_CHECK_RANDOMIZE_WITH_FATAL(andi, !(rd inside {cfg.reserved_regs, reserved_rd, ZERO});)
        andi.imm_str = $urandom_range(0, 3) == 0 ? "-1" : "0";
        instr_list.push_back(andi);
        add_illegal(andi.rd, illegal_word::MHARTID_WRITE);
      end
      7, 8, 9, 10: begin
        add_misaligned(base);
        case ($urandom_range(0, 4))  // found in ID, in the same cycle as the older one in EX
          0: add_plain($urandom_range(0, 1) ? ECALL : EBREAK);
          1: add_illegal(riscv_reg_t'($urandom_range(0, 31)));
          2: begin  // one cycle later
            add_random(1);
            add_plain($urandom_range(0, 1) ? ECALL : EBREAK);
          end
          3: add_jal(return_to);  // no exception, but also wants to change the PC
          default: ;
        endcase
      end
      11, 12, 13: begin
        add_misaligned_jump(base, return_to);
        case ($urandom_range(0, 4))  // in EX while a branch in MEM finds out that it has an exception
          0: add_misaligned(base);
          1: add_misaligned_jump(base, return_to);
          2: add_jal(return_to);
          3: add_alu(add_rand_load(base));
          default: ;
        endcase
      end
      14: begin
        add_branch(misaligned_target(return_to), .always_taken(0));
        add_plain($urandom_range(0, 1) ? ECALL : EBREAK);
      end
    endcase
    add_behind(base, return_to);

    handler_idx = instr_list.size();
    add_random($urandom_range(1, 3));
    foreach (saved[i]) add_csr_reg(CSRRS, saved[i], ZERO);
    p = add_la(return_to);
    add_csr_reg(CSRRW, MEPC, p);
    add_random($urandom_range(0, 2));
    if ($urandom_range(0, 2) == 0) add_csr_reg(rand_csr_form(), MSTATUS, riscv_reg_t'($urandom_range(0, 31)));
    add_plain(MRET);
    add_behind(base, return_to);
    add_random(1);

    make_atomic();
    set_label(handler_idx, handler);
    set_label(instr_list.size() - 1, return_to);
  endfunction

  function void add_behind(riscv_reg_t base, string target);
    if ($urandom_range(0, 2) == 0) begin
      add_alu(add_rand_load(base));  // stalls in the cycle in which MEM changes the PC
      add_wrong_path(base, target);
    end else begin
      repeat (3) add_wrong_path(base, target);
    end
  endfunction

  // Never executed. The register of JALR is random: if it is executed after all, it goes anywhere.
  function void add_wrong_path(riscv_reg_t base, string target);
    case ($urandom_range(0, 7))
      0: void'(add_rand_load(base));
      1: add_rand_store(base);
      2: add_branch(target, .always_taken(0));
      3: add_jal(target);
      4: add_jalr(base, 0);
      5: add_random(1);
      6: add_rand_csr();
      7: add_trap(base, target);
    endcase
  endfunction

endclass

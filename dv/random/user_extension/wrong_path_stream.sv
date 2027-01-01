// Any kind of instruction in each of the three places behind a taken branch or a jump.
//
//           la    base, region + n
//           la    t2, target_2 - k
//           la    t1, target_1               JALR only
//           la    h, target_2               exceptions and MRET only: if the branch is not taken they execute,
//           csrrw r, mtvec, h                and go to target_2
//           csrrw r, mepc, h
//           <0-2 random instructions>
//           beq   r, r, target_1             or: jal, jalr. Half of the branches are always taken,
//                                            the others are a random compare
//           <3 instructions>                 each one a load, a store, a branch, JAL or JALR to target_2, a
//                                            CSR instruction, ECALL, EBREAK, MRET, an illegal instruction or a
//                                            misaligned load, store or jump target (not behind a CSR instruction, which may change
//                                            mtvec or mepc), or a random ALU instruction, LUI or AUIPC.
//                                            1 of 4: a load, an instruction that reads the loaded value, and one of these
//   target_1:
//           <1-3 random instructions>
//   target_2:
//           <random instruction>
//
// riscv-dv never puts a jump, a store or a load-use pair directly behind a taken branch. What goes wrong if the hardware does:
//   jump      both want to set the PC in the same cycle. The branch is older and must win.
//   store     flushed too late, it writes memory but does not retire: only the final memory shows it.
//   load-use  stall and flush are both 1. The flush must win.
// A JALR in the second place is common code: `if (!p) return -1; return *p;` compiles to beqz, lw, ret.
// Jumps on the wrong path go to target_2, so one that survives skips target_1.
// If the branch is not taken the three instructions execute, which is a valid program too.
class wrong_path_stream extends branch_stream_base;

  `uvm_object_utils(wrong_path_stream)

  function new(string name = "");
    super.new(name);
  endfunction

  function void post_randomize();
    string target_1 = {label, "_target_1"};
    string target_2 = {label, "_target_2"};
    int redirect = $urandom_range(0, 3);
    int k = $urandom_range(0, 2047) - 1024;
    riscv_reg_t base, t1, t2, h;
    bit trap_ok = $urandom_range(0, 2) != 0;  // mtvec and mepc are set and no CSR instruction has come since
    int behind = 3;
    int target_1_idx;

    instr_list.delete();
    reserved_rd.delete();
    setup_allowed_instr(.no_branch(1), .no_load_store(1));

    base = add_region_la();
    t2 = add_la($sformatf("%0s-(%0d)", target_2, k));
    if (redirect == 3) t1 = add_la(target_1);
    if (trap_ok) begin
      h = add_la(target_2);
      add_csr_reg(CSRRW, MTVEC, h);
      add_csr_reg(CSRRW, MEPC, h);
    end
    add_random($urandom_range(0, 2));

    case (redirect)
      2: add_jal(target_1);
      3: add_jalr(t1, 0);
      default: add_branch(target_1, .always_taken($urandom_range(0, 1)));
    endcase

    if ($urandom_range(0, 3) == 0) begin  // stalls in the cycle in which the branch in MEM is taken: the flush must win
      add_alu(add_rand_load(base));
      behind = 1;
    end
    repeat (behind) begin
      case ($urandom_range(0, trap_ok ? 8 : 6))
        0: void'(add_rand_load(base));
        1: add_rand_store(base);
        2: add_branch(target_2, .always_taken(0));
        3: add_jal(target_2);
        4: add_jalr(t2, k);
        5: add_random(1);
        6: begin
          add_rand_csr();
          trap_ok = 1'b0;
        end
        7, 8: add_trap(base, target_2);
      endcase
    end

    target_1_idx = instr_list.size();
    add_random($urandom_range(1, 3));
    add_random(1);

    make_atomic();
    set_label(target_1_idx, target_1);
    set_label(instr_list.size() - 1, target_2);
  endfunction

endclass

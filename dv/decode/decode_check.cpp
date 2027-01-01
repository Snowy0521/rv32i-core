// Gives the decoder of cpu.v all 2^32 instruction words and compares it with the table below. See run_decode.py.
//
// The table comes from the instruction listings of the ISA manual, not from cpu.v, and it says what is legal where the
// RTL says what is illegal. A copy of the RTL expression would have the same mistakes.
#include <atomic>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <thread>
#include <vector>
#include "Vdecode_all.h"

// An instruction word belongs to this instruction if (word & mask) == match
struct Instruction { const char* name; uint32_t mask, match; };

const uint32_t OP = 0x0000007f, OP_F3 = 0x0000707f, OP_F3_F7 = 0xfe00707f, ALL = 0xffffffff;

const Instruction LEGAL[] = {
    {"lui",    OP,       0x00000037}, {"auipc",  OP,       0x00000017}, {"jal",    OP,       0x0000006f},
    {"jalr",   OP_F3,    0x00000067},
    {"beq",    OP_F3,    0x00000063}, {"bne",    OP_F3,    0x00001063}, {"blt",    OP_F3,    0x00004063},
    {"bge",    OP_F3,    0x00005063}, {"bltu",   OP_F3,    0x00006063}, {"bgeu",   OP_F3,    0x00007063},
    {"lb",     OP_F3,    0x00000003}, {"lh",     OP_F3,    0x00001003}, {"lw",     OP_F3,    0x00002003},
    {"lbu",    OP_F3,    0x00004003}, {"lhu",    OP_F3,    0x00005003},
    {"sb",     OP_F3,    0x00000023}, {"sh",     OP_F3,    0x00001023}, {"sw",     OP_F3,    0x00002023},
    {"addi",   OP_F3,    0x00000013}, {"slti",   OP_F3,    0x00002013}, {"sltiu",  OP_F3,    0x00003013},
    {"xori",   OP_F3,    0x00004013}, {"ori",    OP_F3,    0x00006013}, {"andi",   OP_F3,    0x00007013},
    {"slli",   OP_F3_F7, 0x00001013}, {"srli",   OP_F3_F7, 0x00005013}, {"srai",   OP_F3_F7, 0x40005013},
    {"add",    OP_F3_F7, 0x00000033}, {"sub",    OP_F3_F7, 0x40000033}, {"sll",    OP_F3_F7, 0x00001033},
    {"slt",    OP_F3_F7, 0x00002033}, {"sltu",   OP_F3_F7, 0x00003033}, {"xor",    OP_F3_F7, 0x00004033},
    {"srl",    OP_F3_F7, 0x00005033}, {"sra",    OP_F3_F7, 0x40005033}, {"or",     OP_F3_F7, 0x00006033},
    {"and",    OP_F3_F7, 0x00007033},
    {"fence",  OP_F3,    0x0000000f},  // the other fields are reserved and must be ignored
    {"ecall",  ALL,      0x00000073}, {"ebreak", ALL,      0x00100073}, {"mret",   ALL,      0x30200073},
    // Zicsr, legal only if csr_access_ok() agrees
    {"csrrw",  OP_F3,    0x00001073}, {"csrrs",  OP_F3,    0x00002073}, {"csrrc",  OP_F3,    0x00003073},
    {"csrrwi", OP_F3,    0x00005073}, {"csrrsi", OP_F3,    0x00006073}, {"csrrci", OP_F3,    0x00007073},
};

const uint32_t ECALL = 0x00000073, EBREAK = 0x00100073, MRET = 0x30200073;

bool csr_access_ok(uint32_t word) {
    uint32_t csr = word >> 20, rs1 = (word >> 15) & 31, form = (word >> 12) & 3;  // form 1: CSRRW, CSRRWI
    switch (csr) {
        case 0x300: case 0x305: case 0x340: case 0x341: case 0x342: case 0x343: return true;
        case 0xf14: return form != 1 && rs1 == 0;  // mhartid: only the forms that do not write
        default: return false;
    }
}

int main(int argc, char** argv) {
    const unsigned threads = argc > 1 ? atoi(argv[1]) : 1;
    const bool stop_at_first = argc > 2;  // for mutants: one wrong word is enough
    const uint32_t STEPS = 1u << 25;  // each step checks the 128 words with the same upper 25 bits

    std::vector<Instruction> by_opcode[128];
    for (const Instruction& i : LEGAL) by_opcode[i.match & 127].push_back(i);

    std::atomic<uint64_t> checked{0}, legal_words{0}, wrong{0};
    auto run = [&](uint32_t first) {
        VerilatedContext context;
        Vdecode_all dut{&context};
        uint64_t n = 0, n_legal = 0;
        for (uint32_t high = first; high < STEPS && !(stop_at_first && wrong); high += threads) {
            dut.high = high;
            dut.eval();
            for (uint32_t op = 0; op < 128; op++, n++) {
                uint32_t word = high << 7 | op;
                bool legal = false;
                for (const Instruction& i : by_opcode[op])
                    if ((word & i.mask) == i.match) legal = (op == 0x73 && (word & 0x3000)) ? csr_access_ok(word) : true;
                n_legal += legal;

                // What the privileged specification wants: mcause 2 illegal instruction, 3 EBREAK, 11 ECALL
                uint32_t cause = !legal ? 2 : word == EBREAK ? 3 : word == ECALL ? 11 : 0;
                auto bit = [&](const auto& v) { return v[op / 32] >> (op % 32) & 1; };
                uint32_t dut_cause = dut.cause[op / 8] >> (op % 8 * 4) & 15;
                if (bit(dut.illegal) == legal || bit(dut.exception) != (cause != 0) || (cause && dut_cause != cause) ||
                    bit(dut.is_mret) != (word == MRET)) {
                    if (wrong++ == 0)
                        printf("[FAIL] 0x%08x: illegal %d, exception %d, cause %u, mret %d; the manual says %s, cause %u\n", word,
                               (int)bit(dut.illegal), (int)bit(dut.exception), dut_cause, (int)bit(dut.is_mret),
                               legal ? "legal" : "illegal", cause);
                }
            }
        }
        checked += n;
        legal_words += n_legal;
    };
    std::vector<std::thread> pool;
    for (unsigned t = 0; t < threads; t++) pool.emplace_back(run, t);
    for (auto& t : pool) t.join();

    printf("%llu of 2^32 instruction words checked, %llu legal, %llu decoded wrong\n", (unsigned long long)checked,
           (unsigned long long)legal_words, (unsigned long long)wrong);
    return wrong != 0 || checked != 1ull << 32;
}

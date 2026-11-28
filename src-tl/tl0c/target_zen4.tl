// tl0c's machine description: the bench box CPU class, AMD EPYC 9254
// (Zen 4, "Genoa": 24 cores in 4 CCDs of 6, 2.9 GHz base, 4.15 GHz boost,
// 128 MiB L3). Data only: tl0c/cost.tl reads it for @insns budgets' cycle
// estimates (docs/ARCHITECTURE.md, "Static instruction budgets"), and a
// backend choice that depends on the machine reads its number from here
// instead of a hand-tuned constant (gen.tl t0_div_by_mul). Change a value
// only with its source.
//
// Sources (public):
//   [AMD]   AMD, "Software Optimization Guide for the AMD Zen4
//           Microarchitecture", publication 57647, rev. 1.00 (2023):
//           2.1 (6 macro-ops dispatched a cycle, 8 retired), 2.9-2.11
//           (4 integer ALUs, 3 AGUs: 3 loads or 2 stores a cycle; 2
//           branches a cycle), 2.12 (cache sizes and latencies), 2.20
//           (AVX-512 executed on 256-bit data paths).
//   [UOPS]  uops.info instruction tables, ZEN4 column (latency /
//           reciprocal throughput per form: IMUL r64,r64 3/1, MUL r64 3/1,
//           MULX r64 4/2, DIV r64 10-18 / 7-12, SHL r64,imm 1/0.5,
//           LEA 3-operand 2/0.5).
//   [AGNER] Agner Fog, "Instruction tables" (2024), AMD Zen 4 section, and
//           "The microarchitecture of Intel, AMD and VIA CPUs", chapter 22
//           (Zen 4: 320-entry reorder buffer).
//   [C&C]   Chips and Cheese, "AMD's Zen 4 Part 1" and "Part 2" (2022):
//           L3 ~50 cycles inside the CCD, DRAM ~90-100 ns past it.
//   [EPYC]  AMD EPYC 9254 product page: 24 cores, 2.9/4.15 GHz, 128 MiB
//           L3, AVX-512 (F, VL, BW, DQ, CD, IFMA, VBMI, VBMI2, VNNI,
//           BITALG, VPOPCNTDQ, BF16).

// ---- the core ----
const TZ_MHZ_BASE = 2900;          // [EPYC]
const TZ_MHZ_BOOST = 4150;         // [EPYC]
const TZ_DISPATCH = 6;             // macro-ops dispatched a cycle [AMD 2.1]
const TZ_RETIRE = 8;               // [AMD 2.1]
const TZ_ALUS = 4;                 // integer ALU pipes [AMD 2.10]
const TZ_LOADS = 3;                // loads a cycle (2 at 256 bits and up) [AMD 2.11]
const TZ_STORES = 2;               // stores a cycle [AMD 2.11]
const TZ_BRANCHES = 2;             // branches a cycle [AMD 2.9]
const TZ_ROB = 320;                // reorder buffer entries [AGNER 22]
const TZ_AVX512 = 1;               // AVX-512 F/VL/BW/DQ/IFMA/VBMI2 [EPYC]
const TZ_VEC_BITS = 256;           // datapath width: a zmm op runs as two halves [AMD 2.20]

// ---- caches and memory ----
const TZ_LINE = 64;                // cache line bytes
const TZ_L1D = 32768;              // L1D bytes a core, 8-way [AMD 2.12]
const TZ_L1D_LAT = 4;              // cycles, integer load (5 for FP and complex addressing) [AMD 2.12]
const TZ_L2 = 1048576;             // L2 bytes a core, 8-way [AMD 2.12]
const TZ_L2_LAT = 14;              // [AMD 2.12]
const TZ_L3 = 33554432;            // L3 bytes a CCD (128 MiB in 4 CCDs) [EPYC]
const TZ_L3_LAT = 50;              // cycles inside the CCD [C&C]
const TZ_DRAM_NS = 100;            // ns past L3 [C&C]
const TZ_DRAM_LAT = 290;           // cycles at the base clock (100 ns x 2.9 GHz)

// ---- instruction classes: tl0c/cost.tl ic_dec puts every instruction it
// decodes in one ----
const TZ_K_ALU = 0;      // add sub and or xor cmp test inc dec neg not, mov between registers, setcc, cmov
const TZ_K_LEA = 1;
const TZ_K_SHIFT = 2;    // shl shr sar rol ror bswap
const TZ_K_LOAD = 3;     // mov, movzx, movsx from memory
const TZ_K_STORE = 4;    // mov to memory
const TZ_K_LDOP = 5;     // an ALU op with a memory operand (a load and an op, or read-modify-write)
const TZ_K_JCC = 6;
const TZ_K_JMP = 7;
const TZ_K_CALL = 8;
const TZ_K_RET = 9;
const TZ_K_MUL = 10;     // imul, mul, mulx
const TZ_K_DIV = 11;     // div, idiv
const TZ_K_VEC = 12;     // SSE, VEX and EVEX forms
const TZ_K_SYS = 13;     // syscall
const TZ_K_PUSH = 14;
const TZ_K_POP = 15;
const TZ_K_ICALL = 16;   // call through a register or memory (call2)
const TZ_K_NOP = 17;     // nop, ud2, prefetch
const TZ_K_STR = 18;     // a rep string op (one instruction, rcx steps)
const TZ_K_UNK = 19;     // a byte the decoder does not know (one instruction each)
const TZ_K_SER = 20;     // mfence, lfence, sfence, pause, rdtsc: microcoded or ordering
const TZ_NK = 21;

// Issue cost per class in hundredths of a cycle: the reciprocal throughput
// on the class's pipes (25 = four a cycle) [AMD 2.9-2.11, UOPS ZEN4].
const TZ_C_ALU = 25;     // 4 ALUs
const TZ_C_LEA = 25;     // 2-operand on any ALU (3-operand 1/2)
const TZ_C_SHIFT = 50;   // 2 of the 4 ALUs shift
const TZ_C_LOAD = 33;    // 3 AGUs
const TZ_C_STORE = 50;   // 2 stores a cycle
const TZ_C_LDOP = 58;    // a load (33) and an ALU op (25)
const TZ_C_JCC = 50;     // 2 branches a cycle
const TZ_C_JMP = 50;
const TZ_C_CALL = 50;
const TZ_C_RET = 50;
const TZ_C_MUL = 100;    // one 64-bit multiplier
const TZ_C_DIV = 700;    // DIV r64: 7-12 cycles a divide, not pipelined
const TZ_C_VEC = 50;
const TZ_C_SYS = 7000;   // the user-side cost of the transition, ~70 cycles
const TZ_C_PUSH = 50;    // a store
const TZ_C_POP = 33;     // a load
const TZ_C_ICALL = 50;
const TZ_C_NOP = 17;     // dispatch slot only (6 a cycle)
const TZ_C_STR = 100;    // one step (rcx is not known statically)
const TZ_C_UNK = 100;
// RDTSC's reciprocal throughput, 35 cycles [UOPS ZEN4]; mfence and pause
// are dearer still (60-100 cycles back to back measured on a Zen 4c EPYC
// 8224P under a hypervisor), so this is a floor for the class.
const TZ_C_SER = 3500;

// Latency per class in cycles on the critical path [AMD 2.12, UOPS ZEN4].
const TZ_L_ALU = 1;
const TZ_L_LEA = 1;      // 2 with three operands
const TZ_L_SHIFT = 1;
const TZ_L_LOAD = 4;     // TZ_L1D_LAT
const TZ_L_STORE = 1;    // store-to-load forwarding 5 [AGNER 22]
const TZ_L_LDOP = 5;
const TZ_L_BRANCH = 1;
const TZ_L_CALL = 2;
const TZ_L_MUL = 3;      // IMUL r64,r64; MULX 4
const TZ_L_MULHI = 3;    // MUL r64 (rdx:rax)
const TZ_L_DIV = 18;     // DIV r64: 10-18
const TZ_L_VEC = 3;
const TZ_L_SYS = 70;

// A callee priced by @cost(N, "reason") has no code to decode: its N
// instructions cost TZ_CPI_CC hundredths of a cycle each (an integer stream
// at about 2 instructions a cycle).
const TZ_CPI_CC = 50;

// The issue cost (hundredths of a cycle) of one instruction of class k.
@total fn tz_cost(k: u64) -> u64 {
    if k == TZ_K_ALU { return TZ_C_ALU; }
    if k == TZ_K_LEA { return TZ_C_LEA; }
    if k == TZ_K_SHIFT { return TZ_C_SHIFT; }
    if k == TZ_K_LOAD { return TZ_C_LOAD; }
    if k == TZ_K_STORE { return TZ_C_STORE; }
    if k == TZ_K_LDOP { return TZ_C_LDOP; }
    if k == TZ_K_JCC { return TZ_C_JCC; }
    if k == TZ_K_JMP { return TZ_C_JMP; }
    if k == TZ_K_CALL { return TZ_C_CALL; }
    if k == TZ_K_RET { return TZ_C_RET; }
    if k == TZ_K_MUL { return TZ_C_MUL; }
    if k == TZ_K_DIV { return TZ_C_DIV; }
    if k == TZ_K_VEC { return TZ_C_VEC; }
    if k == TZ_K_SYS { return TZ_C_SYS; }
    if k == TZ_K_PUSH { return TZ_C_PUSH; }
    if k == TZ_K_POP { return TZ_C_POP; }
    if k == TZ_K_ICALL { return TZ_C_ICALL; }
    if k == TZ_K_NOP { return TZ_C_NOP; }
    if k == TZ_K_STR { return TZ_C_STR; }
    if k == TZ_K_SER { return TZ_C_SER; }
    return TZ_C_UNK;
}

// Constant division (gen.tl t0_div_by_mul): a divide by a constant d runs
// as a multiply by its reciprocal (t0_magic_divmod: mul, then up to a
// sub, shr, add and shr, and for a remainder an imul and a sub) when that
// sequence's latency is below DIV's. Its worst case on this machine:
// MUL 3 + 4 ALU/shift steps + IMUL 3 + SUB 1 = 11 cycles against DIV's 18.
@total fn tz_div_by_mul() -> u64 {
    let seq = TZ_L_MULHI + 4 * TZ_L_SHIFT + TZ_L_MUL + TZ_L_ALU;
    return seq < TZ_L_DIV;
}

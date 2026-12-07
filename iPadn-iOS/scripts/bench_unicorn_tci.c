// Interpreter benchmark for the Unicorn TCI build that the Mac PKG bridge ships.
// Two x86-64 guest workloads, both timed with a monotonic clock:
//   loop      one hot translation block run many times (execution-bound)
//   straight  a long block of distinct instructions in a fresh engine each
//             time (translation-bound, closer to starting up a real binary)
// Usage: bench_unicorn_tci <loop-iterations> <straight-repeats>
// Prints one line: loop_ms=<n> straight_ms=<n> rax=<checksum>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unicorn/unicorn.h>

#define BASE 0x1000000ULL
#define DATA 0x1400000ULL
#define SIZE (8 * 1024 * 1024)

static double now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

static uc_engine *open_engine(const uint8_t *code, size_t length) {
    uc_engine *uc = NULL;
    uc_err err = uc_open(UC_ARCH_X86, UC_MODE_64, &uc);
    if (err) { fprintf(stderr, "uc_open: %s\n", uc_strerror(err)); exit(2); }
    if ((err = uc_mem_map(uc, BASE, SIZE, UC_PROT_ALL))) {
        fprintf(stderr, "uc_mem_map: %s\n", uc_strerror(err)); exit(2);
    }
    if ((err = uc_mem_write(uc, BASE, code, length))) {
        fprintf(stderr, "uc_mem_write: %s\n", uc_strerror(err)); exit(2);
    }
    return uc;
}

static void put64(uint8_t *p, uint64_t v) { memcpy(p, &v, 8); }

int main(int argc, char **argv) {
    uint64_t iterations = argc > 1 ? strtoull(argv[1], NULL, 10) : 5000000ULL;
    int repeats = argc > 2 ? atoi(argv[2]) : 20;

    // loop: mov rcx, N; xor eax, eax; mov rsi, DATA
    //   L: add rax, rcx; mov [rsi], rax; mov rdx, [rsi]; add rax, rdx;
    //      imul rax, rax, 3; dec rcx; jnz L
    uint8_t loop[64];
    size_t n = 0;
    loop[n++] = 0x48; loop[n++] = 0xB9; put64(loop + n, iterations); n += 8;
    loop[n++] = 0x31; loop[n++] = 0xC0;
    loop[n++] = 0x48; loop[n++] = 0xBE; put64(loop + n, DATA); n += 8;
    size_t body = n;
    const uint8_t inner[] = {0x48, 0x01, 0xC8, 0x48, 0x89, 0x06, 0x48, 0x8B, 0x16, 0x48, 0x01, 0xD0,
                             0x48, 0x6B, 0xC0, 0x03, 0x48, 0xFF, 0xC9};
    memcpy(loop + n, inner, sizeof inner); n += sizeof inner;
    loop[n++] = 0x75; loop[n] = (uint8_t)(-(int)(n + 1 - body)); n++;
    size_t loop_end = n;

    uc_engine *uc = open_engine(loop, loop_end);
    double t0 = now_ms();
    uc_err err = uc_emu_start(uc, BASE, BASE + loop_end, 0, 0);
    double loop_ms = now_ms() - t0;
    if (err) { fprintf(stderr, "loop: %s\n", uc_strerror(err)); return 3; }
    uint64_t rax = 0;
    uc_reg_read(uc, UC_X86_REG_RAX, &rax);
    uc_close(uc);

    // straight: 40,000 blocks of distinct immediates, each ending in a short
    // forward jump so every block is translated separately.
    const int blocks = 40000;
    size_t cap = (size_t)blocks * 24 + 16;
    uint8_t *code = malloc(cap);
    n = 0;
    code[n++] = 0x31; code[n++] = 0xC0;                        // xor eax, eax
    for (int i = 0; i < blocks; i++) {
        uint32_t imm = 0x9E3779B9u * (uint32_t)(i + 1);
        code[n++] = 0x48; code[n++] = 0x05; memcpy(code + n, &imm, 4); n += 4; // add rax, imm32
        code[n++] = 0x48; code[n++] = 0x31; code[n++] = 0xC2;                // xor rdx, rax
        code[n++] = 0x48; code[n++] = 0xC1; code[n++] = 0xC0; code[n++] = 7; // rol rax, 7
        code[n++] = 0x48; code[n++] = 0x01; code[n++] = 0xD0;                // add rax, rdx
        code[n++] = 0xEB; code[n++] = 0x00;                                  // jmp +0
    }
    size_t straight_end = n;
    double straight_ms = 0;
    for (int r = 0; r < repeats; r++) {
        uc = open_engine(code, straight_end);
        t0 = now_ms();
        err = uc_emu_start(uc, BASE, BASE + straight_end, 0, 0);
        straight_ms += now_ms() - t0;
        if (err) { fprintf(stderr, "straight: %s\n", uc_strerror(err)); return 3; }
        uint64_t value = 0;
        uc_reg_read(uc, UC_X86_REG_RAX, &value);
        rax ^= value;
        uc_close(uc);
    }
    free(code);
    printf("loop_ms=%.1f straight_ms=%.1f rax=%llx\n", loop_ms, straight_ms, (unsigned long long)rax);
    return 0;
}

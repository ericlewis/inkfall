// Only synthetic state changes. This program has no audio or window inputs.
#include <stdint.h>

static void __attribute__((noinline)) display(uint32_t state) {
    __asm__ volatile("mov w8, %w0\n"
                     ".globl _fixtureMeterWrite\n"
                     "_fixtureMeterWrite:\n"
                     "nop\n" :: "r"(state) : "x8");
}
int main(void) {
    const uint32_t changes[] = {1, 0, 0, 1, 1, 0, 1, 0};
    for (unsigned i = 0; i < sizeof(changes)/sizeof(changes[0]); ++i) display(changes[i]);
    return 0;
}

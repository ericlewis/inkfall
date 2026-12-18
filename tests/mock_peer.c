#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

// Match the ARM64 getter's final call with bytes in x2 and length in x3.
// Label the instruction immediately after bl so the expected LR is exact.
extern void mock_receive(void *, void *, const char *, size_t);
extern void mock_call(void *, void *, const char *, size_t);
__asm__(
    ".text\n"
    ".p2align 2\n"
    ".globl _mock_receive\n"
    "_mock_receive:\n"
    "ret\n"
    ".globl _mock_call\n"
    "_mock_call:\n"
    "stp x29, x30, [sp, #-16]!\n"
    "mov x29, sp\n"
    "bl _mock_receive\n"
    ".globl _mock_return\n"
    "_mock_return:\n"
    "ldp x29, x30, [sp], #16\n"
    "ret\n"
);

static void emit(const char *json) {
    mock_call(NULL, NULL, json, strlen(json));
}

static volatile sig_atomic_t requested = 0;

static void request(int signum) {
    requested = signum;
}

int main(int argc, char **argv) {
    signal(SIGUSR1, request);
    signal(SIGUSR2, request);
    puts("READY");
    fflush(stdout);
    while (requested != SIGUSR2) {
        if (requested == SIGUSR1) {
            requested = 0;
            // Optional test packets precede the normal, valid reply.
            for (int i = 1; i < argc; i++) emit(argv[i]);
            // A valid response from a different caller must be filtered out.
            static const char unrelated[] =
                "{\"type\":\"computer.commands\",\"updates\":[{\"command_id\":\"wrong-caller\","
                "\"op\":\"ready\",\"command\":{\"type\":\"computer.ink\",\"tool\":\"text1\","
                "\"text\":\"Unexpected response.\"}}]}";
            mock_receive(NULL, NULL, unrelated, sizeof(unrelated) - 1);
            emit("{\"type\":\"computer.commands\",\"updates\":[{\"command_id\":\"other\",\"op\":\"ready\",\"command\":{\"type\":\"computer.ink\",\"tool\":\"line\",\"text\":\"ignore\"}}]}");
            emit("{\"type\":\"computer.commands\",\"updates\":[{\"command_id\":\"cancel-1\",\"command_type\":\"computer.ink\",\"op\":\"begin\",\"preview\":{\"type\":\"computer.ink\"}}]}");
            emit("{\"type\":\"computer.commands\",\"updates\":[{\"command_id\":\"cancel-1\",\"op\":\"delta\",\"append\":\"Do not speak\"}]}");
            emit("{\"type\":\"computer.commands\",\"updates\":[{\"command_id\":\"cancel-1\",\"op\":\"cancelled\"}]}");
            emit("{\"type\":\"computer.commands\",\"updates\":[{\"command_id\":\"mock-1\",\"command_type\":\"computer.ink\",\"op\":\"begin\",\"preview\":{\"type\":\"computer.ink\"}}]}");
            emit("{\"type\":\"computer.commands\",\"updates\":[{\"command_id\":\"mock-1\",\"op\":\"delta\",\"append\":\"Mock \"}]}");
            emit("{\"type\":\"computer.commands\",\"updates\":[{\"command_id\":\"mock-1\",\"op\":\"delta\",\"append\":\"response.\"}]}");
            emit("{\"type\":\"computer.commands\",\"updates\":[{\"command_id\":\"mock-1\",\"op\":\"ready\",\"command\":{\"type\":\"computer.ink\",\"tool\":\"text1\",\"text\":\"Mock response.\"}}]}");
            emit("{\"type\":\"computer.commands\",\"updates\":[{\"command_id\":\"mock-1\",\"op\":\"ready\",\"command\":{\"type\":\"computer.ink\",\"tool\":\"text1\",\"text\":\"Mock response.\"}}]}");
            puts("DONE");
            fflush(stdout);
        }
        usleep(10000);
    }
    return 0;
}

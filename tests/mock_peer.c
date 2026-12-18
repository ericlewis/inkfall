#include <stdint.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

struct SharedBuffer {
    uint64_t unused[2];
    const char *data;
};

struct CopyOnWriteBuffer {
    struct SharedBuffer *shared;
    uint64_t offset;
    uint64_t size;
    uint8_t is_binary;
};

struct DataBuffer {
    void *isa;
    struct CopyOnWriteBuffer *buffer;
};

__attribute__((noinline, used))
void mock_receive(void *self, void *cmd, void *channel, void *buffer) {
    __asm__ volatile("" : : "r"(self), "r"(cmd), "r"(channel), "r"(buffer) : "memory");
}

static void emit(const char *json) {
    struct SharedBuffer shared = {{0, 0}, json};
    struct CopyOnWriteBuffer cow = {&shared, 0, strlen(json), 0};
    struct DataBuffer object = {0, &cow};
    mock_receive(0, 0, 0, &object);
}

static volatile sig_atomic_t requested = 0;

static void request(int signum) {
    requested = signum;
}

int main(void) {
    signal(SIGUSR1, request);
    signal(SIGUSR2, request);
    puts("READY");
    fflush(stdout);
    while (requested != SIGUSR2) {
        if (requested == SIGUSR1) {
            requested = 0;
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

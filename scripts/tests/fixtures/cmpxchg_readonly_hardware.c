#define _GNU_SOURCE
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

struct result {
    int kind;
    int signal_number;
    int stage;
    uintptr_t fault_address;
    uint32_t accumulator;
    uint32_t memory;
};

static int result_fd = -1;
static volatile sig_atomic_t instruction_stage = 0;

static void segv_handler(int signal_number, siginfo_t *info, void *context) {
    (void)context;
    const struct result result = {
        .kind = 1,
        .signal_number = signal_number,
        .stage = instruction_stage,
        .fault_address = (uintptr_t)info->si_addr,
        .accumulator = 0,
        .memory = 0,
    };
    const ssize_t written = write(result_fd, &result, sizeof(result));
    if (written != (ssize_t)sizeof(result)) _exit(92);
    _exit(128 + signal_number);
}

static int run_case(const char *name, int locked, int read_only,
                    uint32_t initial_accumulator, uint32_t initial_memory,
                    uint32_t source, int expect_fault,
                    uint32_t expected_accumulator, uint32_t expected_memory) {
    const long page_size = sysconf(_SC_PAGESIZE);
    if (page_size <= 0) return 1;
    volatile uint32_t *destination = mmap(NULL, (size_t)page_size,
        PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (destination == MAP_FAILED) return 1;
    *destination = initial_memory;
    if (read_only && mprotect((void *)destination, (size_t)page_size, PROT_READ) != 0) {
        munmap((void *)destination, (size_t)page_size);
        return 1;
    }

    int descriptors[2];
    if (pipe(descriptors) != 0) {
        munmap((void *)destination, (size_t)page_size);
        return 1;
    }
    const pid_t child = fork();
    if (child < 0) {
        close(descriptors[0]);
        close(descriptors[1]);
        munmap((void *)destination, (size_t)page_size);
        return 1;
    }
    if (child == 0) {
        close(descriptors[0]);
        result_fd = descriptors[1];
        struct rlimit core_limit = { 0, 0 };
        (void)setrlimit(RLIMIT_CORE, &core_limit);
        struct sigaction action = { 0 };
        action.sa_sigaction = segv_handler;
        action.sa_flags = SA_SIGINFO;
        sigemptyset(&action.sa_mask);
        if (sigaction(SIGSEGV, &action, NULL) != 0) _exit(90);

        uint32_t accumulator = initial_accumulator;
        const uint32_t source_value = source;
        instruction_stage = 1;
        if (locked) {
            __asm__ volatile("lock cmpxchgl %2, (%1)"
                : "+a"(accumulator) : "r"(destination), "r"(source_value)
                : "memory", "cc");
        } else {
            __asm__ volatile("cmpxchgl %2, (%1)"
                : "+a"(accumulator) : "r"(destination), "r"(source_value)
                : "memory", "cc");
        }
        instruction_stage = 2;

        const struct result result = {
            .kind = 2,
            .signal_number = 0,
            .stage = instruction_stage,
            .fault_address = 0,
            .accumulator = accumulator,
            .memory = *destination,
        };
        if (write(descriptors[1], &result, sizeof(result)) != (ssize_t)sizeof(result))
            _exit(91);
        close(descriptors[1]);
        _exit(0);
    }

    close(descriptors[1]);
    struct result observed = { 0 };
    const ssize_t received = read(descriptors[0], &observed, sizeof(observed));
    close(descriptors[0]);
    int status = 0;
    const pid_t waited = waitpid(child, &status, 0);
    const uintptr_t expected_fault_address = (uintptr_t)destination;
    munmap((void *)destination, (size_t)page_size);
    if (waited != child) return 1;

    if (expect_fault) {
        if (received == (ssize_t)sizeof(observed) && WIFEXITED(status) &&
            WEXITSTATUS(status) == 128 + SIGSEGV && observed.kind == 1 &&
            observed.signal_number == SIGSEGV && observed.stage == 1 &&
            observed.fault_address == expected_fault_address) {
            printf("PASS %s: SIGSEGV at CMPXCHG write cycle\n", name);
            return 0;
        }
        fprintf(stderr, "FAIL %s: expected CMPXCHG SIGSEGV, received=%zd status=%d kind=%d signal=%d stage=%d fault=%p expected=%p\n",
                name, received, status, observed.kind, observed.signal_number,
                observed.stage, (void *)observed.fault_address, (void *)expected_fault_address);
        return 1;
    }

    if (received == (ssize_t)sizeof(observed) && WIFEXITED(status) &&
        WEXITSTATUS(status) == 0 && observed.kind == 2 && observed.stage == 2 &&
        observed.accumulator == expected_accumulator &&
        observed.memory == expected_memory) {
        printf("PASS %s: accumulator=%08x memory=%08x\n",
               name, observed.accumulator, observed.memory);
        return 0;
    }
    fprintf(stderr,
        "FAIL %s: received=%zd status=%d kind=%d accumulator=%08x memory=%08x\n",
        name, received, status, observed.kind, observed.accumulator, observed.memory);
    return 1;
}

int main(void) {
    int failures = 0;
    failures += run_case("unlocked read-only mismatch", 0, 1, 5, 7, 9, 1, 0, 0);
    failures += run_case("locked read-only mismatch", 1, 1, 5, 7, 9, 1, 0, 0);
    failures += run_case("unlocked read-only match", 0, 1, 7, 7, 9, 1, 0, 0);
    failures += run_case("locked read-only match", 1, 1, 7, 7, 9, 1, 0, 0);
    failures += run_case("unlocked writable mismatch", 0, 0, 5, 7, 9, 0, 7, 7);
    failures += run_case("locked writable mismatch", 1, 0, 5, 7, 9, 0, 7, 7);
    failures += run_case("unlocked writable match", 0, 0, 7, 7, 9, 0, 7, 9);
    failures += run_case("locked writable match", 1, 0, 7, 7, 9, 0, 7, 9);
    return failures == 0 ? 0 : 1;
}

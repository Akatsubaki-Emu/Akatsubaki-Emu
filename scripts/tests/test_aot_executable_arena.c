#include "AOTExecutableArena.h"
#include <assert.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#define THREADS 8
#define PER_THREAD 96
#define BLOCK_SIZE 128

typedef struct {
    iSteamAOTExecutableArena *arena;
    size_t offsets[PER_THREAD];
    bool ok;
} Worker;

static void test_gap_reuse_and_alignment(void) {
    iSteamAOTExecutableArena *arena = iSteamAOTExecutableArenaCreate(16384);
    assert(arena != NULL);
    size_t a = SIZE_MAX, b = SIZE_MAX, c = SIZE_MAX, replacement = SIZE_MAX;
    assert(iSteamAOTExecutableArenaAllocate(arena, 513, 256, &a) && a == 0);
    assert(iSteamAOTExecutableArenaAllocate(arena, 1024, 1024, &b) && b == 1024);
    assert(iSteamAOTExecutableArenaAllocate(arena, 257, 128, &c) && c == 640);
    assert(iSteamAOTExecutableArenaFree(arena, b, 1024));
    assert(iSteamAOTExecutableArenaAllocate(arena, 768, 256, &replacement));
    assert(replacement == 1024);
    assert(replacement % 256 == 0);
    assert(iSteamAOTExecutableArenaFree(arena, a, 513));
    assert(iSteamAOTExecutableArenaFree(arena, replacement, 768));
    assert(iSteamAOTExecutableArenaFree(arena, c, 257));
    assert(iSteamAOTExecutableArenaFreeBytes(arena) == 16384);
    size_t full = SIZE_MAX;
    assert(iSteamAOTExecutableArenaAllocate(arena, 16384, 4096, &full) && full == 0);
    assert(iSteamAOTExecutableArenaFree(arena, full, 16384));
    iSteamAOTExecutableArenaDestroy(arena);
}

static void test_invalid_requests_and_exact_release(void) {
    iSteamAOTExecutableArena *arena = iSteamAOTExecutableArenaCreate(4096);
    assert(arena != NULL);
    size_t offset = 0;
    assert(!iSteamAOTExecutableArenaAllocate(NULL, 1, 1, &offset));
    assert(!iSteamAOTExecutableArenaAllocate(arena, 0, 1, &offset));
    assert(!iSteamAOTExecutableArenaAllocate(arena, 1, 0, &offset));
    assert(!iSteamAOTExecutableArenaAllocate(arena, 1, 1, NULL));
    assert(!iSteamAOTExecutableArenaAllocate(arena, 4097, 1, &offset));
    assert(iSteamAOTExecutableArenaAllocate(arena, 1, 1, &offset));
    size_t impossible = 0;
    assert(!iSteamAOTExecutableArenaAllocate(arena, 8, SIZE_MAX, &impossible));
    assert(iSteamAOTExecutableArenaFree(arena, offset, 1));
    assert(!iSteamAOTExecutableArenaFree(arena, 0, 0));

    assert(iSteamAOTExecutableArenaAllocate(arena, 256, 64, &offset));
    assert(!iSteamAOTExecutableArenaFree(arena, offset + 1, 255));
    assert(!iSteamAOTExecutableArenaFree(arena, offset, 255));
    assert(!iSteamAOTExecutableArenaFree(arena, offset, 257));
    assert(iSteamAOTExecutableArenaFree(arena, offset, 256));
    assert(!iSteamAOTExecutableArenaFree(arena, offset, 256));
    assert(iSteamAOTExecutableArenaFreeBytes(arena) == 4096);
    iSteamAOTExecutableArenaDestroy(arena);
}

static void *allocate_worker(void *opaque) {
    Worker *worker = opaque;
    worker->ok = true;
    for (size_t index = 0; index < PER_THREAD; ++index) {
        if (!iSteamAOTExecutableArenaAllocate(worker->arena, BLOCK_SIZE, 64,
                                             &worker->offsets[index])) {
            worker->ok = false;
            break;
        }
    }
    return NULL;
}

static void test_parallel_allocations_are_disjoint(void) {
    iSteamAOTExecutableArena *arena = iSteamAOTExecutableArenaCreate(
        THREADS * PER_THREAD * BLOCK_SIZE);
    assert(arena != NULL);
    Worker workers[THREADS] = {0};
    pthread_t threads[THREADS];
    for (size_t index = 0; index < THREADS; ++index) {
        workers[index].arena = arena;
        assert(pthread_create(&threads[index], NULL, allocate_worker, &workers[index]) == 0);
    }
    for (size_t index = 0; index < THREADS; ++index) {
        assert(pthread_join(threads[index], NULL) == 0);
        assert(workers[index].ok);
    }
    for (size_t left_thread = 0; left_thread < THREADS; ++left_thread) {
        for (size_t left = 0; left < PER_THREAD; ++left) {
            const size_t start = workers[left_thread].offsets[left];
            assert(start % 64 == 0);
            for (size_t right_thread = left_thread; right_thread < THREADS; ++right_thread) {
                const size_t right_begin = right_thread == left_thread ? left + 1 : 0;
                for (size_t right = right_begin; right < PER_THREAD; ++right) {
                    const size_t other = workers[right_thread].offsets[right];
                    assert(start + BLOCK_SIZE <= other || other + BLOCK_SIZE <= start);
                }
            }
        }
    }
    for (size_t thread = 0; thread < THREADS; ++thread)
        for (size_t index = 0; index < PER_THREAD; ++index)
            assert(iSteamAOTExecutableArenaFree(arena, workers[thread].offsets[index], BLOCK_SIZE));
    assert(iSteamAOTExecutableArenaFreeBytes(arena) == THREADS * PER_THREAD * BLOCK_SIZE);
    iSteamAOTExecutableArenaDestroy(arena);
}

static uint32_t next_value(uint32_t *state) {
    *state = *state * 1664525u + 1013904223u;
    return *state;
}

typedef struct { size_t offset; size_t size; bool used; } Slot;

static void test_randomized_allocate_release(void) {
    enum { CAPACITY = 1 << 20, SLOT_COUNT = 128, ITERATIONS = 12000 };
    iSteamAOTExecutableArena *arena = iSteamAOTExecutableArenaCreate(CAPACITY);
    assert(arena != NULL);
    Slot slots[SLOT_COUNT] = {0};
    uint32_t random_state = 0xA17B09C3u;

    for (size_t step = 0; step < ITERATIONS; ++step) {
        Slot *slot = &slots[next_value(&random_state) % SLOT_COUNT];
        if (slot->used) {
            assert(iSteamAOTExecutableArenaFree(arena, slot->offset, slot->size));
            slot->used = false;
        } else {
            const size_t amount = ((next_value(&random_state) % 8u) + 1u) * 1024u;
            const size_t alignment = (size_t)1024u << (next_value(&random_state) % 3u);
            size_t address = SIZE_MAX;
            if (iSteamAOTExecutableArenaAllocate(arena, amount, alignment, &address)) {
                assert(address % alignment == 0);
                for (size_t other = 0; other < SLOT_COUNT; ++other) {
                    if (!slots[other].used) continue;
                    const size_t end = address + amount;
                    const size_t other_end = slots[other].offset + slots[other].size;
                    assert(end <= slots[other].offset || other_end <= address);
                }
                *slot = (Slot){address, amount, true};
            }
        }
    }

    for (size_t index = 0; index < SLOT_COUNT; ++index)
        if (slots[index].used)
            assert(iSteamAOTExecutableArenaFree(arena, slots[index].offset, slots[index].size));
    assert(iSteamAOTExecutableArenaFreeBytes(arena) == CAPACITY);
    iSteamAOTExecutableArenaDestroy(arena);
}

int main(void) {
    test_gap_reuse_and_alignment();
    test_invalid_requests_and_exact_release();
    test_parallel_allocations_are_disjoint();
    test_randomized_allocate_release();
    puts("Kenran Butō executable arena allocator tests passed (independent regression suite)");
    return 0;
}

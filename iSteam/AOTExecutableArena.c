#include "AOTExecutableArena.h"

#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/* Live extents are kept in ascending address order. */
typedef struct {
    size_t start;
    size_t length;
} LiveExtent;

struct iSteamAOTExecutableArena {
    size_t capacity;
    LiveExtent *live;
    size_t live_count;
    size_t live_capacity;
    pthread_mutex_t mutex;
};

static bool rounded_start(size_t value, size_t alignment, size_t *result) {
    if (alignment == 0 || result == NULL) return false;
    const size_t remainder = value % alignment;
    const size_t adjustment = remainder == 0 ? 0 : alignment - remainder;
    if (value > SIZE_MAX - adjustment) return false;
    *result = value + adjustment;
    return true;
}

static bool reserve_extent_slot(iSteamAOTExecutableArena *arena) {
    if (arena->live_count < arena->live_capacity) return true;

    size_t next_capacity = arena->live_capacity == 0 ? 8 : arena->live_capacity;
    if (arena->live_capacity != 0) {
        if (arena->live_capacity > SIZE_MAX / 2) return false;
        next_capacity = arena->live_capacity * 2;
    }
    if (next_capacity > SIZE_MAX / sizeof(*arena->live)) return false;

    void *storage = realloc(arena->live, next_capacity * sizeof(*arena->live));
    if (storage == NULL) return false;
    arena->live = storage;
    arena->live_capacity = next_capacity;
    return true;
}

iSteamAOTExecutableArena *iSteamAOTExecutableArenaCreate(size_t capacity) {
    if (capacity == 0) return NULL;

    iSteamAOTExecutableArena *arena = calloc(1, sizeof(*arena));
    if (arena == NULL) return NULL;
    if (pthread_mutex_init(&arena->mutex, NULL) != 0) {
        free(arena);
        return NULL;
    }
    arena->capacity = capacity;
    return arena;
}

bool iSteamAOTExecutableArenaAllocate(iSteamAOTExecutableArena *arena,
                                      size_t size,
                                      size_t alignment,
                                      size_t *offset) {
    if (arena == NULL || size == 0 || alignment == 0 || offset == NULL) return false;
    if (pthread_mutex_lock(&arena->mutex) != 0) return false;

    size_t candidate = 0;
    size_t insertion = arena->live_count;
    size_t previous_end = 0;
    bool available = false;
    bool state_valid = true;

    for (size_t index = 0; index < arena->live_count; ++index) {
        const LiveExtent current = arena->live[index];
        if (current.start > arena->capacity ||
            current.length > arena->capacity - current.start ||
            (index != 0 && current.start < previous_end)) {
            state_valid = false;
            break;
        }
        if (!rounded_start(candidate, alignment, &candidate)) break;
        if (candidate <= current.start && size <= current.start - candidate) {
            insertion = index;
            available = true;
            break;
        }
        previous_end = current.start + current.length;
        candidate = previous_end;
    }

    if (state_valid && !available &&
        rounded_start(candidate, alignment, &candidate) &&
        candidate <= arena->capacity && size <= arena->capacity - candidate) {
        available = true;
    }

    if (!available || !reserve_extent_slot(arena)) {
        pthread_mutex_unlock(&arena->mutex);
        return false;
    }

    if (insertion < arena->live_count) {
        memmove(&arena->live[insertion + 1], &arena->live[insertion],
                (arena->live_count - insertion) * sizeof(*arena->live));
    }
    arena->live[insertion] = (LiveExtent){ .start = candidate, .length = size };
    arena->live_count++;
    *offset = candidate;
    pthread_mutex_unlock(&arena->mutex);
    return true;
}

bool iSteamAOTExecutableArenaFree(iSteamAOTExecutableArena *arena,
                                  size_t offset,
                                  size_t size) {
    if (arena == NULL || size == 0 || offset > arena->capacity ||
        size > arena->capacity - offset) return false;
    if (pthread_mutex_lock(&arena->mutex) != 0) return false;

    size_t found = arena->live_count;
    for (size_t index = 0; index < arena->live_count; ++index) {
        if (arena->live[index].start == offset && arena->live[index].length == size) {
            found = index;
            break;
        }
    }
    if (found == arena->live_count) {
        pthread_mutex_unlock(&arena->mutex);
        return false;
    }

    if (found + 1 < arena->live_count) {
        memmove(&arena->live[found], &arena->live[found + 1],
                (arena->live_count - found - 1) * sizeof(*arena->live));
    }
    arena->live_count--;
    pthread_mutex_unlock(&arena->mutex);
    return true;
}

size_t iSteamAOTExecutableArenaFreeBytes(iSteamAOTExecutableArena *arena) {
    if (arena == NULL || pthread_mutex_lock(&arena->mutex) != 0) return 0;

    size_t occupied = 0;
    for (size_t index = 0; index < arena->live_count; ++index) {
        const size_t length = arena->live[index].length;
        if (length > arena->capacity - occupied) {
            occupied = arena->capacity;
            break;
        }
        occupied += length;
    }

    const size_t available = arena->capacity - occupied;
    pthread_mutex_unlock(&arena->mutex);
    return available;
}

void iSteamAOTExecutableArenaDestroy(iSteamAOTExecutableArena *arena) {
    if (arena == NULL) return;
    if (pthread_mutex_lock(&arena->mutex) == 0) {
        free(arena->live);
        arena->live = NULL;
        arena->live_count = 0;
        arena->live_capacity = 0;
        pthread_mutex_unlock(&arena->mutex);
    }
    pthread_mutex_destroy(&arena->mutex);
    free(arena);
}

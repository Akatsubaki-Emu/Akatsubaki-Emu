#include "AOTExecutableArena.h"

#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>

typedef struct iSteamAOTExecutableAllocation {
    size_t offset;
    size_t size;
    struct iSteamAOTExecutableAllocation *next;
} iSteamAOTExecutableAllocation;

struct iSteamAOTExecutableArena {
    size_t capacity;
    iSteamAOTExecutableAllocation *allocations;
    pthread_mutex_t lock;
};

static bool align_offset(size_t value, size_t alignment, size_t *aligned) {
    if (alignment == 0 || aligned == NULL) return false;
    const size_t remainder = value % alignment;
    const size_t padding = remainder == 0 ? 0 : alignment - remainder;
    if (value > SIZE_MAX - padding) return false;
    *aligned = value + padding;
    return true;
}

iSteamAOTExecutableArena *iSteamAOTExecutableArenaCreate(size_t capacity) {
    if (capacity == 0) return NULL;

    iSteamAOTExecutableArena *arena = calloc(1, sizeof(*arena));
    if (arena == NULL) return NULL;
    if (pthread_mutex_init(&arena->lock, NULL) != 0) {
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

    iSteamAOTExecutableAllocation *allocation = malloc(sizeof(*allocation));
    if (allocation == NULL) return false;
    if (pthread_mutex_lock(&arena->lock) != 0) {
        free(allocation);
        return false;
    }

    size_t candidate = 0;
    iSteamAOTExecutableAllocation **position = &arena->allocations;
    while (*position != NULL) {
        iSteamAOTExecutableAllocation *occupied = *position;
        size_t alignedCandidate = 0;
        if (!align_offset(candidate, alignment, &alignedCandidate)) {
            pthread_mutex_unlock(&arena->lock);
            free(allocation);
            return false;
        }

        if (alignedCandidate <= occupied->offset &&
            size <= occupied->offset - alignedCandidate) {
            candidate = alignedCandidate;
            break;
        }

        if (occupied->offset > arena->capacity ||
            occupied->size > arena->capacity - occupied->offset) {
            pthread_mutex_unlock(&arena->lock);
            free(allocation);
            return false;
        }
        candidate = occupied->offset + occupied->size;
        position = &occupied->next;
    }

    if (!align_offset(candidate, alignment, &candidate) ||
        candidate > arena->capacity || size > arena->capacity - candidate) {
        pthread_mutex_unlock(&arena->lock);
        free(allocation);
        return false;
    }

    allocation->offset = candidate;
    allocation->size = size;
    allocation->next = *position;
    *position = allocation;
    *offset = candidate;

    pthread_mutex_unlock(&arena->lock);
    return true;
}

bool iSteamAOTExecutableArenaFree(iSteamAOTExecutableArena *arena,
                                  size_t offset,
                                  size_t size) {
    if (arena == NULL || size == 0 || offset > arena->capacity ||
        size > arena->capacity - offset) {
        return false;
    }
    if (pthread_mutex_lock(&arena->lock) != 0) return false;

    iSteamAOTExecutableAllocation **position = &arena->allocations;
    while (*position != NULL &&
           ((*position)->offset != offset || (*position)->size != size)) {
        position = &(*position)->next;
    }
    if (*position == NULL) {
        pthread_mutex_unlock(&arena->lock);
        return false;
    }

    iSteamAOTExecutableAllocation *released = *position;
    *position = released->next;
    free(released);

    pthread_mutex_unlock(&arena->lock);
    return true;
}

size_t iSteamAOTExecutableArenaFreeBytes(iSteamAOTExecutableArena *arena) {
    if (arena == NULL || pthread_mutex_lock(&arena->lock) != 0) return 0;

    size_t occupiedBytes = 0;
    for (iSteamAOTExecutableAllocation *entry = arena->allocations;
         entry != NULL; entry = entry->next) {
        if (entry->size > arena->capacity - occupiedBytes) {
            occupiedBytes = arena->capacity;
            break;
        }
        occupiedBytes += entry->size;
    }

    const size_t available = arena->capacity - occupiedBytes;
    pthread_mutex_unlock(&arena->lock);
    return available;
}

void iSteamAOTExecutableArenaDestroy(iSteamAOTExecutableArena *arena) {
    if (arena == NULL) return;

    iSteamAOTExecutableAllocation *entry = arena->allocations;
    while (entry != NULL) {
        iSteamAOTExecutableAllocation *next = entry->next;
        free(entry);
        entry = next;
    }

    pthread_mutex_destroy(&arena->lock);
    free(arena);
}

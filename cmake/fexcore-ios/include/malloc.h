#pragma once

#include <malloc/malloc.h>
#include <stddef.h>

static inline size_t malloc_usable_size(void* pointer) {
  return malloc_size(pointer);
}

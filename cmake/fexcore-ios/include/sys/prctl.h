#pragma once

#include <errno.h>
#include <pthread.h>
#include <stdarg.h>

#ifndef PR_SET_NAME
#define PR_SET_NAME 15
#endif

static inline int prctl(int option, ...) {
  if (option == PR_SET_NAME) {
    va_list arguments;
    va_start(arguments, option);
    const char* name = va_arg(arguments, const char*);
    va_end(arguments);
    return pthread_setname_np(name);
  }

  errno = ENOTSUP;
  return -1;
}

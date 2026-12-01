// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
#include "p3/Support/LargeStack.h"

#include <cstddef>

#ifdef _WIN32
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#else
#include <csignal>
#include <pthread.h>
#endif

namespace {

// Address space reserved, not memory: for MaxTreeDepth levels in the
// self-hosted compiler's code generator (up to 84 KB a level, measured on
// Linux ARM64).
constexpr std::size_t StackSize = std::size_t(512) << 20;

struct Call {
  void (*Fn)(void *);
  void *Arg;
};

#ifdef _WIN32
DWORD WINAPI start(LPVOID P) {
  Call *C = static_cast<Call *>(P);
  C->Fn(C->Arg);
  return 0;
}
#else
void *start(void *P) {
  Call *C = static_cast<Call *>(P);
  C->Fn(C->Arg);
  return nullptr;
}
#endif

} // namespace

extern "C" void p3_run_on_large_stack(void (*Fn)(void *), void *Arg) {
  Call C = {Fn, Arg};
#ifdef _WIN32
  // (Without the flag the size would be committed at once.)
  if (HANDLE T = CreateThread(nullptr, StackSize, start, &C,
                              STACK_SIZE_PARAM_IS_A_RESERVATION, nullptr)) {
    WaitForSingleObject(T, INFINITE);
    CloseHandle(T);
    return;
  }
#else
  pthread_attr_t Attr;
  if (pthread_attr_init(&Attr) == 0) {
    pthread_t T;
    bool Started = pthread_attr_setstacksize(&Attr, StackSize) == 0 &&
                   pthread_create(&T, &Attr, start, &C) == 0;
    pthread_attr_destroy(&Attr);
    if (Started) {
      // This thread only waits. SIGALRM is how llvm::sys::ExecuteAndWait
      // ends a program that runs too long: it is sent to the process, and
      // must reach the thread that is waiting for the program, not this
      // one. (Blocked only here: T already has its own mask.)
      sigset_t Alarm, Before;
      sigemptyset(&Alarm);
      sigaddset(&Alarm, SIGALRM);
      pthread_sigmask(SIG_BLOCK, &Alarm, &Before);
      pthread_join(T, nullptr);
      pthread_sigmask(SIG_SETMASK, &Before, nullptr);
      return;
    }
  }
#endif
  Fn(Arg);
}

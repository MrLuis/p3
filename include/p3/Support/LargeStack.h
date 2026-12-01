// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- LargeStack.h - Run the compiler on a large stack -----------*- C++ -*-===//
//
// Both compilers walk programs recursively, one or more frames for each
// level of nesting. They accept MaxTreeDepth levels (and report "nesting
// too deep" beyond that), and run on a stack that holds them: the usual
// 8 MB holds a few thousand levels in the C++ p3, and in the self-hosted
// one, whose code generator's frames are large, only a few hundred.
//
// (In the library p3LatePasses, which both link however they are built.)
//
//===----------------------------------------------------------------------===//
#ifndef P3_SUPPORT_LARGESTACK_H
#define P3_SUPPORT_LARGESTACK_H

extern "C" {
/// Calls Fn(Arg) on a new thread with a large stack and waits for it. Only
/// the part of the stack that is used takes memory. If there is no such
/// thread to be had (a limit on virtual memory, say), calls it here.
void p3_run_on_large_stack(void (*Fn)(void *), void *Arg);
}

#endif // P3_SUPPORT_LARGESTACK_H

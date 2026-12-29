// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- RunJobs.h - Run child processes in parallel --------------*- C++ -*-===//
#ifndef P3_SUPPORT_RUNJOBS_H
#define P3_SUPPORT_RUNJOBS_H

extern "C" {
/// See src/support/RunJobs.cpp.
int p3_run_jobs(const char *const *Args, int Count);
int p3_run_to_files(const char *const *Args, int Count, int Jobs,
                    int *Status);
int p3_process_id();
int p3_replace_file(const char *From, const char *To);
/// Removes directory Path (if there is one) and what is in it.
void p3_remove_tree(const char *Path);
}

#endif // P3_SUPPORT_RUNJOBS_H

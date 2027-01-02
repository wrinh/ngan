// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 ngan contributors

// Synchronous fork/join for independent MoonBit pitch jobs. Never share
// scratch or reference counts between jobs. The caller owns the
// job array and cannot resume until every callback has returned.
#include <moonbit.h>
#include <moonbit_runtime.h>
#include <stdlib.h>

#if defined(_WIN32)
#include <windows.h>
#elif defined(__unix__) || defined(__APPLE__)
#include <pthread.h>
#include <unistd.h>
#endif

enum { MAX_WORKERS = 16 };

int32_t ngan_pitch_workers(void) {
  // The optional cycle collector has process-global mutable state.
#if MOONBIT_TRIAL_DELETION
  return 1;
#else
#if defined(_WIN32)
  SYSTEM_INFO info;
  GetSystemInfo(&info);
  long cpus = info.dwNumberOfProcessors;
#elif defined(_SC_NPROCESSORS_ONLN)
  long cpus = sysconf(_SC_NPROCESSORS_ONLN);
#else
  long cpus = 1;
#endif
  const char *s = getenv("NGAN_THREADS");
  char *end;
  long limit = s ? strtol(s, &end, 10) : 0;
  if (s && *end) limit = 0;
  if (limit < 1) limit = 8;
  if (limit > MAX_WORKERS) limit = MAX_WORKERS;
  return cpus < 1 ? 1 : (int32_t)(cpus < limit ? cpus : limit);
#endif
}

typedef struct {
  void (*run)(void *);
  void *job;
#if defined(_WIN32)
  PTP_WORK work;
#elif defined(__unix__) || defined(__APPLE__)
  pthread_t thread;
  int started;
#endif
} PitchTask;

#if defined(_WIN32)
static void CALLBACK pitch_entry(PTP_CALLBACK_INSTANCE instance, void *ctx, PTP_WORK work) {
  (void)instance;
  (void)work;
  PitchTask *task = ctx;
  task->run(task->job);
}
#elif defined(__unix__) || defined(__APPLE__)
static void *pitch_entry(void *ctx) {
  PitchTask *task = ctx;
  task->run(task->job);
  return NULL;
}
#endif

void ngan_pitch_run(void **jobs, void (*run)(void *)) {
  PitchTask tasks[MAX_WORKERS];
  int n = Moonbit_array_length(jobs);
  if (n < 1 || n > MAX_WORKERS) abort();
  for (int i = 1; i < n; ++i) {
    // FuncRef borrows the block. Its owning array stays live until join.
    tasks[i].job = jobs[i];
    tasks[i].run = run;
#if defined(_WIN32)
    tasks[i].work = CreateThreadpoolWork(pitch_entry, &tasks[i], NULL);
    if (tasks[i].work) {
      SubmitThreadpoolWork(tasks[i].work);
      continue;
    }
#elif defined(__unix__) || defined(__APPLE__)
    tasks[i].started = pthread_create(&tasks[i].thread, NULL, pitch_entry, &tasks[i]) == 0;
    if (tasks[i].started) continue;
#endif
    run(jobs[i]);
  }
  run(jobs[0]);
  for (int i = 1; i < n; ++i) {
#if defined(_WIN32)
    if (tasks[i].work) {
      WaitForThreadpoolWorkCallbacks(tasks[i].work, FALSE);
      CloseThreadpoolWork(tasks[i].work);
    }
#elif defined(__unix__) || defined(__APPLE__)
    if (tasks[i].started && pthread_join(tasks[i].thread, NULL) != 0) abort();
#endif
  }
}

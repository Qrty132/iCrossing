/* pc_prof.c - slow-phase profiler: logs any wrapped call over a threshold.
 * Threshold set via PC_PROF_MS env var (default 50 ms). */
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#ifdef PC_IOS
#include <stdint.h>
#include <mach/mach_time.h>
#endif
#include "pc_prof.h"

static long long g_thresh_us = -1;

static void prof_init(void) {
    const char* env = getenv("PC_PROF_MS");
    long ms = 50;
    if (env && *env) {
        ms = strtol(env, NULL, 10);
        if (ms <= 0) ms = 50;
    }
    g_thresh_us = (long long)ms * 1000;
}

unsigned long long pc_prof_now_us(void) {
#ifdef _WIN32
    /* coarse fallback; instrumentation targets the Linux device build */
    return (unsigned long long)clock() * 1000000ull / CLOCKS_PER_SEC;
#elif defined(PC_IOS)
    /* iOS 6 has no clock_gettime(); mach_absolute_time() is the monotonic
     * clock. Ticks -> us: ticks * numer / denom = ns, then / 1000. */
    static mach_timebase_info_data_t tb = {0, 0};
    if (tb.denom == 0) mach_timebase_info(&tb);
    return (unsigned long long)mach_absolute_time() * tb.numer /
           ((unsigned long long)tb.denom * 1000ull);
#else
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (unsigned long long)ts.tv_sec * 1000000ull + (unsigned long long)(ts.tv_nsec / 1000);
#endif
}

void pc_prof_report(const char* tag, int id, unsigned long long t0_us) {
    unsigned long long dt;
    if (g_thresh_us < 0) prof_init();
    dt = pc_prof_now_us() - t0_us;
    if ((long long)dt >= g_thresh_us) {
        printf("[PROF] %s(0x%X): %llu.%03llums\n", tag, (unsigned)id,
               dt / 1000, dt % 1000);
        fflush(stdout);
    }
}

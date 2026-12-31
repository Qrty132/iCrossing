/* sdl_shim.m - SDL2 shim for iOS 6 armv7: init/error, timing, threads,
 * window/display stubs.
 *
 * Input/events live in sdl_shim_input.m, audio in sdl_shim_audio.m.
 * GL context/swap (SDL_GL_*) and SDL_ShowMessageBox are NOT provided here;
 * they belong to the EAGL/UIKit layer.
 *
 * Built without ARC.
 */
#ifdef PC_IOS

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <unistd.h>

#include "SDL.h"

int SDL_SetError(const char* fmt, ...);

/* ------------------------------------------------------------------------
 * Init / error
 * ---------------------------------------------------------------------- */
/* Single shared buffer: errors are diagnostic-only, so a rare cross-thread
 * overwrite is acceptable. */
static char s_error[256] = "";

int SDL_SetError(const char* fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(s_error, sizeof(s_error), fmt, ap);
    va_end(ap);
    return -1;
}

const char* SDL_GetError(void) {
    return s_error;
}

void SDL_SetMainReady(void) {}

int SDL_Init(Uint32 flags) {
    (void)flags;
    return 0;
}

void SDL_Quit(void) {}

/* ------------------------------------------------------------------------
 * Timing (mach_absolute_time)
 * ---------------------------------------------------------------------- */
static mach_timebase_info_data_t s_timebase;
static uint64_t                  s_ticks_base;
static pthread_once_t            s_time_once = PTHREAD_ONCE_INIT;

static void pc_ios_time_init(void) {
    mach_timebase_info(&s_timebase);
    if (s_timebase.denom == 0) { s_timebase.numer = 1; s_timebase.denom = 1; }
    s_ticks_base = mach_absolute_time();
}

Uint64 SDL_GetPerformanceCounter(void) {
    return mach_absolute_time();
}

Uint64 SDL_GetPerformanceFrequency(void) {
    pthread_once(&s_time_once, pc_ios_time_init);
    /* counter ticks/sec = 1e9 * denom / numer */
    return ((Uint64)1000000000ULL * s_timebase.denom) / s_timebase.numer;
}

Uint32 SDL_GetTicks(void) {
    pthread_once(&s_time_once, pc_ios_time_init);
    uint64_t elapsed = mach_absolute_time() - s_ticks_base;
    uint64_t ns = elapsed * s_timebase.numer / s_timebase.denom;
    return (Uint32)(ns / 1000000ULL);
}

void SDL_Delay(Uint32 ms) {
    /* usleep() is only guaranteed for < 1,000,000 us; sleep in chunks. */
    while (ms > 0) {
        Uint32 chunk = ms > 500 ? 500 : ms;
        usleep(chunk * 1000u);
        ms -= chunk;
    }
}

/* ------------------------------------------------------------------------
 * Threads (pthread)
 * ---------------------------------------------------------------------- */
#define PC_IOS_THREAD_STACK_SIZE  (2u * 1024u * 1024u)  /* secondary-thread default is 512 KB */

struct SDL_Thread {
    pthread_t          handle;
    SDL_ThreadFunction fn;
    void*              data;
    int                status;
    char               name[32];
};

static void* pc_ios_thread_main(void* arg) {
    SDL_Thread* t = (SDL_Thread*)arg;
    @autoreleasepool {
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 30200
        /* pthread_setname_np() first appeared in iOS 3.2; no-op on 3.1.3. */
        if (t->name[0]) {
            pthread_setname_np(t->name);
        }
#endif
        t->status = t->fn(t->data);
    }
    return NULL;
}

SDL_Thread* SDL_CreateThread(SDL_ThreadFunction fn, const char* name, void* data) {
    if (!fn) {
        SDL_SetError("SDL_CreateThread: NULL function");
        return NULL;
    }
    SDL_Thread* t = (SDL_Thread*)calloc(1, sizeof(*t));
    if (!t) {
        SDL_SetError("Out of memory");
        return NULL;
    }
    t->fn   = fn;
    t->data = data;
    if (name) {
        strncpy(t->name, name, sizeof(t->name) - 1);
    }

    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setstacksize(&attr, PC_IOS_THREAD_STACK_SIZE);
    int rc = pthread_create(&t->handle, &attr, pc_ios_thread_main, t);
    pthread_attr_destroy(&attr);
    if (rc != 0) {
        SDL_SetError("pthread_create failed (%d)", rc);
        free(t);
        return NULL;
    }
    return t;
}

void SDL_WaitThread(SDL_Thread* thread, int* status) {
    if (!thread) return;
    pthread_join(thread->handle, NULL);
    if (status) *status = thread->status;
    free(thread);
}

/* ------------------------------------------------------------------------
 * Mutexes (pthread_mutex_t). SDL mutexes are recursive, so use a recursive
 * pthread mutex.
 * ---------------------------------------------------------------------- */
struct SDL_mutex {
    pthread_mutex_t handle;
};

SDL_mutex* SDL_CreateMutex(void) {
    SDL_mutex* m = (SDL_mutex*)calloc(1, sizeof(*m));
    if (!m) {
        SDL_SetError("Out of memory");
        return NULL;
    }
    pthread_mutexattr_t attr;
    pthread_mutexattr_init(&attr);
    pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_RECURSIVE);
    int rc = pthread_mutex_init(&m->handle, &attr);
    pthread_mutexattr_destroy(&attr);
    if (rc != 0) {
        SDL_SetError("pthread_mutex_init failed (%d)", rc);
        free(m);
        return NULL;
    }
    return m;
}

void SDL_DestroyMutex(SDL_mutex* mutex) {
    if (!mutex) return;
    pthread_mutex_destroy(&mutex->handle);
    free(mutex);
}

int SDL_LockMutex(SDL_mutex* mutex) {
    if (!mutex) return -1;
    return pthread_mutex_lock(&mutex->handle) == 0 ? 0 : -1;
}

int SDL_UnlockMutex(SDL_mutex* mutex) {
    if (!mutex) return -1;
    return pthread_mutex_unlock(&mutex->handle) == 0 ? 0 : -1;
}

/* ------------------------------------------------------------------------
 * Display / window stubs
 *
 * iOS has exactly one always-fullscreen window; size is reported in points
 * (like SDL's UIKit backend), landscape orientation.
 * ---------------------------------------------------------------------- */
static void pc_ios_screen_size(int* w, int* h) {
    int sw = 480, sh = 320;
    @autoreleasepool {
        CGRect b = [[UIScreen mainScreen] bounds];
        int a = (int)b.size.width, c = (int)b.size.height;
        if (a > 0 && c > 0) {
            sw = a > c ? a : c;
            sh = a > c ? c : a;
        }
    }
    *w = sw;
    *h = sh;
}

const char* SDL_GetCurrentVideoDriver(void) {
    return "uikit";
}

int SDL_GetCurrentDisplayMode(int displayIndex, SDL_DisplayMode* mode) {
    if (displayIndex != 0 || !mode) {
        return SDL_SetError("Invalid display index");
    }
    memset(mode, 0, sizeof(*mode));
    pc_ios_screen_size(&mode->w, &mode->h);
    mode->refresh_rate = 60;
    return 0;
}

struct SDL_Window {
    int    w, h;
    Uint32 flags;
    char   title[128];
};

SDL_Window* SDL_CreateWindow(const char* title, int x, int y, int w, int h, Uint32 flags) {
    (void)x; (void)y; (void)w; (void)h;
    SDL_Window* win = (SDL_Window*)calloc(1, sizeof(*win));
    if (!win) {
        SDL_SetError("Out of memory");
        return NULL;
    }
    pc_ios_screen_size(&win->w, &win->h);
    win->flags = flags | SDL_WINDOW_SHOWN | SDL_WINDOW_FULLSCREEN;
    if (title) strncpy(win->title, title, sizeof(win->title) - 1);
    return win;
}

void SDL_DestroyWindow(SDL_Window* window) {
    free(window);
}

void SDL_SetWindowTitle(SDL_Window* window, const char* title) {
    (void)window; (void)title;
}

void SDL_SetWindowSize(SDL_Window* window, int w, int h) {
    (void)window; (void)w; (void)h;
}

void SDL_SetWindowPosition(SDL_Window* window, int x, int y) {
    (void)window; (void)x; (void)y;
}

void SDL_GetWindowSize(SDL_Window* window, int* w, int* h) {
    int sw, sh;
    if (window) { sw = window->w; sh = window->h; }
    else        { pc_ios_screen_size(&sw, &sh); }
    if (w) *w = sw;
    if (h) *h = sh;
}

Uint32 SDL_GetWindowFlags(SDL_Window* window) {
    return window ? window->flags : 0;
}

int SDL_SetWindowFullscreen(SDL_Window* window, Uint32 flags) {
    (void)window; (void)flags;
    return 0; /* always fullscreen */
}

#endif /* PC_IOS */

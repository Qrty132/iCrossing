/* SDL.h - minimal SDL2 API surface for the iOS 6 armv7 port.
 *
 * iOS builds do not link SDL2. This header declares ONLY the types, enums,
 * macros and prototypes that pc/src and pc/include reference, with values and
 * struct layouts matching SDL 2.0.x so the shared code compiles unchanged.
 * The functions are NOT implemented here; they must be provided by the iOS
 * backend (UIKit/EAGL/AudioQueue/etc.) or the callers must be guarded/ported.
 *
 * Included from pc_platform.h when PC_IOS is defined.
 */
#ifndef PC_IOS_SDL_H
#define PC_IOS_SDL_H

#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <stdlib.h>
#include <strings.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ------------------------------------------------------------------------
 * Basic types (normally from SDL_stdinc.h)
 * ---------------------------------------------------------------------- */
typedef int8_t   Sint8;
typedef uint8_t  Uint8;
typedef int16_t  Sint16;
typedef uint16_t Uint16;
typedef int32_t  Sint32;
typedef uint32_t Uint32;
typedef int64_t  Sint64;
typedef uint64_t Uint64;

typedef enum { SDL_FALSE = 0, SDL_TRUE = 1 } SDL_bool;

/* Libc wrappers that SDL provides as macros/functions */
#define SDL_memcpy       memcpy
#define SDL_getenv       getenv
#define SDL_strcasecmp   strcasecmp
#define SDL_strncasecmp  strncasecmp

/* Keyboard scancodes: SDL_Scancode, SDL_SCANCODE_*, SDL_NUM_SCANCODES */
#include "SDL_scancode.h"

/* ------------------------------------------------------------------------
 * Opaque handles
 * ---------------------------------------------------------------------- */
typedef struct SDL_Window SDL_Window;
typedef void* SDL_GLContext;
typedef struct _SDL_GameController SDL_GameController;
typedef struct _SDL_Joystick SDL_Joystick;
typedef struct SDL_Thread SDL_Thread;
typedef Uint32 SDL_AudioDeviceID;

/* ------------------------------------------------------------------------
 * Init / error / timing
 * ---------------------------------------------------------------------- */
#define SDL_INIT_TIMER           0x00000001u
#define SDL_INIT_AUDIO           0x00000010u
#define SDL_INIT_VIDEO           0x00000020u
#define SDL_INIT_GAMECONTROLLER  0x00002000u

void        SDL_SetMainReady(void);
int         SDL_Init(Uint32 flags);
void        SDL_Quit(void);
const char* SDL_GetError(void);

Uint32 SDL_GetTicks(void);
Uint64 SDL_GetPerformanceCounter(void);
Uint64 SDL_GetPerformanceFrequency(void);
void   SDL_Delay(Uint32 ms);

/* ------------------------------------------------------------------------
 * Atomics / memory barriers / threads
 * ---------------------------------------------------------------------- */
typedef struct { int value; } SDL_atomic_t;

static inline int SDL_AtomicGet(SDL_atomic_t* a) {
    return __atomic_load_n(&a->value, __ATOMIC_SEQ_CST);
}
static inline int SDL_AtomicSet(SDL_atomic_t* a, int v) {
    return __atomic_exchange_n(&a->value, v, __ATOMIC_SEQ_CST);
}
#define SDL_MemoryBarrierRelease()  __atomic_thread_fence(__ATOMIC_RELEASE)
#define SDL_MemoryBarrierAcquire()  __atomic_thread_fence(__ATOMIC_ACQUIRE)

/* Mutex: backed by pthread_mutex_t in sdl_shim.m (recursive, like SDL's). */
typedef struct SDL_mutex SDL_mutex;
SDL_mutex* SDL_CreateMutex(void);
void       SDL_DestroyMutex(SDL_mutex* mutex);
int        SDL_LockMutex(SDL_mutex* mutex);    /* 0 on success */
int        SDL_UnlockMutex(SDL_mutex* mutex);  /* 0 on success */

typedef int (*SDL_ThreadFunction)(void* data);
SDL_Thread* SDL_CreateThread(SDL_ThreadFunction fn, const char* name, void* data);
void        SDL_WaitThread(SDL_Thread* thread, int* status);

/* ------------------------------------------------------------------------
 * Video / window / GL
 * ---------------------------------------------------------------------- */
typedef enum {
    SDL_WINDOW_FULLSCREEN         = 0x00000001,
    SDL_WINDOW_OPENGL             = 0x00000002,
    SDL_WINDOW_SHOWN              = 0x00000004,
    SDL_WINDOW_RESIZABLE          = 0x00000020,
    SDL_WINDOW_FULLSCREEN_DESKTOP = (SDL_WINDOW_FULLSCREEN | 0x00001000)
} SDL_WindowFlags;

#define SDL_WINDOWPOS_CENTERED  0x2FFF0000u

typedef struct {
    Uint32 format;
    int    w;
    int    h;
    int    refresh_rate;
    void*  driverdata;
} SDL_DisplayMode;

typedef enum {
    SDL_GL_RED_SIZE, SDL_GL_GREEN_SIZE, SDL_GL_BLUE_SIZE, SDL_GL_ALPHA_SIZE,
    SDL_GL_BUFFER_SIZE, SDL_GL_DOUBLEBUFFER, SDL_GL_DEPTH_SIZE,
    SDL_GL_STENCIL_SIZE,
    SDL_GL_ACCUM_RED_SIZE, SDL_GL_ACCUM_GREEN_SIZE, SDL_GL_ACCUM_BLUE_SIZE,
    SDL_GL_ACCUM_ALPHA_SIZE,
    SDL_GL_STEREO,
    SDL_GL_MULTISAMPLEBUFFERS, SDL_GL_MULTISAMPLESAMPLES,
    SDL_GL_ACCELERATED_VISUAL, SDL_GL_RETAINED_BACKING,
    SDL_GL_CONTEXT_MAJOR_VERSION, SDL_GL_CONTEXT_MINOR_VERSION,
    SDL_GL_CONTEXT_EGL, SDL_GL_CONTEXT_FLAGS, SDL_GL_CONTEXT_PROFILE_MASK
} SDL_GLattr;

typedef enum {
    SDL_GL_CONTEXT_PROFILE_CORE          = 0x0001,
    SDL_GL_CONTEXT_PROFILE_COMPATIBILITY = 0x0002,
    SDL_GL_CONTEXT_PROFILE_ES            = 0x0004
} SDL_GLprofile;

const char* SDL_GetCurrentVideoDriver(void);
int         SDL_GetCurrentDisplayMode(int displayIndex, SDL_DisplayMode* mode);

SDL_Window* SDL_CreateWindow(const char* title, int x, int y, int w, int h, Uint32 flags);
void        SDL_DestroyWindow(SDL_Window* window);
void        SDL_SetWindowTitle(SDL_Window* window, const char* title);
void        SDL_SetWindowSize(SDL_Window* window, int w, int h);
void        SDL_SetWindowPosition(SDL_Window* window, int x, int y);
void        SDL_GetWindowSize(SDL_Window* window, int* w, int* h);
Uint32      SDL_GetWindowFlags(SDL_Window* window);
int         SDL_SetWindowFullscreen(SDL_Window* window, Uint32 flags);

int           SDL_GL_SetAttribute(SDL_GLattr attr, int value);
SDL_GLContext SDL_GL_CreateContext(SDL_Window* window);
void          SDL_GL_DeleteContext(SDL_GLContext context);
void*         SDL_GL_GetProcAddress(const char* proc);
int           SDL_GL_SetSwapInterval(int interval);
void          SDL_GL_GetDrawableSize(SDL_Window* window, int* w, int* h);
void          SDL_GL_SwapWindow(SDL_Window* window);

/* ------------------------------------------------------------------------
 * Message box
 * ---------------------------------------------------------------------- */
typedef enum {
    SDL_MESSAGEBOX_INFORMATION = 0x00000040
} SDL_MessageBoxFlags;

typedef enum {
    SDL_MESSAGEBOX_BUTTON_RETURNKEY_DEFAULT = 0x00000001,
    SDL_MESSAGEBOX_BUTTON_ESCAPEKEY_DEFAULT = 0x00000002
} SDL_MessageBoxButtonFlags;

typedef struct {
    Uint32      flags;
    int         buttonid;
    const char* text;
} SDL_MessageBoxButtonData;

/* Colour scheme is never used (callers pass NULL); kept opaque. */
typedef struct SDL_MessageBoxColorScheme SDL_MessageBoxColorScheme;

typedef struct {
    Uint32                           flags;
    SDL_Window*                      window;
    const char*                      title;
    const char*                      message;
    int                              numbuttons;
    const SDL_MessageBoxButtonData*  buttons;
    const SDL_MessageBoxColorScheme* colorScheme;
} SDL_MessageBoxData;

int SDL_ShowMessageBox(const SDL_MessageBoxData* messageboxdata, int* buttonid);

/* ------------------------------------------------------------------------
 * Keyboard / mouse
 * ---------------------------------------------------------------------- */
typedef Sint32 SDL_Keycode;

#define SDLK_SCANCODE_MASK            (1 << 30)
#define SDL_SCANCODE_TO_KEYCODE(X)    ((X) | SDLK_SCANCODE_MASK)

enum {
    SDLK_RETURN    = '\r',
    SDLK_ESCAPE    = '\x1B',
    SDLK_BACKSPACE = '\b',
    SDLK_TAB       = '\t',
    SDLK_F3        = SDL_SCANCODE_TO_KEYCODE(SDL_SCANCODE_F3),
    SDLK_RIGHT     = SDL_SCANCODE_TO_KEYCODE(SDL_SCANCODE_RIGHT),
    SDLK_LEFT      = SDL_SCANCODE_TO_KEYCODE(SDL_SCANCODE_LEFT),
    SDLK_DOWN      = SDL_SCANCODE_TO_KEYCODE(SDL_SCANCODE_DOWN),
    SDLK_UP        = SDL_SCANCODE_TO_KEYCODE(SDL_SCANCODE_UP),
    SDLK_KP_ENTER  = SDL_SCANCODE_TO_KEYCODE(SDL_SCANCODE_KP_ENTER)
};

#define SDL_BUTTON(X)       (1 << ((X) - 1))
#define SDL_BUTTON_LEFT     1
#define SDL_BUTTON_MIDDLE   2
#define SDL_BUTTON_RIGHT    3

const Uint8* SDL_GetKeyboardState(int* numkeys);
Uint32       SDL_GetMouseState(int* x, int* y);
const char*  SDL_GetScancodeName(SDL_Scancode scancode);
SDL_Scancode SDL_GetScancodeFromName(const char* name);
void         SDL_StartTextInput(void);
void         SDL_StopTextInput(void);

/* ------------------------------------------------------------------------
 * Events
 * ---------------------------------------------------------------------- */
typedef enum {
    SDL_QUIT                 = 0x100,
    SDL_WINDOWEVENT          = 0x200,
    SDL_KEYDOWN              = 0x300,
    SDL_TEXTINPUT            = 0x303,
    SDL_JOYBUTTONDOWN        = 0x603,
    SDL_JOYDEVICEADDED       = 0x605,
    SDL_CONTROLLERBUTTONDOWN = 0x650
} SDL_EventType;

#define SDL_WINDOWEVENT_SIZE_CHANGED  6

typedef struct {
    SDL_Scancode scancode;
    SDL_Keycode  sym;
    Uint16       mod;
    Uint32       unused;
} SDL_Keysym;

typedef struct {
    Uint32     type;
    Uint32     timestamp;
    Uint32     windowID;
    Uint8      state;
    Uint8      repeat;
    Uint8      padding2;
    Uint8      padding3;
    SDL_Keysym keysym;
} SDL_KeyboardEvent;

#define SDL_TEXTINPUTEVENT_TEXT_SIZE  32
typedef struct {
    Uint32 type;
    Uint32 timestamp;
    Uint32 windowID;
    char   text[SDL_TEXTINPUTEVENT_TEXT_SIZE];
} SDL_TextInputEvent;

typedef struct {
    Uint32 type;
    Uint32 timestamp;
    Uint32 windowID;
    Uint8  event;
    Uint8  padding1;
    Uint8  padding2;
    Uint8  padding3;
    Sint32 data1;
    Sint32 data2;
} SDL_WindowEvent;

typedef struct {
    Uint32 type;
    Uint32 timestamp;
    Sint32 which;
} SDL_JoyDeviceEvent;

typedef struct {
    Uint32 type;
    Uint32 timestamp;
    Sint32 which;
    Uint8  button;
    Uint8  state;
    Uint8  padding1;
    Uint8  padding2;
} SDL_ControllerButtonEvent;

typedef union SDL_Event {
    Uint32                    type;
    SDL_WindowEvent           window;
    SDL_KeyboardEvent         key;
    SDL_TextInputEvent        text;
    SDL_JoyDeviceEvent        jdevice;
    SDL_ControllerButtonEvent cbutton;
    Uint8                     padding[56];
} SDL_Event;

void SDL_PumpEvents(void);
int  SDL_PollEvent(SDL_Event* event);

/* ------------------------------------------------------------------------
 * Joystick / game controller
 * ---------------------------------------------------------------------- */
typedef enum {
    SDL_CONTROLLER_BINDTYPE_NONE = 0,
    SDL_CONTROLLER_BINDTYPE_BUTTON,
    SDL_CONTROLLER_BINDTYPE_AXIS,
    SDL_CONTROLLER_BINDTYPE_HAT
} SDL_GameControllerBindType;

typedef struct {
    SDL_GameControllerBindType bindType;
    union {
        int button;
        int axis;
        struct { int hat; int hat_mask; } hat;
    } value;
} SDL_GameControllerButtonBind;

typedef enum {
    SDL_CONTROLLER_AXIS_INVALID = -1,
    SDL_CONTROLLER_AXIS_LEFTX,
    SDL_CONTROLLER_AXIS_LEFTY,
    SDL_CONTROLLER_AXIS_RIGHTX,
    SDL_CONTROLLER_AXIS_RIGHTY,
    SDL_CONTROLLER_AXIS_TRIGGERLEFT,
    SDL_CONTROLLER_AXIS_TRIGGERRIGHT,
    SDL_CONTROLLER_AXIS_MAX
} SDL_GameControllerAxis;

typedef enum {
    SDL_CONTROLLER_BUTTON_INVALID = -1,
    SDL_CONTROLLER_BUTTON_A,
    SDL_CONTROLLER_BUTTON_B,
    SDL_CONTROLLER_BUTTON_X,
    SDL_CONTROLLER_BUTTON_Y,
    SDL_CONTROLLER_BUTTON_BACK,
    SDL_CONTROLLER_BUTTON_GUIDE,
    SDL_CONTROLLER_BUTTON_START,
    SDL_CONTROLLER_BUTTON_LEFTSTICK,
    SDL_CONTROLLER_BUTTON_RIGHTSTICK,
    SDL_CONTROLLER_BUTTON_LEFTSHOULDER,
    SDL_CONTROLLER_BUTTON_RIGHTSHOULDER,
    SDL_CONTROLLER_BUTTON_DPAD_UP,
    SDL_CONTROLLER_BUTTON_DPAD_DOWN,
    SDL_CONTROLLER_BUTTON_DPAD_LEFT,
    SDL_CONTROLLER_BUTTON_DPAD_RIGHT,
    SDL_CONTROLLER_BUTTON_MISC1,
    SDL_CONTROLLER_BUTTON_PADDLE1,
    SDL_CONTROLLER_BUTTON_PADDLE2,
    SDL_CONTROLLER_BUTTON_PADDLE3,
    SDL_CONTROLLER_BUTTON_PADDLE4,
    SDL_CONTROLLER_BUTTON_TOUCHPAD,
    SDL_CONTROLLER_BUTTON_MAX
} SDL_GameControllerButton;

int           SDL_NumJoysticks(void);
SDL_Joystick* SDL_JoystickOpen(int device_index);
int           SDL_JoystickNumAxes(SDL_Joystick* joystick);

SDL_bool            SDL_IsGameController(int joystick_index);
SDL_GameController* SDL_GameControllerOpen(int joystick_index);
void                SDL_GameControllerClose(SDL_GameController* gamecontroller);
SDL_bool            SDL_GameControllerGetAttached(SDL_GameController* gamecontroller);
const char*         SDL_GameControllerName(SDL_GameController* gamecontroller);
SDL_Joystick*       SDL_GameControllerGetJoystick(SDL_GameController* gamecontroller);
Uint8               SDL_GameControllerGetButton(SDL_GameController* gamecontroller,
                                                SDL_GameControllerButton button);
Sint16              SDL_GameControllerGetAxis(SDL_GameController* gamecontroller,
                                              SDL_GameControllerAxis axis);
SDL_GameControllerButtonBind SDL_GameControllerGetBindForAxis(SDL_GameController* gamecontroller,
                                                              SDL_GameControllerAxis axis);
const char*              SDL_GameControllerGetStringForButton(SDL_GameControllerButton button);
SDL_GameControllerButton SDL_GameControllerGetButtonFromString(const char* str);
int                      SDL_GameControllerRumble(SDL_GameController* gamecontroller,
                                                  Uint16 low_frequency_rumble,
                                                  Uint16 high_frequency_rumble,
                                                  Uint32 duration_ms);

/* ------------------------------------------------------------------------
 * Audio
 * ---------------------------------------------------------------------- */
typedef Uint16 SDL_AudioFormat;
#define AUDIO_S16LSB  0x8010
#define AUDIO_S16SYS  AUDIO_S16LSB   /* armv7 iOS is little-endian */

typedef void (*SDL_AudioCallback)(void* userdata, Uint8* stream, int len);

typedef struct {
    int               freq;
    SDL_AudioFormat   format;
    Uint8             channels;
    Uint8             silence;
    Uint16            samples;
    Uint16            padding;
    Uint32            size;
    SDL_AudioCallback callback;
    void*             userdata;
} SDL_AudioSpec;

SDL_AudioDeviceID SDL_OpenAudioDevice(const char* device, int iscapture,
                                      const SDL_AudioSpec* desired,
                                      SDL_AudioSpec* obtained,
                                      int allowed_changes);
void SDL_PauseAudioDevice(SDL_AudioDeviceID dev, int pause_on);
void SDL_CloseAudioDevice(SDL_AudioDeviceID dev);

#ifdef __cplusplus
}
#endif

#endif /* PC_IOS_SDL_H */

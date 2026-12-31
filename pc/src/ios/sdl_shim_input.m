/* sdl_shim_input.m - SDL2 shim for iOS 6 armv7: event queue, keyboard state,
 * mouse state, text-input flags, joystick / game controller stubs.
 *
 * The UIKit layer (touch overlay, hardware keyboard, etc.) feeds this module
 * through the pc_ios_* functions below; the shared game code consumes it via
 * the normal SDL_PollEvent / SDL_GetKeyboardState API.
 *
 * No game controller is ever reported: SDL_NumJoysticks() == 0 and every
 * SDL_GameController* / SDL_Joystick* call returns its "none attached" value.
 *
 * Built without ARC.
 */
#ifdef PC_IOS

#import <Foundation/Foundation.h>
#include <pthread.h>
#include <stdio.h>

#include "SDL.h"

/* ------------------------------------------------------------------------
 * Producer API (called from the UIKit layer; thread-safe)
 * ---------------------------------------------------------------------- */
int  pc_ios_push_event(const SDL_Event* event);
void pc_ios_set_key(SDL_Scancode scancode, int down);  /* updates keys[] + queues SDL_KEYDOWN/UP-style event */
void pc_ios_set_mouse(int x, int y, Uint32 buttons);
int  pc_ios_text_input_active(void);

/* ------------------------------------------------------------------------
 * Ring-buffer event queue
 * ---------------------------------------------------------------------- */
#define PC_IOS_EVENT_QUEUE_SIZE  256   /* power of two */

static SDL_Event       s_queue[PC_IOS_EVENT_QUEUE_SIZE];
static unsigned        s_q_head = 0;   /* next slot to read  */
static unsigned        s_q_tail = 0;   /* next slot to write */
static pthread_mutex_t s_q_lock = PTHREAD_MUTEX_INITIALIZER;

int pc_ios_push_event(const SDL_Event* event) {
    int ok = 0;
    if (!event) return 0;
    pthread_mutex_lock(&s_q_lock);
    if (((s_q_tail + 1) & (PC_IOS_EVENT_QUEUE_SIZE - 1)) != s_q_head) {
        s_queue[s_q_tail] = *event;
        s_q_tail = (s_q_tail + 1) & (PC_IOS_EVENT_QUEUE_SIZE - 1);
        ok = 1;
    }   /* else: queue full, drop newest */
    pthread_mutex_unlock(&s_q_lock);
    return ok;
}

void SDL_PumpEvents(void) {
    /* Nothing to pump: UIKit callbacks push into the queue directly. */
}

int SDL_PollEvent(SDL_Event* event) {
    int have = 0;
    SDL_PumpEvents();
    pthread_mutex_lock(&s_q_lock);
    if (s_q_head != s_q_tail) {
        if (event) *event = s_queue[s_q_head];
        s_q_head = (s_q_head + 1) & (PC_IOS_EVENT_QUEUE_SIZE - 1);
        have = 1;
    }
    pthread_mutex_unlock(&s_q_lock);
    return have;
}

/* ------------------------------------------------------------------------
 * Keyboard / mouse state
 * ---------------------------------------------------------------------- */
static Uint8  s_keys[SDL_NUM_SCANCODES];
static int    s_mouse_x = 0, s_mouse_y = 0;
static Uint32 s_mouse_buttons = 0;
static int    s_text_input = 0;

const Uint8* SDL_GetKeyboardState(int* numkeys) {
    if (numkeys) *numkeys = SDL_NUM_SCANCODES;
    return s_keys;
}

void pc_ios_set_key(SDL_Scancode scancode, int down) {
    SDL_Event ev;
    if ((int)scancode <= 0 || (int)scancode >= SDL_NUM_SCANCODES) return;
    s_keys[scancode] = down ? 1 : 0;

    memset(&ev, 0, sizeof(ev));
    ev.type = SDL_KEYDOWN;               /* only SDL_KEYDOWN is declared in SDL.h */
    ev.key.timestamp = SDL_GetTicks();
    ev.key.state = down ? 1 : 0;
    ev.key.keysym.scancode = scancode;
    if (down) pc_ios_push_event(&ev);    /* key-up is visible through keys[] only */
}

void pc_ios_set_mouse(int x, int y, Uint32 buttons) {
    s_mouse_x = x;
    s_mouse_y = y;
    s_mouse_buttons = buttons;
}

Uint32 SDL_GetMouseState(int* x, int* y) {
    if (x) *x = s_mouse_x;
    if (y) *y = s_mouse_y;
    return s_mouse_buttons;
}

void SDL_StartTextInput(void) { s_text_input = 1; }
void SDL_StopTextInput(void)  { s_text_input = 0; }
int  pc_ios_text_input_active(void) { return s_text_input; }

/* ------------------------------------------------------------------------
 * Scancode names (compact: letters, digits, common keys)
 * ---------------------------------------------------------------------- */
const char* SDL_GetScancodeName(SDL_Scancode scancode) {
    static const char* const letters[26] = {
        "A","B","C","D","E","F","G","H","I","J","K","L","M",
        "N","O","P","Q","R","S","T","U","V","W","X","Y","Z"
    };
    static const char* const digits[10] = {
        "1","2","3","4","5","6","7","8","9","0"
    };
    int sc = (int)scancode;
    if (sc >= SDL_SCANCODE_A && sc <= SDL_SCANCODE_Z)       return letters[sc - SDL_SCANCODE_A];
    if (sc >= SDL_SCANCODE_1 && sc <= SDL_SCANCODE_0)       return digits[sc - SDL_SCANCODE_1];
    switch (scancode) {
        case SDL_SCANCODE_RETURN:    return "Return";
        case SDL_SCANCODE_ESCAPE:    return "Escape";
        case SDL_SCANCODE_BACKSPACE: return "Backspace";
        case SDL_SCANCODE_TAB:       return "Tab";
        case SDL_SCANCODE_SPACE:     return "Space";
        case SDL_SCANCODE_RIGHT:     return "Right";
        case SDL_SCANCODE_LEFT:      return "Left";
        case SDL_SCANCODE_DOWN:      return "Down";
        case SDL_SCANCODE_UP:        return "Up";
        case SDL_SCANCODE_LSHIFT:    return "Left Shift";
        case SDL_SCANCODE_RSHIFT:    return "Right Shift";
        case SDL_SCANCODE_LCTRL:     return "Left Ctrl";
        case SDL_SCANCODE_RCTRL:     return "Right Ctrl";
        default:                     return "";
    }
}

SDL_Scancode SDL_GetScancodeFromName(const char* name) {
    int i;
    if (!name || !*name) return SDL_SCANCODE_UNKNOWN;
    for (i = 1; i < SDL_NUM_SCANCODES; i++) {
        const char* n = SDL_GetScancodeName((SDL_Scancode)i);
        if (*n && strcasecmp(n, name) == 0) return (SDL_Scancode)i;
    }
    return SDL_SCANCODE_UNKNOWN;
}

/* ------------------------------------------------------------------------
 * Joystick / game controller stubs: nothing is ever attached.
 * ---------------------------------------------------------------------- */
int SDL_NumJoysticks(void) { return 0; }

SDL_Joystick* SDL_JoystickOpen(int device_index) {
    (void)device_index;
    return NULL;
}

int SDL_JoystickNumAxes(SDL_Joystick* joystick) {
    (void)joystick;
    return 0;
}

SDL_bool SDL_IsGameController(int joystick_index) {
    (void)joystick_index;
    return SDL_FALSE;
}

SDL_GameController* SDL_GameControllerOpen(int joystick_index) {
    (void)joystick_index;
    return NULL;
}

void SDL_GameControllerClose(SDL_GameController* gamecontroller) {
    (void)gamecontroller;
}

SDL_bool SDL_GameControllerGetAttached(SDL_GameController* gamecontroller) {
    (void)gamecontroller;
    return SDL_FALSE;
}

const char* SDL_GameControllerName(SDL_GameController* gamecontroller) {
    (void)gamecontroller;
    return NULL;
}

SDL_Joystick* SDL_GameControllerGetJoystick(SDL_GameController* gamecontroller) {
    (void)gamecontroller;
    return NULL;
}

Uint8 SDL_GameControllerGetButton(SDL_GameController* gamecontroller,
                                  SDL_GameControllerButton button) {
    (void)gamecontroller; (void)button;
    return 0;
}

Sint16 SDL_GameControllerGetAxis(SDL_GameController* gamecontroller,
                                 SDL_GameControllerAxis axis) {
    (void)gamecontroller; (void)axis;
    return 0;
}

SDL_GameControllerButtonBind SDL_GameControllerGetBindForAxis(SDL_GameController* gamecontroller,
                                                              SDL_GameControllerAxis axis) {
    SDL_GameControllerButtonBind bind;
    (void)gamecontroller; (void)axis;
    memset(&bind, 0, sizeof(bind));
    bind.bindType = SDL_CONTROLLER_BINDTYPE_NONE;
    return bind;
}

/* Names match SDL2's SDL_GameControllerGetStringForButton() so saved
 * keybinding INI files stay compatible with the desktop port. */
static const char* const s_button_names[SDL_CONTROLLER_BUTTON_MAX] = {
    "a", "b", "x", "y", "back", "guide", "start", "leftstick", "rightstick",
    "leftshoulder", "rightshoulder", "dpup", "dpdown", "dpleft", "dpright",
    "misc1", "paddle1", "paddle2", "paddle3", "paddle4", "touchpad"
};

const char* SDL_GameControllerGetStringForButton(SDL_GameControllerButton button) {
    if (button < 0 || button >= SDL_CONTROLLER_BUTTON_MAX) return NULL;
    return s_button_names[button];
}

SDL_GameControllerButton SDL_GameControllerGetButtonFromString(const char* str) {
    int i;
    if (!str) return SDL_CONTROLLER_BUTTON_INVALID;
    for (i = 0; i < SDL_CONTROLLER_BUTTON_MAX; i++) {
        if (strcasecmp(str, s_button_names[i]) == 0) return (SDL_GameControllerButton)i;
    }
    return SDL_CONTROLLER_BUTTON_INVALID;
}

int SDL_GameControllerRumble(SDL_GameController* gamecontroller,
                             Uint16 low_frequency_rumble,
                             Uint16 high_frequency_rumble,
                             Uint32 duration_ms) {
    (void)gamecontroller; (void)low_frequency_rumble;
    (void)high_frequency_rumble; (void)duration_ms;
    return -1;
}

#endif /* PC_IOS */

/* pc_ios_touch.h - minimal on-screen touch controls for the iOS 6 port.
 *
 * PCTouchOverlayView is a transparent, multi-touch UIView placed above the GL
 * view. It draws a translucent virtual analog joystick (bottom-left, mapped to
 * W/A/S/D) plus translucent buttons (A/B/X/Y, Start, Z/L/R) and turns touches
 * into pc_ios_set_key() calls (see sdl_shim_input.m), using the default
 * scancodes from pc_keybindings.c.
 *
 * Built without ARC.
 */
#ifndef PC_IOS_TOUCH_H
#define PC_IOS_TOUCH_H

#ifdef PC_IOS

#import <UIKit/UIKit.h>

#define PC_TOUCH_CONTROL_COUNT 12   /* must equal PCT_COUNT in pc_ios_touch.m */

@interface PCTouchOverlayView : UIView {
    CGRect   _rect[PC_TOUCH_CONTROL_COUNT];   /* draw/hit rect of each button (joystick slots unused) */
    CGPoint  _stickCenter;                    /* joystick ring center */
    CGPoint  _stickKnob;                      /* thumb knob center (clamped to the ring) */
    UITouch* _stickTouch;                     /* touch driving the joystick (not retained) */
    int      _state[PC_TOUCH_CONTROL_COUNT];  /* 1 = currently pressed */
}

/* Releases every key that is currently held down by the overlay. */
- (void)releaseAllKeys;

/* Re-reads g_pc_settings.touch_scale and re-lays out / redraws the controls
 * (releases held keys first). Main thread only. */
- (void)updateTouchScale;

@end

#endif /* PC_IOS */

#endif /* PC_IOS_TOUCH_H */

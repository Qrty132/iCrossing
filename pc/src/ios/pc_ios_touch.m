/* pc_ios_touch.m - minimal on-screen touch controls for the iOS 6 port.
 *
 * One transparent UIView draws every control in a single drawRect: pass
 * (CoreGraphics / UIBezierPath, no subviews, no images) and is only redrawn
 * when a button changes state, which keeps it cheap on the iPad 2 (SGX 543).
 *
 * Input model: on every touch event the full pressed-state is recomputed from
 * all touches that are still down, then diffed against the previous state and
 * pc_ios_set_key() is called for each change. This makes dragging a thumb
 * between buttons, and multi-touch, work naturally.
 *
 * Joystick: a circular translucent virtual analog stick at the bottom-left
 * (outer ring + inner thumb knob). A touch that begins inside the stick zone
 * owns the stick until it ends/cancels; the knob follows the finger, clamped
 * to the ring radius, and snaps back to the center on release/cancel. The
 * knob offset is mapped to W/A/S/D (8-way) with a small deadzone.
 *
 * Key mapping = the defaults in pc_keybindings.c:
 *   Joystick -> main stick (W/A/S/D)   A=Space  B=LShift  X=X  Y=Y
 *   Start=Return  Z=Z  L=Q  R=E
 * The joystick drives the main stick (not the GameCube D-pad keys I/J/K/L)
 * because that is what walks the player and moves menu cursors.
 *
 * Built without ARC (manual retain/release), like the other iOS files.
 */
#ifdef PC_IOS

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include <string.h>

#include "SDL.h"
#include "pc_ios_touch.h"

/* Implemented by sdl_shim_input.m */
void pc_ios_set_key(SDL_Scancode scancode, int down);

enum {
    PCT_UP, PCT_DOWN, PCT_LEFT, PCT_RIGHT,
    PCT_A, PCT_B, PCT_X, PCT_Y,
    PCT_START, PCT_Z, PCT_L, PCT_R,
    PCT_COUNT
};

typedef char pct_count_matches_header[(PCT_COUNT == PC_TOUCH_CONTROL_COUNT) ? 1 : -1];

#define PCT_FIRST_BUTTON  PCT_A     /* PCT_UP..PCT_RIGHT are the joystick's W/S/A/D outputs */

static const SDL_Scancode s_scancodes[PCT_COUNT] = {
    SDL_SCANCODE_W, SDL_SCANCODE_S, SDL_SCANCODE_A, SDL_SCANCODE_D,
    SDL_SCANCODE_SPACE, SDL_SCANCODE_LSHIFT, SDL_SCANCODE_X, SDL_SCANCODE_Y,
    SDL_SCANCODE_RETURN, SDL_SCANCODE_Z, SDL_SCANCODE_Q, SDL_SCANCODE_E
};

static NSString* const s_labels[PCT_COUNT] = {
    nil, nil, nil, nil,            /* D-pad arms draw arrows instead */
    @"A", @"B", @"X", @"Y",
    @"START", @"Z", @"L", @"R"
};

#define PCT_STICK_RADIUS     72.0f  /* outer ring radius; knob is clamped to this */
#define PCT_KNOB_RADIUS      30.0f  /* inner thumb knob radius */
#define PCT_STICK_ZONE       104.0f /* a touch beginning within this radius grabs the stick */
#define PCT_STICK_DEADZONE   0.20f  /* fraction of ring radius with no output */
#define PCT_STICK_AXIS_THR   0.38f  /* |component of unit vector| to count as a direction */
#define PCT_FACE_RADIUS      38.0f
#define PCT_HIT_SLOP       8.0f

@interface PCTouchOverlayView (Private)
- (void)relayout;
- (void)updateStickFromTouches:(NSSet*)touches;
- (void)computeWanted:(int*)want fromTouches:(NSSet*)touches;
- (void)applyTouches:(NSSet*)touches;
- (CGRect)stickDirtyRect;
@end

@implementation PCTouchOverlayView

- (id)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        self.multipleTouchEnabled = YES;
        self.userInteractionEnabled = YES;
        self.clearsContextBeforeDrawing = YES;
        self.contentMode = UIViewContentModeRedraw;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        memset(_state, 0, sizeof(_state));
        memset(_rect, 0, sizeof(_rect));
        _stickTouch = nil;
        [self relayout];
    }
    return self;
}

- (void)dealloc {
    [self releaseAllKeys];
    [super dealloc];
}

/* ---- layout ---------------------------------------------------------- */

- (void)relayout {
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    CGFloat m = 28.0f;

    /* Virtual joystick: bottom-left circle. PCT_UP..PCT_RIGHT have no rects;
     * they are only W/S/A/D output slots driven by the knob offset. */
    _stickCenter = CGPointMake(m + PCT_STICK_RADIUS + 10.0f, h - m - PCT_STICK_RADIUS);
    if (!_stickTouch) _stickKnob = _stickCenter;

    /* Face buttons: bottom-right diamond (A right, B bottom, X top, Y left) */
    CGFloat r  = PCT_FACE_RADIUS;
    CGFloat fo = 68.0f;
    CGPoint f  = CGPointMake(w - m - fo - r, h - m - fo - r);
    _rect[PCT_A] = CGRectMake(f.x + fo - r, f.y - r,      r * 2, r * 2);
    _rect[PCT_B] = CGRectMake(f.x - r,      f.y + fo - r, r * 2, r * 2);
    _rect[PCT_X] = CGRectMake(f.x - r,      f.y - fo - r, r * 2, r * 2);
    _rect[PCT_Y] = CGRectMake(f.x - fo - r, f.y - r,      r * 2, r * 2);

    /* Start: bottom-center pill */
    CGFloat pw = 104.0f, ph = 40.0f;
    _rect[PCT_START] = CGRectMake((w - pw) * 0.5f, h - m - ph, pw, ph);

    /* Shoulders: top corners (L left, R right, Z just inside R) */
    CGFloat sw = 84.0f, sh = 40.0f, t = 20.0f;
    _rect[PCT_L] = CGRectMake(m, t, sw, sh);
    _rect[PCT_R] = CGRectMake(w - m - sw, t, sw, sh);
    _rect[PCT_Z] = CGRectMake(w - m - sw * 2 - 14.0f, t, sw, sh);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self relayout];
    [self setNeedsDisplay];
}

/* ---- hit testing / state --------------------------------------------- */

static BOOL pct_is_round(int i) {
    return i >= PCT_A && i <= PCT_Y;
}

/* Square covering the whole joystick (ring + stroke), for partial redraws. */
- (CGRect)stickDirtyRect {
    CGFloat e = PCT_STICK_RADIUS + 4.0f;
    return CGRectMake(_stickCenter.x - e, _stickCenter.y - e, e * 2.0f, e * 2.0f);
}

/* Moves the knob to follow _stickTouch (clamped to the ring) and snaps it back
 * to the center once that touch is gone. A new touch starting inside the stick
 * zone grabs the stick if it is free. Returns via _stickKnob / _stickTouch. */
- (void)updateStickFromTouches:(NSSet*)touches {
    /* Release if our touch ended/cancelled or vanished from the event. */
    if (_stickTouch) {
        BOOL alive = NO;
        for (UITouch* t in touches) {
            if (t == _stickTouch) {
                UITouchPhase ph = t.phase;
                alive = (ph != UITouchPhaseEnded && ph != UITouchPhaseCancelled);
                break;
            }
        }
        if (!alive) _stickTouch = nil;
    }

    /* Grab: only a touch that just began inside the stick zone. */
    if (!_stickTouch) {
        for (UITouch* t in touches) {
            if (t.phase != UITouchPhaseBegan) continue;
            CGPoint p = [t locationInView:self];
            CGFloat dx = p.x - _stickCenter.x, dy = p.y - _stickCenter.y;
            if (dx * dx + dy * dy <= PCT_STICK_ZONE * PCT_STICK_ZONE) {
                _stickTouch = t;
                break;
            }
        }
    }

    CGPoint knob = _stickCenter;
    if (_stickTouch) {
        CGPoint p = [_stickTouch locationInView:self];
        CGFloat dx = p.x - _stickCenter.x, dy = p.y - _stickCenter.y;
        CGFloat len = sqrtf(dx * dx + dy * dy);
        if (len > PCT_STICK_RADIUS) {
            dx *= PCT_STICK_RADIUS / len;
            dy *= PCT_STICK_RADIUS / len;
        }
        knob = CGPointMake(_stickCenter.x + dx, _stickCenter.y + dy);
    }
    if (knob.x != _stickKnob.x || knob.y != _stickKnob.y) {
        _stickKnob = knob;
        [self setNeedsDisplayInRect:[self stickDirtyRect]];
    }
}

- (void)computeWanted:(int*)want fromTouches:(NSSet*)touches {
    memset(want, 0, sizeof(int) * PCT_COUNT);

    /* Joystick: knob offset -> W/A/S/D (8-way, small deadzone) */
    {
        CGFloat dx = _stickKnob.x - _stickCenter.x;
        CGFloat dy = _stickKnob.y - _stickCenter.y;
        CGFloat len = sqrtf(dx * dx + dy * dy);
        if (_stickTouch && len >= PCT_STICK_DEADZONE * PCT_STICK_RADIUS) {
            CGFloat nx = dx / len, ny = dy / len;
            if (ny < -PCT_STICK_AXIS_THR) want[PCT_UP]    = 1;   /* W */
            if (ny >  PCT_STICK_AXIS_THR) want[PCT_DOWN]  = 1;   /* S */
            if (nx < -PCT_STICK_AXIS_THR) want[PCT_LEFT]  = 1;   /* A */
            if (nx >  PCT_STICK_AXIS_THR) want[PCT_RIGHT] = 1;   /* D */
        }
    }

    for (UITouch* t in touches) {
        UITouchPhase ph = t.phase;
        if (ph == UITouchPhaseEnded || ph == UITouchPhaseCancelled) continue;
        if (t == _stickTouch) continue;   /* the joystick finger never presses buttons */
        CGPoint p = [t locationInView:self];

        for (int i = PCT_FIRST_BUTTON; i < PCT_COUNT; i++) {
            if (pct_is_round(i)) {
                CGFloat cx = CGRectGetMidX(_rect[i]) - p.x;
                CGFloat cy = CGRectGetMidY(_rect[i]) - p.y;
                CGFloat rr = PCT_FACE_RADIUS + PCT_HIT_SLOP;
                if (cx * cx + cy * cy <= rr * rr) want[i] = 1;
            } else if (CGRectContainsPoint(CGRectInset(_rect[i], -PCT_HIT_SLOP, -PCT_HIT_SLOP), p)) {
                want[i] = 1;
            }
        }
    }
}

- (void)applyTouches:(NSSet*)touches {
    int want[PCT_COUNT];
    BOOL changed = NO;
    [self updateStickFromTouches:touches];
    [self computeWanted:want fromTouches:touches];
    for (int i = 0; i < PCT_COUNT; i++) {
        if (want[i] != _state[i]) {
            _state[i] = want[i];
            pc_ios_set_key(s_scancodes[i], want[i]);
            changed = YES;
        }
    }
    if (changed) [self setNeedsDisplay];
}

- (void)releaseAllKeys {
    BOOL changed = NO;
    /* Joystick: drop the touch and snap the knob back to the center. */
    _stickTouch = nil;
    if (_stickKnob.x != _stickCenter.x || _stickKnob.y != _stickCenter.y) {
        _stickKnob = _stickCenter;
        changed = YES;
    }
    for (int i = 0; i < PCT_COUNT; i++) {
        if (_state[i]) {
            _state[i] = 0;
            pc_ios_set_key(s_scancodes[i], 0);
            changed = YES;
        }
    }
    if (changed) [self setNeedsDisplay];
}

- (void)touchesBegan:(NSSet*)touches withEvent:(UIEvent*)event {
    (void)touches;
    [self applyTouches:[event allTouches]];
}

- (void)touchesMoved:(NSSet*)touches withEvent:(UIEvent*)event {
    (void)touches;
    [self applyTouches:[event allTouches]];
}

- (void)touchesEnded:(NSSet*)touches withEvent:(UIEvent*)event {
    (void)touches;
    [self applyTouches:[event allTouches]];
}

- (void)touchesCancelled:(NSSet*)touches withEvent:(UIEvent*)event {
    (void)touches;
    (void)event;
    /* Cancel (system gesture / interruption): drop everything. */
    [self releaseAllKeys];
}

/* ---- drawing --------------------------------------------------------- */

- (void)drawRect:(CGRect)dirty {
    (void)dirty;
    CGContextRef g = UIGraphicsGetCurrentContext();
    if (!g) return;

    UIFont* font  = [UIFont boldSystemFontOfSize:20.0f];
    UIFont* small = [UIFont boldSystemFontOfSize:14.0f];
    CGContextSetLineWidth(g, 2.0f);

    /* Joystick: translucent outer ring + inner thumb knob */
    {
        CGRect ring = CGRectMake(_stickCenter.x - PCT_STICK_RADIUS, _stickCenter.y - PCT_STICK_RADIUS,
                                 PCT_STICK_RADIUS * 2.0f, PCT_STICK_RADIUS * 2.0f);
        UIBezierPath* rp = [UIBezierPath bezierPathWithOvalInRect:ring];
        [[UIColor colorWithWhite:1.0f alpha:0.12f] setFill];
        [[UIColor colorWithWhite:1.0f alpha:0.50f] setStroke];
        [rp fill];
        [rp stroke];

        CGRect knob = CGRectMake(_stickKnob.x - PCT_KNOB_RADIUS, _stickKnob.y - PCT_KNOB_RADIUS,
                                 PCT_KNOB_RADIUS * 2.0f, PCT_KNOB_RADIUS * 2.0f);
        UIBezierPath* kp = [UIBezierPath bezierPathWithOvalInRect:knob];
        [[UIColor colorWithWhite:1.0f alpha:(_stickTouch ? 0.55f : 0.30f)] setFill];
        [[UIColor colorWithWhite:1.0f alpha:0.70f] setStroke];
        [kp fill];
        [kp stroke];
    }

    for (int i = PCT_FIRST_BUTTON; i < PCT_COUNT; i++) {
        CGRect r = _rect[i];
        CGFloat fillA = _state[i] ? 0.55f : 0.20f;
        UIBezierPath* path;
        if (pct_is_round(i)) {
            path = [UIBezierPath bezierPathWithOvalInRect:r];
        } else {
            path = [UIBezierPath bezierPathWithRoundedRect:r cornerRadius:r.size.height * 0.5f];
        }
        [[UIColor colorWithWhite:1.0f alpha:fillA] setFill];
        [[UIColor colorWithWhite:1.0f alpha:0.55f] setStroke];
        [path fill];
        [path stroke];

        [[UIColor colorWithWhite:1.0f alpha:0.85f] setFill];
        UIFont* f = (i == PCT_START) ? small : font;
        CGRect tr = r;
        tr.origin.y += (r.size.height - f.lineHeight) * 0.5f;
        tr.size.height = f.lineHeight;
        [s_labels[i] drawInRect:tr
                       withFont:f
                  lineBreakMode:UILineBreakModeClip
                      alignment:UITextAlignmentCenter];
    }
}

@end

#endif /* PC_IOS */


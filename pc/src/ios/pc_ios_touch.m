/* pc_ios_touch.m - minimal on-screen touch controls for the iOS 6 port.
 *
 * One transparent UIView draws every control in a single drawRect: pass
 * (pure CoreGraphics paths, no subviews, no images) and is only redrawn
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
 * Layout (every size scales with the screen, see -relayout):
 *   left column   : D-pad stacked above the main stick (bottom-left)
 *   right column  : C-stick stacked above the A/B/X/Y diamond (bottom-right)
 *   top corners   : L (left), Z + R (right)      bottom center: Start pill
 * The middle of the screen is left free for the game view.
 *
 * Key mapping = the defaults in pc_keybindings.c:
 *   Joystick -> main stick (W/A/S/D)   A=Space  B=LShift  X=X  Y=Y
 *   Start=Return  Z=Z  L=Q  R=E
 *   D-pad    -> I (up)  K (down)  J (left)  L (right)
 *   C-stick  -> Up / Down / Left / Right arrow keys
 * The joystick drives the main stick (not the GameCube D-pad keys I/J/K/L)
 * because that is what walks the player and moves menu cursors.
 *
 * pc_ios_touch.h is unchanged: its _rect/_state ivars only cover the original
 * 12 controls, so the per-control rects/state (which now include the D-pad and
 * C-stick) live in file-level statics. Only one overlay view exists.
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
#include "pc_settings.h"

/* Implemented by sdl_shim_input.m */
void pc_ios_set_key(SDL_Scancode scancode, int down);

enum {
    PCT_UP, PCT_DOWN, PCT_LEFT, PCT_RIGHT,
    PCT_A, PCT_B, PCT_X, PCT_Y,
    PCT_START, PCT_Z, PCT_L, PCT_R,
    PCT_CORE_COUNT,                 /* the 12 controls counted in pc_ios_touch.h */
    PCT_DPAD_UP = PCT_CORE_COUNT, PCT_DPAD_DOWN, PCT_DPAD_LEFT, PCT_DPAD_RIGHT,
    PCT_CSTICK_UP, PCT_CSTICK_DOWN, PCT_CSTICK_LEFT, PCT_CSTICK_RIGHT,
    PCT_COUNT
};

typedef char pct_count_matches_header[(PCT_CORE_COUNT == PC_TOUCH_CONTROL_COUNT) ? 1 : -1];

#define PCT_FIRST_BUTTON  PCT_A     /* PCT_UP..PCT_RIGHT are the joystick's W/S/A/D outputs */

static const SDL_Scancode s_scancodes[PCT_COUNT] = {
    SDL_SCANCODE_W, SDL_SCANCODE_S, SDL_SCANCODE_A, SDL_SCANCODE_D,
    SDL_SCANCODE_SPACE, SDL_SCANCODE_LSHIFT, SDL_SCANCODE_X, SDL_SCANCODE_Y,
    SDL_SCANCODE_RETURN, SDL_SCANCODE_Z, SDL_SCANCODE_Q, SDL_SCANCODE_E,
    SDL_SCANCODE_I, SDL_SCANCODE_K, SDL_SCANCODE_J, SDL_SCANCODE_L,              /* D-pad   */
    SDL_SCANCODE_UP, SDL_SCANCODE_DOWN, SDL_SCANCODE_LEFT, SDL_SCANCODE_RIGHT    /* C-stick */
};

static NSString* const s_labels[PCT_COUNT] = {
    nil, nil, nil, nil,            /* joystick outputs: no button */
    @"A", @"B", @"X", @"Y",
    @"START", @"Z", @"L", @"R",
    nil, nil, nil, nil,            /* D-pad arms draw arrows instead */
    nil, nil, nil, nil             /* C-stick arms draw arrows instead */
};

/* Design metrics in points for a 480x320 screen (iPhone / iPod touch).
 * -relayout multiplies them by a scale derived from the real screen size. */
#define PCT_REF_W             480.0f
#define PCT_REF_H             320.0f
#define PCT_SCALE_MIN         0.85f
#define PCT_SCALE_MAX         1.80f
/* Design height (points at scale 1.0) of the tallest column: bottom margin +
 * A/B/X/Y diamond + gap + C-stick (246) + the R/Z shoulder row above it (44).
 * A user touch_scale may enlarge the controls only until that column would
 * collide with the shoulder buttons / leave the screen (on a 320-point-tall
 * iPhone that is ~110%; the iPad has plenty of room). */
#define PCT_FIT_HEIGHT        290.0f
#define PCT_STROKE_PAD          4.0f  /* dirty-rect padding for stroke / antialiasing */

#define PCT_MARGIN            12.0f  /* screen-edge margin */
#define PCT_GAP               12.0f  /* gap between stacked control groups */
#define PCT_STICK_R           48.0f  /* joystick ring radius; knob is clamped to this */
#define PCT_KNOB_R            21.0f  /* joystick thumb knob radius */
#define PCT_STICK_ZONE_EXTRA   8.0f  /* a touch beginning within ring radius + this grabs the stick */
#define PCT_FACE_R            23.0f  /* A/B/X/Y radius */
#define PCT_FACE_OFF          38.0f  /* A/B/X/Y distance from diamond center */
#define PCT_ARM_R             20.0f  /* D-pad / C-stick arm radius */
#define PCT_ARM_OFF           30.0f  /* arm distance from cross center */
#define PCT_HIT_SLOP           6.0f  /* extra hit radius for face buttons / pills */
#define PCT_ARM_SLOP           4.0f  /* arms are close together: small slop, diagonals still hit 2 arms */
#define PCT_PILL_W            84.0f  /* Start */
#define PCT_PILL_H            32.0f
#define PCT_SHOULDER_W        68.0f  /* L / Z / R */
#define PCT_SHOULDER_H        32.0f
#define PCT_SHOULDER_TOP      12.0f

#define PCT_STICK_DEADZONE    0.20f  /* fraction of ring radius with no output */
#define PCT_STICK_AXIS_THR    0.38f  /* |component of unit vector| to count as a direction */

/* Runtime (scaled) metrics and per-control rects / pressed state. */
static CGFloat s_scale     = 1.0f;
static CGFloat s_stickR    = PCT_STICK_R;
static CGFloat s_knobR     = PCT_KNOB_R;
static CGFloat s_stickZone = PCT_STICK_R + PCT_STICK_ZONE_EXTRA;
static CGFloat s_hitSlop   = PCT_HIT_SLOP;
static CGFloat s_armSlop   = PCT_ARM_SLOP;
static CGRect  s_rect[PCT_COUNT];
static int     s_state[PCT_COUNT];

/* Inputs of the last layout; -relayout is a no-op while they are unchanged. */
static CGFloat s_lastW = 0.0f, s_lastH = 0.0f, s_lastScale = 0.0f;

@interface PCTouchOverlayView (Private)
- (void)relayout;
- (void)invalidateControl:(int)i;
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
        memset(s_state, 0, sizeof(s_state));
        memset(s_rect, 0, sizeof(s_rect));
        s_lastW = s_lastH = s_lastScale = 0.0f;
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

/* Lays out four round arms (up, down, left, right order) around center c. */
static void pct_layout_cross(CGRect* out, CGPoint c, CGFloat off, CGFloat r) {
    out[0] = CGRectMake(c.x - r,       c.y - off - r, r * 2, r * 2);   /* up    */
    out[1] = CGRectMake(c.x - r,       c.y + off - r, r * 2, r * 2);   /* down  */
    out[2] = CGRectMake(c.x - off - r, c.y - r,       r * 2, r * 2);   /* left  */
    out[3] = CGRectMake(c.x + off - r, c.y - r,       r * 2, r * 2);   /* right */
}

- (void)relayout {
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;

    /* One scale factor from the landscape size: 1.0 on iPhone / iPod touch
     * (480x320, 568x320 points), clamped to 1.8 on iPad and iPad Retina
     * (both 1024x768 points). Retina only changes pixels, not points. */
    CGFloat lw = (w > h) ? w : h;
    CGFloat lh = (w > h) ? h : w;
    CGFloat sx = lw / PCT_REF_W, sy = lh / PCT_REF_H;
    CGFloat base = (sx < sy) ? sx : sy;
    if (base < PCT_SCALE_MIN) base = PCT_SCALE_MIN;
    if (base > PCT_SCALE_MAX) base = PCT_SCALE_MAX;

    /* User "Touch Scale" setting (percent): multiplies the screen-size factor.
     * Clamped to the valid setting range, and growth is capped so the tallest
     * control stack stays on screen (the cap never goes below the default
     * size, so 100% is always exactly the previous layout). */
    CGFloat user = (CGFloat)g_pc_settings.touch_scale / 100.0f;
    if (user < (CGFloat)PC_TOUCH_SCALE_MIN / 100.0f) user = (CGFloat)PC_TOUCH_SCALE_MIN / 100.0f;
    if (user > (CGFloat)PC_TOUCH_SCALE_MAX / 100.0f) user = (CGFloat)PC_TOUCH_SCALE_MAX / 100.0f;
    CGFloat s   = base * user;
    CGFloat fit = lh / PCT_FIT_HEIGHT;
    CGFloat cap = (fit > base) ? fit : base;
    if (s > cap) s = cap;

    /* Nothing that affects the layout changed (layoutSubviews also fires for
     * unrelated reasons): keep held keys and the stick as they are. */
    if (w == s_lastW && h == s_lastH && s == s_lastScale) return;
    s_lastW = w;
    s_lastH = h;
    s_lastScale = s;

    /* The rects are about to move: a finger resting on an old position must
     * not leave its key stuck down. */
    [self releaseAllKeys];

    s_scale     = s;
    s_stickR    = PCT_STICK_R * s;
    s_knobR     = PCT_KNOB_R * s;
    s_stickZone = s_stickR + PCT_STICK_ZONE_EXTRA * s;
    s_hitSlop   = PCT_HIT_SLOP * s;
    s_armSlop   = PCT_ARM_SLOP * s;

    CGFloat m   = PCT_MARGIN * s;
    CGFloat gap = PCT_GAP * s;
    CGFloat armExtent = (PCT_ARM_OFF + PCT_ARM_R) * s;   /* cross center -> outer edge */

    /* Virtual joystick: bottom-left circle. PCT_UP..PCT_RIGHT have no rects;
     * they are only W/S/A/D output slots driven by the knob offset. */
    _stickCenter = CGPointMake(m + s_stickR + 6.0f * s, h - m - s_stickR);
    if (!_stickTouch) _stickKnob = _stickCenter;

    /* D-pad: cross stacked directly above the joystick */
    CGPoint dc = CGPointMake(_stickCenter.x, _stickCenter.y - s_stickR - gap - armExtent);
    pct_layout_cross(&s_rect[PCT_DPAD_UP], dc, PCT_ARM_OFF * s, PCT_ARM_R * s);

    /* Face buttons: bottom-right diamond (A right, B bottom, X top, Y left) */
    CGFloat r  = PCT_FACE_R * s;
    CGFloat fo = PCT_FACE_OFF * s;
    CGPoint f  = CGPointMake(w - m - fo - r, h - m - fo - r);
    s_rect[PCT_A] = CGRectMake(f.x + fo - r, f.y - r,      r * 2, r * 2);
    s_rect[PCT_B] = CGRectMake(f.x - r,      f.y + fo - r, r * 2, r * 2);
    s_rect[PCT_X] = CGRectMake(f.x - r,      f.y - fo - r, r * 2, r * 2);
    s_rect[PCT_Y] = CGRectMake(f.x - fo - r, f.y - r,      r * 2, r * 2);

    /* C-stick: cross stacked directly above the face buttons */
    CGPoint cc = CGPointMake(f.x, f.y - fo - r - gap - armExtent);
    pct_layout_cross(&s_rect[PCT_CSTICK_UP], cc, PCT_ARM_OFF * s, PCT_ARM_R * s);

    /* Start: bottom-center pill */
    CGFloat pw = PCT_PILL_W * s, ph = PCT_PILL_H * s;
    s_rect[PCT_START] = CGRectMake((w - pw) * 0.5f, h - m - ph, pw, ph);

    /* Shoulders: top corners (L left, R right, Z just inside R) */
    CGFloat sw = PCT_SHOULDER_W * s, sh = PCT_SHOULDER_H * s, t = PCT_SHOULDER_TOP * s;
    s_rect[PCT_L] = CGRectMake(m, t, sw, sh);
    s_rect[PCT_R] = CGRectMake(w - m - sw, t, sw, sh);
    s_rect[PCT_Z] = CGRectMake(w - m - sw * 2 - 10.0f * s, t, sw, sh);

    /* Everything moved / resized: repaint the whole overlay once. */
    [self setNeedsDisplay];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self relayout];   /* no-op (and no redraw) unless size / scale changed */
}

/* Live update from the settings panel. */
- (void)updateTouchScale {
    [self relayout];
}

/* ---- hit testing / state --------------------------------------------- */

static BOOL pct_is_arm(int i) {
    return i >= PCT_DPAD_UP && i < PCT_COUNT;
}

static BOOL pct_is_round(int i) {
    return (i >= PCT_A && i <= PCT_Y) || pct_is_arm(i);
}

/* Square covering the whole joystick for partial redraws: the ring plus the
 * knob at its farthest position (knob center is clamped to the ring radius,
 * so the knob can reach ring radius + knob radius) plus stroke padding. */
- (CGRect)stickDirtyRect {
    CGFloat e = s_stickR + s_knobR + PCT_STROKE_PAD * s_scale;
    return CGRectMake(_stickCenter.x - e, _stickCenter.y - e, e * 2.0f, e * 2.0f);
}

/* Redraws only the area of control i (a button / D-pad arm / C-stick arm). */
- (void)invalidateControl:(int)i {
    if (i < PCT_FIRST_BUTTON || i >= PCT_COUNT) return;   /* joystick outputs have no rect */
    CGFloat pad = PCT_STROKE_PAD * s_scale;
    [self setNeedsDisplayInRect:CGRectInset(s_rect[i], -pad, -pad)];
}

/* Moves the knob to follow _stickTouch (clamped to the ring) and snaps it back
 * to the center once that touch is gone. A new touch starting inside the stick
 * zone grabs the stick if it is free. Returns via _stickKnob / _stickTouch. */
- (void)updateStickFromTouches:(NSSet*)touches {
    UITouch* prevTouch = _stickTouch;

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
            if (dx * dx + dy * dy <= s_stickZone * s_stickZone) {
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
        if (len > s_stickR) {
            dx *= s_stickR / len;
            dy *= s_stickR / len;
        }
        knob = CGPointMake(_stickCenter.x + dx, _stickCenter.y + dy);
    }
    /* Redraw the stick area when the knob moved or the grab state flipped
     * (the knob is drawn brighter while a finger holds it). */
    if (knob.x != _stickKnob.x || knob.y != _stickKnob.y ||
        (prevTouch != nil) != (_stickTouch != nil)) {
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
        if (_stickTouch && len >= PCT_STICK_DEADZONE * s_stickR) {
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
                CGFloat cx = CGRectGetMidX(s_rect[i]) - p.x;
                CGFloat cy = CGRectGetMidY(s_rect[i]) - p.y;
                CGFloat rr = s_rect[i].size.width * 0.5f + (pct_is_arm(i) ? s_armSlop : s_hitSlop);
                if (cx * cx + cy * cy <= rr * rr) want[i] = 1;
            } else if (CGRectContainsPoint(CGRectInset(s_rect[i], -s_hitSlop, -s_hitSlop), p)) {
                want[i] = 1;
            }
        }
    }
}

- (void)applyTouches:(NSSet*)touches {
    int want[PCT_COUNT];
    [self updateStickFromTouches:touches];   /* invalidates the stick area itself */
    [self computeWanted:want fromTouches:touches];
    for (int i = 0; i < PCT_COUNT; i++) {
        if (want[i] != s_state[i]) {
            s_state[i] = want[i];
            pc_ios_set_key(s_scancodes[i], want[i]);
            /* Only buttons / arms are drawn from s_state; the W/S/A/D slots
             * (no rect) are covered by the stick's own dirty rect. */
            [self invalidateControl:i];
        }
    }
}

- (void)releaseAllKeys {
    /* Joystick: drop the touch and snap the knob back to the center. */
    BOOL hadStickTouch = (_stickTouch != nil);
    _stickTouch = nil;
    if (hadStickTouch || _stickKnob.x != _stickCenter.x || _stickKnob.y != _stickCenter.y) {
        _stickKnob = _stickCenter;
        [self setNeedsDisplayInRect:[self stickDirtyRect]];   /* knob fill depends on _stickTouch too */
    }
    for (int i = 0; i < PCT_COUNT; i++) {
        if (s_state[i]) {
            s_state[i] = 0;
            pc_ios_set_key(s_scancodes[i], 0);
            [self invalidateControl:i];
        }
    }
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

/* UIFont.lineHeight exists from iOS 4.0; the iOS 3.x SDK only has -leading
 * (the line-to-line distance there). Decided by the SDK being built against. */
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 40000
#define PCT_FONT_LINE_HEIGHT(f)  ((f).lineHeight)
#else
#define PCT_FONT_LINE_HEIGHT(f)  ((f).leading)
#endif

/* Paths are plain Core Graphics (no UIBezierPath, which needs iOS 3.2+), so
 * the same drawing code runs on the 3.1.3 and 5+ SDKs. Each helper returns a
 * +1 CGMutablePathRef that the caller must CGPathRelease. */
static CGMutablePathRef pct_path_oval(CGRect r) {
    CGMutablePathRef p = CGPathCreateMutable();
    CGPathAddEllipseInRect(p, NULL, r);
    return p;
}

/* Rounded rect with corner radius cr (clamped to half the shorter side). */
static CGMutablePathRef pct_path_round_rect(CGRect r, CGFloat cr) {
    CGFloat minX = CGRectGetMinX(r), midX = CGRectGetMidX(r), maxX = CGRectGetMaxX(r);
    CGFloat minY = CGRectGetMinY(r), midY = CGRectGetMidY(r), maxY = CGRectGetMaxY(r);
    CGFloat lim  = ((r.size.width < r.size.height) ? r.size.width : r.size.height) * 0.5f;
    if (cr > lim) cr = lim;
    CGMutablePathRef p = CGPathCreateMutable();
    CGPathMoveToPoint(p, NULL, minX, midY);
    CGPathAddArcToPoint(p, NULL, minX, minY, midX, minY, cr);
    CGPathAddArcToPoint(p, NULL, maxX, minY, maxX, midY, cr);
    CGPathAddArcToPoint(p, NULL, maxX, maxY, midX, maxY, cr);
    CGPathAddArcToPoint(p, NULL, minX, maxY, minX, midY, cr);
    CGPathCloseSubpath(p);
    return p;
}

/* Fill with the context's fill color, then stroke with its stroke color. */
static void pct_fill_stroke_path(CGContextRef g, CGPathRef p) {
    CGContextAddPath(g, p);
    CGContextDrawPath(g, kCGPathFillStroke);
}

/* Filled triangle arrow inside round arm rect r; dir 0=up 1=down 2=left 3=right.
 * Uses the context's current fill color. */
static void pct_draw_arrow(CGContextRef g, CGRect r, int dir) {
    static const CGFloat dxs[4] = { 0.0f, 0.0f, -1.0f, 1.0f };
    static const CGFloat dys[4] = { -1.0f, 1.0f, 0.0f, 0.0f };
    CGFloat dx = dxs[dir], dy = dys[dir];
    CGFloat px = -dy, py = dx;                         /* perpendicular */
    CGFloat cx = CGRectGetMidX(r), cy = CGRectGetMidY(r);
    CGFloat k  = r.size.width * 0.28f;
    CGContextBeginPath(g);
    CGContextMoveToPoint(g, cx + dx * k, cy + dy * k);
    CGContextAddLineToPoint(g, cx - dx * k * 0.7f + px * k, cy - dy * k * 0.7f + py * k);
    CGContextAddLineToPoint(g, cx - dx * k * 0.7f - px * k, cy - dy * k * 0.7f - py * k);
    CGContextClosePath(g);
    CGContextFillPath(g);
}

- (void)drawRect:(CGRect)dirty {
    CGContextRef g = UIGraphicsGetCurrentContext();
    if (!g) return;

    UIFont* font  = [UIFont boldSystemFontOfSize:17.0f * s_scale];
    UIFont* small = [UIFont boldSystemFontOfSize:13.0f * s_scale];
    CGContextSetLineWidth(g, 2.0f * (s_scale > 1.0f ? sqrtf(s_scale) : 1.0f));

    /* Joystick: translucent outer ring + inner thumb knob */
    if (CGRectIntersectsRect(dirty, [self stickDirtyRect])) {
        CGRect ring = CGRectMake(_stickCenter.x - s_stickR, _stickCenter.y - s_stickR,
                                 s_stickR * 2.0f, s_stickR * 2.0f);
        CGMutablePathRef rp = pct_path_oval(ring);
        [[UIColor colorWithWhite:1.0f alpha:0.12f] setFill];
        [[UIColor colorWithWhite:1.0f alpha:0.50f] setStroke];
        pct_fill_stroke_path(g, rp);
        CGPathRelease(rp);

        CGRect knob = CGRectMake(_stickKnob.x - s_knobR, _stickKnob.y - s_knobR,
                                 s_knobR * 2.0f, s_knobR * 2.0f);
        CGMutablePathRef kp = pct_path_oval(knob);
        [[UIColor colorWithWhite:1.0f alpha:(_stickTouch ? 0.55f : 0.30f)] setFill];
        [[UIColor colorWithWhite:1.0f alpha:0.70f] setStroke];
        pct_fill_stroke_path(g, kp);
        CGPathRelease(kp);
    }

    for (int i = PCT_FIRST_BUTTON; i < PCT_COUNT; i++) {
        CGRect r = s_rect[i];
        /* Partial redraw: skip controls the dirty region does not touch
         * (CoreGraphics clips the rest anyway; this saves path building). */
        if (!CGRectIntersectsRect(dirty, CGRectInset(r, -PCT_STROKE_PAD * s_scale, -PCT_STROKE_PAD * s_scale)))
            continue;
        BOOL cstick = (i >= PCT_CSTICK_UP);
        CGFloat fillA = s_state[i] ? 0.55f : 0.20f;
        CGMutablePathRef path;
        if (pct_is_round(i)) {
            path = pct_path_oval(r);
        } else {
            path = pct_path_round_rect(r, r.size.height * 0.5f);
        }
        /* C-stick is tinted yellow (like the GameCube's) to tell it from the D-pad */
        if (cstick) {
            [[UIColor colorWithRed:1.0f green:0.85f blue:0.2f alpha:fillA] setFill];
            [[UIColor colorWithRed:1.0f green:0.85f blue:0.2f alpha:0.65f] setStroke];
        } else {
            [[UIColor colorWithWhite:1.0f alpha:fillA] setFill];
            [[UIColor colorWithWhite:1.0f alpha:0.55f] setStroke];
        }
        pct_fill_stroke_path(g, path);
        CGPathRelease(path);

        if (pct_is_arm(i)) {
            if (cstick) [[UIColor colorWithRed:1.0f green:0.9f blue:0.4f alpha:0.90f] setFill];
            else        [[UIColor colorWithWhite:1.0f alpha:0.85f] setFill];
            pct_draw_arrow(g, r, (i - PCT_DPAD_UP) & 3);
            continue;
        }

        [[UIColor colorWithWhite:1.0f alpha:0.85f] setFill];
        UIFont* f = (i == PCT_START) ? small : font;
        CGFloat lineH = PCT_FONT_LINE_HEIGHT(f);
        CGRect tr = r;
        tr.origin.y += (r.size.height - lineH) * 0.5f;
        tr.size.height = lineH;
        [s_labels[i] drawInRect:tr
                       withFont:f
                  lineBreakMode:UILineBreakModeClip
                      alignment:UITextAlignmentCenter];
    }
}

@end

#endif /* PC_IOS */

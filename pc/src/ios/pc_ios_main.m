/* pc_ios_main.m - minimal UIKit + EAGL shell for the iOS 6 armv7 port.
 *
 * Provides:
 *   - main() -> UIApplicationMain with PCAppDelegate
 *   - PCAppDelegate: landscape fullscreen UIWindow, root view controller hosting
 *     a CAEAGLLayer-backed view (PCGLView), OpenGL ES 2.0 EAGLContext, color +
 *     depth/stencil renderbuffers and the layer FBO (registered with
 *     pc_ios_set_screen_fbo() so glBindFramebuffer(.., 0) means "the screen")
 *   - the game itself (pc_game_main) on a background pthread (8 MB stack)
 *   - SDL_GL_* (context / swap / drawable size) and SDL_ShowMessageBox
 *
 * Threading: all GL objects are created on the main thread, then the context is
 * detached (setCurrentContext:nil). The game thread's SDL_GL_CreateContext()
 * makes that same context current on the game thread. An EAGLContext may only be
 * current on one thread at a time, so the main thread never touches GL again.
 *
 * Built without ARC (manual retain/release), like the other shims.
 */
#ifdef PC_IOS

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <OpenGLES/EAGL.h>
#import <OpenGLES/EAGLDrawable.h>

/* GCD (<dispatch/dispatch.h>) and Blocks only exist in the iOS 4.0+ SDKs. The
 * iOS 3.1.3 SDK has neither, so there the message box uses NSCondition +
 * performSelectorOnMainThread:withObject:waitUntilDone: instead. */
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 40000
#define PC_IOS_HAVE_GCD 1
#include <dispatch/dispatch.h>
#else
#define PC_IOS_HAVE_GCD 0
#endif

/* NSTextAlignment (and NSTextAlignment* constants) are iOS 6+; older SDKs use
 * UITextAlignment. The UITextAlignment* constants exist in every SDK. */
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 60000
typedef NSTextAlignment PCTextAlignment;
#else
typedef UITextAlignment PCTextAlignment;
#endif
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>
#include <strings.h>
#include <dirent.h>
#include <sys/stat.h>

#include "SDL.h"
#include "pc_gl_ios.h"
#include "pc_ios_touch.h"
#include "pc_settings.h"

/* Implemented by sdl_shim.m / pc_main.c */
int SDL_SetError(const char* fmt, ...);
int pc_game_main(int argc, char* argv[]);

/* Implemented by sdl_shim_input.m (thread-safe event queue) */
int pc_ios_push_event(const SDL_Event* event);

/* Frame pacing globals (pc_main.c / pc_vi.c), driven by the fps_target setting */
extern int  g_pc_fps_target;
extern int  g_pc_no_framelimit;
void pc_dynamic_fps_reset(void);

#define PC_IOS_GAME_STACK_SIZE  (8u * 1024u * 1024u)  /* requirement: >= 2 MB */

/* ------------------------------------------------------------------------
 * Shared GL state. Written on the main thread before the game thread is
 * created (pthread_create is a full barrier), read-only afterwards.
 * ---------------------------------------------------------------------- */
static EAGLContext* s_context      = nil;
static GLuint       s_color_rb     = 0;
static GLuint       s_depth_rb     = 0;
static GLuint       s_fbo          = 0;
static int          s_backing_w    = 0;
static int          s_backing_h    = 0;

static int    s_argc = 0;
static char** s_argv = NULL;

/* ------------------------------------------------------------------------
 * Debug log (build with -DPC_IOS_DEBUG_LOG; OFF in normal Release builds so
 * nothing is written to flash): stdout/stderr are redirected to
 * Documents/ac_debug.log at the very start of main() (unbuffered), since a
 * device launched over SSH has no usable stderr and may die without a
 * CrashReporter log.
 * ---------------------------------------------------------------------- */
#ifdef PC_IOS_DEBUG_LOG
static void pc_ios_redirect_output(void) {
    char path[1024];
    const char* home = getenv("HOME");
    path[0] = '\0';
    if (home && home[0]) {
        snprintf(path, sizeof(path), "%s/Documents", home);
        mkdir(path, 0755);   /* normally exists already; ignore failure */
        snprintf(path, sizeof(path), "%s/Documents/ac_debug.log", home);
    }
    if (!path[0]) {
        const char* tmp = getenv("TMPDIR");
        snprintf(path, sizeof(path), "%sac_debug.log", (tmp && tmp[0]) ? tmp : "/tmp/");
    }

    /* Both streams in append mode so stdout/stderr lines interleave in order
     * (O_APPEND: every write lands at the current end of file) instead of
     * stdout's "w" handle clobbering stderr's writes. Nothing truncates the
     * log, so it grows across launches — delete it from Documents to reset. */
    FILE* f1 = freopen(path, "a", stdout);
    FILE* f2 = freopen(path, "a", stderr);
    setbuf(stdout, NULL);
    setbuf(stderr, NULL);
    if (!f1 || !f2) {
        /* Nothing sensible to write to if this failed; best effort only. */
        fprintf(stderr, "[PC] freopen(%s) failed: stdout=%s stderr=%s errno=%d (%s)\n",
                path, f1 ? "ok" : "FAIL", f2 ? "ok" : "FAIL", errno, strerror(errno));
    }
    fprintf(stderr, "[PC] log opened: %s\n", path);
}
#endif /* PC_IOS_DEBUG_LOG */

/* ------------------------------------------------------------------------
 * ROM directory lookup. A disc image is searched for, in order, in:
 *   1. $HOME/Documents/rom/
 *   2. /var/mobile/Media/OpenCrossing/rom/   (survives appinst reinstalls)
 *   3. <bundle>/rom/                         (fallback)
 * The first directory that contains a .iso/.gcm/.ciso wins and is logged.
 * Only the disc image comes from here; shaders/ keeps loading from the .app
 * bundle (cwd is the bundle, see pc_ios_game_thread). Used by pc_disc.c.
 * ---------------------------------------------------------------------- */
static int pc_ios_ends_ci(const char* s, const char* suffix) {
    size_t sl = strlen(s), el = strlen(suffix);
    if (sl < el) return 0;
    return strcasecmp(s + sl - el, suffix) == 0;
}

static int pc_ios_dir_has_disc(const char* dir) {
    DIR* dp = opendir(dir);
    struct dirent* ent;
    int found = 0;
    if (!dp) return 0;
    while ((ent = readdir(dp)) != NULL) {
        if (pc_ios_ends_ci(ent->d_name, ".ciso") ||
            pc_ios_ends_ci(ent->d_name, ".iso")  ||
            pc_ios_ends_ci(ent->d_name, ".gcm")) {
            found = 1;
            break;
        }
    }
    closedir(dp);
    return found;
}

const char* pc_ios_rom_dir(void) {
    static char s_rom_dir[1024];
    static int  s_resolved = 0;
    char cand[1024];

    if (s_resolved) return s_rom_dir[0] ? s_rom_dir : NULL;
    s_resolved = 1;
    s_rom_dir[0] = '\0';

    const char* home = getenv("HOME");
    if (home && home[0]) {
        snprintf(cand, sizeof(cand), "%s/Documents/rom", home);
        if (pc_ios_dir_has_disc(cand)) {
            snprintf(s_rom_dir, sizeof(s_rom_dir), "%s", cand);
            fprintf(stderr, "[PC] ROM path: %s (Documents)\n", s_rom_dir);
            return s_rom_dir;
        }
    }

    snprintf(cand, sizeof(cand), "%s", "/var/mobile/Media/OpenCrossing/rom");
    if (pc_ios_dir_has_disc(cand)) {
        snprintf(s_rom_dir, sizeof(s_rom_dir), "%s", cand);
        fprintf(stderr, "[PC] ROM path: %s (persistent, survives reinstall)\n", s_rom_dir);
        return s_rom_dir;
    }

    NSString* res = [[NSBundle mainBundle] resourcePath];
    if (res) {
        snprintf(cand, sizeof(cand), "%s/rom", [res fileSystemRepresentation]);
        if (pc_ios_dir_has_disc(cand)) {
            snprintf(s_rom_dir, sizeof(s_rom_dir), "%s", cand);
            fprintf(stderr, "[PC] ROM path: %s (app bundle fallback)\n", s_rom_dir);
            return s_rom_dir;
        }
    }

    fprintf(stderr, "[PC] ROM path: no disc image in %s/Documents/rom, "
                    "/var/mobile/Media/OpenCrossing/rom or <bundle>/rom\n",
            (home && home[0]) ? home : "$HOME");
    return NULL;
}

/* Uncaught Objective-C exceptions otherwise end in a silent abort(). */
static void pc_ios_uncaught_exception(NSException* e) {
    fprintf(stderr, "[PC] FATAL uncaught exception: %s: %s\n",
            [[e name] UTF8String], [[e reason] UTF8String]);
    /* -[NSException callStackSymbols] was added in iOS 4.0; guard it so the
     * iOS 3.1.3 build neither needs the declaration nor crashes at runtime. */
    if ([e respondsToSelector:@selector(callStackSymbols)]) {
        NSArray* syms = [e performSelector:@selector(callStackSymbols)];
        for (NSString* s in syms) {
            fprintf(stderr, "[PC]   %s\n", [s UTF8String]);
        }
    }
}

/* ------------------------------------------------------------------------
 * PCGLView: UIView backed by a CAEAGLLayer
 * ---------------------------------------------------------------------- */
@interface PCGLView : UIView
@end

@implementation PCGLView

+ (Class)layerClass {
    return [CAEAGLLayer class];
}

- (id)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        CAEAGLLayer* layer = (CAEAGLLayer*)self.layer;
        layer.opaque = YES;
        layer.drawableProperties = [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:NO], kEAGLDrawablePropertyRetainedBacking,
            kEAGLColorFormatRGBA8,        kEAGLDrawablePropertyColorFormat,
            nil];
        /* 1 pixel per point: the game renders to its own offscreen target and
         * scales, so a Retina-sized present buffer would only cost fill rate. */
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 40000
        if ([self respondsToSelector:@selector(setContentScaleFactor:)]) {
            self.contentScaleFactor = 1.0f;
        }
#endif  /* iOS 3.1.3 SDK: no contentScaleFactor; the scale is always 1.0 */
        self.multipleTouchEnabled = YES;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    }
    return self;
}

@end

/* ------------------------------------------------------------------------
 * PCSettingsPanelView: native UIKit settings panel (dimmed full-screen
 * backdrop + centered card) for show_fps / msaa / fps_target / render_scale /
 * touch_scale, so users do not have to edit settings.ini by hand.
 *
 * Runs on the main thread while the game thread keeps running. Writes are
 * plain int stores into g_pc_settings (the same ones the in-game menu does);
 * render_scale additionally queues an SDL_WINDOWEVENT_SIZE_CHANGED event so
 * pc_platform_update_window_size() runs on the game thread, where it belongs.
 * touch_scale is applied live on the main thread (UIKit only, no GL).
 * The ini is written by the controller when the panel is closed.
 * ---------------------------------------------------------------------- */
#define PC_SETTINGS_ROWS 5

/* FPS target enum (pc_settings.h) -> Hz; same table as pc_overlay.c / pc_settings.c */
static const int s_panel_fps_hz[7]  = {60, 50, 40, 30, 20, 0, 60};
static const int s_panel_msaa[4]    = {0, 2, 4, 8};
/* Render scale % (pc_main.c accepts 1..200; values above 100 supersample). */
#define PC_PANEL_SCALE_COUNT 7
#define PC_PANEL_SCALE_100_INDEX 3
static const int s_panel_scale[PC_PANEL_SCALE_COUNT] = {25, 50, 75, 100, 125, 150, 200};
/* Touch controls scale % (within PC_TOUCH_SCALE_MIN..MAX). */
#define PC_PANEL_TOUCH_COUNT 4
#define PC_PANEL_TOUCH_100_INDEX 1
static const int s_panel_touch[PC_PANEL_TOUCH_COUNT] = {75, 100, 125, 150};

@interface PCSettingsPanelView : UIView {
    UISwitch*           _fpsSwitch;   /* owned by the view hierarchy */
    UISegmentedControl* _msaaSeg;
    UISegmentedControl* _fpsSeg;
    UISegmentedControl* _scaleSeg;
    UISegmentedControl* _touchSeg;
    UILabel*            _noteLabel;
    PCTouchOverlayView* _touchView;   /* not retained; updated live */
    id                  _target;      /* not retained */
    SEL                 _action;
}
- (void)setTarget:(id)target action:(SEL)action;
- (void)setTouchView:(PCTouchOverlayView*)view;
- (void)syncFromSettings;
@end

static UILabel* pc_panel_label(NSString* text, UIFont* font, UIColor* color, PCTextAlignment align) {
    UILabel* l = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
    l.text = text;
    l.font = font;
    l.textColor = color;
    l.backgroundColor = [UIColor clearColor];
    l.textAlignment = align;
    return l;
}

/* Autoreleased segmented control; the caller adds it to a view. */
static UISegmentedControl* pc_panel_segmented(id target, SEL action, NSArray* titles) {
    UISegmentedControl* seg = [[[UISegmentedControl alloc] initWithItems:titles] autorelease];
    seg.segmentedControlStyle = UISegmentedControlStyleBar;
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 50000
    if ([seg respondsToSelector:@selector(setTitleTextAttributes:forState:)]) {
        [seg setTitleTextAttributes:[NSDictionary dictionaryWithObject:[UIFont boldSystemFontOfSize:12.0f]
                                                                forKey:UITextAttributeFont]
                           forState:UIControlStateNormal];
    }
#endif  /* SDK < 5.0: keep the default segment title font */
    [seg addTarget:target action:action forControlEvents:UIControlEventValueChanged];
    return seg;
}

@implementation PCSettingsPanelView

- (id)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    self.backgroundColor = [UIColor colorWithWhite:0.0f alpha:0.55f];   /* dims the game, swallows touches */
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;

    /* Card size: fits 480x320 iPhone / iPod touch (with a margin), capped on iPad. */
    CGFloat cw = frame.size.width  - 20.0f; if (cw > 440.0f) cw = 440.0f;
    CGFloat ch = frame.size.height - 16.0f; if (ch > 290.0f) ch = 290.0f;
    CGFloat titleH = 34.0f, doneH = 40.0f, padB = 10.0f, noteH = 30.0f;
    CGFloat rh = (ch - titleH - doneH - padB - noteH - 6.0f) / PC_SETTINGS_ROWS;
    if (rh > 48.0f) rh = 48.0f;

    UIView* card = [[UIView alloc] initWithFrame:CGRectMake(floorf((frame.size.width  - cw) * 0.5f),
                                                            floorf((frame.size.height - ch) * 0.5f), cw, ch)];
    card.backgroundColor = [UIColor colorWithWhite:0.10f alpha:0.92f];
    card.layer.cornerRadius = 10.0f;
    card.layer.borderWidth = 1.0f;
    card.layer.borderColor = [[UIColor colorWithWhite:1.0f alpha:0.35f] CGColor];
    card.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin |
                            UIViewAutoresizingFlexibleTopMargin  | UIViewAutoresizingFlexibleBottomMargin;
    [self addSubview:card];

    UIFont*  labFont = [UIFont boldSystemFontOfSize:14.0f];
    UIColor* white   = [UIColor whiteColor];

    UILabel* title = pc_panel_label(@"Settings", [UIFont boldSystemFontOfSize:17.0f], white, UITextAlignmentCenter);
    title.frame = CGRectMake(0.0f, 4.0f, cw, titleH - 4.0f);
    [card addSubview:title];

    CGFloat labW = 112.0f;
    CGFloat ctlX = 12.0f + labW;
    CGFloat ctlW = cw - ctlX - 12.0f;
    CGFloat segH = 30.0f;
    CGFloat y = titleH + 3.0f;

    /* Row 0: Show FPS */
    UILabel* l0 = pc_panel_label(@"Show FPS", labFont, white, UITextAlignmentLeft);
    l0.frame = CGRectMake(12.0f, y, labW, rh);
    [card addSubview:l0];
    _fpsSwitch = [[[UISwitch alloc] initWithFrame:CGRectZero] autorelease];
    CGSize sw = _fpsSwitch.frame.size;
    _fpsSwitch.frame = CGRectMake(ctlX, y + floorf((rh - sw.height) * 0.5f), sw.width, sw.height);
    [_fpsSwitch addTarget:self action:@selector(fpsSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [card addSubview:_fpsSwitch];
    y += rh;

    /* Row 1: MSAA (saved; takes effect on next launch) */
    UILabel* l1 = pc_panel_label(@"MSAA (restart)", [UIFont boldSystemFontOfSize:13.0f], white, UITextAlignmentLeft);
    l1.frame = CGRectMake(12.0f, y, labW, rh);
    [card addSubview:l1];
    _msaaSeg = pc_panel_segmented(self, @selector(msaaChanged:),
                                  [NSArray arrayWithObjects:@"Off", @"2x", @"4x", @"8x", nil]);
    _msaaSeg.frame = CGRectMake(ctlX, y + floorf((rh - segH) * 0.5f), ctlW, segH);
    [card addSubview:_msaaSeg];
    y += rh;

    /* Row 2: FPS target (segment index == fps_target enum value) */
    UILabel* l2 = pc_panel_label(@"FPS Target", labFont, white, UITextAlignmentLeft);
    l2.frame = CGRectMake(12.0f, y, labW, rh);
    [card addSubview:l2];
    _fpsSeg = pc_panel_segmented(self, @selector(fpsTargetChanged:),
                                 [NSArray arrayWithObjects:@"60", @"50", @"40", @"30", @"20", @"Max", @"Auto", nil]);
    _fpsSeg.frame = CGRectMake(ctlX, y + floorf((rh - segH) * 0.5f), ctlW, segH);
    [card addSubview:_fpsSeg];
    y += rh;

    /* Row 3: Render scale */
    UILabel* l3 = pc_panel_label(@"Render Scale", labFont, white, UITextAlignmentLeft);
    l3.frame = CGRectMake(12.0f, y, labW, rh);
    [card addSubview:l3];
    _scaleSeg = pc_panel_segmented(self, @selector(renderScaleChanged:),
                                   [NSArray arrayWithObjects:@"25%", @"50%", @"75%", @"100%",
                                                             @"125%", @"150%", @"200%", nil]);
    _scaleSeg.frame = CGRectMake(ctlX, y + floorf((rh - segH) * 0.5f), ctlW, segH);
    [card addSubview:_scaleSeg];
    y += rh;

    /* Row 4: Touch controls scale (live) */
    UILabel* l4 = pc_panel_label(@"Touch Scale", labFont, white, UITextAlignmentLeft);
    l4.frame = CGRectMake(12.0f, y, labW, rh);
    [card addSubview:l4];
    _touchSeg = pc_panel_segmented(self, @selector(touchScaleChanged:),
                                   [NSArray arrayWithObjects:@"75%", @"100%", @"125%", @"150%", nil]);
    _touchSeg.frame = CGRectMake(ctlX, y + floorf((rh - segH) * 0.5f), ctlW, segH);
    [card addSubview:_touchSeg];
    y += rh;

    /* Performance note (turns orange when MSAA and >100% scale are both on) */
    _noteLabel = pc_panel_label(@"MSAA + render scale above 100% may cause slowdowns.",
                                [UIFont systemFontOfSize:11.0f],
                                [UIColor colorWithWhite:1.0f alpha:0.65f], UITextAlignmentCenter);
    _noteLabel.numberOfLines = 2;
    _noteLabel.frame = CGRectMake(12.0f, y + 2.0f, cw - 24.0f, noteH - 2.0f);
    [card addSubview:_noteLabel];

    UIButton* done = [UIButton buttonWithType:UIButtonTypeRoundedRect];
    [done setTitle:@"Done" forState:UIControlStateNormal];
    done.titleLabel.font = [UIFont boldSystemFontOfSize:16.0f];
    done.frame = CGRectMake(floorf((cw - 140.0f) * 0.5f), ch - doneH - padB, 140.0f, doneH);
    [done addTarget:self action:@selector(doneTapped:) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:done];

    [card release];
    [self syncFromSettings];
    return self;
}

- (void)setTarget:(id)target action:(SEL)action {
    _target = target;
    _action = action;
}

- (void)setTouchView:(PCTouchOverlayView*)view {
    _touchView = view;   /* not retained: owned by the view controller's hierarchy */
}

/* Highlight the performance note while the heavy combination is active. */
- (void)updateNote {
    BOOL heavy = (g_pc_settings.msaa > 0 && g_pc_settings.render_scale > 100);
    _noteLabel.textColor = heavy ? [UIColor colorWithRed:1.0f green:0.65f blue:0.2f alpha:1.0f]
                                 : [UIColor colorWithWhite:1.0f alpha:0.65f];
}

/* Reflect the live g_pc_settings values in the controls. */
- (void)syncFromSettings {
    int i, sel;

    _fpsSwitch.on = g_pc_settings.show_fps ? YES : NO;

    sel = 0;
    for (i = 0; i < 4; i++) if (s_panel_msaa[i] == g_pc_settings.msaa) sel = i;
    _msaaSeg.selectedSegmentIndex = sel;

    sel = g_pc_settings.fps_target;
    if (sel < 0 || sel > 6) sel = 6;
    _fpsSeg.selectedSegmentIndex = sel;

    sel = PC_PANEL_SCALE_100_INDEX;
    for (i = 0; i < PC_PANEL_SCALE_COUNT; i++) if (s_panel_scale[i] == g_pc_settings.render_scale) sel = i;
    _scaleSeg.selectedSegmentIndex = sel;

    sel = PC_PANEL_TOUCH_100_INDEX;
    for (i = 0; i < PC_PANEL_TOUCH_COUNT; i++) if (s_panel_touch[i] == g_pc_settings.touch_scale) sel = i;
    _touchSeg.selectedSegmentIndex = sel;

    [self updateNote];
}

- (void)fpsSwitchChanged:(id)sender {
    g_pc_settings.show_fps = ((UISwitch*)sender).on ? 1 : 0;
}

- (void)msaaChanged:(id)sender {
    NSInteger i = ((UISegmentedControl*)sender).selectedSegmentIndex;
    if (i >= 0 && i < 4) g_pc_settings.msaa = s_panel_msaa[i];   /* applied on next launch */
    [self updateNote];
}

- (void)fpsTargetChanged:(id)sender {
    NSInteger v = ((UISegmentedControl*)sender).selectedSegmentIndex;
    if (v < 0 || v > 6) return;
    /* Same sequence as the in-game menu's MI_FPS_TARGET. */
    g_pc_settings.fps_target = (int)v;
    g_pc_fps_target = s_panel_fps_hz[v];
    g_pc_no_framelimit = (v == 5) ? 1 : 0;
    pc_dynamic_fps_reset();
}

- (void)renderScaleChanged:(id)sender {
    NSInteger i = ((UISegmentedControl*)sender).selectedSegmentIndex;
    if (i < 0 || i >= PC_PANEL_SCALE_COUNT) return;
    g_pc_settings.render_scale = s_panel_scale[i];
    [self updateNote];

    /* Recompute g_pc_render_w/h on the game thread (pc_platform_poll_events
     * handles SIZE_CHANGED with pc_platform_update_window_size()). */
    SDL_Event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = SDL_WINDOWEVENT;
    ev.window.type = SDL_WINDOWEVENT;
    ev.window.event = SDL_WINDOWEVENT_SIZE_CHANGED;
    pc_ios_push_event(&ev);
}

/* Live: re-lays out the on-screen controls right away (main thread, UIKit
 * only). The value is written to settings.ini when the panel is closed. */
- (void)touchScaleChanged:(id)sender {
    NSInteger i = ((UISegmentedControl*)sender).selectedSegmentIndex;
    if (i < 0 || i >= PC_PANEL_TOUCH_COUNT) return;
    g_pc_settings.touch_scale = s_panel_touch[i];
    [_touchView updateTouchScale];
}

- (void)doneTapped:(id)sender {
    (void)sender;
    if (_target && _action) [_target performSelector:_action withObject:self];
}

@end




/* ------------------------------------------------------------------------
 * PCViewController: landscape only, hosts PCGLView
 * ---------------------------------------------------------------------- */
@interface PCViewController : UIViewController {
    PCTouchOverlayView*  _touchView;        /* owned by the view hierarchy */
    UIButton*            _settingsButton;   /* owned by the view hierarchy */
    PCSettingsPanelView* _settingsPanel;    /* non-nil while the panel is open */
}
@end

@implementation PCViewController

- (void)loadView {
    CGRect b = [[UIScreen mainScreen] bounds];
    CGFloat w = b.size.width > b.size.height ? b.size.width : b.size.height;
    CGFloat h = b.size.width > b.size.height ? b.size.height : b.size.width;
    PCGLView* v = [[PCGLView alloc] initWithFrame:CGRectMake(0, 0, w, h)];
    self.view = v;

    /* Transparent touch-control overlay on top of the GL view (feeds
     * pc_ios_set_key). Plain UIKit/CoreGraphics; never touches GL. */
    PCTouchOverlayView* touch = [[PCTouchOverlayView alloc] initWithFrame:v.bounds];
    touch.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [v addSubview:touch];
    _touchView = touch;
    [touch release];

    /* Small translucent "Settings" button, top center (the top corners hold
     * the L / Z / R touch buttons). Added after the touch overlay so it gets
     * touches first. Slightly larger on iPad. */
    CGFloat s  = (w >= 700.0f) ? 1.4f : 1.0f;
    CGFloat bw = 76.0f * s, bh = 26.0f * s;
    UIButton* btn = [UIButton buttonWithType:UIButtonTypeCustom];
    btn.frame = CGRectMake(floorf((w - bw) * 0.5f), 6.0f * s, bw, bh);
    btn.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    btn.backgroundColor = [UIColor colorWithWhite:0.0f alpha:0.35f];
    btn.layer.cornerRadius = 6.0f * s;
    btn.layer.borderWidth = 1.0f;
    btn.layer.borderColor = [[UIColor colorWithWhite:1.0f alpha:0.45f] CGColor];
    [btn setTitle:@"Settings" forState:UIControlStateNormal];
    [btn setTitleColor:[UIColor colorWithWhite:1.0f alpha:0.85f] forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont boldSystemFontOfSize:12.0f * s];
    [btn addTarget:self action:@selector(openSettings:) forControlEvents:UIControlEventTouchUpInside];
    [v addSubview:btn];
    _settingsButton = btn;

    [v release];
}

- (void)openSettings:(id)sender {
    (void)sender;
    if (_settingsPanel) return;

    /* A finger may still be holding a virtual button or the stick. */
    [_touchView releaseAllKeys];

    PCSettingsPanelView* p = [[PCSettingsPanelView alloc] initWithFrame:self.view.bounds];
    [p setTarget:self action:@selector(closeSettings:)];
    [p setTouchView:_touchView];
    [self.view addSubview:p];
    _settingsPanel = p;
    [p release];
    _settingsButton.hidden = YES;
}

- (void)closeSettings:(id)sender {
    (void)sender;
    if (!_settingsPanel) return;
    [_settingsPanel removeFromSuperview];
    _settingsPanel = nil;
    _settingsButton.hidden = NO;
    pc_settings_save();   /* persist to settings.ini */
}

#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 60000
/* iOS 6 */
- (BOOL)shouldAutorotate {
    return YES;
}

- (NSUInteger)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskLandscape;
}
#endif

/* iOS 5 and earlier */
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o {
    return UIInterfaceOrientationIsLandscape(o);
}

- (BOOL)prefersStatusBarHidden {
    return YES;
}

@end

/* ------------------------------------------------------------------------
 * Game thread
 * ---------------------------------------------------------------------- */
static void* pc_ios_game_thread(void* arg) {
    (void)arg;
    int rc;
    @autoreleasepool {
        /* Relative asset paths (e.g. shaders/) are resolved against the cwd,
         * which on iOS is not the bundle. chdir is process-wide. */
        NSString* res = [[NSBundle mainBundle] resourcePath];
        if (!res || chdir([res fileSystemRepresentation]) != 0) {
            fprintf(stderr, "[PC] chdir(resourcePath=%s) failed: errno=%d (%s)\n",
                    res ? [res fileSystemRepresentation] : "(null)", errno, strerror(errno));
        } else {
            char cwd[1024];
            fprintf(stderr, "[PC] chdir ok: cwd=%s\n", getcwd(cwd, sizeof(cwd)) ? cwd : "(unknown)");
        }

        /* Resolve + log the ROM directory (cwd stays the bundle for shaders/). */
        (void)pc_ios_rom_dir();

        fprintf(stderr, "[PC] pc_game_main: calling (argc=%d)\n", s_argc);
        rc = pc_game_main(s_argc, s_argv);
    }
    fprintf(stderr, "[PC] pc_game_main returned %d; calling exit(%d) (game loop ended)\n", rc, rc);
    exit(rc);
    return NULL;
}

static void pc_ios_start_game_thread(void) {
    pthread_attr_t attr;
    pthread_t      tid;
    fprintf(stderr, "[PC] starting game thread (stack=%u bytes)\n", (unsigned)PC_IOS_GAME_STACK_SIZE);
    pthread_attr_init(&attr);
    pthread_attr_setstacksize(&attr, PC_IOS_GAME_STACK_SIZE);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    int rc = pthread_create(&tid, &attr, pc_ios_game_thread, NULL);
    pthread_attr_destroy(&attr);
    if (rc != 0) {
        fprintf(stderr, "[PC] pthread_create(game) failed: rc=%d (%s); calling exit(1)\n",
                rc, strerror(rc));
        exit(1);
    }
}

/* ------------------------------------------------------------------------
 * PCAppDelegate
 * ---------------------------------------------------------------------- */
@interface PCAppDelegate : UIResponder <UIApplicationDelegate> {
    UIWindow*         _window;
    PCViewController* _viewController;
}
@end

@implementation PCAppDelegate

- (BOOL)createGLResourcesForView:(PCGLView*)view {
    fprintf(stderr, "[PC] EAGLContext: creating (OpenGL ES 2.0)\n");
    EAGLContext* ctx = [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES2];
    fprintf(stderr, "[PC] EAGLContext: alloc/init -> %p\n", (void*)ctx);
    if (!ctx || ![EAGLContext setCurrentContext:ctx]) {
        fprintf(stderr, "[PC] Failed to create/activate OpenGL ES 2.0 EAGLContext (ctx=%p)\n", (void*)ctx);
        [ctx release];
        return NO;
    }

    /* Color renderbuffer backed by the CAEAGLLayer */
    glGenRenderbuffers(1, &s_color_rb);
    glBindRenderbuffer(GL_RENDERBUFFER, s_color_rb);
    if (![ctx renderbufferStorage:GL_RENDERBUFFER fromDrawable:(CAEAGLLayer*)view.layer]) {
        fprintf(stderr, "[PC] renderbufferStorage:fromDrawable: failed\n");
        [EAGLContext setCurrentContext:nil];
        [ctx release];
        return NO;
    }
    GLint w = 0, h = 0;
    glGetRenderbufferParameteriv(GL_RENDERBUFFER, GL_RENDERBUFFER_WIDTH,  &w);
    glGetRenderbufferParameteriv(GL_RENDERBUFFER, GL_RENDERBUFFER_HEIGHT, &h);
    if (w < h) {
        fprintf(stderr, "[PC] Warning: drawable is portrait (%dx%d); landscape expected\n", (int)w, (int)h);
    }

    /* Depth + stencil renderbuffer (packed 24/8, GL_OES_packed_depth_stencil) */
    glGenRenderbuffers(1, &s_depth_rb);
    glBindRenderbuffer(GL_RENDERBUFFER, s_depth_rb);
    glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH24_STENCIL8_OES, w, h);

    /* Layer FBO (use the real entry point: this is the FBO being registered) */
    glGenFramebuffers(1, &s_fbo);
    glBindFramebuffer(GL_FRAMEBUFFER, s_fbo);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, s_color_rb);
    /* Packed buffer is attached to both depth and stencil points */
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT,   GL_RENDERBUFFER, s_depth_rb);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_STENCIL_ATTACHMENT, GL_RENDERBUFFER, s_depth_rb);

    GLenum status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
    fprintf(stderr, "[PC] FBO status: 0x%x (%s), size=%dx%d\n", status,
            status == GL_FRAMEBUFFER_COMPLETE ? "COMPLETE" : "INCOMPLETE", (int)w, (int)h);
    if (status != GL_FRAMEBUFFER_COMPLETE) {
        fprintf(stderr, "[PC] Layer framebuffer incomplete: 0x%x\n", status);
        [EAGLContext setCurrentContext:nil];
        [ctx release];
        return NO;
    }

    s_backing_w = (int)w;
    s_backing_h = (int)h;
    s_context   = ctx;   /* keeps the +1 from alloc; released by SDL_GL_DeleteContext */
    pc_ios_set_screen_fbo(s_fbo);
    glFlush();

    /* Hand the context over to the game thread. */
    [EAGLContext setCurrentContext:nil];
    fprintf(stderr, "[PC] EAGL ready: %dx%d fbo=%u\n", (int)w, (int)h, s_fbo);
    return YES;
}

- (BOOL)application:(UIApplication*)application didFinishLaunchingWithOptions:(NSDictionary*)launchOptions {
    (void)launchOptions;
    fprintf(stderr, "[PC] didFinishLaunching\n");
    application.statusBarHidden = YES;
    application.idleTimerDisabled = YES;

    _window = [[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
    _viewController = [[PCViewController alloc] init];
#if defined(__IPHONE_OS_VERSION_MAX_ALLOWED) && __IPHONE_OS_VERSION_MAX_ALLOWED >= 40000
    _window.rootViewController = _viewController;
#else
    /* iOS 3.1.3 SDK: no rootViewController. MRC (-fno-objc-arc): the +1 from
     * alloc/init above is owned by the _viewController ivar (released in
     * -dealloc), so the controller stays alive although only its view is in
     * the window's hierarchy. */
    _viewController.view.frame = _window.bounds;
    [_window addSubview:_viewController.view];
#endif
    [_window makeKeyAndVisible];

    PCGLView* view = (PCGLView*)_viewController.view;
    if (![self createGLResourcesForView:view]) {
        fprintf(stderr, "[PC] GL setup failed (see the EAGLContext/renderbuffer/FBO message above); calling exit(1)\n");
        exit(1);
    }

    pc_ios_start_game_thread();
    return YES;
}

- (void)dealloc {
    [_viewController release];
    [_window release];
    [super dealloc];
}

@end

/* ------------------------------------------------------------------------
 * main
 * ---------------------------------------------------------------------- */
int main(int argc, char* argv[]) {
#ifdef PC_IOS_DEBUG_LOG
    pc_ios_redirect_output();
#endif
    fprintf(stderr, "[PC] main (argc=%d)\n", argc);
    s_argc = argc;
    s_argv = argv;
    NSSetUncaughtExceptionHandler(&pc_ios_uncaught_exception);
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([PCAppDelegate class]));
    }
}


/* ------------------------------------------------------------------------
 * SDL_GL_* (EAGL)
 * ---------------------------------------------------------------------- */
int SDL_GL_SetAttribute(SDL_GLattr attr, int value) {
    (void)attr; (void)value;
    return 0;   /* fixed config: GLES 2.0, RGBA8, 24/8 depth/stencil */
}

int SDL_GL_SetSwapInterval(int interval) {
    (void)interval;
    return 0;   /* presentRenderbuffer: is always vsynced by the compositor */
}

SDL_GLContext SDL_GL_CreateContext(SDL_Window* window) {
    (void)window;
    if (!s_context) {
        SDL_SetError("EAGLContext was not created by the app delegate");
        return NULL;
    }
    /* Make the app-delegate-created context current on the calling (game) thread. */
    if (![EAGLContext setCurrentContext:s_context]) {
        SDL_SetError("EAGLContext setCurrentContext failed");
        return NULL;
    }
    return (SDL_GLContext)s_context;
}

void SDL_GL_DeleteContext(SDL_GLContext context) {
    EAGLContext* ctx = (EAGLContext*)context;
    if (!ctx) return;
    if ([EAGLContext currentContext] == ctx) {
        [EAGLContext setCurrentContext:nil];
    }
    if (ctx == s_context) {
        s_context = nil;
        [ctx release];
    }
}

void SDL_GL_GetDrawableSize(SDL_Window* window, int* w, int* h) {
    (void)window;
    if (w) *w = s_backing_w;
    if (h) *h = s_backing_h;
}

void SDL_GL_SwapWindow(SDL_Window* window) {
    (void)window;
    EAGLContext* ctx = [EAGLContext currentContext];
    if (!ctx) ctx = s_context;
    if (!ctx) return;
    /* The renderer binds its own renderbuffers; re-bind the layer's color
     * renderbuffer so presentRenderbuffer: presents the right one. */
    glBindRenderbuffer(GL_RENDERBUFFER, s_color_rb);
    [ctx presentRenderbuffer:GL_RENDERBUFFER];
}

/* ------------------------------------------------------------------------
 * SDL_ShowMessageBox (UIAlertView dispatched to the main queue)
 *
 * Blocks the calling (game) thread until the user dismisses the alert. On the
 * main thread that would deadlock, so that case logs and fails instead.
 * ---------------------------------------------------------------------- */
@interface PCAlertHandler : NSObject <UIAlertViewDelegate> {
@public
#if PC_IOS_HAVE_GCD
    dispatch_semaphore_t sem;
#else
    NSCondition*         cond;      /* guards done; the game thread waits on it */
    BOOL                 done;
    NSString*            title;     /* request, consumed on the main thread */
    NSString*            message;
    NSArray*             titles;
#endif
    int                  chosen;   /* index into buttons[] */
}
#if !PC_IOS_HAVE_GCD
- (void)showAlert;                  /* main thread only */
#endif
@end

@implementation PCAlertHandler

- (void)alertView:(UIAlertView*)alertView clickedButtonAtIndex:(NSInteger)buttonIndex {
    (void)alertView;
    chosen = (int)buttonIndex;
}

- (void)alertView:(UIAlertView*)alertView didDismissWithButtonIndex:(NSInteger)buttonIndex {
    (void)buttonIndex;
    alertView.delegate = nil;
#if PC_IOS_HAVE_GCD
    dispatch_semaphore_signal(sem);
#else
    [cond lock];
    done = YES;
    [cond signal];
    [cond unlock];
#endif
}

#if !PC_IOS_HAVE_GCD
- (void)showAlert {
    UIAlertView* alert = [[UIAlertView alloc] initWithTitle:title
                                                    message:message
                                                   delegate:self
                                          cancelButtonTitle:nil
                                          otherButtonTitles:nil];
    /* addButtonWithTitle: indices match buttons[] order. */
    for (NSString* t in titles) {
        [alert addButtonWithTitle:t];
    }
    [alert show];
    [alert release];   /* UIKit retains it while visible */
}

- (void)dealloc {
    [cond release];
    [title release];
    [message release];
    [titles release];
    [super dealloc];
}
#endif

@end

static void pc_ios_log_message_box(const SDL_MessageBoxData* d) {
    fprintf(stderr, "[PC] MessageBox: %s: %s\n",
            d->title ? d->title : "", d->message ? d->message : "");
}

int SDL_ShowMessageBox(const SDL_MessageBoxData* messageboxdata, int* buttonid) {
    if (!messageboxdata) return SDL_SetError("NULL message box data");

    const SDL_MessageBoxData* d = messageboxdata;
    if ([NSThread isMainThread]) {
        /* Cannot block the main thread waiting on a main-queue alert. */
        pc_ios_log_message_box(d);
        return SDL_SetError("SDL_ShowMessageBox called on the main thread");
    }

    const int nbuttons = d->numbuttons;

    /* Result if dismissed without a button press: escape button, else first. */
    int fallback_idx = 0;
    for (int i = 0; i < nbuttons; i++) {
        if (d->buttons[i].flags & SDL_MESSAGEBOX_BUTTON_ESCAPEKEY_DEFAULT) {
            fallback_idx = i;
            break;
        }
    }

    PCAlertHandler* handler = [[PCAlertHandler alloc] init];
    handler->chosen = fallback_idx;
#if PC_IOS_HAVE_GCD
    handler->sem    = dispatch_semaphore_create(0);
    if (!handler->sem) {
        [handler release];
        pc_ios_log_message_box(d);
        return SDL_SetError("dispatch_semaphore_create failed");
    }
#else
    handler->cond = [[NSCondition alloc] init];
    handler->done = NO;
    if (!handler->cond) {
        [handler release];
        pc_ios_log_message_box(d);
        return SDL_SetError("NSCondition alloc failed");
    }
#endif

    NSString* title   = [NSString stringWithUTF8String:(d->title   ? d->title   : "")];
    NSString* message = [NSString stringWithUTF8String:(d->message ? d->message : "")];
    if (!title)   title   = @"";
    if (!message) message = @"";

    /* Copy button titles now so the block never touches caller memory. */
    NSMutableArray* titles = [NSMutableArray arrayWithCapacity:(nbuttons > 0 ? nbuttons : 1)];
    for (int i = 0; i < nbuttons; i++) {
        NSString* t = d->buttons[i].text ? [NSString stringWithUTF8String:d->buttons[i].text] : nil;
        [titles addObject:(t ? t : @"")];
    }
    if (nbuttons <= 0) {
        [titles addObject:@"OK"];
    }

#if PC_IOS_HAVE_GCD
    dispatch_async(dispatch_get_main_queue(), ^{
        UIAlertView* alert = [[UIAlertView alloc] initWithTitle:title
                                                        message:message
                                                       delegate:handler
                                              cancelButtonTitle:nil
                                              otherButtonTitles:nil];
        /* addButtonWithTitle: indices match buttons[] order. */
        for (NSString* t in titles) {
            [alert addButtonWithTitle:t];
        }
        [alert show];
        [alert release];   /* UIKit retains it while visible */
    });

    dispatch_semaphore_wait(handler->sem, DISPATCH_TIME_FOREVER);
#else
    /* No GCD / Blocks: hand the request to the main thread via a selector.
     * performSelectorOnMainThread: retains the handler until showAlert ran. */
    handler->title   = [title   retain];
    handler->message = [message retain];
    handler->titles  = [titles  retain];
    [handler performSelectorOnMainThread:@selector(showAlert)
                              withObject:nil
                           waitUntilDone:NO];

    [handler->cond lock];
    while (!handler->done) {
        [handler->cond wait];
    }
    [handler->cond unlock];
#endif

    int idx = handler->chosen;
    if (idx < 0 || (nbuttons > 0 && idx >= nbuttons)) idx = fallback_idx;
    if (buttonid) *buttonid = (nbuttons > 0) ? d->buttons[idx].buttonid : 0;

#if PC_IOS_HAVE_GCD
    dispatch_release(handler->sem);
#endif
    [handler release];
    return 0;
}

#endif /* PC_IOS */


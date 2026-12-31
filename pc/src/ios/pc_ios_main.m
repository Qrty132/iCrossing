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
#include <dispatch/dispatch.h>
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

/* Implemented by sdl_shim.m / pc_main.c */
int SDL_SetError(const char* fmt, ...);
int pc_game_main(int argc, char* argv[]);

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
 * Debug log: stdout/stderr are redirected to Documents/ac_debug.log at the
 * very start of main() (unbuffered), since a device launched over SSH has no
 * usable stderr and may die without a CrashReporter log.
 * ---------------------------------------------------------------------- */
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

    FILE* f1 = freopen(path, "w", stdout);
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
    NSArray* syms = [e callStackSymbols];
    for (NSString* s in syms) {
        fprintf(stderr, "[PC]   %s\n", [s UTF8String]);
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
        self.contentScaleFactor = 1.0f;
        self.multipleTouchEnabled = YES;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    }
    return self;
}

@end

/* ------------------------------------------------------------------------
 * PCViewController: landscape only, hosts PCGLView
 * ---------------------------------------------------------------------- */
@interface PCViewController : UIViewController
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
    [touch release];

    [v release];
}

/* iOS 6 */
- (BOOL)shouldAutorotate {
    return YES;
}

- (NSUInteger)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskLandscape;
}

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
    _window.rootViewController = _viewController;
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
    pc_ios_redirect_output();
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
    dispatch_semaphore_t sem;
    int                  chosen;   /* index into buttons[] */
}
@end

@implementation PCAlertHandler

- (void)alertView:(UIAlertView*)alertView clickedButtonAtIndex:(NSInteger)buttonIndex {
    (void)alertView;
    chosen = (int)buttonIndex;
}

- (void)alertView:(UIAlertView*)alertView didDismissWithButtonIndex:(NSInteger)buttonIndex {
    (void)buttonIndex;
    alertView.delegate = nil;
    dispatch_semaphore_signal(sem);
}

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
    handler->sem    = dispatch_semaphore_create(0);
    handler->chosen = fallback_idx;
    if (!handler->sem) {
        [handler release];
        pc_ios_log_message_box(d);
        return SDL_SetError("dispatch_semaphore_create failed");
    }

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

    int idx = handler->chosen;
    if (idx < 0 || (nbuttons > 0 && idx >= nbuttons)) idx = fallback_idx;
    if (buttonid) *buttonid = (nbuttons > 0) ? d->buttons[idx].buttonid : 0;

    dispatch_release(handler->sem);
    [handler release];
    return 0;
}

#endif /* PC_IOS */


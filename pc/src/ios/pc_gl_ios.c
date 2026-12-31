/* pc_gl_ios.c - iOS GL glue: layer FBO redirect for glBindFramebuffer(.., 0) */
#ifdef PC_IOS

#include "pc_gl_ios.h"

/* Reach the real OpenGLES entry point, not our wrapper macro. */
#undef glBindFramebuffer

#include <string.h>
#include <dlfcn.h>

/* Runtime extension flags; all 0 until pc_ios_gl_load_extensions() runs. */
int GLAD_GL_OES_vertex_array_object = 0;
int GLAD_GL_OES_depth24 = 0;
int GLAD_GL_OES_packed_depth_stencil = 0;
int GLAD_GL_OES_rgb8_rgba8 = 0;
int GLAD_GL_OES_texture_npot = 0;
int GLAD_GL_OES_get_program_binary = 0;
int GLAD_GL_OES_mapbuffer = 0;
int GLAD_GL_OES_element_index_uint = 0;
int GLAD_GL_OES_standard_derivatives = 0;
int GLAD_GL_EXT_discard_framebuffer = 0;

/* VAOs (GL_OES_vertex_array_object). The iOS 3.1.3 SDK does not declare these
 * entry points, so nothing can be taken by address at file scope: start NULL
 * and resolve in pc_ios_gl_load_extensions(). pc_gl_compat_init() then points
 * the generic pointers at the OES ones, or at its no-op stubs if still NULL. */
PFNGLGENVERTEXARRAYSPROC    glad_glGenVertexArrays      = NULL;
PFNGLBINDVERTEXARRAYPROC    glad_glBindVertexArray      = NULL;
PFNGLDELETEVERTEXARRAYSPROC glad_glDeleteVertexArrays   = NULL;
PFNGLGENVERTEXARRAYSPROC    glad_glGenVertexArraysOES    = NULL;
PFNGLBINDVERTEXARRAYPROC    glad_glBindVertexArrayOES    = NULL;
PFNGLDELETEVERTEXARRAYSPROC glad_glDeleteVertexArraysOES = NULL;

#ifndef GL_EXT_discard_framebuffer
/* SDK lacks glDiscardFramebufferEXT (iOS 3.1.3): runtime-resolved, else NULL. */
PFNGLDISCARDFRAMEBUFFEREXTPROC glad_glDiscardFramebufferEXT = NULL;
#endif

/* GLES3-only entry points: unavailable on iOS 6 (GLES 2.0). */
PFNGLMAPBUFFERRANGEPROC         glad_glMapBufferRange         = NULL;
PFNGLUNMAPBUFFERPROC            glad_glUnmapBuffer            = NULL;
PFNGLDRAWELEMENTSBASEVERTEXPROC glad_glDrawElementsBaseVertex = NULL;
PFNGLBLITFRAMEBUFFERPROC        glad_glBlitFramebuffer        = NULL;
PFNGLINVALIDATEFRAMEBUFFERPROC  glad_glInvalidateFramebuffer  = NULL;
PFNGLPROGRAMBINARYPROC          glad_glProgramBinary          = NULL;
PFNGLGETPROGRAMBINARYPROC       glad_glGetProgramBinary       = NULL;
PFNGLPROGRAMPARAMETERIPROC      glad_glProgramParameteri      = NULL;
PFNGLGETSTRINGIPROC             glad_glGetStringi             = NULL;

PFNGLPROGRAMBINARYPROC          glad_glProgramBinaryOES          = NULL;
PFNGLGETPROGRAMBINARYPROC       glad_glGetProgramBinaryOES       = NULL;
PFNGLDRAWELEMENTSBASEVERTEXPROC glad_glDrawElementsBaseVertexOES = NULL;

/* Whole-word match so "GL_OES_depth24" doesn't hit "GL_OES_depth24_foo". */
static int has_ext(const char* list, const char* name) {
    size_t n = strlen(name);
    const char* p = list;
    while (p && (p = strstr(p, name)) != NULL) {
        if ((p == list || p[-1] == ' ') && (p[n] == ' ' || p[n] == '\0'))
            return 1;
        p += n;
    }
    return 0;
}

void pc_ios_gl_load_extensions(void) {
    const char* exts = (const char*)glGetString(GL_EXTENSIONS);
    if (!exts) exts = "";
    GLAD_GL_OES_vertex_array_object = has_ext(exts, "GL_OES_vertex_array_object");
    GLAD_GL_OES_depth24             = has_ext(exts, "GL_OES_depth24");
    GLAD_GL_OES_packed_depth_stencil = has_ext(exts, "GL_OES_packed_depth_stencil");
    GLAD_GL_OES_rgb8_rgba8          = has_ext(exts, "GL_OES_rgb8_rgba8");
    GLAD_GL_OES_texture_npot        = has_ext(exts, "GL_OES_texture_npot");
    GLAD_GL_OES_get_program_binary  = has_ext(exts, "GL_OES_get_program_binary");
    GLAD_GL_OES_mapbuffer           = has_ext(exts, "GL_OES_mapbuffer");
    GLAD_GL_OES_element_index_uint  = has_ext(exts, "GL_OES_element_index_uint");
    GLAD_GL_OES_standard_derivatives = has_ext(exts, "GL_OES_standard_derivatives");
    GLAD_GL_EXT_discard_framebuffer = has_ext(exts, "GL_EXT_discard_framebuffer");

    /* Resolve entry points. SDKs that declare the extension link them
     * directly (iOS 5/6 behaviour unchanged); the iOS 3.1.3 SDK does not, so
     * look them up at runtime and only if the driver advertises the
     * extension. Anything unresolved stays NULL and callers fall back. */
#ifdef GL_OES_vertex_array_object
    glad_glGenVertexArraysOES    = glGenVertexArraysOES;
    glad_glBindVertexArrayOES    = glBindVertexArrayOES;
    glad_glDeleteVertexArraysOES = glDeleteVertexArraysOES;
#else
    if (GLAD_GL_OES_vertex_array_object) {
        glad_glGenVertexArraysOES    = (PFNGLGENVERTEXARRAYSPROC)dlsym(RTLD_DEFAULT, "glGenVertexArraysOES");
        glad_glBindVertexArrayOES    = (PFNGLBINDVERTEXARRAYPROC)dlsym(RTLD_DEFAULT, "glBindVertexArrayOES");
        glad_glDeleteVertexArraysOES = (PFNGLDELETEVERTEXARRAYSPROC)dlsym(RTLD_DEFAULT, "glDeleteVertexArraysOES");
        if (!glad_glGenVertexArraysOES || !glad_glBindVertexArrayOES || !glad_glDeleteVertexArraysOES) {
            glad_glGenVertexArraysOES = NULL;
            glad_glBindVertexArrayOES = NULL;
            glad_glDeleteVertexArraysOES = NULL;
            GLAD_GL_OES_vertex_array_object = 0;
        }
    }
#endif
    glad_glGenVertexArrays    = glad_glGenVertexArraysOES;
    glad_glBindVertexArray    = glad_glBindVertexArrayOES;
    glad_glDeleteVertexArrays = glad_glDeleteVertexArraysOES;

#ifndef GL_EXT_discard_framebuffer
    if (GLAD_GL_EXT_discard_framebuffer) {
        glad_glDiscardFramebufferEXT = (PFNGLDISCARDFRAMEBUFFEREXTPROC)dlsym(RTLD_DEFAULT, "glDiscardFramebufferEXT");
        if (!glad_glDiscardFramebufferEXT)
            GLAD_GL_EXT_discard_framebuffer = 0;
    }
#endif
}

static GLuint s_layer_fbo = 0;

void pc_ios_set_layer_fbo(GLuint fbo) {
    s_layer_fbo = fbo;
}

void pc_ios_set_screen_fbo(GLuint fbo) {
    pc_ios_set_layer_fbo(fbo);
}

GLuint pc_ios_get_layer_fbo(void) {
    return s_layer_fbo;
}

void pc_ios_glBindFramebuffer(GLenum target, GLuint framebuffer) {
    /* FBO 0 means "the screen" to the shared renderer; on iOS that is the
     * CAEAGLLayer-backed framebuffer. */
    if (framebuffer == 0) {
        framebuffer = s_layer_fbo;
    }
    glBindFramebuffer(target, framebuffer);
}

#endif /* PC_IOS */

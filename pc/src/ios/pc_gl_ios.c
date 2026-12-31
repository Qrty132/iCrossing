/* pc_gl_ios.c - iOS GL glue: layer FBO redirect for glBindFramebuffer(.., 0) */
#ifdef PC_IOS

#include "pc_gl_ios.h"

/* Reach the real OpenGLES entry point, not our wrapper macro. */
#undef glBindFramebuffer

#include <string.h>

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

/* VAOs: the real GL_OES_vertex_array_object entry points (glext.h). */
PFNGLGENVERTEXARRAYSPROC    glad_glGenVertexArrays      = glGenVertexArraysOES;
PFNGLBINDVERTEXARRAYPROC    glad_glBindVertexArray      = glBindVertexArrayOES;
PFNGLDELETEVERTEXARRAYSPROC glad_glDeleteVertexArrays   = glDeleteVertexArraysOES;
PFNGLGENVERTEXARRAYSPROC    glad_glGenVertexArraysOES    = glGenVertexArraysOES;
PFNGLBINDVERTEXARRAYPROC    glad_glBindVertexArrayOES    = glBindVertexArrayOES;
PFNGLDELETEVERTEXARRAYSPROC glad_glDeleteVertexArraysOES = glDeleteVertexArraysOES;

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

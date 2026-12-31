/* pc_gl_ios.h - OpenGL ES 2.0 header shim for iOS (replaces glad)
 *
 * On iOS there is no glad loader: GL entry points come straight from the
 * OpenGLES framework. This header is what pc_platform.h includes in place of
 * <glad/gles2.h> / <glad/gl.h>.
 *
 * iOS specifics handled here:
 *   - The "default framebuffer" (FBO 0) does not exist on iOS. Presentable
 *     pixels live in a renderbuffer attached to a framebuffer created by the
 *     app for the CAEAGLLayer. The shared renderer calls
 *     glBindFramebuffer(GL_FRAMEBUFFER, 0) expecting "the screen", so that
 *     call is redirected through pc_ios_glBindFramebuffer(), which substitutes
 *     the layer FBO registered with pc_ios_set_layer_fbo().
 *
 * Caveat: glGetIntegerv(GL_FRAMEBUFFER_BINDING) will report the layer FBO
 * name, not 0, while the "screen" is bound.
 */
#ifndef PC_GL_IOS_H
#define PC_GL_IOS_H

#include <OpenGLES/ES2/gl.h>
#include <OpenGLES/ES2/glext.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ---------------------------------------------------------------------------
 * glad-style compatibility layer.
 *
 * The shared renderer (pc_gl_compat.c, pc_gx.c, pc_gx_tev.c, pc_overlay.c,
 * pc_texture_pack.c) is written against glad's GLES2 loader: GLAD_GL_* extension
 * flags, glad_gl* function pointers and GLES3-only enums. iOS 6 is GLES 2.0
 * only, so emulate just enough of that surface:
 *   - GLES 3.x is never available (GLAD_GL_ES_VERSION_3_0 == 0), so the
 *     renderer always takes its GLES2 path.
 *   - GLES3-only entry points are NULL glad_gl* pointers (callers test them).
 *   - VAOs map onto the real GL_OES_vertex_array_object entry points.
 *   - GLAD_GL_OES_* / GLAD_GL_EXT_* flags are runtime ints filled in by
 *     pc_ios_gl_load_extensions() from glGetString(GL_EXTENSIONS).
 * ------------------------------------------------------------------------- */
#define GLAD_API_PTR            /* no calling-convention decoration on iOS */
#define GLAD_GL_ES_VERSION_3_0 0

/* Runtime extension flags (glad exposes these as writable ints). */
extern int GLAD_GL_OES_vertex_array_object;
extern int GLAD_GL_OES_depth24;
extern int GLAD_GL_OES_packed_depth_stencil;
extern int GLAD_GL_OES_rgb8_rgba8;
extern int GLAD_GL_OES_texture_npot;
extern int GLAD_GL_OES_get_program_binary;
extern int GLAD_GL_OES_mapbuffer;
extern int GLAD_GL_OES_element_index_uint;
extern int GLAD_GL_OES_standard_derivatives;
extern int GLAD_GL_EXT_discard_framebuffer;

/* Fill the GLAD_GL_* flags above. Needs a current GL context; call once after
 * the EAGLContext is made current and before pc_gl_compat_init(). */
void pc_ios_gl_load_extensions(void);

/* Function pointer types (glad naming). */
typedef void      (GLAD_API_PTR *PFNGLGENVERTEXARRAYSPROC)(GLsizei n, GLuint* arrays);
typedef void      (GLAD_API_PTR *PFNGLBINDVERTEXARRAYPROC)(GLuint array);
typedef void      (GLAD_API_PTR *PFNGLDELETEVERTEXARRAYSPROC)(GLsizei n, const GLuint* arrays);
typedef void*     (GLAD_API_PTR *PFNGLMAPBUFFERRANGEPROC)(GLenum target, GLintptr offset, GLsizeiptr length, GLbitfield access);
typedef GLboolean (GLAD_API_PTR *PFNGLUNMAPBUFFERPROC)(GLenum target);
typedef void      (GLAD_API_PTR *PFNGLDRAWELEMENTSBASEVERTEXPROC)(GLenum mode, GLsizei count, GLenum type, const void* indices, GLint basevertex);
typedef void      (GLAD_API_PTR *PFNGLBLITFRAMEBUFFERPROC)(GLint srcX0, GLint srcY0, GLint srcX1, GLint srcY1, GLint dstX0, GLint dstY0, GLint dstX1, GLint dstY1, GLbitfield mask, GLenum filter);
typedef void      (GLAD_API_PTR *PFNGLINVALIDATEFRAMEBUFFERPROC)(GLenum target, GLsizei numAttachments, const GLenum* attachments);
typedef void      (GLAD_API_PTR *PFNGLPROGRAMBINARYPROC)(GLuint program, GLenum binaryFormat, const void* binary, GLsizei length);
typedef void      (GLAD_API_PTR *PFNGLGETPROGRAMBINARYPROC)(GLuint program, GLsizei bufSize, GLsizei* length, GLenum* binaryFormat, void* binary);
typedef void      (GLAD_API_PTR *PFNGLPROGRAMPARAMETERIPROC)(GLuint program, GLenum pname, GLint value);
typedef const GLubyte* (GLAD_API_PTR *PFNGLGETSTRINGIPROC)(GLenum name, GLuint index);

/* VAOs: initialised to the real GL_OES_vertex_array_object entry points. The
 * *OES pointers keep the originals so pc_gl_compat_init() can re-point the
 * generic ones at its no-op stubs when the extension is absent. */
extern PFNGLGENVERTEXARRAYSPROC    glad_glGenVertexArrays;
extern PFNGLBINDVERTEXARRAYPROC    glad_glBindVertexArray;
extern PFNGLDELETEVERTEXARRAYSPROC glad_glDeleteVertexArrays;
extern PFNGLGENVERTEXARRAYSPROC    glad_glGenVertexArraysOES;
extern PFNGLBINDVERTEXARRAYPROC    glad_glBindVertexArrayOES;
extern PFNGLDELETEVERTEXARRAYSPROC glad_glDeleteVertexArraysOES;

/* GLES3-only entry points: always NULL on iOS 6. */
extern PFNGLMAPBUFFERRANGEPROC          glad_glMapBufferRange;
extern PFNGLUNMAPBUFFERPROC             glad_glUnmapBuffer;
extern PFNGLDRAWELEMENTSBASEVERTEXPROC  glad_glDrawElementsBaseVertex;
extern PFNGLBLITFRAMEBUFFERPROC         glad_glBlitFramebuffer;
extern PFNGLINVALIDATEFRAMEBUFFERPROC   glad_glInvalidateFramebuffer;
extern PFNGLPROGRAMBINARYPROC           glad_glProgramBinary;
extern PFNGLGETPROGRAMBINARYPROC        glad_glGetProgramBinary;
extern PFNGLPROGRAMPARAMETERIPROC       glad_glProgramParameteri;
extern PFNGLGETSTRINGIPROC              glad_glGetStringi;

/* OES aliases the compat layer tests for; not shipped in the iOS 6 SDK. */
extern PFNGLPROGRAMBINARYPROC           glad_glProgramBinaryOES;
extern PFNGLGETPROGRAMBINARYPROC        glad_glGetProgramBinaryOES;
extern PFNGLDRAWELEMENTSBASEVERTEXPROC  glad_glDrawElementsBaseVertexOES;

/* GL_EXT_discard_framebuffer: the iOS 3.1.3 SDK glext.h does not declare it
 * (iOS 4.0+ SDKs do, guarded by GL_EXT_discard_framebuffer). Where the SDK
 * lacks it, expose a runtime-resolved pointer (NULL unless the driver
 * advertises the extension) so callers can test it before calling. */
#ifndef GL_EXT_discard_framebuffer
typedef void (GLAD_API_PTR *PFNGLDISCARDFRAMEBUFFEREXTPROC)(GLenum target, GLsizei numAttachments, const GLenum* attachments);
extern PFNGLDISCARDFRAMEBUFFEREXTPROC glad_glDiscardFramebufferEXT;
#define glDiscardFramebufferEXT glad_glDiscardFramebufferEXT
#endif

/* Register the FBO wrapping the CAEAGLLayer's color renderbuffer. Call once
 * the layer storage has been (re)allocated; pass 0 to clear. */
void   pc_ios_set_layer_fbo(GLuint fbo);

/* Alias of pc_ios_set_layer_fbo(): register the "screen" FBO that
 * glBindFramebuffer(GL_FRAMEBUFFER, 0) maps to. Used by pc_ios_main.m. */
void   pc_ios_set_screen_fbo(GLuint fbo);

/* Currently registered layer FBO (0 if none registered yet). */
GLuint pc_ios_get_layer_fbo(void);

/* glBindFramebuffer replacement: binding name 0 binds the layer FBO. */
void   pc_ios_glBindFramebuffer(GLenum target, GLuint framebuffer);

#ifdef __cplusplus
}
#endif

/* Redirect every glBindFramebuffer call in game/platform code. Defined after
 * the GL headers so their own prototype is left untouched; pc_gl_ios.c
 * #undefs it to reach the real entry point. */
#define glBindFramebuffer pc_ios_glBindFramebuffer

/* Route the GL calls the renderer makes through the glad-style pointers. */
#define glGenVertexArrays         glad_glGenVertexArrays
#define glBindVertexArray         glad_glBindVertexArray
#define glDeleteVertexArrays      glad_glDeleteVertexArrays
#define glMapBufferRange          glad_glMapBufferRange
#define glUnmapBuffer             glad_glUnmapBuffer
#define glDrawElementsBaseVertex  glad_glDrawElementsBaseVertex
#define glBlitFramebuffer         glad_glBlitFramebuffer
#define glInvalidateFramebuffer   glad_glInvalidateFramebuffer
#define glProgramBinary           glad_glProgramBinary
#define glGetProgramBinary        glad_glGetProgramBinary
#define glProgramParameteri       glad_glProgramParameteri
#define glGetStringi              glad_glGetStringi

/* --- Constants: GLES2 has no core name, alias the extension value or the
 * GLES3 value (all values per the Khronos registry). ------------------------ */

/* VAO binding query (GL_OES_vertex_array_object, from glext.h). The iOS 3.1.3
 * SDK does not declare the extension; use the registry value there (only ever
 * queried when g_pc_has_vao is set). */
#ifndef GL_VERTEX_ARRAY_BINDING_OES
#define GL_VERTEX_ARRAY_BINDING_OES 0x85B5
#endif
#define GL_VERTEX_ARRAY_BINDING   GL_VERTEX_ARRAY_BINDING_OES

/* GLES2 has a single FBO target; there is no separate read/draw binding. */
#define GL_READ_FRAMEBUFFER       GL_FRAMEBUFFER
#define GL_DRAW_FRAMEBUFFER       GL_FRAMEBUFFER

/* Packed depth/stencil + sized color formats (OES_packed_depth_stencil,
 * OES_rgb8_rgba8). */
#define GL_DEPTH24_STENCIL8       GL_DEPTH24_STENCIL8_OES
#define GL_RGBA8                  GL_RGBA8_OES
#ifndef GL_DEPTH_STENCIL_ATTACHMENT
#define GL_DEPTH_STENCIL_ATTACHMENT 0x821A
#endif

/* Single-channel textures (EXT_texture_rg; the renderer only uses these on a
 * non-GLES2 context, so this exists purely to compile). */
#ifndef GL_R8
#  ifdef GL_R8_EXT
#    define GL_R8               GL_R8_EXT
#  else
#    define GL_R8               0x8229
#  endif
#endif
#ifndef GL_RED
#  ifdef GL_RED_EXT
#    define GL_RED              GL_RED_EXT
#  else
#    define GL_RED              0x1903
#  endif
#endif

#ifndef GL_NUM_EXTENSIONS
#define GL_NUM_EXTENSIONS                   0x821D
#endif

/* Program binary (GLES3 / GL_OES_get_program_binary). */
#ifndef GL_PROGRAM_BINARY_LENGTH
#define GL_PROGRAM_BINARY_LENGTH            0x8741
#endif
#ifndef GL_NUM_PROGRAM_BINARY_FORMATS
#define GL_NUM_PROGRAM_BINARY_FORMATS       0x87FE
#endif
#ifndef GL_PROGRAM_BINARY_FORMATS
#define GL_PROGRAM_BINARY_FORMATS           0x87FF
#endif
#ifndef GL_PROGRAM_BINARY_RETRIEVABLE_HINT
#define GL_PROGRAM_BINARY_RETRIEVABLE_HINT  0x8257
#endif

/* glMapBufferRange access bits (GL_EXT_map_buffer_range values; used by
 * pc_gx.c only behind a NULL-checked glMapBufferRange). */
#ifndef GL_MAP_READ_BIT_EXT
#define GL_MAP_READ_BIT_EXT                0x0001
#endif
#ifndef GL_MAP_WRITE_BIT_EXT
#define GL_MAP_WRITE_BIT_EXT               0x0002
#endif
#ifndef GL_MAP_INVALIDATE_RANGE_BIT_EXT
#define GL_MAP_INVALIDATE_RANGE_BIT_EXT    0x0004
#endif
#ifndef GL_MAP_UNSYNCHRONIZED_BIT_EXT
#define GL_MAP_UNSYNCHRONIZED_BIT_EXT      0x0020
#endif
#define GL_MAP_READ_BIT              GL_MAP_READ_BIT_EXT
#define GL_MAP_WRITE_BIT             GL_MAP_WRITE_BIT_EXT
#define GL_MAP_INVALIDATE_RANGE_BIT  GL_MAP_INVALIDATE_RANGE_BIT_EXT
#define GL_MAP_UNSYNCHRONIZED_BIT    GL_MAP_UNSYNCHRONIZED_BIT_EXT

#endif /* PC_GL_IOS_H */

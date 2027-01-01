/* GLSL ES 1.00 port of default.vert for GLES 2.0 GPUs (Mali-400 / Miyoo A30).
 * Keep the math in sync with default.vert. Differences:
 *  - attribute/varying, no layout(location) (pc_gx_tev binds locations)
 *  - no bitwise ops: u_light_mask is the active-light COUNT here (the CPU
 *    packs lights into slots 0..n-1), not the GX bitmask
 *  - per-TEV-stage texcoord selection (u_tevN_tc_src) happens here, so the
 *    fragment shader feeds untouched varyings straight into texture2D —
 *    Mali-400 fragment math is fp16, but direct varying lookups aren't. */
attribute vec3 a_position;
attribute vec3 a_normal;
attribute vec4 a_color0;
attribute vec2 a_texcoord0;
uniform mat4 u_projection;
uniform mat4 u_modelview;
uniform mat3 u_normal_mtx;
uniform vec4 u_texmtx_row0;
uniform vec4 u_texmtx_row1;
uniform int u_texmtx_enable;
uniform vec4 u_texmtx1_row0;
uniform vec4 u_texmtx1_row1;
uniform int u_texmtx1_enable;
uniform int u_texgen_src0;  /* 1=GX_TG_NRM, 4=GX_TG_TEX0, etc. */
uniform int u_texgen_src1;
uniform int u_tev0_tc_src;
uniform int u_tev1_tc_src;
uniform int u_tev2_tc_src;
/* Per-vertex GX lighting */
uniform int u_lighting_enabled;
uniform int u_light_mask;
uniform vec3 u_light_pos[8];
uniform vec4 u_light_color[8];
uniform int u_diff_fn;
uniform int u_attn_fn;
uniform vec3 u_light_dir[8];
uniform vec3 u_light_a[8];  /* angular attenuation: a0, a1, a2 */
uniform vec3 u_light_k[8];  /* distance attenuation: k0, k1, k2 */
varying vec4 v_color;
varying vec2 v_stc0;
varying vec2 v_stc1;
varying vec2 v_stc2;
varying float v_fog_z;
varying vec3 v_light_accum;  /* per-vertex light contributions (ambient added in frag) */
void main() {
    /* Positions / eye space stay at the default (highp) vertex precision. */
    vec4 eyePos = u_modelview * vec4(a_position, 1.0);
    gl_Position = u_projection * eyePos;
    v_fog_z = -eyePos.z;
    v_color = a_color0;

    bool lit = (u_lighting_enabled != 0 && u_light_mask != 0);
    /* tc1 is only consumed when some TEV stage selects texgen unit 1
     * (u_tevN_tc_src != 0; unused stages are uploaded as 0). */
    bool use_tc1 = (u_tev0_tc_src != 0 || u_tev1_tc_src != 0 || u_tev2_tc_src != 0);

    /* The normal is only needed for lighting or GX_TG_NRM texgen. */
    vec3 N = vec3(0.0, 0.0, 1.0);
    if (lit || u_texgen_src0 == 1 || (use_tc1 && u_texgen_src1 == 1))
        N = normalize(u_normal_mtx * a_normal);

    /* Compute per-vertex light contributions */
    v_light_accum = vec3(0.0);
    if (lit) {
        /* u_light_mask is the COUNT of active lights on this path (the CPU
         * packs them into slots 0..n-1), so there is no mod/floor bit
         * peeling: a constant-bound loop with an early break that the
         * compiler can unroll, indexing u_light_* by the loop counter. */
        bool do_diff_clamp = (u_diff_fn == 2);
        bool do_diff_sign = (u_diff_fn == 1);
        /* GXAttnFn: GX_AF_SPEC=0, GX_AF_SPOT=1, GX_AF_NONE=2 */
        bool do_spot = (u_attn_fn == 1);
        for (int i = 0; i < 8; i++) {
            if (i >= u_light_mask) break;  /* no lights left */
            vec3 lv = u_light_pos[i] - eyePos.xyz;
            float d = length(lv);
            vec3 L = (d > 0.0001) ? lv / d : vec3(0.0, 0.0, 1.0);
            /* Diffuse: GX_DF_NONE=0, GX_DF_SIGN=1, GX_DF_CLAMP=2 */
            float diff = 1.0;
            if (do_diff_clamp)     diff = max(0.0, dot(N, L));
            else if (do_diff_sign) diff = dot(N, L);
            /* Attenuation: the spot/distance path runs only for GX_AF_SPOT
             * (u_attn_fn == 1); GX_AF_NONE (2) and GX_AF_SPEC (0) skip it. */
            float atten = 1.0;
            if (do_spot) {
                /* u_light_dir is normalized on the CPU at upload time
                 * (zero vector stays zero -> no spot term). */
                vec3 ld = u_light_dir[i];
                if (dot(ld, ld) > 0.5) {
                    float ca = dot(L, ld);
                    float spot = u_light_a[i].x + u_light_a[i].y * ca + u_light_a[i].z * ca * ca;
                    float dk = u_light_k[i].x + u_light_k[i].y * d + u_light_k[i].z * d * d;
                    atten = (dk > 0.0001) ? clamp(spot / dk, 0.0, 1.0) : 1.0;
                }
            }
            v_light_accum += u_light_color[i].rgb * diff * atten;
        }
    }
    vec2 tc0, tc1;
    vec4 src0 = (u_texgen_src0 == 1) ? vec4(N, 1.0) : vec4(a_texcoord0, 0.0, 1.0);
    if (u_texmtx_enable != 0) {
        tc0 = vec2(dot(u_texmtx_row0, src0), dot(u_texmtx_row1, src0));
    } else {
        tc0 = src0.xy;
    }
    if (!use_tc1) {
        /* No stage reads tc1: skip the texgen-1 / texmtx1 math entirely. */
        tc1 = tc0;
    } else if (u_texgen_src1 == u_texgen_src0 && u_texmtx1_enable == 0 && u_texmtx_enable == 0) {
        tc1 = tc0;  /* same source, no matrices: identical result */
    } else {
        vec4 src1 = (u_texgen_src1 == 1) ? vec4(N, 1.0) : vec4(a_texcoord0, 0.0, 1.0);
        if (u_texmtx1_enable != 0) {
            tc1 = vec2(dot(u_texmtx1_row0, src1), dot(u_texmtx1_row1, src1));
        } else {
            tc1 = src1.xy;
        }
    }
    v_stc0 = (u_tev0_tc_src == 0) ? tc0 : tc1;
    v_stc1 = (u_tev1_tc_src == 0) ? tc0 : tc1;
    v_stc2 = (u_tev2_tc_src == 0) ? tc0 : tc1;
}

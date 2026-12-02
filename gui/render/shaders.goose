// The viewport's GLSL (Controls/ModelViewport.cs's shaders, in GLSL 450 for
// SDL_GPU): lit meshes with optional normal maps and terrain layers, the
// sky, the water plane and the floor grid. Colours are tone mapped and
// gamma corrected in the shader, as the original did, and blended output is
// premultiplied so the target keeps an alpha of 1 for the ui to show.

namespace render;

let FINISH = """
    vec3 finish(vec3 c) {
        c = c / (c + vec3(1.0)) * 1.6;
        return pow(clamp(c, 0.0, 1.0), vec3(1.0 / 2.2));
    }
    vec3 apply_fog(vec3 c, vec4 fog, float dist) {
        float f = 1.0 - exp(-pow(dist * fog.w, 2.0));
        return mix(c, fog.rgb, clamp(f, 0.0, 1.0));
    }
    """;

let MESH_INPUTS = """
    layout(location = 0) in vec3 a_pos;
    layout(location = 1) in vec4 a_normal;
    layout(location = 2) in vec2 a_uv;
    layout(location = 3) in vec2 a_uv1;
    layout(location = 4) in vec4 a_tint;
    layout(set = 1, binding = 0) uniform Transform { mat4 u_mvp; mat4 u_model; };
    layout(location = 0) out vec3 v_world;
    layout(location = 1) out vec3 v_normal;
    layout(location = 2) out vec2 v_uv;
    layout(location = 3) out vec2 v_uv1;
    layout(location = 4) out float v_alpha;
    layout(location = 5) out vec3 v_tint;
    void emit(vec4 local, vec3 n) {
        v_world = (u_model * local).xyz;
        v_normal = mat3(u_model[0].xyz, u_model[1].xyz, u_model[2].xyz) * n;
        v_uv = a_uv;
        v_uv1 = a_uv1;
        v_alpha = a_normal.w;
        v_tint = a_tint.rgb;
        gl_Position = u_mvp * local;
    }
    """;

let MESH_VS = embed_shader("vert", MESH_INPUTS, """
    void main() { emit(vec4(a_pos, 1.0), a_normal.xyz); }
    """);

let MESH_INSTANCED_VS = embed_shader("vert", MESH_INPUTS, """
    layout(location = 5) in vec4 a_i0;
    layout(location = 6) in vec4 a_i1;
    layout(location = 7) in vec4 a_i2;
    layout(location = 8) in vec4 a_i3;
    // The normal goes through the cofactor matrix of the instance's basis,
    // transpose(inverse(basis)) times its determinant, signed so a mirrored
    // basis keeps the normal's side: HLSL has no inverse(), and the
    // fragment shader normalizes anyway.
    void main() {
        mat4 inst = mat4(a_i0, a_i1, a_i2, a_i3);
        vec3 c0 = a_i0.xyz;
        vec3 c1 = a_i1.xyz;
        vec3 c2 = a_i2.xyz;
        mat3 cofactor = mat3(cross(c1, c2), cross(c2, c0), cross(c0, c1));
        emit(inst * vec4(a_pos, 1.0), cofactor * a_normal.xyz * sign(dot(c0, cross(c1, c2))));
    }
    """);

// The mesh fragment shader. MESH_SOLID_FS is the same without its discards,
// for opaque draws that are not cut out: a shader that can discard makes
// the GPU shade a fragment before its depth test, so hidden ones cost too.
let MESH_FS_SOURCE = """
    layout(location = 0) in vec3 v_world;
    layout(location = 1) in vec3 v_normal;
    layout(location = 2) in vec2 v_uv;
    layout(location = 3) in vec2 v_uv1;
    layout(location = 4) in float v_alpha;
    layout(location = 5) in vec3 v_tint;
    layout(set = 2, binding = 0) uniform sampler2D u_tex;
    layout(set = 2, binding = 1) uniform sampler2D u_normal_tex;
    layout(set = 2, binding = 2) uniform sampler2D u_mask;
    layout(set = 2, binding = 3) uniform sampler2D u_layer0;
    layout(set = 2, binding = 4) uniform sampler2D u_layer1;
    layout(set = 2, binding = 5) uniform sampler2D u_layer2;
    layout(set = 2, binding = 6) uniform sampler2D u_layer3;
    layout(set = 3, binding = 0) uniform Scene {
        vec4 u_light; vec4 u_light_color; vec4 u_fill; vec4 u_sky_ambient;
        vec4 u_ground_ambient; vec4 u_fog; vec4 u_eye;
    };
    layout(set = 3, binding = 1) uniform Draw { ivec4 u_flags; ivec4 u_layers; };
    layout(location = 0) out vec4 result;

    vec3 perturb(vec3 n, vec3 p, vec2 uv) {
        vec2 xy = texture(u_normal_tex, uv).xy * 2.0 - 1.0;
        xy.y = -xy.y;
        vec3 m = vec3(xy, sqrt(max(0.0, 1.0 - dot(xy, xy))));
        vec3 dp1 = dFdx(p);
        vec3 dp2 = dFdy(p);
        vec2 duv1 = dFdx(uv);
        vec2 duv2 = dFdy(uv);
        vec3 dp2perp = cross(dp2, n);
        vec3 dp1perp = cross(n, dp1);
        vec3 t = dp2perp * duv1.x + dp1perp * duv2.x;
        vec3 b = dp2perp * duv1.y + dp1perp * duv2.y;
        float len = max(dot(t, t), dot(b, b));
        if (len < 1e-20) return n;
        float inv = inversesqrt(len);
        return normalize(mat3(t * inv, b * inv, n) * m);
    }

    void main() {
        bool has_tex = u_flags.x == 1;
        bool has_normal = u_flags.y == 1;
        bool cutout = u_flags.z == 1;
        bool blend = u_flags.w == 1;
        int layers = u_layers.x;
        vec4 base = has_tex ? texture(u_tex, v_uv) : vec4(0.62, 0.64, 0.68, 1.0);
        if (layers > 0) {
            vec4 w = texture(u_mask, v_uv);
            vec3 l0 = texture(u_layer0, v_uv1).rgb;
            vec3 l1 = layers > 1 ? texture(u_layer1, v_uv1).rgb : l0;
            vec3 l2 = layers > 2 ? texture(u_layer2, v_uv1).rgb : l0;
            vec3 l3 = layers > 3 ? texture(u_layer3, v_uv1).rgb : l2;
            vec3 near_mix = mix(l0, l1, w.b);
            vec3 far_mix = mix(l2, l3, w.b);
            base = vec4(mix(near_mix, far_mix, w.g), 1.0);
        }
        base.rgb *= v_tint;
        #ifndef SOLID
        if (cutout && base.a < 0.5) discard;
        #endif
        if (blend) base.a *= v_alpha;
        #ifndef SOLID
        if (blend && base.a < 0.02) discard;
        #endif
        vec3 albedo = pow(base.rgb, vec3(2.2));

        vec3 v = normalize(u_eye.xyz - v_world);
        vec3 n = normalize(v_normal);
        if (dot(n, v) < 0.0) n = -n;

        // Cavity: how fast the normal bends across the pixel, along the
        // surface, darkens creases and lifts edges, as Blender's viewport does.
        vec3 dpx = dFdx(v_world);
        vec3 dpy = dFdy(v_world);
        float lx = length(dpx);
        float ly = length(dpy);
        float curv = 0.0;
        if (lx > 1e-6) curv += dot(dFdx(n), dpx / lx);
        if (ly > 1e-6) curv += dot(dFdy(n), dpy / ly);
        float cavity = clamp(1.0 + clamp(curv, -1.0, 1.0) * (has_tex ? 0.14 : 0.28), 0.72, 1.28);

        if (has_normal) n = perturb(n, v_world - u_eye.xyz, v_uv);

        vec3 key = normalize(u_light.xyz);
        float d_key = max(dot(n, key), 0.0);
        float d_fill = max(dot(n, normalize(u_fill.xyz)), 0.0) * u_fill.w;
        vec3 ambient = mix(u_ground_ambient.rgb, u_sky_ambient.rgb, n.y * 0.5 + 0.5);
        vec3 h = normalize(key + v);
        float spec = pow(max(dot(n, h), 0.0), 48.0) * (has_tex ? 0.22 : 0.28) * step(0.0, d_key);
        float rim = pow(1.0 - max(dot(n, v), 0.0), 3.0) * 0.16;

        vec3 color = albedo * cavity * (ambient + u_light_color.rgb * d_key + vec3(0.55, 0.65, 0.8) * d_fill)
            + u_light_color.rgb * spec + ambient * rim;
        color = apply_fog(color, u_fog, length(u_eye.xyz - v_world));
        float a = blend ? base.a : 1.0;
        result = vec4(finish(color) * a, a);
    }
    """;

let MESH_FS = embed_shader("frag", FINISH, MESH_FS_SOURCE);
let MESH_SOLID_FS = embed_shader("frag", "#define SOLID", FINISH, MESH_FS_SOURCE);

// The sky at the far plane, drawn after the opaque meshes, so only the
// pixels they leave are shaded.
let SKY_VS = embed_shader("vert", """
    layout(location = 0) out vec2 v_ndc;
    void main() {
        vec2 p = vec2(gl_VertexIndex == 1 ? 3.0 : -1.0, gl_VertexIndex == 2 ? 3.0 : -1.0);
        v_ndc = p;
        gl_Position = vec4(p, 1.0, 1.0);
    }
    """);

let SKY_FS = embed_shader("frag", FINISH, """
    layout(location = 0) in vec2 v_ndc;
    layout(set = 3, binding = 0) uniform Sky {
        mat4 u_inv_vp; vec4 u_eye; vec4 u_sun; vec4 u_sun_color; vec4 u_zenith; vec4 u_horizon; vec4 u_night;
    };
    layout(location = 0) out vec4 result;

    float hash(vec3 p) {
        p = fract(p * 0.3183099 + 0.1);
        p *= 17.0;
        return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
    }

    void main() {
        vec4 far_point = u_inv_vp * vec4(v_ndc, 1.0, 1.0);
        vec3 dir = normalize(far_point.xyz / far_point.w - u_eye.xyz);
        float h = dir.y;
        vec3 sky = mix(u_horizon.rgb, u_zenith.rgb, pow(clamp(h, 0.0, 1.0), 0.45));
        if (h < 0.0) sky = mix(u_horizon.rgb, u_horizon.rgb * 0.45, clamp(-h * 4.0, 0.0, 1.0));
        vec3 sun = normalize(u_sun.xyz);
        float s = max(dot(dir, sun), 0.0);
        sky += u_sun_color.rgb * (pow(s, 900.0) * 24.0 + pow(s, 12.0) * 0.22 + pow(s, 3.0) * 0.08);
        float m = max(dot(dir, -sun), 0.0);
        sky += vec3(0.75, 0.8, 0.9) * pow(m, 1400.0) * 6.0 * u_night.x;
        if (h > 0.0) {
            vec3 cell = floor(dir * 900.0);
            float star = step(0.9985, hash(cell));
            sky += vec3(star) * smoothstep(0.6, 1.0, u_night.x) * smoothstep(0.05, 0.3, h) * (0.2 + 0.5 * hash(cell + 7.0));
        }
        result = vec4(finish(sky), 1.0);
    }
    """);

let WATER_VS = embed_shader("vert", """
    layout(set = 1, binding = 0) uniform Water { mat4 u_vp; vec4 u_area; };
    layout(location = 0) out vec3 v_world;
    void main() {
        int i = gl_VertexIndex;
        vec2 p = vec2((i == 1 || i == 2 || i == 4) ? 1.0 : -1.0, (i == 2 || i == 4 || i == 5) ? 1.0 : -1.0);
        v_world = vec3(u_area.x + p.x * u_area.w, u_area.y, u_area.z + p.y * u_area.w);
        gl_Position = u_vp * vec4(v_world, 1.0);
    }
    """);

let WATER_FS = embed_shader("frag", FINISH, """
    layout(location = 0) in vec3 v_world;
    layout(set = 3, binding = 0) uniform WaterLight {
        vec4 u_eye; vec4 u_light; vec4 u_light_color; vec4 u_zenith; vec4 u_horizon; vec4 u_deep; vec4 u_fog;
    };
    layout(location = 0) out vec4 result;
    void main() {
        vec2 p = v_world.xz;
        vec3 n = normalize(vec3(
            sin(p.x * 0.21 + p.y * 0.13) * 0.035 + sin(p.x * 0.83 - p.y * 0.57) * 0.018 + sin(p.x * 2.7 + p.y * 1.9) * 0.008,
            1.0,
            cos(p.y * 0.19 - p.x * 0.11) * 0.035 + cos(p.y * 0.77 + p.x * 0.49) * 0.018 + cos(p.y * 2.3 - p.x * 2.1) * 0.008));
        vec3 v = normalize(u_eye.xyz - v_world);
        float f = 0.02 + 0.98 * pow(1.0 - max(dot(n, v), 0.0), 5.0);
        vec3 r = reflect(-v, n);
        vec3 sky = mix(u_horizon.rgb, u_zenith.rgb, pow(clamp(r.y, 0.0, 1.0), 0.45));
        vec3 spec = u_light_color.rgb * pow(max(dot(r, normalize(u_light.xyz)), 0.0), 350.0) * 5.0;
        vec3 color = mix(u_deep.rgb, sky, f) + spec;
        color = apply_fog(color, u_fog, length(u_eye.xyz - v_world));
        float a = mix(0.82, 1.0, f);
        result = vec4(finish(color) * a, a);
    }
    """);

let GRID_VS = embed_shader("vert", """
    layout(location = 0) in vec3 a_pos;
    layout(set = 1, binding = 0) uniform Grid { mat4 u_mvp; };
    void main() { gl_Position = u_mvp * vec4(a_pos, 1.0); }
    """);

let GRID_FS = embed_shader("frag", """
    layout(location = 0) out vec4 result;
    void main() { result = vec4(0.42, 0.42, 0.46, 1.0); }
    """);

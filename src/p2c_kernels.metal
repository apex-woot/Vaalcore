#include <metal_stdlib>
using namespace metal;
// Compute versions of the PoE2 post-processing pixel shaders that src/passes.m replaces (p2c_kinds.h), validated
// bit-exact against the game's passes. A dispatch writes the pass's viewport (Pass) of the colour target (texture 0);
// buffer 2 is the pass's top-level argument buffer as the game bound it for the pixel shader.
// Metal Shader Converter top-level argument buffer entries (no root signature): 24 bytes each.
struct TexE { ulong va; texture2d<float> t; ulong meta; };
struct BufE { constant uint4 *p; ulong id; ulong meta; };
struct SmpE { sampler s; ulong id; ulong meta; };
struct AB_TCS { TexE t0; BufE b0; SmpE s0; };
struct AB_TC { TexE t0; BufE b0; };
struct Pass { int2 origin; uint2 size; };

// ApplyBlur (PS 1fd2ce2adaef389c): separable gaussian x triangle weights in pow space.
kernel void apply_blur(constant AB_TCS &ab [[buffer(2)]], constant Pass &ps [[buffer(3)]],
                       texture2d<float, access::write> out [[texture(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= ps.size.x || gid.y >= ps.size.y) return;
    const int2 px = int2(gid) + ps.origin;
    const float2 pos = float2(px) + 0.5f;
    constant uint4 *cb = ab.b0.p;
    const float2 inv = 1.0f / float2(as_type<int2>(cb[0].xy));
    const float4 c1 = as_type<float4>(cb[1]);
    const float4 c2 = as_type<float4>(cb[2]);
    const int rx = int(c1.x + 0.5f), ry = int(c1.y + 0.5f);
    const bool horiz = rx > ry;
    const int r = max(rx, ry);
    const float lod = float(as_type<int>(cb[2].z));
    float4 sum = 0.0f; float wsum = 1.0e-5f;
    if (!(r < -r)) {
        const float rp1 = float(r) + 1.0f;
        for (int i = -r; ; i++) {
            const float2 o = horiz ? float2(float(i), 0.0f) : float2(0.0f, float(i));
            const float4 s = ab.t0.t.sample(ab.s0.s, (o + pos) * inv, level(lod));
            const float g = exp2(float(-(i * i)) * 1.44269502f * c2.y);
            const float w = ((rp1 - float(abs(i))) / rp1) * g;
            sum += exp2(log2(abs(s)) * c2.x) * w;
            wsum += w;
            if (!(i < r)) break;
        }
    }
    out.write(exp2(log2(sum / wsum) * (1.0f / c2.x)), uint2(px));
}

// Resample (PS eab274e9fbc91889): box filter over n x n source texels.
kernel void resample(constant AB_TCS &ab [[buffer(2)]], constant Pass &ps [[buffer(3)]],
                     texture2d<float, access::write> out [[texture(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= ps.size.x || gid.y >= ps.size.y) return;
    const int2 px = int2(gid) + ps.origin;
    const float2 p = float2(px);  // SV_Position - 0.5
    constant float4 *cb = (constant float4 *)ab.b0.p;
    const float2 n = floor((cb[0].xy * cb[1].xy) / cb[2].xy + 0.5f);
    const float2 base = n * p;
    const float w = 1.0f / (floor(n.y + 0.5f) * floor(n.x + 0.5f) + 1.0e-5f);
    const float bx = n.x - 0.5f, by = n.y - 0.5f;
    const float4 c4 = cb[4];
    float4 sum = 0.0f;
    if (bx > 0.0f) {
        for (float oy = 0.0f; ; ) {
            if (by > 0.0f) {
                for (float ox = 0.0f; ; ) {
                    const float2 uv = float2(base.x + 0.5f + ox + c4.x, base.y + 0.5f + oy + c4.y) / cb[1].xy;
                    sum += ab.t0.t.sample(ab.s0.s, uv, level(c4.z)) * w;
                    ox += 1.0f;
                    if (!(ox < by)) break;
                }
            }
            oy += 1.0f;
            if (!(oy < bx)) break;
        }
    }
    out.write(sum, uint2(px));
}

// DepthMinmax (PS f2aff0544d18ecd6): min/max over a (2k+s)^2 window of texel loads (out of bounds read 0, as D3D).
kernel void depth_minmax(constant AB_TC &ab [[buffer(2)]], constant Pass &ps [[buffer(3)]],
                         texture2d<float, access::write> out [[texture(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= ps.size.x || gid.y >= ps.size.y) return;
    const int2 px = int2(gid) + ps.origin;
    constant uint4 *cb = ab.b0.p;
    const uint s = cb[0].w / cb[0].z;
    const int k = as_type<int>(cb[1].x);
    const int hi = k + int(s);
    const int2 base = int2(s) * px;
    texture2d<float> t = ab.t0.t;
    const int2 tsz = int2(t.get_width(), t.get_height());
    float mn = 1.0e5f, mx0 = -1.0e5f, mx1 = -1.0e5f;
    if (hi > -k) {
        for (int y = -k; ; ) {
            for (int x = -k; ; ) {
                const int2 c = int2(x, y) + base;
                float2 v = 0.0f;
                if (all(c >= 0) && all(c < tsz)) v = t.read(uint2(c)).xy;
                mn = min(v.x, mn); mx0 = max(v.x, mx0); mx1 = max(v.y, mx1);
                x++;
                if (!(x < hi)) break;
            }
            y++;
            if (!(y < hi)) break;
        }
    }
    out.write(float4(mn, cb[0].z == 1 ? mx0 : mx1, 0.0f, 0.0f), uint2(px));
}

// A render pass's clear, for passes that clear the whole target but draw into part of it.
kernel void p2c_clear(texture2d<float, access::write> out [[texture(0)]], constant float4 &color [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
    out.write(color, gid);
}

struct AB_TTC { TexE t0; TexE t1; BufE b0; };
static inline float4 ld(texture2d<float> t, int2 c) {
    return (all(c >= 0) && c.x < int(t.get_width()) && c.y < int(t.get_height())) ? t.read(uint2(c)) : float4(0.0f);
}
// View depth from a depth-buffer value and normalized screen position (inverse projection rows in c4..c7 .zw).
static inline float view_z(float d, float nx, float ny, float4 ca, float4 cb, float4 cc, float4 cd) {
    const float num = fma(d, cc.z, fma(ny, cb.z, nx * ca.z)) + cd.z;
    float den = fma(d, cc.w, fma(ny, cb.w, nx * ca.w)) + cd.w;
    den = abs(den) > 0.0f ? den : 1.0e-7f;
    return num / den;
}

// ApplyBlur, depth-aware variant (PS 409e20de87b664fd): separable bilateral blur in pow space.
kernel void blur_depth(constant AB_TTC &ab [[buffer(2)]], constant Pass &ps [[buffer(3)]],
                       texture2d<float, access::write> out [[texture(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= ps.size.x || gid.y >= ps.size.y) return;
    const int2 px = int2(gid) + ps.origin;
    const float2 pos = float2(px) + 0.5f;
    constant uint4 *cu = ab.b0.p;
    constant float4 *cf = (constant float4 *)cu;
    const float e = exp2(float(cu[11].x));
    const uint2 ip = uint2(pos);
    const float d0 = ld(ab.t1.t, int2(ip)).x;
    const uint eu = uint(e);
    const float sx = float(cu[0].x / eu) * cf[9].x;
    const float sy = float(cu[0].y / eu) * cf[9].y;
    const float ry = 1.0f / sy;
    const float fx = float(ip.x), fy = float(ip.y);
    const float4 c5 = cf[5], c6 = cf[6], c7 = cf[7], c8 = cf[8];
    const float k = 2.0f / sx;
    const float z0 = view_z(d0, k * fx - 1.0f, (1.0f - ry * fy) * 2.0f - 1.0f, c5, c6, c7, c8);
    const uint a = uint(cf[10].x + 0.5f), b = uint(cf[10].y + 0.5f);
    const bool horiz = a > b;
    const float dx = horiz ? 1.0f : 0.0f, dy = horiz ? 0.0f : 1.0f;
    const uint m = max(a, b), count = (m << 1) | 1u;
    const float p = cf[11].y;
    const float fall = -1.44269502f / e;
    float4 sum = 0.0f; float wsum = 1.0e-5f;
    for (uint j = 0; j < count; j++) {
        const float o = float(int(j) - int(m));
        const uint ux = uint(o * dx + fx), uy = uint(o * dy + fy);
        const float4 s = ld(ab.t0.t, int2(ux, uy));
        const float4 sp = exp2(log2(abs(s)) * p);
        const float dd = ld(ab.t1.t, int2(ux, uy)).x;
        const float z = view_z(dd, float(ux) * k - 1.0f, (1.0f - float(uy) * ry) * 2.0f - 1.0f, c5, c6, c7, c8);
        const float w = exp2(fall * abs(z - z0));
        sum = w * sp + sum;
        wsum = w + wsum;
    }
    out.write(exp2(log2(abs(sum / wsum)) * (1.0f / p)), uint2(px));
}

// Resample, single tap (PS 07b773cd23867c4a).
kernel void resample_tap(constant AB_TCS &ab [[buffer(2)]], constant Pass &ps [[buffer(3)]],
                         texture2d<float, access::write> out [[texture(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= ps.size.x || gid.y >= ps.size.y) return;
    const int2 px = int2(gid) + ps.origin;
    const float2 pos = float2(px) + 0.5f;
    constant float4 *cf = (constant float4 *)ab.b0.p;
    const float4 c4 = cf[4];
    out.write(ab.t0.t.sample(ab.s0.s, (c4.xy + pos) / cf[1].xy, level(c4.z)), uint2(px));
}

// Resample, one tap at the scaled position (PS 138c9393837ec07a).
kernel void resample_scaled(constant AB_TCS &ab [[buffer(2)]], constant Pass &ps [[buffer(3)]],
                            texture2d<float, access::write> out [[texture(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= ps.size.x || gid.y >= ps.size.y) return;
    const int2 px = int2(gid) + ps.origin;
    const float2 p = float2(px);
    constant float4 *cf = (constant float4 *)ab.b0.p;
    const float2 n = floor((cf[0].xy * cf[1].xy) / cf[2].xy + 0.5f);
    const float4 c4 = cf[4];
    const float2 uv = (n * p + 0.5f + c4.xy) / cf[1].xy;
    out.write(ab.t0.t.sample(ab.s0.s, uv, level(c4.z)), uint2(px));
}

// DepthAwareUpsample (PS c2984d262afc1ee5): bilinear x depth-similarity weighted upsample of t1 guided by depth t0.
kernel void depth_upsample(constant AB_TTC &ab [[buffer(2)]], constant Pass &ps [[buffer(3)]],
                           texture2d<float, access::write> out [[texture(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= ps.size.x || gid.y >= ps.size.y) return;
    const int2 px = int2(gid) + ps.origin;
    const float2 pos = float2(px) + 0.5f;
    constant int4 *ci = (constant int4 *)ab.b0.p;
    constant float4 *cf = (constant float4 *)ab.b0.p;
    const uint2 ip = uint2(pos);
    const int s = ci[9].y, half_s = s / 2;
    const int W = ci[8].x, H = ci[8].y, LW = ci[8].z, LH = ci[8].w, f = ci[9].x;
    const float invW = 1.0f / float(W), invH = 1.0f / float(H);
    const float hp = float(half_s) + 0.5f, fs = float(s);
    const float u = (hp + fs * float(ip.x)) * invW, v = (hp + fs * float(ip.y)) * invH;
    const float4 c4 = cf[4], c5 = cf[5], c6 = cf[6], c7 = cf[7];
    const float d0 = ld(ab.t0.t, int2(s * int(ip.x) + half_s, s * int(ip.y) + half_s)).x;
    const float z0 = view_z(d0, u * 2.0f - 1.0f, (1.0f - v) * 2.0f - 1.0f, c4, c5, c6, c7);
    const int fh = f / 2;
    const float ff = float(f), rf = 1.0f / ff, fhh = float(fh);
    const float a72 = -0.5f - fhh, a73 = fhh + 0.5f, a74 = a73 * invH, a75 = invH * ff;
    const float g79 = (a72 + u * float(W)) * rf, g81 = (a72 + v * float(H)) * rf;
    const int bx = int(floor(g79)), by = int(floor(g81));
    const float fx = fract(g79), fy = fract(g81);
    float w[4] = {(1.0f - fy) * (1.0f - fx), (1.0f - fy) * fx, (1.0f - fx) * fy, fy * fx};
    const int2 off[4] = {int2(0, 0), int2(1, 0), int2(0, 1), int2(1, 1)};
    const float k2 = 2.0f / float(W);
    float total = 0.0f;
    for (int i = 0; i < 4; i++) {
        const int qx = off[i].x + bx, qy = off[i].y + by;
        const int cx = min(max(qx * f + fh, 0), W - 1), cy = min(max(qy * f + fh, 0), H - 1);
        const float d = ld(ab.t0.t, int2(cx, cy)).x;
        const float nx = k2 * (float(qx) * ff + a73) - 1.0f;
        const float ny = ((1.0f - a74) - a75 * float(qy)) * 2.0f - 1.0f;
        const float t = (view_z(d, nx, ny, c4, c5, c6, c7) - z0) / ff;
        w[i] = (exp2(t * t * -0.144269502f) + 1.0e-7f) * w[i];
        total = w[i] + total;
    }
    float4 acc = 0.0f;
    for (int i = 0; i < 4; i++) {
        const int qx = min(max(off[i].x + bx, 0), LW - 1), qy = min(max(off[i].y + by, 0), LH - 1);
        acc = ld(ab.t1.t, int2(qx, qy)) * (w[i] / total) + acc;
    }
    out.write(acc, uint2(px));
}

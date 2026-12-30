// The whole picture. `scene_ps` follows a ray for every pixel through a world made of formulas;
// `down_ps` and `up_ps` spread bright light into a glow; `final_ps` grades, adds text and film grain.
cbuffer P : register(b0) {
    float4 A;   // width, height, time, scene scale
    float4 B;   // eye, zoom
    float4 C;   // look-at point, roll
    float4 D;   // flash, brightness, orb radius, orb charge
    float4 E;   // shock ring radius, title rise, lightning, beat
    float4 F;   // caption 1, caption 2, press enter, title heat
    float4 G;   // seconds since the burst, fewer flashes, the answer to L, direction of the lightning
    float4 H;   // how far the streams have risen, spare
    float4 I[4];
};
Texture2D<float> title_tex : register(t0);
Texture2D<float> caps_tex : register(t1);
Texture2D src : register(t2);
Texture2D glow : register(t3);
SamplerState smp : register(s0);

#define TIME A.z
static const float3 ARENA = float3(0, 6, 20);
static const float3 TITLE = float3(0, 4.6, 20);
static const float3 MOON = normalize(float3(0.0, 0.30, 1.0));
static const float FAR = 170;

float4 vs(uint id : SV_VertexID) : SV_Position {
    return float4(id == 2 ? 3 : -1, id == 1 ? 3 : -1, 0, 1);
}

float h1(float n) { return frac(sin(n) * 43758.5453); }
float h2(float2 p) { p = frac(p * float2(0.1031, 0.1030)); p += dot(p, p.yx + 33.33); return frac((p.x + p.y) * p.x * 7.13); }
float h3(float3 p) { p = frac(p * 0.1031); p += dot(p, p.zyx + 31.32); return frac((p.x + p.y) * p.z); }
float n2(float2 p) {
    float2 i = floor(p), f = frac(p); f = f * f * (3 - 2 * f);
    return lerp(lerp(h2(i), h2(i + float2(1, 0)), f.x), lerp(h2(i + float2(0, 1)), h2(i + 1), f.x), f.y);
}
float n3(float3 p) {
    float3 i = floor(p), f = frac(p); f = f * f * (3 - 2 * f);
    return lerp(lerp(lerp(h3(i), h3(i + float3(1, 0, 0)), f.x), lerp(h3(i + float3(0, 1, 0)), h3(i + float3(1, 1, 0)), f.x), f.y),
        lerp(lerp(h3(i + float3(0, 0, 1)), h3(i + float3(1, 0, 1)), f.x), lerp(h3(i + float3(0, 1, 1)), h3(i + 1), f.x), f.y), f.z);
}
float fbm(float2 p, int n) {
    float a = 0.5, s = 0;
    for (int i = 0; i < n; i++) { s += a * n2(p); p = mul(float2x2(1.6, 1.2, -1.2, 1.6), p) + 7.3; a *= 0.5; }
    return s;
}
float2 rot(float2 p, float a) { float s = sin(a), c = cos(a); return float2(c * p.x - s * p.y, s * p.x + c * p.y); }
float smin(float a, float b, float k) { float h = max(k - abs(a - b), 0) / k; return min(a, b) - h * h * k * 0.25; }

// ---- light from the sky

// A jagged bolt from the clouds to the horizon, with one branch.
float3 bolt(float3 rd) {
    float h = rd.y, x = atan2(rd.x, rd.z) - G.w, s = G.w * 37;
    if (h < 0 || h > 0.62 || abs(x) > 0.5) return 0;
    float bend = (n2(float2(h * 8, s)) - 0.5) * 0.20 + (n2(float2(h * 27, s + 5)) - 0.5) * 0.060 + (n2(float2(h * 85, s + 9)) - 0.5) * 0.018;
    float d = abs(x - bend);
    float low = max(0.34 - h, 0);
    float side = low > 0 ? abs(x - bend - low * 0.75 - (n2(float2(h * 40, s + 13)) - 0.5) * 0.05 * saturate(low * 20)) : 1;
    float fade = smoothstep(0.62, 0.45, h);
    float3 c = float3(1.0, 0.62, 0.60) * (exp(-d * 420) * 16 + exp(-d * 45) * 0.9);
    c += float3(1.0, 0.55, 0.52) * (exp(-side * 650) * 7 + exp(-side * 70) * 0.3) * smoothstep(0.10, 0.2, h);
    return c * fade * E.z;
}

float3 sky(float3 rd, int oct) {
    float up = max(rd.y, 0);
    float3 c = lerp(float3(0.16, 0.014, 0.017), float3(0.020, 0.005, 0.012), saturate(pow(up * 1.7, 0.5)));
    float m = dot(rd, MOON);
    float ang = acos(clamp(m, -1, 1));
    c += float3(0.24, 0.026, 0.018) * exp(-ang * 4.0) + float3(0.40, 0.065, 0.04) * exp(-ang * 12);
    const float R = 0.215;
    if (ang < R + 0.01) {
        float3 mx = normalize(cross(float3(0, 1, 0), MOON)), my = cross(MOON, mx);
        float2 q = float2(dot(rd, mx), dot(rd, my)) / sin(R);
        float z = sqrt(saturate(1 - dot(q, q)));
        float land = fbm(q * 2.6 + 4, oct) * 0.75 + fbm(q * 8 + 1, oct) * 0.35;
        float3 s = lerp(float3(0.13, 0.010, 0.008), float3(0.86, 0.17, 0.085), smoothstep(0.28, 0.76, land)) * (0.40 + 0.75 * z);
        c = lerp(c, s, smoothstep(R + 0.004, R - 0.004, ang));
    }
    if (rd.y > 0.01) {
        float2 u = rd.xz / (rd.y + 0.16);
        float f = fbm(u * 1.15 + float2(TIME * 0.03, -TIME * 0.05), oct + 1);
        float cloud = smoothstep(0.42, 0.78, f) * smoothstep(0.0, 0.10, rd.y);
        float rim = exp(-ang * 3.2);
        float3 cc = float3(0.018, 0.004, 0.007) + float3(0.42, 0.055, 0.035) * rim * (1 - smoothstep(0.5, 0.8, f)) * 0.9;
        cc += E.z * float3(1.5, 0.75, 0.95) * pow(saturate(f * 1.3), 3) * exp(-6 * abs(u.x - 1.2 * sin(floor(TIME * 0.7) * 5.1)) * 0.25);
        c = lerp(c, cc, cloud * 0.85);
    }
    if (E.z > 0.02) c += bolt(rd);
    return c;
}

// The sky plus lamps behind the camera that only shiny things see, as in a photo studio.
float3 studio(float3 rd) {
    float3 c = sky(rd, 2);
    float3 l = normalize(float3(-0.45, 0.62, -0.70)), x = normalize(cross(float3(0, 1, 0), l)), y = cross(l, x);
    float2 q = float2(dot(rd, x), dot(rd, y)) / max(dot(rd, l), 0.001);
    if (dot(rd, l) > 0) c += float3(3.4, 2.7, 2.5) * smoothstep(0.62, 0.42, abs(q.x)) * smoothstep(0.30, 0.16, abs(q.y));
    float strip = smoothstep(0.06, 0.0, abs(rd.x - 0.78)) * smoothstep(0.75, 0.3, abs(rd.y - 0.1)) * step(rd.z, 0.3);
    return c + float3(2.6, 0.55, 0.25) * strip + E.z * float3(0.8, 0.5, 0.6) * saturate(rd.y);
}

// ---- the solid world

float hexa(float2 p, float r) { p = abs(p); return max(p.x * 0.8660254 + p.y * 0.5, p.y) - r; }

float rocks(float3 p) {
    const float S = 8;
    float2 id = floor(p.xz / S), q = p.xz - (id + 0.5) * S;
    float edge = min(S * 0.5 - abs(q.x), S * 0.5 - abs(q.y));
    float2 mid = (id + 0.5) * S;
    float d = edge + 0.35;
    float r0 = h2(id + 71.3);
    bool open = abs(mid.x) < 7 || length(mid - ARENA.xz) < 27 || mid.y < -100 || (mid.y > 60) || r0 < 0.16;
    if (!open) {
        float r1 = h2(id * 1.7 + 3.1), r2 = h2(id * 2.3 + 9.7);
        float tall = 7 + 20 * r0 * r0 + 9 * saturate((abs(mid.x) - 10) * 0.05);
        q += (float2(r1, r2) - 0.5) * 1.1;
        q.x += (p.y / tall) * (r2 - 0.5) * 1.8;
        q = rot(q, r1 * 6.28);
        float2 k = float2(q.x * 1.0, q.y * (1.0 + r2 * 0.5));
        float w = (1.35 + 1.0 * r1) * (1 - 0.62 * saturate(p.y / tall));
        float a = hexa(k, w);
        // A shorter crystal leans on the first one.
        float b = max(hexa(rot(q - float2(w * 0.9, 0.3), 0.6), w * 0.62), p.y - tall * 0.55 - q.x * 1.2);
        float cut = p.y - tall + q.x * 1.5 + q.y * 0.7;
        d = min(d, min(max(a, cut * 0.6), b) * 0.82);
    }
    return d;
}

// Broken stone rings that the camera flies through.
float gates(float3 p) {
    if (p.z < -98 || p.z > -14) return 9;
    float id = floor((p.z + 98) / 21);
    float3 q = float3(p.x, p.y - 1.5, p.z + 98 - (id + 0.5) * 21);
    float a = atan2(q.y, q.x) + id * 0.7;
    float n = floor(a / 0.5236), off = h1(n + id * 17.0);
    float r = length(q.xy) - 6.3 - off * 0.35;
    float d = max(abs(r) - 0.62, abs(q.z) - 0.75 - off * 0.3);
    float joint = 0.05 - abs(frac(a / 0.5236) - 0.5 < 0 ? frac(a / 0.5236) : 1 - frac(a / 0.5236)) * 0.5236 * 6.3;
    d = max(d, joint);
    return max(d, off > 0.86 ? 0.4 : -9) * 0.8;
}

// Streams of blood that wind up from the sea into the core.
float streams(float3 p) {
    float3 q = float3(p.x - ARENA.x, p.y, p.z - ARENA.z);
    float wide = length(q.xz), top = H.x * ARENA.y;
    float far = max(wide - 3.6, p.y - top - 0.3);
    if (far > 0.5) return far;
    float d = 1e3, y = max(p.y, 0);
    for (int i = 0; i < 6; i++) {
        float a = i * 1.0472 + TIME * 2.2 - y * 0.85;
        float reach = 0.55 + 1.9 * exp(-y * 0.55) + 0.12 * sin(TIME * 1.7 + i * 2.6);
        float thick = 0.17 + 0.07 * h1(i + 4.0) + 0.45 * exp(-y * 2.2) + 0.07 * sin(y * 3.1 - TIME * 9 + i * 1.9);
        thick *= smoothstep(top + 0.05, top - 0.9, p.y) * saturate(H.x * 4);
        d = smin(d, length(q.xz - float2(cos(a), sin(a)) * reach) - thick, 0.30);
    }
    return d * 0.45;
}

float orb(float3 p) {
    float3 q = p - ARENA;
    float R = D.z, l = length(q);
    if (R < 0.02) return 1e3;
    if (l > R + 3.4) return l - R - 2.6;
    float t = TIME;
    float amp = 0.10 + 0.22 * D.w;
    float d = l - R * (1 + 0.05 * E.w);
    d += amp * (sin(q.x * 2.3 + t * 2.1) * sin(q.y * 2.6 - t * 1.7) * sin(q.z * 2.2 + t * 1.3)) * R * 0.5;
    d += amp * 0.30 * sin(q.x * 6.1 - t * 4) * sin(q.y * 5.3 + t * 3) * sin(q.z * 5.7 + t * 5) * D.w;
    for (int i = 0; i < 7; i++) {
        float f = i, a = t * (0.9 + 0.13 * f) + f * 2.4;
        float reach = R * (1.15 + 0.28 * sin(t * 1.1 + f * 1.7));
        float3 c = float3(cos(a) * reach, sin(t * 0.8 + f * 2.1) * R * 0.75, sin(a) * reach);
        d = smin(d, length(q - c) - 0.20 * R * (0.7 + 0.5 * h1(f + 3)), 0.55 * R);
    }
    return d * 0.72;
}

float title_2d(float2 q) {
    float2 uv = float2(q.x / 19.2 + 0.5, 0.5 - q.y / 4.8);
    float2 c = clamp(uv, 0.004, 0.996);
    return title_tex.SampleLevel(smp, c, 0) + length((uv - c) * float2(19.2, 4.8));
}

float title(float3 p) {
    if (E.y <= 0.001) return 1e3;
    float3 q = p - TITLE;
    q.y += (1 - E.y) * 7.5;
    float3 far = abs(q) - float3(9.4, 2.4, 1.1);
    float box = length(max(far, 0));
    if (box > 0.6) return box - 0.2;
    float d2 = title_2d(q.xy);
    // Toward its middle line it gets thicker, like letters cut with a chisel.
    float2 w = float2(d2 + 0.07, abs(q.z) - 0.50 - clamp(-d2, 0, 0.36) * 1.15 + 0.07);
    float d = min(max(w.x, w.y), 0) + length(max(w, 0)) - 0.07;
    // Drips hang from the baseline wherever a letter stands above them.
    if (q.y < -0.9) {
        // A drip can hang over the edge of its own strip, so the strips on both sides count too.
        float mid = floor(q.x / 0.34);
        for (int i = -1; i <= 1; i++) {
            float cell = mid + i, r = h1(cell * 1.37 + 2);
            float x = (cell + 0.5 + (r - 0.5) * 0.4) * 0.34;
            if (r <= 0.35 || title_2d(float2(x, -1.22)) >= -0.10) continue;
            float len = 1.55 * (r - 0.3) * smoothstep(0.0, 1.0, saturate((G.x - 1.6 - r * 2.0) * 0.45));
            float3 k = float3(q.x - x, q.y + 1.25, q.z + 0.30 - 0.5 * h1(cell + 9));
            float down = clamp(-k.y, 0, len);
            float bead = 0.055 + 0.055 * smoothstep(len - 0.35, len, down) * step(0.05, len);
            k.y += down;
            d = smin(d, length(k) - bead, 0.16);
        }
    }
    return d * 0.68;
}

// Returns the distance to the nearest solid and what it is: 1 rock, 2 gate, 3 orb, 4 title.
float2 map(float3 p) {
    float2 r = float2(p.y > 39 ? p.y - 37 : rocks(p), 1);
    float g = gates(p); if (g < r.x) r = float2(g, 2);
    float o = orb(p);
    if (H.x > 0.01) o = smin(o, streams(p), 0.5);
    if (o < r.x) r = float2(o, 3);
    float t = title(p); if (t < r.x) r = float2(t, 4);
    return r;
}

float3 normal(float3 p, float e) {
    float2 k = float2(1, -1);
    float3 g = k.xyy * map(p + k.xyy * e).x + k.yyx * map(p + k.yyx * e).x + k.yxy * map(p + k.yxy * e).x + k.xxx * map(p + k.xxx * e).x;
    return g / max(length(g), 1e-7);
}

float2 march(float3 ro, float3 rd, float far, int steps) {
    float t = 0.05;
    for (int i = 0; i < steps; i++) {
        float2 h = map(ro + rd * t);
        if (h.x < 0.0009 * t + 0.0008) return float2(t, h.y);
        t += h.x;
        // Nothing stands higher than 37, so a rising ray above that only meets sky.
        if (t > far || (rd.y > 0 && ro.y + rd.y * t > 37)) break;
    }
    return float2(far, 0);
}

float3 haze(float3 c, float3 rd, float t) {
    float m = saturate(dot(rd, MOON));
    float3 f = float3(0.050, 0.0065, 0.0085) + float3(0.21, 0.028, 0.018) * pow(m, 7);
    return lerp(f, c, exp(-t * 0.0145));
}

// How noise at p slopes along each axis.
float3 slope3(float3 p) {
    float3 i = floor(p), f = frac(p), u = f * f * f * (f * (f * 6 - 15) + 10), du = 30 * f * f * (f * (f - 2) + 1);
    float a = h3(i), b = h3(i + float3(1, 0, 0)), c = h3(i + float3(0, 1, 0)), d = h3(i + float3(1, 1, 0));
    float e = h3(i + float3(0, 0, 1)), g = h3(i + float3(1, 0, 1)), h = h3(i + float3(0, 1, 1)), k = h3(i + 1);
    return du * float3(
        lerp(lerp(b - a, d - c, u.y), lerp(g - e, k - h, u.y), u.z),
        lerp(lerp(c - a, d - b, u.x), lerp(h - e, k - g, u.x), u.z),
        lerp(lerp(e - a, g - b, u.x), lerp(h - c, k - d, u.x), u.y));
}

// Rough stone: three sizes of bumps, each turned so that their grids never line up. Bumps too small
// for a pixel at distance t fade out.
float3 rough(float3 p, float t) {
    const float3x3 M = float3x3(0, 0.8, 0.6, -0.8, 0.36, -0.48, -0.6, -0.48, 0.64);
    float3 s = 0;
    float3x3 back = transpose(M);
    float3 q = mul(M, p);
    s += mul(back, slope3(q * 1.7)) * 0.45;
    q = mul(M, q); back = mul(back, transpose(M));
    s += mul(back, slope3(q * 4.6)) * 0.35 * saturate(1.5 - t * 0.02);
    q = mul(M, q); back = mul(back, transpose(M));
    return s + mul(back, slope3(q * 12.5)) * 0.30 * saturate(1.3 - t * 0.04);
}

float veins(float3 p) {
    float w = n3(p * 0.55) + 0.5 * n3(p * 1.4 + 5);
    float l = smoothstep(0.045, 0.0, abs(w - 0.75)) + 0.35 * smoothstep(0.16, 0.0, abs(w - 0.75));
    return l * smoothstep(0.35, 0.65, n3(p * 0.23 + 11));
}

// Liquid: the core and the title.
float3 shade_wet(float3 p, float3 rd, float id, float3 n, bool full) {
    float ndv = saturate(-dot(n, rd));
    float fres = pow(1 - ndv, 5);
    if (id > 3.5) {
        // Blood runs down the letters, so their faces are never quite flat.
        float3 w = p * float3(2.6, 1.1, 2.6) + float3(0, TIME * 0.35, 0);
        n = normalize(n + (float3(n3(w), n3(w + 17), n3(w + 31)) - 0.5) * 0.34);
        ndv = saturate(-dot(n, rd)); fres = pow(1 - ndv, 5);
    }
    float3 r = reflect(rd, n);
    float3 env = full ? studio(r) : sky(r, 2);
    float wrap = saturate(0.5 + 0.5 * dot(n, normalize(float3(-0.4, 0.8, -0.5))));
    float3 body = float3(0.30, 0.003, 0.007) * (0.10 + 0.90 * wrap * wrap) + float3(0.40, 0.02, 0.012) * pow(1 - ndv, 2) * 0.4;
    float3 c = body * (id > 3.5 ? 0.55 : 0.7) + env * (0.13 + 0.85 * fres);
    // Two lamps in front pick out the slopes of the liquid.
    float3 la = normalize(float3(-0.55, 0.75, -0.55)), lb = normalize(float3(0.8, 0.15, -0.6));
    float sa = saturate(dot(n, normalize(la - rd))), sb = saturate(dot(n, normalize(lb - rd)));
    c += float3(1.0, 0.62, 0.55) * (pow(sa, 90) * 1.5 + pow(sa, 14) * 0.10) + float3(1.0, 0.16, 0.06) * (pow(sb, 60) * 0.9 + pow(sb, 8) * 0.12);
    c += float3(0.34, 0.004, 0.007) * pow(saturate(dot(n, la)), 2) * (id > 3.5 ? 1 : 0.4);
    if (id < 3.5) {
        // Fire shows through cracks that open as the core charges.
        float w = n3(p * 1.5 + float3(0, TIME * 0.8, 0)) + 0.5 * n3(p * 3.7 - TIME * 0.6);
        float crack = smoothstep(0.05 + 0.13 * D.w * D.w, 0, abs(w - 0.75));
        c += float3(4.6, 0.36, 0.045) * crack * crack * D.w * (0.5 + 0.8 * E.w);
    }
    else {
        // Fresh from the fire: glowing seams that close as the letters cool.
        float w = n3(p * 1.3 + float3(0, -TIME * 0.7, 0)) + 0.5 * n3(p * 3.3);
        float hot = smoothstep(0.03 + 0.55 * F.w * F.w, 0, abs(w - 0.75));
        c += float3(5.0, 0.48, 0.06) * hot * hot * smoothstep(0.02, 0.5, F.w);
        // Afterwards the seams glow faintly with every heartbeat.
        c += float3(2.4, 0.20, 0.03) * smoothstep(0.035, 0, abs(w - 0.75)) * E.w * smoothstep(0.35, 0.05, F.w);
        // A warm light sweeps across the letters now and then, but not over the drips.
        float s = p.x + p.y * 0.6 - (frac(TIME / 6 - 0.55) * 60 - 18);
        c += float3(0.42, 0.12, 0.05) * exp(-s * s * 7) * saturate(-n.z + 0.3) * step(0.98, E.y) * smoothstep(-1.45, -1.0, p.y - TITLE.y);
    }
    return c;
}

float3 shade_stone(float3 p, float3 rd, float id, float t, float3 n) {
    float3 flat_n = n;
    n = normalize(n - rough(p, t) * 0.22);
    float rim = pow(1 - saturate(-dot(flat_n, rd)), 3) * saturate(0.4 + dot(flat_n, MOON));
    float3 c = float3(0.125, 0.062, 0.064) * (0.625 + 0.375 * n.y - 0.25 * n.z);
    c += float3(0.75, 0.13, 0.08) * (saturate(dot(n, MOON)) * 0.16 + rim * 0.5);
    c += E.z * float3(0.75, 0.42, 0.55) * saturate(n.y * 0.6 + 0.4 - n.z * 0.3) * 0.6;
    float3 h = normalize(MOON - rd);
    c += float3(1.0, 0.25, 0.15) * pow(saturate(dot(n, h)), 40) * 0.6;
    float wave = 0.35 + 0.65 * pow(0.5 + 0.5 * sin(p.z * 0.22 + p.y * 0.35 - TIME * 3.0), 3) + E.w * 0.5;
    float v = veins(p) * smoothstep(17, 1, p.y) * (id > 1.5 ? 1.7 : 1.0);
    c += float3(3.0, 0.20, 0.05) * v * wave;
    // The burning orb and the shock ring light the stones around them.
    float3 to = ARENA - p; float dd = dot(to, to);
    c += float3(1, 0.13, 0.05) * saturate(dot(n, normalize(to))) * (D.w * D.w * 26 + F.w * 40) / (12 + dd);
    return c;
}

float3 shade(float3 p, float3 rd, float id, float t, bool full) {
    float3 n = normal(p, id > 3.5 ? 0.022 : id > 2.5 ? 0.012 : 0.006 + 0.0006 * t);
    float3 c;
    if (id > 2.5) c = shade_wet(p, rd, id, n, full);
    else c = shade_stone(p, rd, id, t, n);
    return c;
}

// ---- the sea

float3 sea_normal(float2 p, float t) {
    float2 g = 0;
    float2 dir = float2(0.6, 0.8); float k = 0.55, a = 0.085;
    for (int i = 0; i < 6; i++) {
        float ph = dot(p, dir) * k + TIME * sqrt(k) * 1.5 + n2(p * 0.13 + i) * 3;
        g += dir * cos(ph) * a * saturate(1.6 - t * k * 0.011);
        dir = rot(dir, 1.9); k *= 1.75; a *= 0.80;
    }
    float2 q = p - ARENA.xz; float r = length(q) + 0.001;
    float o = r - E.x;
    if (E.x > 0) g += q / r * cos(o * 1.7) * exp(-o * o * 0.10) * 0.55;
    // Rings under the orb, one for each heartbeat.
    if (D.z > 0.02) g += q / r * sin(r * 3.2 - TIME * 7) * 0.16 * exp(-r * 0.22) * (0.4 + D.w);
    return normalize(float3(-g.x, 1, -g.y));
}

float3 trace(float3 ro, float3 rd, out float dist) {
    float sea = rd.y < -0.0005 ? -ro.y / rd.y : FAR;
    float2 h = march(ro, rd, min(sea, FAR), 130);
    dist = h.x;
    if (h.y > 0.5) return haze(shade(ro + rd * h.x, rd, h.y, h.x, true), rd, h.x);
    if (sea >= FAR) return sky(rd, 4);
    float3 p = ro + rd * sea;
    float3 n = sea_normal(p.xz, sea);
    float3 r = reflect(rd, n); r.y = abs(r.y) + 0.004; r = normalize(r);
    float2 q = march(p + float3(0, 0.02, 0), r, 60, 48);
    float3 c;
    if (q.y > 0.5) { float3 hp = p + r * q.x; c = haze(shade(hp, r, q.y, sea + q.x, false), r, q.x); }
    else c = sky(r, 2);
    float f = 0.06 + 0.94 * pow(1 - saturate(dot(n, -rd)), 5);
    c = c * (0.16 + 0.84 * f) + float3(0.045, 0.0008, 0.002);
    float o = length(p.xz - ARENA.xz) - E.x;
    if (E.x > 0) c += float3(4.5, 0.5, 0.12) * exp(-o * o * 0.35) * exp(-E.x * 0.035);
    float under = length(p.xz - ARENA.xz);
    c += float3(1.6, 0.10, 0.02) * (D.w * D.w * 2 + F.w * 3) / (1 + under * under * 0.05) * 0.35;
    return haze(c, rd, sea);
}

// ---- things that fly

// Drops thrown out by the burst: real balls on real arcs.
float3 spray(float3 c, float3 ro, float3 rd, float dist) {
    if (G.x < 0 || G.x > 4.5) return c;
    float best = dist;
    for (int i = 0; i < 48; i++) {
        float f = i;
        float a = h1(f * 1.3) * 6.2832, up = h1(f * 2.7 + 1), sp = 5 + 11 * h1(f * 3.9 + 2);
        float3 v = float3(cos(a) * sp, 2 + up * 11, sin(a) * sp);
        float3 q = ARENA + v * G.x * 0.9 - float3(0, 4.4, 0) * G.x * G.x;
        if (q.y < -0.3) continue;
        float r = 0.10 + 0.26 * h1(f * 5.1) * h1(f * 7.7);
        float3 oc = ro - q; float b = dot(oc, rd), k = b * b - dot(oc, oc) + r * r;
        if (k < 0) continue;
        float t = -b - sqrt(k);
        if (t < 0.3 || t > best) continue;
        best = t;
        float3 n = (ro + rd * t - q) / r;
        float fr = pow(1 - saturate(-dot(n, rd)), 5);
        c = float3(0.26, 0.004, 0.008) * (0.4 + 0.6 * n.y) + studio(reflect(rd, n)) * (0.1 + 0.8 * fr) + float3(4, 0.6, 0.1) * exp(-G.x * 1.8);
    }
    return c;
}

// Broken stone thrown out by the burst: turning blocks with glowing edges.
float3 debris(float3 c, float3 ro, float3 rd, inout float dist) {
    if (G.x < 0 || G.x > 5) return c;
    for (int i = 0; i < 26; i++) {
        float f = i + 100;
        float a = h1(f * 1.9) * 6.2832, sp = 4 + 10 * h1(f * 2.3);
        float3 v = float3(cos(a) * sp, 3 + 10 * h1(f * 4.1), sin(a) * sp - 2.5);
        float3 q = ARENA + v * G.x - float3(0, 3.6, 0) * G.x * G.x;
        if (q.y < -0.6) continue;
        float3 size = 0.09 + 0.60 * float3(h1(f * 5.3), h1(f * 6.1), h1(f * 7.9)) * h1(f * 3.3);
        float3 o = ro - q, r = rd;
        float s = length(size), b = dot(o, rd);
        if (dot(o, o) - b * b > s * s) continue;
        float t1 = G.x * (2 + 4 * h1(f * 8.3)) + f, t2 = G.x * (1 + 3 * h1(f * 9.1)) + f * 2;
        o.xy = rot(o.xy, t1); r.xy = rot(r.xy, t1); o.yz = rot(o.yz, t2); r.yz = rot(r.yz, t2);
        // Five pairs of parallel planes cut each splinter to shape.
        float t = -1e3, out_at = 1e3; float3 n = 0;
        for (int j = 0; j < 5; j++) {
            float3 axis = j == 0 ? float3(1, 0, 0) : j == 1 ? float3(0, 1, 0) : j == 2 ? float3(0, 0, 1)
                : normalize(float3(h1(f + j * 3.1), h1(f + j * 5.7), h1(f + j * 7.3)) - 0.5);
            float half_w = j < 3 ? size[min(j, 2)] : 0.45 * s * (0.5 + 0.5 * h1(f * 1.7 + j));
            float across = dot(r, axis), at = dot(o, axis);
            across = abs(across) < 1e-5 ? 1e-5 : across;
            float in_t = (-sign(across) * half_w - at) / across;
            if (in_t > t) { t = in_t; n = -sign(across) * axis; }
            out_at = min(out_at, (sign(across) * half_w - at) / across);
        }
        if (t > out_at || t < 0.3 || t > dist) continue;
        dist = t;
        float3 p = o + r * t;
        n.yz = rot(n.yz, -t2); n.xy = rot(n.xy, -t1);
        c = float3(0.075, 0.034, 0.036) * (0.7 + 0.5 * n.y) + float3(0.9, 0.17, 0.09) * saturate(dot(n, MOON)) * 0.22;
        c += float3(2.2, 0.32, 0.06) * saturate(dot(n, normalize(ARENA - q))) * F.w * F.w;
        c += float3(4.0, 0.42, 0.06) * smoothstep(0.07, 0, abs(n3(p * 5 + f) - 0.5)) * exp(-G.x * 0.7);
    }
    return c;
}

float3 embers(float3 ro, float3 rd, float dist) {
    float3 c = 0;
    const float S = 14;
    for (int i = 0; i < 30; i++) {
        float f = i;
        float3 h = float3(h1(f * 1.17 + 0.3), h1(f * 2.31 + 1.7), h1(f * 3.77 + 4.1));
        float3 drift = float3(sin(TIME * 0.5 + f) * 0.7, TIME * (0.4 + 0.7 * h.x), cos(TIME * 0.4 + f * 2) * 0.7);
        float3 q = (frac(h + (drift - ro) / S) - 0.5) * S;
        float t = dot(q, rd);
        if (t < 0.4 || t > dist) continue;
        float d = length(q - rd * t);
        float s = 0.011 + 0.012 * h.y;
        c += float3(3.2, 0.65, 0.16) * exp(-d * d / (s * s)) * smoothstep(S * 0.5, S * 0.3, length(q)) * (0.5 + 0.5 * sin(TIME * 5 * h.z + f)) * smoothstep(0.4, 1.4, t);
    }
    return c;
}

float4 scene_ps(float4 at : SV_Position) : SV_Target {
    float2 res = A.xy * A.w;
    float2 u = (at.xy - 0.5 * res) / res.y; u.y = -u.y;
    u = rot(u, C.w);
    float3 ro = B.xyz, w = normalize(C.xyz - ro), x = normalize(cross(float3(0, 1, 0), w)), y = cross(w, x);
    float3 rd = normalize(x * u.x + y * u.y + w * B.w);
    float dist;
    float3 c = trace(ro, rd, dist);
    c = debris(c, ro, rd, dist);
    c = spray(c, ro, rd, dist);
    // Light that the glowing core and the burst leave in the air.
    float3 oc = ARENA - ro; float k = max(dot(oc, rd), 0);
    float near = length(oc - rd * k);
    if (k > 0 && dist > k - 4) c += float3(1.5, 0.13, 0.035) * (D.w * D.w * 1.0 * (0.8 + 0.4 * E.w)) / (1 + near * near * 0.5);
    c += float3(1.5, 0.2, 0.06) * F.w * F.w * 0.30 / (1 + near * near * 0.02);
    c += embers(ro, rd, dist);
    return float4(min(max(c, 0), 40), 1);  // max also turns an invalid number into 0
}

// ---- glow and grading

float4 down_ps(float4 at : SV_Position) : SV_Target {
    uint w, h; src.GetDimensions(w, h);
    if (w > 0) {
        // The first step reads the scene and keeps only what is bright.
        float2 px = 1 / float2(w, h), uv = at.xy * 2 * px * A.w, hi = A.w - px;
        float3 s = 0;
        for (int i = 0; i < 4; i++) {
            float2 o = float2(i & 1 ? 1 : -1, i & 2 ? 1 : -1) * px;
            float3 c = src.SampleLevel(smp, min(uv + o, hi), 0).rgb;
            s += c / (1 + max(c.r, max(c.g, c.b)) * 0.25);
        }
        s *= 0.25;
        return float4(s * smoothstep(0.25, 1.1, max(s.r, max(s.g, s.b))), 1);
    }
    glow.GetDimensions(w, h);
    float2 px = 1 / float2(w, h), uv = at.xy * 2 * px;
    float3 s = glow.SampleLevel(smp, uv, 0).rgb * 4;
    for (int i = 0; i < 4; i++) s += glow.SampleLevel(smp, uv + float2(i & 1 ? 1.5 : -1.5, i & 2 ? 1.5 : -1.5) * px, 0).rgb;
    return float4(s / 8, 1);
}

float4 up_ps(float4 at : SV_Position) : SV_Target {
    uint w, h; glow.GetDimensions(w, h);
    float2 px = 1 / float2(w, h), uv = at.xy * 0.5 * px;
    float3 s = 0;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++)
        s += glow.SampleLevel(smp, uv + float2(x, y) * px, 0).rgb * (2 - abs(x)) * (2 - abs(y));
    return float4(s / 16 * 0.85, 1);
}

float3 film(float3 x) { return saturate(x * (2.51 * x + 0.03) / (x * (2.43 * x + 0.59) + 0.14)); }
float3 scene_at(float2 uv) { return src.SampleLevel(smp, clamp(uv * A.w, 0, A.w - 1 / A.xy), 0).rgb; }

// One line of text from the caption sheet, `size` of the screen's height tall, centred on `mid`.
float caption(float2 uv, float row, float mid, float size) {
    float2 q = float2((uv.x - 0.5) * A.x / A.y, uv.y - mid) / size;
    if (abs(q.x) > 8 || abs(q.y) > 0.5) return 0;
    return caps_tex.SampleLevel(smp, float2(q.x / 16 + 0.5, (row + q.y + 0.5) / 5), 0);
}

// Where a point of the world is on the screen, from (0, 0) to (1, 1); z is above 0 in front of the camera.
float3 on_screen(float3 p) {
    float3 w = normalize(C.xyz - B.xyz), x = normalize(cross(float3(0, 1, 0), w)), y = cross(w, x), d = p - B.xyz;
    float z = dot(d, w);
    float2 u = rot(float2(dot(d, x), dot(d, y)) * B.w / max(z, 0.1), -C.w);
    return float3(0.5 + float2(u.x * A.y / A.x, -u.y), z);
}

// Light that streams outward from `from`, blocked by whatever stands in front of it.
float3 rays(float2 uv, float2 from, float size, float noise) {
    float2 wide = float2(A.x / A.y, 1), go = (from - uv) / 18;
    float3 s = 0;
    for (int i = 0; i < 18; i++) {
        float2 q = uv + go * (i + noise);
        float d = length((q - from) * wide);
        s += clamp(scene_at(q) - 0.22, 0, 2) * smoothstep(size, size * 0.6, d);
    }
    return s / 18 * smoothstep(1.15, 0.15, length((uv - from) * wide));
}

// A caption that burns into the picture: it catches fire letter by letter as `k` goes from 0 to 1.
float3 burn(float3 c, float2 uv, float row, float mid, float size, float k) {
    if (k <= 0.001 || abs(uv.y - mid) > size) return c;
    uv.x = 0.5 + (uv.x - 0.5) * (1.10 - 0.10 * k);
    float x = (uv.x - 0.5) * A.x / A.y / size;
    float n = n2(float2(x * 9, (uv.y - mid) / size * 9)) * 0.55 + n2(float2(x * 1.3 + row * 9, 3)) * 0.45;
    float on = smoothstep(n - 0.04, n + 0.10, k * 1.2), hot = on * (1 - smoothstep(n + 0.10, n + 0.38, k * 1.2));
    float t = caption(uv, row, mid, size), soft = 0;
    for (int i = 0; i < 12; i++) {
        float2 o = float2(cos(i * 0.5236), sin(i * 0.5236)) * (i & 1 ? 0.10 : 0.05) * size;
        soft += caption(uv + o * float2(A.y / A.x, 1), row, mid, size);
    }
    c += float3(0.75, 0.13, 0.05) * soft / 12 * on * (0.30 + 1.6 * hot);
    return lerp(c, lerp(float3(1.0, 0.90, 0.86), float3(1.0, 0.62, 0.22), hot), t * on);
}

float4 final_ps(float4 at : SV_Position) : SV_Target {
    float2 uv = at.xy / A.xy, m = uv - 0.5;
    // The burst bends the picture in a ring that runs outward.
    float2 wide = float2(A.x / A.y, 1);
    float3 heart = on_screen(ARENA), moon = on_screen(B.xyz + MOON * 1000);
    float2 away = uv - heart.xy;
    float r = length(away * wide), ring = r - 1.5 * G.x;
    float bend = G.x > 0 && G.x < 1.4 ? exp(-ring * ring * 260) * exp(-G.x * 2.2) * (1 - 0.7 * G.y) : 0;
    uv -= away / (r + 0.12) * bend * 0.035;
    float split = 0.0010 + 0.010 * D.x + 0.010 * bend;
    float3 c = float3(scene_at(uv - m * split).r, scene_at(uv).g, scene_at(uv + m * split).b);
    // Smooth stair-steps: blend along edges where brightness jumps.
    float2 px = 1 / (A.xy * A.w);
    float3 a = scene_at(uv + float2(px.x, 0)), b = scene_at(uv - float2(px.x, 0)), d = scene_at(uv + float2(0, px.y)), e = scene_at(uv - float2(0, px.y));
    float3 lo = min(min(a, b), min(d, e)), hi = max(max(a, b), max(d, e));
    float jump = saturate((film(hi).r - film(lo).r) * 2.5 - 0.15);
    c = lerp(c, (a + b + d + e + 2 * c) / 6, jump * 0.8);
    float3 g = glow.SampleLevel(smp, uv, 0).rgb;
    c = c + g * 0.115;
    float dither = h2(at.xy + frac(TIME) * 317);
    if (moon.z > 0) c += rays(uv, moon.xy, 0.36, dither) * float3(1.0, 0.66, 0.48) * 0.24;
    float power = D.w * D.w * 0.22 + F.w * F.w * 0.30;
    if (heart.z > 0 && power > 0.02) c += rays(uv, heart.xy, 0.42, dither) * float3(1.0, 0.42, 0.20) * power;
    // Very bright spots draw a thin line across the lens.
    float3 line_sum = 0;
    for (int i = -7; i <= 7; i++) line_sum += max(glow.SampleLevel(smp, uv + float2((i + dither - 0.5) * 0.016, 0), 0).rgb - 2.2, 0) * exp(-i * i * 0.05);
    c += line_sum * float3(0.050, 0.014, 0.010);
    c += D.x * float3(1.2, 0.30, 0.13);
    c *= 1.35 * (1 - 0.45 * smoothstep(0.35, 1.05, length(m * float2(1.15, 1.0)) * 1.25));
    c = film(c);
    c = pow(c, 1 / 2.2);
    c = lerp(c, c * c * (3 - 2 * c), 0.20);
    float3 ink = float3(1.0, 0.88, 0.84);
    c = burn(c, uv, 0, 0.5, 0.115, F.x);
    c = burn(c, uv, 1, 0.5, 0.115, F.y);
    // The prompt breathes, but every letter stays.
    c = lerp(c, burn(c, uv, 2, 0.84, 0.072, saturate(F.z * 1.9)), saturate(F.z * 1.15));
    // A fine line grows out from both sides of the prompt.
    float lx = abs(m.x) * A.x / A.y;
    c += float3(1.0, 0.45, 0.30) * F.z * smoothstep(1.3 / A.y, 0, abs(uv.y - 0.84)) * smoothstep(0.215, 0.235, lx) * smoothstep(0.24 + 0.36 * F.z, 0.22, lx) * 0.8;
    c = lerp(c, ink, caption(uv, 3 + G.y, 0.92, 0.050) * G.z);
    c += (h2(at.xy + frac(TIME) * 911) - 0.5) * 0.035;
    c *= D.y;
    // Cinema bars on screens that are not already this wide.
    float bar = 0.5 - 0.5 * (A.x / A.y) / 2.39;
    if (min(uv.y, 1 - uv.y) < bar) c = 0;
    return float4(c, 1);
}

#version 460 core
#include <flutter/runtime_effect.glsl>
precision highp float;

// Hiệu ứng phủ lên một cảnh: uT giây từ đầu cảnh, uBeat 1 đúng lúc phách rồi tắt dần về 0, uAmt mức mạnh 0..1.
// uKind là số của kiểu (lib/video/effects.dart).
uniform vec2 uSize;
uniform float uT;
uniform float uBeat;
uniform float uAmt;
uniform float uKind;
uniform sampler2D uA;
out vec4 fragColor;

const float PI = 3.14159265;

float hash(vec2 p) { p = fract(p * vec2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
float noise(vec2 p) {
  vec2 i = floor(p), f = fract(p);
  f = f * f * (3.0 - 2.0 * f);
  return mix(mix(hash(i), hash(i + vec2(1.0, 0.0)), f.x), mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), f.x), f.y);
}
float fbm(vec2 p) {
  float v = 0.0, a = 0.5;
  for (int i = 0; i < 4; i++) { v += a * noise(p); p = p * 2.03 + 17.1; a *= 0.5; }
  return v / 0.9375;
}
vec2 up(vec2 u) {
#if defined(IMPELLER_TARGET_OPENGLES) && !defined(IMPELLER_OPENGLES_UNFLIPPED_DEPRECATED)
  u.y = 1.0 - u.y;
#endif
  return u;
}
vec3 A(vec2 u) { return texture(uA, up(abs(mod(u + 1.0, 2.0) - 1.0))).rgb; }
float luma(vec3 c) { return dot(c, vec3(0.299, 0.587, 0.114)); }

vec3 disc(vec2 uv, float r, float jit, float asp) {
  vec3 c = vec3(0.0);
  for (int i = 0; i < 32; i++) {
    float a = (float(i) + jit) * 2.399963, q = sqrt((float(i) + 0.5) / 32.0) * r;
    c += A(uv + vec2(cos(a) / asp, sin(a)) * q);
  }
  return c / 32.0;
}

// Trái tim nằm trong ô [-1, 1].
float heart(vec2 p) {
  return smoothstep(0.62, 0.55, length(vec2(p.x, -p.y * 1.1 - 0.5 * sqrt(abs(p.x)) + 0.12)));
}

// Ngôi sao bốn cánh lóe.
float glint(vec2 p) {
  float d = length(p);
  return clamp(0.018 / (abs(p.x) * 6.0 + abs(p.y) * 0.4 + 0.012) + 0.018 / (abs(p.y) * 6.0 + abs(p.x) * 0.4 + 0.012), 0.0, 1.6) * smoothstep(1.0, 0.1, d);
}

void main() {
  vec2 px = FlutterFragCoord().xy, uv = px / uSize;
  float asp = uSize.x / uSize.y, jit = hash(px + 0.5), t = uT, k = uAmt;
  vec2 sq = vec2(uv.x * asp, uv.y);
  float unit = min(uSize.x, uSize.y) / 1080.0;
  int kind = int(uKind + 0.5);
  vec3 c = A(uv);

  if (kind == 1) { // Phóng theo nhịp
    vec2 d = uv - 0.5;
    float b = uBeat * k;
    c = vec3(0.0);
    for (int i = 0; i < 12; i++) c += A(0.5 + d * (1.0 - b * 0.16) * (1.0 - b * 0.10 * (float(i) + jit) / 12.0));
    c /= 12.0;
  }
  if (kind == 2) { // Tách màu theo nhịp
    float s = (0.006 + 0.03 * uBeat) * k;
    vec2 d = (uv - 0.5) * 2.0;
    c = vec3(A(uv + vec2(s, 0.0) + d * s * 0.6).r, c.g, A(uv - vec2(s, 0.0) - d * s * 0.6).b);
  }
  if (kind == 3) { // Rung theo nhịp
    float b = uBeat * k;
    vec2 o = vec2(sin(t * 83.0), cos(t * 67.0)) * 0.03 * b;
    c = vec3(A(0.5 + (uv - 0.5) * (1.0 - 0.08 * b) + o * 1.3).r, A(0.5 + (uv - 0.5) * (1.0 - 0.08 * b) + o).g, A(0.5 + (uv - 0.5) * (1.0 - 0.08 * b) + o * 0.7).b);
  }
  if (kind == 4) { // Chớp theo nhịp
    float b = uBeat * uBeat * k;
    c = c * (1.0 + 1.1 * b) + 0.38 * b;
  }
  if (kind == 5) { // Lóa mơ
    vec3 g = disc(uv, 0.055, jit * 0.5, asp);
    float l = smoothstep(0.25, 0.95, luma(g));
    c = 1.0 - (1.0 - c * (1.0 - 0.08 * k)) * (1.0 - clamp(g * (0.18 + 0.75 * l) * vec3(1.0, 0.95, 0.9), 0.0, 1.0) * k);
  }
  if (kind == 6) { // Nắng xiên
    float a = fbm(sq * 1.3 + vec2(t * 0.16, -t * 0.09)), e = smoothstep(0.35, 1.1, 1.25 - length(uv - vec2(0.05 + 0.12 * sin(t * 0.5), 0.08)) + (a - 0.5) * 0.9);
    vec3 hot = vec3(1.0, 0.52, 0.2) * e + vec3(0.5, 0.35, 0.3) * e * e;
    c = 1.0 - (1.0 - c) * (1.0 - clamp(hot * 0.85 * k, 0.0, 1.0));
  }
  if (kind == 7) { // Lấp lánh
    vec3 add = vec3(0.0);
    for (int i = 0; i < 14; i++) {
      float n = float(i), life = 1.1 + hash(vec2(n, 2.0)), age = t / life + hash(vec2(n, 7.0)), seed = floor(age), f = fract(age);
      vec2 at = vec2(hash(vec2(n, seed)), hash(vec2(seed, n + 3.0)) * 0.92 + 0.04), d = (uv - at) * vec2(asp, 1.0);
      float size = mix(0.07, 0.20, hash(vec2(n + 5.0, seed))), on = sin(PI * f);
      add += (glint(d / size) + 0.8 * smoothstep(0.10, 0.0, length(d / size))) * on * on * vec3(1.0, 0.96, 0.86);
    }
    vec3 g = disc(uv, 0.03, jit * 0.5, asp);
    c = 1.0 - (1.0 - c) * (1.0 - clamp((add + g * 0.22) * k, 0.0, 1.0));
  }
  if (kind == 8) { // Tim bay
    for (int i = 0; i < 12; i++) {
      float n = float(i), life = 2.6 + 1.6 * hash(vec2(n, 1.0)), age = t / life + hash(vec2(n, 4.0)), seed = floor(age), f = fract(age);
      float size = mix(0.022, 0.06, hash(vec2(n, seed + 1.0)));
      vec2 at = vec2(hash(vec2(n, seed)) * asp + sin(f * 6.0 + n) * 0.03, 1.08 - f * 1.2), d = (sq - at) / size;
      float a = sin(f * 5.0 + n) * 0.35;
      d = vec2(cos(a) * d.x - sin(a) * d.y, sin(a) * d.x + cos(a) * d.y);
      vec3 pink = mix(vec3(1.0, 0.36, 0.5), vec3(1.0, 0.72, 0.8), hash(vec2(n, 9.0))) + 0.16 * smoothstep(0.5, 0.0, length(d - vec2(-0.25, -0.2)));
      c = mix(c, pink, heart(d) * smoothstep(0.0, 0.12, f) * smoothstep(1.0, 0.7, f) * min(1.0, k * 1.5));
    }
  }
  if (kind == 9) { // Tuyết rơi
    float s = 0.0;
    for (int i = 0; i < 5; i++) {
      float n = float(i), z = 4.0 + n * 3.2;
      vec2 q = sq * z + vec2(sin(t * 0.7 + n) * 0.5 + n * 3.7, -t * (1.5 + n * 0.25)), id = floor(q), f = fract(q) - 0.5;
      vec2 o = (vec2(hash(id + n), hash(id + n + 40.0)) - 0.5) * 0.6;
      s += smoothstep(0.13, 0.02, length(f - o)) * step(0.45, hash(id + n + 80.0)) * (1.0 - n * 0.12);
    }
    c = mix(c, vec3(1.0), clamp(s, 0.0, 1.0) * 0.92 * k);
  }
  if (kind == 10) { // Mưa trên kính
    float m = 0.0;
    vec2 o = vec2(0.0);
    for (int i = 0; i < 3; i++) {
      float n = float(i), z = 7.0 + n * 5.0;
      vec2 q = vec2(sq.x * z, sq.y * z * 0.55);
      float col = floor(q.x), v = 0.25 + 0.5 * hash(vec2(col, n));
      q.y -= t * v + hash(vec2(col, n + 5.0)) * 9.0;
      vec2 id = floor(q), f = fract(q) - 0.5;
      vec2 d = (f - vec2((hash(id + n) - 0.5) * 0.5, 0.1)) * vec2(1.0, 1.0 / 0.55);
      float r = length(d), on = step(0.5, hash(id + n + 11.0)), drop = smoothstep(0.24, 0.12, r) * on;
      o += d * drop;
      m = max(m, drop);
      m = max(m, smoothstep(0.05, 0.0, abs(d.x)) * step(d.y, 0.0) * smoothstep(-0.9, 0.0, d.y) * on * 0.35);
    }
    vec3 soft = disc(uv, 0.012, jit * 0.5, asp) * vec3(0.90, 0.96, 1.04);
    c = mix(c, mix(soft, A(uv - o * 0.35) * 1.12 + 0.03, m), k);
  }
  if (kind == 11) { // Băng VHS
    float roll = smoothstep(0.03, 0.0, abs(fract(uv.y - t * 0.17) - 0.5)) * 0.5, line = hash(vec2(floor(uv.y * uSize.y / (4.0 * unit + 1.0)), floor(t * 14.0)));
    vec2 u = uv + vec2((noise(vec2(uv.y * 90.0, t * 9.0)) - 0.5) * 0.006 + roll * 0.03 * (line - 0.3), 0.0);
    float s = 0.006;
    vec3 v = vec3(A(u + vec2(s, 0.0)).r, A(u).g, A(u - vec2(s * 1.4, 0.0)).b);
    v = mix(v, vec3(luma(v)), 0.22) * vec3(1.05, 1.0, 1.06) + 0.035;
    v += (hash(px + floor(t * 24.0) * 7.0) - 0.5) * 0.13 + roll * 0.18 * line;
    v *= 0.93 + 0.07 * sin(uv.y * uSize.y / max(unit, 0.2) * 1.1);
    v = mix(v, vec3(0.85), step(0.965, uv.y) * step(0.5, hash(vec2(floor(uv.x * 60.0), floor(uv.y * 300.0) + floor(t * 20.0)))) * 0.7);
    c = mix(c, v, k);
  }
  if (kind == 12) { // Phim cũ
    float f = floor(t * 12.0);
    vec2 u = uv + (vec2(hash(vec2(f, 1.0)), hash(vec2(f, 2.0))) - 0.5) * 0.006;
    float l = luma(A(u));
    vec3 v = pow(vec3(l), vec3(1.05)) * vec3(1.08, 0.96, 0.78) + vec3(0.04, 0.025, 0.0);
    v *= 0.92 + 0.12 * hash(vec2(f, 3.0));
    for (int i = 0; i < 3; i++) {
      float n = float(i), x = hash(vec2(n, floor(t * 3.0)));
      v += smoothstep(0.0016, 0.0, abs(uv.x - x - 0.004 * noise(vec2(uv.y * 8.0, n)))) * step(0.35, hash(vec2(n, floor(t * 3.0) + 9.0))) * 0.30;
      vec2 at = vec2(hash(vec2(f, n + 20.0)) * asp, hash(vec2(f, n + 30.0)));
      v *= 1.0 - 0.75 * smoothstep(0.012, 0.006, length(sq - at) + 0.006 * noise(sq * 200.0)) * step(0.4, hash(vec2(f, n + 40.0)));
    }
    v += (hash(px + f * 3.0) - 0.5) * 0.11;
    v *= smoothstep(1.05, 0.35, length((uv - 0.5) * vec2(1.05, 1.0)) * 1.15);
    c = mix(c, v, k);
  }
  if (kind == 13) { // Mắt cá
    vec2 d = (uv - 0.5) * 2.0 * vec2(asp, 1.0) / max(1.0, asp);
    float r = length(d), lim = asp < 1.0 ? length(vec2(asp, 1.0)) : 1.15, z = 1.0 - 0.55 * k * (1.0 - r * r / (lim * lim));
    c = A(0.5 + (uv - 0.5) * z) * (1.0 - 0.35 * k * smoothstep(0.7, 1.2, r));
  }
  if (kind == 14) { // Soi gương
    vec2 u = uv;
    u.x = u.x < 0.5 ? u.x : 1.0 - u.x;
    c = mix(c, A(vec2(u.x + 0.25, u.y)), step(0.02, k));
  }
  if (kind == 15) { // Ba màn hình
    float n = 3.0, i = floor(uv.y * n);
    vec2 u = vec2(0.5 + (uv.x - 0.5) * (1.0 / 1.0), 0.5 + (fract(uv.y * n) - 0.5) / n);
    float z = 1.0 - 0.10 * uBeat * k * (i == 1.0 ? 1.0 : 0.3);
    c = A(0.5 + (u - 0.5) * z);
    c = i == 1.0 ? c : mix(c, vec3(luma(c)), k);
    c *= smoothstep(0.0, 0.006, abs(fract(uv.y * n + 0.5) - 0.5) / n);
  }
  if (kind == 16) { // Truyện tranh
    vec2 e = 1.6 * max(unit, 0.4) / uSize * 1.2;
    float gx = luma(A(uv + vec2(e.x, 0.0))) - luma(A(uv - vec2(e.x, 0.0))), gy = luma(A(uv + vec2(0.0, e.y))) - luma(A(uv - vec2(0.0, e.y)));
    float ink = smoothstep(0.10, 0.32, length(vec2(gx, gy)));
    vec3 v = disc(uv, 0.004, jit * 0.3, asp);
    float l = luma(v);
    v = mix(vec3(l), v, 1.55);
    v = floor(clamp(v, 0.0, 1.0) * 5.0 + 0.5) / 5.0;
    float cell = 11.0 * max(unit, 0.35);
    vec2 q = mat2(0.707, -0.707, 0.707, 0.707) * px / cell;
    float dots = smoothstep(0.06, -0.06, length(fract(q) - 0.5) - 0.62 * (1.0 - l) + 0.12);
    v = mix(v, v * 0.62, dots * smoothstep(0.75, 0.35, l));
    c = mix(c, mix(v, vec3(0.06, 0.05, 0.08), ink), k);
  }
  if (kind == 17) { // Viền neon
    vec2 e = 2.2 * max(unit, 0.5) / uSize;
    float gx = luma(A(uv + vec2(e.x, 0.0))) - luma(A(uv - vec2(e.x, 0.0))), gy = luma(A(uv + vec2(0.0, e.y))) - luma(A(uv - vec2(0.0, e.y)));
    float g = smoothstep(0.05, 0.38, length(vec2(gx, gy)));
    vec3 hue = 0.5 + 0.5 * cos(6.2832 * (vec3(0.0, 0.33, 0.67) + sq.y * 0.6 + t * 0.25));
    c = mix(c, c * 0.32 + hue * g * (1.25 + uBeat), k);
  }
  if (kind == 18) { // Nhòe viền
    float r = smoothstep(0.22, 0.62, length((uv - 0.5) * vec2(0.95, 0.8)));
    c = mix(c, disc(uv, 0.05 * r * k + 0.0001, jit * 0.5, asp), step(0.01, r)) * (1.0 - 0.28 * r * k);
  }
  fragColor = vec4(clamp(c, 0.0, 1.0), 1.0);
}

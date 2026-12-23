#version 460 core
#include <flutter/runtime_effect.glsl>
precision highp float;

// Chuyển cảnh: uA là cảnh trước, uB là cảnh sau, uP chạy 0..1, uKind là số của kiểu (lib/video/transitions.dart).
uniform vec2 uSize;
uniform float uP;
uniform float uKind;
uniform float uSeed;
uniform sampler2D uA;
uniform sampler2D uB;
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

// Ảnh soi gương ở ngoài mép, để lia và phóng không bao giờ hở nền.
vec2 mir(vec2 u) { return abs(mod(u + 1.0, 2.0) - 1.0); }
// Máy Android cũ chạy OpenGL ES lưu ảnh lộn ngược (bản Flutter mới đã bỏ việc này).
vec2 up(vec2 u) {
#if defined(IMPELLER_TARGET_OPENGLES) && !defined(IMPELLER_OPENGLES_UNFLIPPED_DEPRECATED)
  u.y = 1.0 - u.y;
#endif
  return u;
}
vec3 A(vec2 u) { return texture(uA, up(mir(u))).rgb; }
vec3 B(vec2 u) { return texture(uB, up(mir(u))).rgb; }
float inside(vec2 u) { return step(0.0, u.x) * step(u.x, 1.0) * step(0.0, u.y) * step(u.y, 1.0); }

// Vào chậm, vọt nhanh ở giữa, ra êm.
float rush(float p) { return p < 0.5 ? 8.0 * p * p * p * p : 1.0 - 8.0 * pow(1.0 - p, 4.0); }
float speed(float p) { float q = p < 0.5 ? p : 1.0 - p; return 8.0 * q * q * q; }
float ease(float p) { return p * p * (3.0 - 2.0 * p); }
float outBack(float p) { float q = p - 1.0; return 1.0 + 2.2 * q * q * q + 1.2 * q * q; }

vec3 whip(vec2 uv, vec2 dir, float jit) {
  float e = rush(uP), v = speed(uP);
  float turns = 2.0, w = smoothstep(0.44, 0.56, uP);
  vec3 c = vec3(0.0);
  for (int i = 0; i < 20; i++) {
    float k = (float(i) + jit) / 20.0 - 0.5;
    vec2 o = dir * k * v * 0.75;
    if (w < 1.0) c += A(uv + dir * e * turns + o) * (1.0 - w);
    if (w > 0.0) c += B(uv + dir * (e - 1.0) * turns + o) * w;
  }
  return c / 20.0;
}

vec3 rushZoom(vec2 uv, float way, float jit) {
  float e = rush(uP), v = speed(uP), w = smoothstep(0.44, 0.56, uP);
  vec2 d = uv - 0.5;
  float za = exp(-way * e * 1.5), zb = exp(-way * (e - 1.0) * 1.5);
  vec3 c = vec3(0.0);
  for (int i = 0; i < 20; i++) {
    float k = 1.0 + ((float(i) + jit) / 20.0 - 0.5) * v * 0.7;
    if (w < 1.0) c += A(0.5 + d * za * k) * (1.0 - w);
    if (w > 0.0) c += B(0.5 + d * zb * k) * w;
  }
  return c / 20.0;
}

vec2 turn(vec2 d, float a, float asp) {
  float s = sin(a), c = cos(a);
  d.x *= asp;
  d = vec2(c * d.x - s * d.y, s * d.x + c * d.y);
  d.x /= asp;
  return d;
}

vec3 spin(vec2 uv, float jit, float asp) {
  float e = rush(uP), v = speed(uP), w = smoothstep(0.44, 0.56, uP);
  vec2 d = uv - 0.5;
  float za = 1.0 - 0.35 * e, zb = 1.0 - 0.35 * (1.0 - e);
  vec3 c = vec3(0.0);
  for (int i = 0; i < 20; i++) {
    float k = ((float(i) + jit) / 20.0 - 0.5) * v * 0.9;
    if (w < 1.0) c += A(0.5 + turn(d, e * 2.6 + k, asp) * za) * (1.0 - w);
    if (w > 0.0) c += B(0.5 + turn(d, (e - 1.0) * 2.6 + k, asp) * zb) * w;
  }
  return c / 20.0;
}

// Nhòe tròn đều (xoắn ốc hoa hướng dương).
vec3 disc(vec2 uv, float r, float w, float jit, float asp) {
  vec3 c = vec3(0.0);
  for (int i = 0; i < 40; i++) {
    float a = (float(i) + jit * 0.5) * 2.399963, q = sqrt((float(i) + 0.5) / 40.0) * r;
    vec2 o = vec2(cos(a) / asp, sin(a)) * q;
    if (w < 1.0) c += A(uv + o) * (1.0 - w);
    if (w > 0.0) c += B(uv + o) * w;
  }
  return c / 40.0;
}

vec3 burn(vec2 uv, float asp) {
  float env = sin(PI * uP);
  vec2 q = vec2(uv.x * asp, uv.y);
  float n = fbm(q * 1.7 + vec2(uSeed * 7.0 + uP * 1.6, uSeed * 3.0 - uP * 0.7));
  // Vệt sáng quét chéo qua khung.
  float band = 1.0 - abs(uv.x + (uv.y - 0.5) * 0.25 - mix(-0.35, 1.35, uP)) / 0.75;
  float h = clamp(band * 1.15 + (n - 0.5) * 1.3, 0.0, 1.6) * smoothstep(0.0, 0.25, env);
  float w = smoothstep(0.4, 0.6, uP + (n - 0.5) * 0.35);
  vec3 c = mix(A(uv), B(uv), w);
  vec3 hot = vec3(1.0, 0.16, 0.03) * smoothstep(0.05, 0.7, h) + vec3(0.25, 0.42, 0.05) * smoothstep(0.45, 1.0, h) + vec3(0.0, 0.4, 0.75) * smoothstep(0.85, 1.35, h);
  return 1.0 - (1.0 - c) * (1.0 - clamp(hot, 0.0, 1.0));
}

vec3 glitch(vec2 uv) {
  float env = sin(PI * uP), tick = floor(uP * 12.0) + uSeed * 31.0;
  float row = floor(uv.y * mix(9.0, 34.0, hash(vec2(tick, 3.0))));
  float jump = (hash(vec2(row, tick)) - 0.5) * step(0.62, hash(vec2(row, tick + 9.0)));
  vec2 u = uv + vec2(jump * 0.32 * env, 0.0);
  float s = 0.028 * env * (0.4 + hash(vec2(tick, 1.0)));
  float w = step(0.5, uP + (hash(vec2(row, tick + 4.0)) - 0.5) * 0.5 * env);
  vec3 a = vec3(A(u + vec2(s, 0.0)).r, A(u).g, A(u - vec2(s, 0.0)).b);
  vec3 b = vec3(B(u + vec2(s, 0.0)).r, B(u).g, B(u - vec2(s, 0.0)).b);
  vec3 c = mix(a, b, w);
  c *= 1.0 - 0.16 * env * step(0.5, fract(uv.y * uSize.y / 6.0));
  return c + step(0.93, hash(vec2(row, tick + 2.0))) * env * 0.35;
}

// Lật trang: giấy cuốn quanh một trục chạy chéo từ góc phải dưới sang trái.
vec3 page(vec2 uv, float asp) {
  vec2 d = normalize(vec2(1.0, 0.42)), pt = vec2(uv.x * asp, uv.y);
  float r = 0.13, most = dot(vec2(asp, 1.0), d) + r;
  float c = mix(most, -r - 0.04, ease(uP)), s = dot(pt, d) - c;
  vec3 back = B(uv);
  if (s > r) return back * (1.0 - 0.45 * exp(-(s - r) * 9.0) * smoothstep(1.0, 0.8, uP));
  float th = s > 0.0 ? asin(clamp(s / r, 0.0, 1.0)) : 0.0;
  vec2 top = pt + d * (s > 0.0 ? (PI - th) * r - s : PI * r - 2.0 * s), low = pt + d * (th * r - s) * step(0.0, s);
  vec2 ut = vec2(top.x / asp, top.y), ul = vec2(low.x / asp, low.y);
  if (inside(ut) > 0.5) {
    float shine = s > 0.0 ? 0.72 + 0.28 * cos(th * 1.2 + 0.4) : 0.93 + 0.07 * smoothstep(-0.3, 0.0, s);
    return mix(vec3(0.97, 0.955, 0.93), A(ut), 0.16) * shine;
  }
  if (inside(ul) > 0.5) {
    float edge = s > 0.0 ? cos(th) * 0.35 + 0.65 : 1.0;
    // Bóng của mép giấy đổ lên phần chưa lật.
    vec2 q = clamp(ut, 0.0, 1.0) - ut;
    float gap = length(vec2(q.x * asp, q.y));
    return A(ul) * edge * (1.0 - 0.35 * exp(-gap * 14.0));
  }
  return back * 0.75;
}

// Xé giấy: hai nửa tách sang hai bên, mép xé trắng xơ.
vec3 tear(vec2 uv, float asp) {
  float o = pow(uP, 2.2) * 0.72 + smoothstep(0.0, 0.25, uP) * 0.02;
  float tilt = 0.10 * uP;
  vec2 l = uv + vec2(o - (uv.y - 0.5) * tilt, uP * 0.03), q = uv - vec2(o + (uv.y - 0.5) * tilt, -uP * 0.05);
  float big = 6.0 / 1.0, y1 = l.y + uSeed * 9.0, y2 = q.y + uSeed * 9.0;
  float x1 = 0.5 + (l.y - 0.5) * 0.16 + (noise(vec2(y1 * big, 1.0)) - 0.5) * 0.10 + (noise(vec2(y1 * 42.0, 2.0)) - 0.5) * 0.018;
  float x2 = 0.5 + (q.y - 0.5) * 0.16 + (noise(vec2(y2 * big, 1.0)) - 0.5) * 0.10 + (noise(vec2(y2 * 42.0, 2.0)) - 0.5) * 0.018;
  float w1 = 0.012 + 0.03 * noise(vec2(y1 * 16.0, 5.0)), w2 = 0.006 + 0.02 * noise(vec2(y2 * 20.0, 6.0));
  float open = smoothstep(0.0, 0.12, uP);
  vec3 paper = vec3(0.985, 0.975, 0.955) * (0.93 + 0.07 * noise(uv * uSize / 5.0));
  if (l.x < x1 + w1 * open && l.x > -0.5) return l.x < x1 ? A(clamp(l, 0.0, 1.0)) : paper;
  if (q.x > x2 - w2 * open && q.x < 1.5) return q.x > x2 ? A(clamp(q, 0.0, 1.0)) : paper;
  float sh = exp(-(l.x - x1 - w1) * 26.0) + exp(-(x2 - w2 - q.x) * 26.0);
  return B(uv) * (1.0 - 0.5 * clamp(sh, 0.0, 1.0) * (1.0 - uP));
}

vec3 cube(vec2 uv, float asp) {
  float th = ease(uP) * PI * 0.5, h = asp * 0.5, far = 1.9;
  vec2 s = (uv - 0.5) * vec2(asp, 1.0) * (1.0 + 0.32 * sin(PI * uP));
  vec3 cam = vec3(0.0, 0.0, -far), ray = vec3(s, far), mid = vec3(0.0, 0.0, h);
  vec3 col = vec3(0.03);
  for (int i = 0; i < 2; i++) {
    float a = th - float(i) * PI * 0.5;
    vec3 n = vec3(-sin(a), 0.0, -cos(a)), t = vec3(cos(a), 0.0, -sin(a));
    float den = dot(ray, n);
    if (den > -0.0001) continue;
    vec3 p = cam + ray * dot(mid + n * h - cam, n) / den;
    vec2 u = vec2(dot(p - mid, t) / asp + 0.5, p.y + 0.5);
    if (inside(u) > 0.5) col = (i == 0 ? A(u) : B(u)) * (0.45 + 0.55 * cos(a));
  }
  return col;
}

void main() {
  vec2 px = FlutterFragCoord().xy, uv = px / uSize;
  float asp = uSize.x / uSize.y, p = uP, jit = hash(px + 0.5);
  int kind = int(uKind + 0.5);
  vec3 c = p < 0.5 ? A(uv) : B(uv);
  // Viết rời từng nhánh: lồng else-if quá sâu thì Skia (Windows) không biên dịch được.
  if (kind == 1) { // Mờ dần
    c = mix(A(uv), B(uv), ease(p));
  }
  if (kind == 2) { // Nhòe
    c = disc(uv, 0.075 * sin(PI * p), smoothstep(0.25, 0.75, p), jit, asp);
  }
  if (kind == 3) { // Qua đen
    c = p < 0.5 ? A(uv) * (1.0 - ease(p * 2.0)) : B(uv) * ease(p * 2.0 - 1.0);
  }
  if (kind == 4) {
    c = rushZoom(uv, 1.0, jit);
  }
  if (kind == 5) {
    c = rushZoom(uv, -1.0, jit);
  }
  if (kind == 6) {
    c = whip(uv, vec2(1.0, 0.0), jit);
  }
  if (kind == 7) {
    c = whip(uv, vec2(0.0, 1.0), jit);
  }
  if (kind == 8) {
    c = spin(uv, jit, asp);
  }
  if (kind == 9) { // Rung lắc: cắt giữa chừng, máy giật rồi tắt dần
    float k = p < 0.5 ? pow(p * 2.0, 3.0) : pow(2.0 - p * 2.0, 1.7);
    vec2 o = vec2(sin(p * 71.0 + uSeed * 6.0), cos(p * 93.0)) * 0.055 * k, m = vec2(cos(p * 71.0), sin(p * 93.0)) * 0.05 * k;
    vec2 u = 0.5 + (uv - 0.5) * (1.0 - 0.14 * k) + o;
    c = vec3(0.0);
    for (int i = 0; i < 10; i++) {
      vec2 q = u + m * ((float(i) + jit) / 10.0 - 0.5);
      c += p < 0.5 ? A(q) : B(q);
    }
    c /= 10.0;
  }
  if (kind == 10) { // Đẩy, tới nơi nảy nhẹ
    float e = p < 0.35 ? 0.16 * pow(p / 0.35, 2.0) : mix(0.16, 1.0, outBack((p - 0.35) / 0.65));
    float x = uv.x + e;
    c = x < 1.0 ? A(vec2(x, uv.y)) : B(vec2(x - 1.0, uv.y));
    c *= 1.0 - 0.3 * exp(-abs(x - 1.0) * 40.0) * sin(PI * p);
  }
  if (kind == 11) { // Chia lát
    float n = 5.0, i = floor(uv.x * n), e = rush(clamp(p * 1.35 - i / n * 0.35, 0.0, 1.0)), way = mod(i, 2.0) < 0.5 ? 1.0 : -1.0;
    float y = uv.y + e * way;
    c = (y >= 0.0 && y <= 1.0) ? A(vec2(uv.x, y)) : B(vec2(uv.x, y - way));
  }
  if (kind == 12) {
    c = cube(uv, asp);
  }
  if (kind == 13) { // Chớp trắng
    float k = p < 0.4 ? pow(p / 0.4, 3.0) : pow(1.0 - (p - 0.4) / 0.6, 2.4);
    c = p < 0.4 ? A(uv) : B(uv);
    c = c * (1.0 + 1.6 * k) + k * 0.85;
  }
  if (kind == 14) {
    c = burn(uv, asp);
  }
  if (kind == 15) { // Lóa mộng: vùng sáng loang ra thành quầng
    float env = sin(PI * p), w = smoothstep(0.35, 0.65, p);
    vec3 g = disc(uv, 0.13 * env + 0.001, w, jit * 0.4, asp), b = mix(A(uv), B(uv), w);
    float l = dot(g, vec3(0.3, 0.59, 0.11));
    vec3 glow = (g * 1.5 + l * vec3(0.55, 0.45, 0.30)) * env;
    c = 1.0 - (1.0 - b * (1.0 - 0.25 * env)) * (1.0 - clamp(glow, 0.0, 1.0));
  }
  if (kind == 16) {
    c = glitch(uv);
  }
  if (kind == 17) { // Nháy hình
    float k = floor(p * 8.0);
    c = (k == 1.0 || k == 3.0 || k == 4.0 || k >= 6.0) ? B(uv) : A(uv);
    c *= 1.0 + 0.45 * step(0.6, fract(p * 8.0)) * sin(PI * p);
  }
  if (kind == 18) {
    c = page(uv, asp);
  }
  if (kind == 19) {
    c = tear(uv, asp);
  }
  if (kind == 20) { // Loang mực
    float n = fbm(vec2(uv.x * asp, uv.y) * 3.2 + uSeed * 11.0) * 0.72 + 0.28 * length((uv - 0.5) * vec2(asp, 1.0));
    float e = mix(0.08, 0.98, ease(p)), m = smoothstep(e - 0.05, e + 0.015, n);
    c = mix(B(uv), A(uv), m);
    c *= 1.0 - 0.55 * smoothstep(0.07, 0.0, abs(n - e)) * sin(PI * p);
  }
  if (kind == 21) { // Hòa hình: hai cảnh chảy vào nhau
    vec2 q = vec2(uv.x * asp, uv.y) * 2.6 + uSeed * 5.0;
    vec2 f = vec2(fbm(q), fbm(q + 23.7)) - 0.5;
    float e = ease(p), m = smoothstep(0.0, 1.0, clamp((p - 0.5 + f.x * 0.9) * 2.2 + 0.5, 0.0, 1.0));
    m = mix(m, e, pow(abs(p * 2.0 - 1.0), 6.0));
    c = mix(A(uv + f * e * 0.75), B(uv - f * (1.0 - e) * 0.75), m);
  }
  if (kind == 22) { // Gợn nước
    vec2 d = (uv - 0.5) * vec2(asp, 1.0);
    float r = length(d), front = mix(-0.07, 1.25, p);
    float wave = sin((r - front) * 38.0) * exp(-pow((r - front) * 5.0, 2.0)) * 0.045 * (1.0 - p * 0.5) * smoothstep(0.0, 0.1, p) * smoothstep(1.0, 0.9, p);
    vec2 u = uv + d / max(r, 0.001) * wave / vec2(asp, 1.0);
    c = mix(B(u), A(u), smoothstep(front - 0.16, front + 0.06, r)) * (1.0 + wave * 5.0);
  }
  if (kind == 23) { // Mở vòng tròn
    float r = length((uv - 0.5) * vec2(asp, 1.0)), most = length(vec2(asp, 1.0)) * 0.5 + 0.03, e = rush(p) * most;
    c = mix(B(0.5 + (uv - 0.5) * mix(0.8, 1.0, ease(p))), A(uv), smoothstep(e - 0.004, e + 0.004, r));
    c = mix(c, vec3(1.0), smoothstep(0.014, 0.008, abs(r - e - 0.006)) * step(0.004, e));
  }
  if (kind == 24) { // Vỡ ô
    float s = mix(1.0, 0.085 * uSize.x, pow(sin(PI * p), 1.5));
    vec2 u = (floor(px / s) + 0.5) * s / uSize;
    c = mix(A(u), B(u), step(0.5, p + (hash(floor(px / s)) - 0.5) * 0.35 * sin(PI * p)));
  }
  fragColor = vec4(clamp(c, 0.0, 1.0), 1.0);
}

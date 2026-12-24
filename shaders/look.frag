#version 460 core
#include <flutter/runtime_effect.glsl>
precision highp float;

// Áp bảng màu 3D (33 lát xếp ngang, mỗi lát 33×33) lên ảnh, dùng lúc đang kéo thanh màu.
uniform vec2 uSize;
uniform sampler2D uPhoto;
uniform sampler2D uCube;
out vec4 fragColor;

const float N = 33.0;

vec2 up(vec2 u) {
#if defined(IMPELLER_TARGET_OPENGLES) && !defined(IMPELLER_OPENGLES_UNFLIPPED_DEPRECATED)
  u.y = 1.0 - u.y;
#endif
  return u;
}
vec3 slice(float b, vec2 rg) { return texture(uCube, up(vec2((b * N + 0.5 + rg.x * (N - 1.0)) / (N * N), (0.5 + rg.y * (N - 1.0)) / N))).rgb; }

void main() {
  vec4 p = texture(uPhoto, up(FlutterFragCoord().xy / uSize));
  vec3 c = clamp(p.rgb, 0.0, 1.0);
  float b = c.b * (N - 1.0), lo = min(floor(b), N - 2.0);
  fragColor = vec4(mix(slice(lo, c.rg), slice(lo + 1.0, c.rg), b - lo), 1.0);
}

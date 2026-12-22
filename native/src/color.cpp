// Xử lý màu toàn ảnh – cùng công thức với lib/engine/pipeline.dart.
#include <algorithm>
#include <cmath>
#include <cstring>
#include <vector>

#include "serene_core.h"

namespace {

inline float clamp01(float v) { return v < 0.f ? 0.f : (v > 1.f ? 1.f : v); }
inline float lum(float r, float g, float b) { return 0.2126f * r + 0.7152f * g + 0.0722f * b; }

std::vector<float> build_tone(const SereneColorParams& p) {
  std::vector<float> lut(1024);
  const float c = 1.f + p.contrast / 100.f * 0.6f;
  for (int i = 0; i < 1024; ++i) {
    float t = i / 1023.f;
    t += p.blacks / 100.f * 0.08f * std::pow(1 - t, 3.f) + p.whites / 100.f * 0.08f * std::pow(t, 3.f);
    t += p.shadows / 100.f * 0.35f * t * (1 - t) * (1 - t) * 2 + p.highlights / 100.f * 0.35f * (1 - t) * t * t * 2;
    t = 0.5f + (t - 0.5f) * c;
    lut[i] = clamp01(t);
  }
  return lut;
}

inline float look(const std::vector<float>& l, float v) { return l[(int)std::lround(clamp01(v) * 1023.f)]; }

void ycc(float r, float g, float b, float o[3]) {
  o[0] = 0.299f * r + 0.587f * g + 0.114f * b;
  o[1] = -0.168736f * r - 0.331264f * g + 0.5f * b;
  o[2] = 0.5f * r - 0.418688f * g - 0.081312f * b;
}

void stats(const uint8_t* px, int w, int h, float mean[3], float sd[3]) {
  const long n = (long)w * h;
  const long step = std::max(1L, n / 40000);
  double s[3] = {0, 0, 0}, q[3] = {0, 0, 0};
  long c = 0;
  for (long i = 0; i < n; i += step) {
    float y[3];
    ycc(px[i * 4] / 255.f, px[i * 4 + 1] / 255.f, px[i * 4 + 2] / 255.f, y);
    for (int k = 0; k < 3; ++k) {
      s[k] += y[k];
      q[k] += y[k] * y[k];
    }
    ++c;
  }
  for (int k = 0; k < 3; ++k) {
    mean[k] = (float)(s[k] / c);
    sd[k] = (float)std::sqrt(std::max(1e-6, q[k] / c - mean[k] * (double)mean[k]));
  }
}

}  // namespace

extern "C" {

void serene_apply_color(uint8_t* px, int32_t w, int32_t h, const SereneColorParams* pp) {
  const SereneColorParams& p = *pp;
  const float wbR = 1 + p.temp / 4000.f, wbB = 1 - p.temp / 4000.f, wbG = 1 - p.tint / 100.f * 0.25f;
  const float gain = std::pow(2.f, p.exposure);
  const auto tone = build_tone(p);
  const float vib = p.vibrance / 100.f, sat = p.saturation / 100.f;
  const float vig = p.vignette / 100.f, mid = p.vignette_mid / 100.f, grain = p.grain / 100.f;
  for (int y = 0; y < h; ++y) {
    const float v = h > 1 ? y / float(h - 1) : 0.5f;
    for (int x = 0; x < w; ++x) {
      uint8_t* o = px + ((size_t)y * w + x) * 4;
      float r = o[0] / 255.f * wbR * gain, g = o[1] / 255.f * wbG * gain, b = o[2] / 255.f * wbB * gain;
      r = look(tone, r);
      g = look(tone, g);
      b = look(tone, b);
      if (vib != 0 || sat != 0) {
        const float l = lum(r, g, b);
        const float s = std::max(r, std::max(g, b)) - std::min(r, std::min(g, b));
        const float k = 1 + sat + vib * clamp01(1 - s);
        r = l + (r - l) * k;
        g = l + (g - l) * k;
        b = l + (b - l) * k;
      }
      if (vig != 0) {
        const float u = w > 1 ? x / float(w - 1) : 0.5f;
        const float d = std::sqrt((u - .5f) * (u - .5f) + (v - .5f) * (v - .5f)) / 0.7071f;
        const float f = std::max(0.f, (d - mid * .6f) / (1 - mid * .6f));
        const float k = 1 + vig * f * f;
        r *= k;
        g *= k;
        b *= k;
      }
      if (grain > 0) {
        uint32_t hsh = (uint32_t)(y * w + x) * 2654435761u;
        hsh ^= hsh >> 15;
        const float n = ((hsh & 0xffff) / 65535.f - .5f) * grain * .12f;
        r += n;
        g += n;
        b += n;
      }
      o[0] = (uint8_t)std::lround(clamp01(r) * 255);
      o[1] = (uint8_t)std::lround(clamp01(g) * 255);
      o[2] = (uint8_t)std::lround(clamp01(b) * 255);
    }
  }
}

void serene_auto_normalize(const uint8_t* px, int32_t w, int32_t h, float keep, SereneAutoResult* out) {
  const long n = (long)w * h, step = std::max(1L, n / 60000);
  std::vector<float> lums;
  double sr = 0, sg = 0, sb = 0, ar = 0, ag = 0, ab = 0;
  long cand = 0, total = 0;
  for (long i = 0; i < n; i += step) {
    const float r = px[i * 4] / 255.f, g = px[i * 4 + 1] / 255.f, b = px[i * 4 + 2] / 255.f;
    const float l = lum(r, g, b), mx = std::max(r, std::max(g, b)), mn = std::min(r, std::min(g, b));
    const float s = mx <= 0 ? 0 : (mx - mn) / mx;
    lums.push_back(l);
    ar += r;
    ag += g;
    ab += b;
    ++total;
    if (l > .3f && l < .95f && s < .3f) {
      sr += r;
      sg += g;
      sb += b;
      ++cand;
    }
  }
  if (cand < 200) {
    sr = ar;
    sg = ag;
    sb = ab;
  }
  const float r = (float)std::max(sr, 1e-4), g = (float)std::max(sg, 1e-4), b = (float)std::max(sb, 1e-4);
  float temp = std::clamp((b - r) / (b + r) * 4000.f, -2000.f, 2000.f);
  const float rb = (r * (1 + temp / 4000.f) + b * (1 - temp / 4000.f)) / 2;
  float tint = std::clamp((1 - rb / g) / .25f * 100.f, -100.f, 100.f);
  const float soften = 1 - keep / 100.f * .5f;

  std::sort(lums.begin(), lums.end());
  auto pct = [&](float q) { return lums[(size_t)std::lround((lums.size() - 1) * q)]; };
  const float median = std::max(pct(.5f), 1e-3f);
  const float ev = std::clamp(std::log2(.46f / median) * .6f, -1.5f, 1.5f);
  const float hi = pct(.995f), lo = pct(.005f);

  out->temp = temp * soften;
  out->tint = tint * soften;
  out->exposure = std::round(ev * 100) / 100;
  out->contrast = std::round(std::clamp((.55f - (pct(.9f) - pct(.1f))) * 60.f, -30.f, 30.f));
  out->highlights = hi > .97f ? -20.f : 0.f;
  out->shadows = lo < .02f ? 15.f : 0.f;
  out->whites = std::round(std::clamp((.97f - hi * std::pow(2.f, ev)) * 300.f, -60.f, 60.f));
  out->blacks = std::round(std::clamp((.02f - lo) * 400.f, -60.f, 60.f));
  out->vibrance = 8.f;
  const float ratio = (float)(sb / std::max(sr, 1e-4));
  out->kelvin = (int32_t)(std::lround(std::clamp(5500.f * std::pow(ratio, 1.6f), 2500.f, 10000.f) / 100.f) * 100);
  out->confidence = (float)cand / std::max(1L, total);
}

void serene_match_color(uint8_t* px, int32_t w, int32_t h, const uint8_t* ref, int32_t rw, int32_t rh, float strength) {
  float sm[3], ss[3], rm[3], rs[3];
  stats(px, w, h, sm, ss);
  stats(ref, rw, rh, rm, rs);
  const size_t n = (size_t)w * h;
  for (size_t i = 0; i < n; ++i) {
    uint8_t* o = px + i * 4;
    float y[3], t[3];
    ycc(o[0] / 255.f, o[1] / 255.f, o[2] / 255.f, y);
    for (int k = 0; k < 3; ++k) t[k] = y[k] + ((y[k] - sm[k]) / ss[k] * rs[k] + rm[k] - y[k]) * strength;
    o[0] = (uint8_t)std::lround(clamp01(t[0] + 1.402f * t[2]) * 255);
    o[1] = (uint8_t)std::lround(clamp01(t[0] - 0.344136f * t[1] - 0.714136f * t[2]) * 255);
    o[2] = (uint8_t)std::lround(clamp01(t[0] + 1.772f * t[1]) * 255);
  }
}

void serene_apply_lut(uint8_t* px, int32_t w, int32_t h, const float* lut, int32_t size, float amount) {
  const int nmax = size - 1;
  const size_t n = (size_t)w * h;
  auto at = [&](int ri, int gi, int bi, int c) { return lut[(((size_t)bi * size + gi) * size + ri) * 3 + c]; };
  for (size_t i = 0; i < n; ++i) {
    uint8_t* o = px + i * 4;
    const float fr = o[0] / 255.f * nmax, fg = o[1] / 255.f * nmax, fb = o[2] / 255.f * nmax;
    const int r0 = (int)fr, g0 = (int)fg, b0 = (int)fb;
    const int r1 = std::min(r0 + 1, nmax), g1 = std::min(g0 + 1, nmax), b1 = std::min(b0 + 1, nmax);
    const float dr = fr - r0, dg = fg - g0, db = fb - b0;
    for (int c = 0; c < 3; ++c) {
      const float c00 = at(r0, g0, b0, c) * (1 - dr) + at(r1, g0, b0, c) * dr;
      const float c10 = at(r0, g1, b0, c) * (1 - dr) + at(r1, g1, b0, c) * dr;
      const float c01 = at(r0, g0, b1, c) * (1 - dr) + at(r1, g0, b1, c) * dr;
      const float c11 = at(r0, g1, b1, c) * (1 - dr) + at(r1, g1, b1, c) * dr;
      const float v = (c00 * (1 - dg) + c10 * dg) * (1 - db) + (c01 * (1 - dg) + c11 * dg) * db;
      const float src = o[c] / 255.f;
      o[c] = (uint8_t)std::lround(clamp01(src + (v - src) * amount) * 255);
    }
  }
}

}  // extern "C"

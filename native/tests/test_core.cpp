// Kiểm tra nhanh lõi: chạy serene_core_test, thoát 0 nếu đạt.
#include <cmath>
#include <cstdio>
#include <vector>

#include "serene_core.h"

static int fails = 0;
#define CHECK(cond, msg)                  \
  do {                                    \
    if (!(cond)) {                        \
      std::printf("FAIL: %s\n", msg);     \
      ++fails;                            \
    } else {                              \
      std::printf("ok:   %s\n", msg);     \
    }                                     \
  } while (0)

int main() {
  const int w = 64, h = 48;
  // Ảnh xám ám vàng (r cao, b thấp).
  std::vector<uint8_t> img(w * h * 4);
  for (int i = 0; i < w * h; ++i) {
    img[i * 4] = 170;
    img[i * 4 + 1] = 150;
    img[i * 4 + 2] = 110;
    img[i * 4 + 3] = 255;
  }

  SereneAutoResult a{};
  serene_auto_normalize(img.data(), w, h, 0, &a);
  CHECK(a.temp < 0, "tu chuan hoa: anh am vang -> nhiet do am (lam lanh)");

  SereneColorParams p{};
  p.temp = a.temp;
  p.tint = a.tint;
  p.vignette_mid = 50;
  std::vector<uint8_t> out = img;
  serene_apply_color(out.data(), w, h, &p);
  const int dr = std::abs(out[0] - out[2]);
  CHECK(dr < 25, "sau khi can bang trang: do va lam gan nhau");

  SereneColorParams zero{};
  zero.vignette_mid = 50;
  std::vector<uint8_t> same = img;
  serene_apply_color(same.data(), w, h, &zero);
  CHECK(std::abs(same[0] - img[0]) <= 1 && std::abs(same[2] - img[2]) <= 1, "thong so 0: anh giu nguyen");

  // LUT đồng nhất 2x2x2.
  float lut[2 * 2 * 2 * 3];
  for (int b = 0; b < 2; ++b)
    for (int g = 0; g < 2; ++g)
      for (int r = 0; r < 2; ++r) {
        float* o = lut + ((b * 2 + g) * 2 + r) * 3;
        o[0] = (float)r;
        o[1] = (float)g;
        o[2] = (float)b;
      }
  std::vector<uint8_t> l = img;
  serene_apply_lut(l.data(), w, h, lut, 2, 1.0f);
  CHECK(std::abs(l[0] - img[0]) <= 1, "LUT dong nhat: anh giu nguyen");

  std::printf("%s\n", serene_version());
  return fails == 0 ? 0 : 1;
}

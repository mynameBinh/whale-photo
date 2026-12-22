// SERENE core – C API dùng qua dart:ffi.
// Phần màu toàn ảnh trùng với lib/engine/pipeline.dart (bản Dart dùng khi chưa có lõi).
// Phần cần lõi: giải mã RAW (LibRaw), AI theo vùng (ONNX Runtime), xử lý ảnh độ phân giải đầy đủ.
#pragma once
#include <stdint.h>

#ifdef _WIN32
#define SERENE_API __declspec(dllexport)
#else
#define SERENE_API __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
  int32_t width, height;
  uint8_t* rgba;  // width*height*4, do lõi cấp phát; giải phóng bằng serene_free_image
} SereneImage;

/// Thông số màu toàn ảnh (đã cộng dồn Chuẩn hóa + Cơ bản).
typedef struct {
  float temp, tint, exposure;
  float contrast, highlights, shadows, whites, blacks;
  float vibrance, saturation;
  float vignette, vignette_mid, grain;
} SereneColorParams;

typedef struct {
  float temp, tint, exposure, contrast, highlights, shadows, whites, blacks, vibrance;
  int32_t kelvin;
  float confidence;
} SereneAutoResult;

SERENE_API const char* serene_version(void);

/// Giải mã RAW (CR2/CR3/NEF/ARW/DNG…). Trả 0 nếu thành công. Cần build với SERENE_WITH_LIBRAW.
SERENE_API int32_t serene_decode_raw(const char* path, int32_t half_size, SereneImage* out);
SERENE_API void serene_free_image(SereneImage* img);

/// Áp thông số màu lên ảnh RGBA tại chỗ.
SERENE_API void serene_apply_color(uint8_t* rgba, int32_t width, int32_t height, const SereneColorParams* p);

/// Tự chuẩn hóa: cân bằng trắng, phơi sáng, điểm trắng/đen. keep 0..100.
SERENE_API void serene_auto_normalize(const uint8_t* rgba, int32_t width, int32_t height, float keep, SereneAutoResult* out);

/// Match màu (Reinhard trên YCbCr) từ ảnh mẫu, strength 0..1, tại chỗ.
SERENE_API void serene_match_color(uint8_t* rgba, int32_t w, int32_t h, const uint8_t* ref, int32_t rw, int32_t rh, float strength);

/// Áp LUT 3D (size^3*3 float, r thay đổi nhanh nhất), amount 0..1, tại chỗ.
SERENE_API void serene_apply_lut(uint8_t* rgba, int32_t w, int32_t h, const float* lut, int32_t size, float amount);

/// Các bước AI (mô hình ONNX trong thư mục models). Trả 0 nếu chạy, -1 nếu chưa có mô hình.
SERENE_API int32_t serene_ai_load_models(const char* models_dir);
SERENE_API int32_t serene_ai_skin(uint8_t* rgba, int32_t w, int32_t h, float amount, float smooth, float even);
SERENE_API int32_t serene_ai_inpaint(uint8_t* rgba, int32_t w, int32_t h, const uint8_t* mask);

#ifdef __cplusplus
}
#endif

// Giải mã RAW (LibRaw) và các bước AI (ONNX Runtime).
#include <cstdlib>
#include <cstring>
#include <string>

#include "serene_core.h"

#ifdef SERENE_WITH_LIBRAW
#include <libraw/libraw.h>
#endif

#ifdef SERENE_WITH_ONNX
#include <onnxruntime_cxx_api.h>
#endif

extern "C" {

const char* serene_version(void) {
  return "serene-core 0.1.0"
#ifdef SERENE_WITH_LIBRAW
         " +libraw"
#endif
#ifdef SERENE_WITH_ONNX
         " +onnx"
#endif
      ;
}

int32_t serene_decode_raw(const char* path, int32_t half_size, SereneImage* out) {
#ifdef SERENE_WITH_LIBRAW
  LibRaw raw;
  if (raw.open_file(path) != LIBRAW_SUCCESS) return -2;
  raw.imgdata.params.use_camera_wb = 1;
  raw.imgdata.params.output_bps = 8;
  raw.imgdata.params.half_size = half_size ? 1 : 0;
  if (raw.unpack() != LIBRAW_SUCCESS || raw.dcraw_process() != LIBRAW_SUCCESS) return -3;
  int err = 0;
  libraw_processed_image_t* im = raw.dcraw_make_mem_image(&err);
  if (!im || im->type != LIBRAW_IMAGE_BITMAP || im->colors != 3) {
    if (im) LibRaw::dcraw_clear_mem(im);
    return -4;
  }
  out->width = im->width;
  out->height = im->height;
  out->rgba = static_cast<uint8_t*>(std::malloc((size_t)im->width * im->height * 4));
  for (size_t i = 0, n = (size_t)im->width * im->height; i < n; ++i) {
    out->rgba[i * 4] = im->data[i * 3];
    out->rgba[i * 4 + 1] = im->data[i * 3 + 1];
    out->rgba[i * 4 + 2] = im->data[i * 3 + 2];
    out->rgba[i * 4 + 3] = 255;
  }
  LibRaw::dcraw_clear_mem(im);
  return 0;
#else
  (void)path;
  (void)half_size;
  (void)out;
  return -1;
#endif
}

void serene_free_image(SereneImage* img) {
  if (img && img->rgba) {
    std::free(img->rgba);
    img->rgba = nullptr;
  }
}

// ── AI ──
// Mô hình dự kiến (đặt trong thư mục models, chạy bằng ONNX Runtime: DirectML / CoreML / NNAPI):
//   face_parsing.onnx   – tách vùng da, môi, mắt, tóc (BiSeNet)      → Màu da, Khuyết điểm, Trang điểm
//   face_landmarks.onnx – 468 điểm mặt                               → Trang điểm, Khuôn mặt
//   body_pose.onnx      – khung xương người                          → Nắn dáng
//   inpaint.onnx        – vẽ lại nền (LaMa)                           → Xóa vật, Khuyết điểm
//   denoise.onnx        – giảm nhiễu                                  → Chi tiết

static std::string g_models;

int32_t serene_ai_load_models(const char* models_dir) {
  g_models = models_dir ? models_dir : "";
#ifdef SERENE_WITH_ONNX
  return 0;
#else
  return -1;
#endif
}

int32_t serene_ai_skin(uint8_t* rgba, int32_t w, int32_t h, float amount, float smooth, float even) {
  (void)rgba; (void)w; (void)h; (void)amount; (void)smooth; (void)even;
  return -1;  // cần face_parsing.onnx
}

int32_t serene_ai_inpaint(uint8_t* rgba, int32_t w, int32_t h, const uint8_t* mask) {
  (void)rgba; (void)w; (void)h; (void)mask;
  return -1;  // cần inpaint.onnx
}

}  // extern "C"

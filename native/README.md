# Lõi xử lý SERENE (C++)

Thư viện `serene_core` (C API, gọi từ Flutter bằng `dart:ffi`) gánh các phần nặng mà bản Dart chưa làm.

| Phần | Trạng thái |
|---|---|
| Màu toàn ảnh: cân bằng trắng, phơi sáng, tông, vibrance, tối góc, hạt | Xong (`src/color.cpp`), cùng công thức với `lib/engine/pipeline.dart` |
| Tự chuẩn hóa (cân bằng trắng + phơi sáng + điểm trắng/đen), đọc nhiệt độ màu | Xong |
| Match màu từ ảnh mẫu (Reinhard trên YCbCr) | Xong |
| Áp LUT .cube | Xong |
| Giải mã RAW | Có mã, bật bằng `-DSERENE_WITH_LIBRAW=ON` (cần LibRaw, vd. qua vcpkg) |
| AI: vùng da, khuyết điểm, trang điểm, nắn dáng, xóa vật, giảm nhiễu | Mới có giao diện C; cần mô hình ONNX (xem chú thích trong `src/core.cpp`) |

## Build và kiểm tra

```
cmake -S native -B native/build -DCMAKE_BUILD_TYPE=Release
cmake --build native/build --config Release
native/build/Release/serene_core_test.exe   # Windows
```

Kèm RAW (dùng vcpkg):

```
vcpkg install libraw
cmake -S native -B native/build -DSERENE_WITH_LIBRAW=ON -DCMAKE_TOOLCHAIN_FILE=<vcpkg>/scripts/buildsystems/vcpkg.cmake
```

## Việc tiếp theo

1. Gắn `serene_core` vào bản build Flutter: Windows qua `windows/CMakeLists.txt` (`add_subdirectory(../native)`), Android qua `externalNativeBuild`, iOS qua podspec.
2. Viết `lib/engine/native_core.dart` (binding FFI). App dùng lõi khi có, nếu không thì dùng bản Dart.
3. Chọn và chuyển đổi mô hình ONNX, kiểm tra giấy phép từng mô hình trước khi đóng gói.

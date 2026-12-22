# SERENE

App chỉnh ảnh tự động cho Windows, Android (APK) và iOS (IPA chưa ký). Thiết kế: [DESIGN.md](DESIGN.md) · Sản phẩm: [PRODUCT.md](PRODUCT.md).

## Cấu trúc

- `lib/model/tools.dart`: danh mục 18 công cụ chia theo 6 tab (Chỉnh ảnh, Trang điểm, Màu, Hiệu chỉnh, Xóa vật, Preset).
- `lib/engine/`: xử lý màu bằng Dart (cân bằng trắng, tông, match màu, trộn màu, màu theo vùng, đường cong, LUT .cube, tối góc, hạt) và các hàm tự động (chuẩn hóa, chấm điểm xám, đọc nhiệt độ màu).
- `lib/state/`: trạng thái chỉnh sửa (hoàn tác, lô ảnh, sao chép/dán, đồng bộ, preset, dự án .serene) và theme.
- `lib/screens/`: Trang chủ, màn chỉnh trên Windows (panel xổ xuống), màn chỉnh trên điện thoại (6 tab), Cài đặt.
- `native/`: lõi C++ (RAW qua LibRaw, AI qua ONNX Runtime). Xem [native/README.md](native/README.md).
- `.github/workflows/build.yml`: build `.exe` Windows, `.apk` và `.ipa` chưa ký trên GitHub Actions.

## Chạy trên máy

Cần cài: Flutter SDK 3.27 trở lên; Visual Studio 2022 (hoặc Build Tools) với workload "Desktop development with C++" để build Windows; Android Studio để build APK.

```
flutter create --platforms=windows,android,ios --project-name serene --org app.serene .
flutter pub get
flutter test
flutter run -d windows
```

`flutter create` chỉ tạo các thư mục `windows/`, `android/`, `ios/` còn thiếu, không ghi đè `lib/`.

## IPA chưa ký

Build iOS cần máy Mac. Không có Mac thì đẩy mã lên GitHub; job `ios` tạo `SERENE-unsigned.ipa`, tải về ở mục Artifacts của lượt chạy. Cài lên iPhone bằng AltStore / Sideloadly (ký bằng Apple ID của bạn) hoặc TrollStore.

## Đã làm / chưa làm

Đã chạy được (bản Dart):
- Mở ảnh JPEG/PNG/TIFF/WebP.
- Chuẩn hóa tự động, chấm điểm xám, đọc nhiệt độ màu.
- Match màu theo ảnh mẫu.
- Các nhóm Cơ bản, Đường cong, Trộn màu, Màu theo vùng, Màu gốc, Tối góc, Hạt.
- Preset: thêm, xóa, nhập .cube, lưu look thành .cube.
- Lô ảnh: sao chép/dán thông số, đồng bộ cho ảnh đã chọn.
- Xuất JPEG từng ảnh và cả lô.
- Lưu và mở dự án.
- Theme Sáng/Tối/Theo hệ thống và 4 bộ màu.

Chưa có (cần lõi C++ + mô hình AI):
- Giải mã RAW.
- Vùng da / làm mịn.
- Xóa khuyết điểm.
- Trang điểm.
- Nắn dáng.
- Xóa vật.
- Giảm nhiễu AI.
- Cắt/xoay và Biến đổi khi xuất.
- Đọc preset .xmp.

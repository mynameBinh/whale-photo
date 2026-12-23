# Bộ nhận ánh sáng (`assets/models/light_net.bin`)

Hai mạng nhỏ tự dạy, dùng cho cân bằng trắng và các nút Tự động về sáng tối. App chạy chúng bằng Dart
(`lib/engine/white_balance.dart`), không cần thư viện ngoài.

- **Màu** (`tint_net.py`): đọc phân bố màu log(R/G), log(B/G) của ảnh. Ánh đèn ám màu làm cả phân bố trượt đi,
  nên mạng chỉ phải tìm nó trượt bao xa. Một nhánh nhìn chính bức ảnh để chọn chỗ đáng tin.
- **Dáng ánh sáng** (`common.py`, lớp `Net`): độ sáng, tương phản, độ đậm lệch bao nhiêu so với ảnh thường.

Cách dạy: lấy ảnh đời thường, làm lệch bằng đúng phép ngược của bộ xử lý trong app, rồi bắt mạng đoán thông số để
sửa lại. 500 ảnh để riêng, không dùng khi dạy, để chấm điểm.

Ảnh dạy (COCO val2017) không nằm trong kho này và không đi kèm app.

```
python prep.py val2017.zip .        # ảnh nhỏ → imgs.npy, names.txt
python train_tint.py 20 net_tint.pt 9   # phút, tệp ra, số luồng CPU
python refine_tint.py 14 4 net_tint2.pt 9 net_tint.pt   # học thêm với ảnh có điểm cháy trắng; lấy trung bình trọng số hai bản
python train_look.py 12 net_look.pt 9
python export.py net_look.pt net_tint2.pt ../../assets/models/light_net.bin
```

Đo trong app: `WHALE_BENCH=<thư mục> flutter test test/auto_bench_test.dart` (tạo thư mục bằng `bench_prep.py`, `tilt_prep.py`).

Điểm trên ảnh chưa từng dạy (góc lệch màu trung bình, 160 ảnh cỡ thật, đo trong app): không sửa 10,5°,
công thức cũ 6,4°, bộ này khoảng 4,8°. Ảnh vốn đúng màu bị làm lệch: 4,1° → khoảng 3,1°.

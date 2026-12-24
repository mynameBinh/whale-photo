# camera_avfoundation (bản riêng của Whale Photo)

Chép từ `camera_avfoundation` 0.11.1 của Flutter (giấy phép BSD, xem LICENSE), thêm quay chống rung.

Gói gốc dùng chung một đường hình cho khung ngắm và tệp video, nên bật chống rung mạnh thì khung ngắm bị trễ.
Bản này làm theo cách Apple khuyên: khung ngắm không chống rung, tệp video lấy từ một đường hình riêng có chống rung
(iOS 16 trở lên). Máy không chạy được hai đường thì chống rung nhẹ trên đường chung.

Chỗ sửa: `StableTake.swift` (mới) và các đoạn có chữ `Whale Photo` trong `DefaultCamera.swift`.

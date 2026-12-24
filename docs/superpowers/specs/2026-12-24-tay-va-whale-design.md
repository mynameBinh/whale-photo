# Tẩy và Whale (đã duyệt 2026-12-24)

**Mục đích:** xóa vật sạch hơn và sửa một vùng ảnh bằng mô tả, không tốn tiền máy chủ.

**Đã chọn:** Cloudflare Workers AI (FLUX.2 klein), gói miễn phí. Google Gemini đẹp hơn và hiểu tiếng Việt sẵn nhưng tính tiền từng ảnh; Apple Image Playground chỉ có trên máy hỗ trợ Apple Intelligence và không chọn được vùng.

- **Tẩy** (thay "Xóa vật"): hai kiểu Thường (chạy trong máy) và AI (gửi lên mạng). Cách chọn vùng giữ như cũ, nút bớt vùng tên "Bớt vùng".
- **Whale:** Chọn (khung vuông, mặc định), Vuốt, Tẩy và một dòng "Nhập câu lệnh". Không có tạo ảnh mới.
- **Chỉ đổi đúng món:** app so ảnh trả về với ảnh gốc, tìm món thật sự đã đổi rồi chỉ dán món đó. Món đổi lấn ra ngoài một chút thì giữ trọn; vật bên cạnh nằm phần lớn ngoài vùng thì trả về như cũ.
- **Chọn vùng (Tẩy và Whale):** nét hiện ngay dưới ngón tay. Mỗi vùng luôn có nút x riêng nằm ngoài vùng, không phải chạm để hiện. Nét bôi chỉ xóa được; khung dời và đổi cỡ được như thường.
- **Hai ngón** luôn là phóng to và di chuyển ở mọi công cụ chọn, bôi; nét đang dở được bỏ.
- Chỉ gửi khi bấm nút, chỉ phần quanh vùng chọn, lần đầu hỏi trước. Máy chủ không lưu ảnh.
- Mã khóa nằm ở máy chủ. Không giới hạn lượt riêng từng người (chỉ hai người dùng); hết mức miễn phí chung trong ngày thì app báo.
- Hoàn tác được. Mất mạng, hết lượt, mô tả không hợp lệ: báo rõ bằng lời thường.

**Giới hạn đã biết:** mô hình chỉ nhận ảnh nhỏ hơn 512×512 nên vùng chọn càng lớn càng kém nét.

**Không làm:** tài khoản người dùng, trả tiền, lưu lịch sử trên mạng.

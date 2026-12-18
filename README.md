# Thiết kế hàng đợi Outbox Pattern, Retry và Dead-Letter Queue cho Webhook

> **Nhóm chuyên môn:** Tích hợp Web/App & Fintech Việt Nam | **Kho độc lập:** `vbc-official/fnt-webhook-outbox-retry-dlq` | **Giấy phép:** MIT

Thiết kế hệ thống gửi và nhận Webhook tin cậy cao sử dụng Transactional Outbox Pattern, cơ chế thử lại theo cấp số nhân (Exponential Backoff + Jitter), Circuit Breaker và hàng đợi lỗi Dead-Letter Queue (DLQ) kèm giao diện xử lý lại.

---

## 1. Chức năng cốt lõi của Skill

Skill này giúp AI Agent và người dùng thực hiện trọn vẹn nghiệp vụ **Thiết kế hàng đợi Outbox Pattern, Retry và Dead-Letter Queue cho Webhook** theo quy trình chuẩn hóa:
1. **Kiểm tra & thu thập đủ đầu vào bắt buộc:** Tự động rà soát 4 trường dữ liệu đầu vào trước khi xử lý.
2. **Thực thi theo quy trình 5 bước chuẩn:** Dẫn dắt từng bước từ phân tích điều kiện, áp dụng căn cứ pháp lý đến hoàn thiện hồ sơ/kết quả đầu ra.
3. **Kiểm soát rủi ro & nghiệm thu:** Áp dụng các quy tắc kiểm soát bắt buộc, cảnh báo lỗi thường gặp và xuất checklist nghiệm thu 4 điểm.

## 2. Khi nào kích hoạt & Câu lệnh gọi mẫu

- Hệ thống cần bắn Webhook thông báo sự kiện (đơn hàng mới, thanh toán thành công) sang đối tác hoặc microservice khác mà không được phép mất sự kiện khi server đích sập.
- Gặp tình trạng đã commit Database nhưng gửi message sang RabbitMQ/Kafka/HTTP Webhook bị lỗi mạng làm dữ liệu hai bên không đồng bộ (Dual-Write Problem).
- Cần cơ chế tự động retry thông minh và cô lập các bản ghi lỗi vĩnh viễn vào Dead-Letter Queue để không làm nghẽn hàng đợi chính.

**Ví dụ câu lệnh gọi AI Agent (Prompt mẫu):**
- *"Áp dụng skill `fnt-webhook-outbox-retry-dlq` để thực hiện: Thiết kế hàng đợi Outbox Pattern, Retry và Dead-Letter Queue cho Webhook."*
- *"Kiểm tra dữ liệu đầu vào và lập checklist nghiệm thu cho nghiệp vụ Thiết kế hàng đợi Outbox Pattern, Retry và Dead-Letter Queue cho Webhook."*
- *"Hướng dẫn chi tiết từng bước và cảnh báo lỗi thường gặp khi làm Thiết kế hàng đợi Outbox Pattern, Retry và Dead-Letter Queue cho Webhook."*

## 3. Căn cứ pháp lý & Chuẩn nghiệp vụ

- Mẫu kiến trúc Transactional Outbox Pattern: ghi sự kiện vào bảng `outbox_events` trong cùng một ACID Database Transaction với dữ liệu nghiệp vụ.
- Chiến lược Retry Exponential Backoff with Full Jitter để tránh hiệu ứng Thundering Herd khi hệ thống đối tác vừa khôi phục.
- Ký xác thực Webhook gửi đi bằng HMAC-SHA256 kèm Timestamp (`X-Signature`, `X-Timestamp`) để đối tác chống giả mạo và replay attack.

## 4. Dữ liệu đầu vào cần chuẩn bị

| Trường dữ liệu | Mô tả & Yêu cầu cụ thể |
| :--- | :--- |
| **Danh sách sự kiện Outbox** | Các loại sự kiện cần phát đi (`order.paid`, `shipment.updated`, `invoice.issued`) và payload chuẩn JSON. |
| **Chính sách Retry & Timeout** | Số lần thử lại tối đa (ví dụ 8-10 lần trong 24h), timeout mỗi lần gọi HTTP (5-10 giây) và công thức backoff. |
| **Cơ chế Worker tiêu thụ** | Polling Worker dùng `SELECT ... FOR UPDATE SKIP LOCKED` hoặc Debezium CDC kết hợp BullMQ / Redis / RabbitMQ. |
| **Ngưỡng kích hoạt Dead-Letter Queue** | Điều kiện đẩy vào DLQ (vượt quá max_attempts hoặc gặp lỗi 400/404/410 vĩnh viễn). |

**Mẫu JSON đầu vào (`input.json`):**
```json
{
  "Danh sách sự kiện Outbox": "<Các loại sự kiện cần phát đi (`order.paid`, `shi>",
  "Chính sách Retry & Timeout": "<Số lần thử lại tối đa (ví dụ 8-10 lần trong 24h)>",
  "Cơ chế Worker tiêu thụ": "<Polling Worker dùng `SELECT ... FOR UPDATE SKIP >",
  "Ngưỡng kích hoạt Dead-Letter Queue": "<Điều kiện đẩy vào DLQ (vượt quá max_attempts hoặ>"
}
```

## 5. Quy trình thực hiện chi tiết từng bước

### Bước 1: Triển khai bảng Outbox trong cùng DB Transaction nghiệp vụ
  - Tạo bảng `outbox_events` (id, aggregate_type, aggregate_id, event_type, payload, status, attempts, next_retry_at, last_error, created_at).
  - Trong mọi service nghiệp vụ (như chốt đơn hàng), chèn bản ghi vào `outbox_events` trong cùng Transaction với lệnh UPDATE bảng `orders` để đảm bảo tính nguyên tử.

### Bước 2: Xây dựng Dispatcher Worker an toàn đa luồng (SKIP LOCKED)
  - Worker định kỳ lấy batch sự kiện đến hạn bằng `SELECT * FROM outbox_events WHERE status = 'PENDING' AND next_retry_at <= NOW() ORDER BY created_at LIMIT 50 FOR UPDATE SKIP LOCKED`.
  - Ký payload bằng HMAC-SHA256 kèm timestamp (`t=...,v1=...`) và gửi HTTP POST với timeout 5-10 giây; chỉ coi mã HTTP 2xx là thành công.

### Bước 3: Áp dụng Exponential Backoff + Jitter và phân loại lỗi
  - Nếu gặp lỗi mạng, timeout hoặc HTTP 429/5xx: tăng `attempts`, tính `next_retry_at = now + min(max_delay, base * 2^attempts) + random_jitter`.
  - Nếu gặp lỗi 400/401/403/404/410 (lỗi cấu hình vĩnh viễn, trừ trường hợp đặc biệt), không cần retry vô ích quá nhiều lần mà chuyển sớm sang DLQ và cảnh báo.

### Bước 4: Đẩy vào Dead-Letter Queue (DLQ) và Cảnh báo vận hành
  - Khi `attempts >= max_attempts`, chuyển trạng thái bản ghi sang `DEAD_LETTER` (hoặc chuyển sang bảng `outbox_dlq`) để giữ bảng chính luôn gọn nhẹ.
  - Gửi cảnh báo qua Slack/Telegram/Email khi số lượng DLQ tăng đột biến hoặc một endpoint đối tác lỗi liên tục (Circuit Breaker).

### Bước 5: Cung cấp API/UI Replay và Dọn dẹp định kỳ
  - Xây dựng công cụ cho phép kỹ thuật viên xem chi tiết lỗi (HTTP status, response body) của bản ghi DLQ và bấm 'Replay' một hoặc hàng loạt bản ghi sau khi đã sửa lỗi.
  - Lập lịch dọn dẹp (archive/delete) các sự kiện `DELIVERED` cũ hơn 14-30 ngày để tránh phình to dung lượng DB.

## 6. Công thức, Định mức & Quy tắc kiểm soát

- Công thức Exponential Backoff with Jitter: `delay_sec = Math.min(3600, 15 * Math.pow(2, attempts)) + Math.floor(Math.random() * 15)`.
- Truy vấn lấy việc đa worker bắt buộc dùng `FOR UPDATE SKIP LOCKED` để nhiều worker chạy song song không xử lý trùng cùng 1 sự kiện.
- Bất biến Dual-Write: Không bao giờ gọi HTTP Webhook hoặc đẩy message queue trực tiếp bên ngoài DB Transaction mà không qua Outbox.

## 7. Lỗi thường gặp & Checklist nghiệm thu

### Lỗi thực tế cần tránh
- [!] Gọi HTTP Webhook ngay trong DB Transaction làm khóa (lock) kết nối DB suốt 5-10 giây nếu mạng đối tác chậm, dẫn đến cạn kiệt Connection Pool.
- [!] Retry cố định mỗi 5 giây không có backoff khiến hệ thống đối tác vừa khởi động lại bị dội bão request (Thundering Herd) và sập tiếp.
- [!] Không có Dead-Letter Queue nên các bản ghi lỗi vĩnh viễn cứ lặp đi lặp lại mãi mãi làm nghẽn toàn bộ các sự kiện mới.

### Checklist đầu ra bắt buộc
- [ ] Migration tạo bảng `outbox_events` (có index trên `(status, next_retry_at)`) và `outbox_dlq`.
- [ ] OutboxDispatcher Worker sử dụng `SKIP LOCKED`, ký HMAC-SHA256 và Exponential Backoff + Jitter.
- [ ] Cơ chế chuyển vào DLQ khi vượt quá `max_attempts` kèm cảnh báo.
- [ ] API/Script Replay lại các sự kiện trong DLQ và job dọn dẹp sự kiện đã giao thành công.

## 8. Hướng dẫn Cài đặt & Cấu trúc Kho

### Cài đặt trực tiếp vào dự án / công cụ AI
```bash
git clone https://github.com/vbc-official/fnt-webhook-outbox-retry-dlq.git
```

- **Antigravity Plugin:** chép thư mục này vào `%USERPROFILE%\.gemini\config\plugins\fnt-webhook-outbox-retry-dlq` (Windows) hoặc `~/.gemini/config/plugins/fnt-webhook-outbox-retry-dlq` (macOS/Linux).
- **Standalone Skill (Antigravity / Claude Code / Codex / Cursor / Gemini CLI):** chép `skills/fnt-webhook-outbox-retry-dlq/` vào `.agents/skills/fnt-webhook-outbox-retry-dlq` hoặc `.claude/skills/fnt-webhook-outbox-retry-dlq`.

### Cấu trúc tệp trong Repository
```text
fnt-webhook-outbox-retry-dlq/
├── SKILL.md                              # Hướng dẫn chuẩn cho AI Agent (YAML + 6 mục)
├── skills/fnt-webhook-outbox-retry-dlq/SKILL.md         # Bản tương thích Plugin/Agents
├── plugin.json                           # Metadata Antigravity Plugin
├── README.md                             # Tài liệu hướng dẫn đầy đủ
└── assets/icon.svg
```

## Giấy phép

MIT License - Copyright (c) 2026 Vietnam Enterprise Community Development Co., Ltd. (VBC).

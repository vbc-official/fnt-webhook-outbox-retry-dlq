---
name: fnt-webhook-outbox-retry-dlq
description: >-
  Kích hoạt khi: Hệ thống cần bắn Webhook thông báo sự kiện (đơn hàng mới, thanh toán thành công) sang đối tác hoặc microservice khác mà không được phép mất sự kiện khi server đích sập. Thiết kế hệ thống gửi và nhận Webhook tin cậy cao sử dụng Transactional Outbox Pattern, cơ chế thử lại theo cấp số nhân (Exponential Backoff + Jitter), Circuit Breaker và hàng đợi lỗi Dead-Letter Queue (DLQ) kèm giao diện xử lý lại. Đầu ra: Migration tạo bảng `outbox_events` (có index trên `(status, next_retry_at)`) và `outbox_dlq`.
---

# Thiết kế hàng đợi Outbox Pattern, Retry và Dead-Letter Queue cho Webhook

> **Nhóm chuyên môn:** Tích hợp Web/App & Fintech Việt Nam | **Repository:** `vbc-official/fnt-webhook-outbox-retry-dlq`

## 1. Khi nào kích hoạt
- Hệ thống cần bắn Webhook thông báo sự kiện (đơn hàng mới, thanh toán thành công) sang đối tác hoặc microservice khác mà không được phép mất sự kiện khi server đích sập.
- Gặp tình trạng đã commit Database nhưng gửi message sang RabbitMQ/Kafka/HTTP Webhook bị lỗi mạng làm dữ liệu hai bên không đồng bộ (Dual-Write Problem).
- Cần cơ chế tự động retry thông minh và cô lập các bản ghi lỗi vĩnh viễn vào Dead-Letter Queue để không làm nghẽn hàng đợi chính.

## 2. Căn cứ pháp lý & Chuẩn nghiệp vụ
- Mẫu kiến trúc Transactional Outbox Pattern: ghi sự kiện vào bảng `outbox_events` trong cùng một ACID Database Transaction với dữ liệu nghiệp vụ.
- Chiến lược Retry Exponential Backoff with Full Jitter để tránh hiệu ứng Thundering Herd khi hệ thống đối tác vừa khôi phục.
- Ký xác thực Webhook gửi đi bằng HMAC-SHA256 kèm Timestamp (`X-Signature`, `X-Timestamp`) để đối tác chống giả mạo và replay attack.

## 3. Dữ liệu đầu vào cần thu thập
| Thông tin cần có | Mô tả & Yêu cầu cụ thể |
| :--- | :--- |
| **Danh sách sự kiện Outbox** | Các loại sự kiện cần phát đi (`order.paid`, `shipment.updated`, `invoice.issued`) và payload chuẩn JSON. |
| **Chính sách Retry & Timeout** | Số lần thử lại tối đa (ví dụ 8-10 lần trong 24h), timeout mỗi lần gọi HTTP (5-10 giây) và công thức backoff. |
| **Cơ chế Worker tiêu thụ** | Polling Worker dùng `SELECT ... FOR UPDATE SKIP LOCKED` hoặc Debezium CDC kết hợp BullMQ / Redis / RabbitMQ. |
| **Ngưỡng kích hoạt Dead-Letter Queue** | Điều kiện đẩy vào DLQ (vượt quá max_attempts hoặc gặp lỗi 400/404/410 vĩnh viễn). |

## 4. Quy trình thực hiện từng bước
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

## 5. Công thức & Quy tắc kiểm soát
- Công thức Exponential Backoff with Jitter: `delay_sec = Math.min(3600, 15 * Math.pow(2, attempts)) + Math.floor(Math.random() * 15)`.
- Truy vấn lấy việc đa worker bắt buộc dùng `FOR UPDATE SKIP LOCKED` để nhiều worker chạy song song không xử lý trùng cùng 1 sự kiện.
- Bất biến Dual-Write: Không bao giờ gọi HTTP Webhook hoặc đẩy message queue trực tiếp bên ngoài DB Transaction mà không qua Outbox.

## 6. Lỗi thường gặp & Checklist nghiệm thu
### Lỗi thực tế cần tránh
- [!] Gọi HTTP Webhook ngay trong DB Transaction làm khóa (lock) kết nối DB suốt 5-10 giây nếu mạng đối tác chậm, dẫn đến cạn kiệt Connection Pool.
- [!] Retry cố định mỗi 5 giây không có backoff khiến hệ thống đối tác vừa khởi động lại bị dội bão request (Thundering Herd) và sập tiếp.
- [!] Không có Dead-Letter Queue nên các bản ghi lỗi vĩnh viễn cứ lặp đi lặp lại mãi mãi làm nghẽn toàn bộ các sự kiện mới.

### Checklist đầu ra bắt buộc
- [ ] Migration tạo bảng `outbox_events` (có index trên `(status, next_retry_at)`) và `outbox_dlq`.
- [ ] OutboxDispatcher Worker sử dụng `SKIP LOCKED`, ký HMAC-SHA256 và Exponential Backoff + Jitter.
- [ ] Cơ chế chuyển vào DLQ khi vượt quá `max_attempts` kèm cảnh báo.
- [ ] API/Script Replay lại các sự kiện trong DLQ và job dọn dẹp sự kiện đã giao thành công.

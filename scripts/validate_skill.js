#!/usr/bin/env node
"use strict";

const fs = require("fs");
const path = require("path");

const SKILL_SPEC = {
  "id": "425",
  "slug": "fnt-webhook-outbox-retry-dlq",
  "title": "Thiết kế hàng đợi Outbox Pattern, Retry và Dead-Letter Queue cho Webhook",
  "description": "Thiết kế hệ thống gửi và nhận Webhook tin cậy cao sử dụng Transactional Outbox Pattern, cơ chế thử lại theo cấp số nhân (Exponential Backoff + Jitter), Circuit Breaker và hàng đợi lỗi Dead-Letter Queue (DLQ) kèm giao diện xử lý lại.",
  "category": "Tích hợp Web/App & Fintech Việt Nam",
  "language": "vi",
  "nd30Compliant": false,
  "inputsRequired": [
    {
      "field": "Danh sách sự kiện Outbox",
      "detail": "Các loại sự kiện cần phát đi (`order.paid`, `shipment.updated`, `invoice.issued`) và payload chuẩn JSON."
    },
    {
      "field": "Chính sách Retry & Timeout",
      "detail": "Số lần thử lại tối đa (ví dụ 8-10 lần trong 24h), timeout mỗi lần gọi HTTP (5-10 giây) và công thức backoff."
    },
    {
      "field": "Cơ chế Worker tiêu thụ",
      "detail": "Polling Worker dùng `SELECT ... FOR UPDATE SKIP LOCKED` hoặc Debezium CDC kết hợp BullMQ / Redis / RabbitMQ."
    },
    {
      "field": "Ngưỡng kích hoạt Dead-Letter Queue",
      "detail": "Điều kiện đẩy vào DLQ (vượt quá max_attempts hoặc gặp lỗi 400/404/410 vĩnh viễn)."
    }
  ],
  "workflowSteps": [
    {
      "stepTitle": "Triển khai bảng Outbox trong cùng DB Transaction nghiệp vụ",
      "actions": [
        "Tạo bảng `outbox_events` (id, aggregate_type, aggregate_id, event_type, payload, status, attempts, next_retry_at, last_error, created_at).",
        "Trong mọi service nghiệp vụ (như chốt đơn hàng), chèn bản ghi vào `outbox_events` trong cùng Transaction với lệnh UPDATE bảng `orders` để đảm bảo tính nguyên tử."
      ]
    },
    {
      "stepTitle": "Xây dựng Dispatcher Worker an toàn đa luồng (SKIP LOCKED)",
      "actions": [
        "Worker định kỳ lấy batch sự kiện đến hạn bằng `SELECT * FROM outbox_events WHERE status = 'PENDING' AND next_retry_at <= NOW() ORDER BY created_at LIMIT 50 FOR UPDATE SKIP LOCKED`.",
        "Ký payload bằng HMAC-SHA256 kèm timestamp (`t=...,v1=...`) và gửi HTTP POST với timeout 5-10 giây; chỉ coi mã HTTP 2xx là thành công."
      ]
    },
    {
      "stepTitle": "Áp dụng Exponential Backoff + Jitter và phân loại lỗi",
      "actions": [
        "Nếu gặp lỗi mạng, timeout hoặc HTTP 429/5xx: tăng `attempts`, tính `next_retry_at = now + min(max_delay, base * 2^attempts) + random_jitter`.",
        "Nếu gặp lỗi 400/401/403/404/410 (lỗi cấu hình vĩnh viễn, trừ trường hợp đặc biệt), không cần retry vô ích quá nhiều lần mà chuyển sớm sang DLQ và cảnh báo."
      ]
    },
    {
      "stepTitle": "Đẩy vào Dead-Letter Queue (DLQ) và Cảnh báo vận hành",
      "actions": [
        "Khi `attempts >= max_attempts`, chuyển trạng thái bản ghi sang `DEAD_LETTER` (hoặc chuyển sang bảng `outbox_dlq`) để giữ bảng chính luôn gọn nhẹ.",
        "Gửi cảnh báo qua Slack/Telegram/Email khi số lượng DLQ tăng đột biến hoặc một endpoint đối tác lỗi liên tục (Circuit Breaker)."
      ]
    },
    {
      "stepTitle": "Cung cấp API/UI Replay và Dọn dẹp định kỳ",
      "actions": [
        "Xây dựng công cụ cho phép kỹ thuật viên xem chi tiết lỗi (HTTP status, response body) của bản ghi DLQ và bấm 'Replay' một hoặc hàng loạt bản ghi sau khi đã sửa lỗi.",
        "Lập lịch dọn dẹp (archive/delete) các sự kiện `DELIVERED` cũ hơn 14-30 ngày để tránh phình to dung lượng DB."
      ]
    }
  ],
  "rules": [
    "Công thức Exponential Backoff with Jitter: `delay_sec = Math.min(3600, 15 * Math.pow(2, attempts)) + Math.floor(Math.random() * 15)`.",
    "Truy vấn lấy việc đa worker bắt buộc dùng `FOR UPDATE SKIP LOCKED` để nhiều worker chạy song song không xử lý trùng cùng 1 sự kiện.",
    "Bất biến Dual-Write: Không bao giờ gọi HTTP Webhook hoặc đẩy message queue trực tiếp bên ngoài DB Transaction mà không qua Outbox."
  ],
  "pitfalls": [
    "Gọi HTTP Webhook ngay trong DB Transaction làm khóa (lock) kết nối DB suốt 5-10 giây nếu mạng đối tác chậm, dẫn đến cạn kiệt Connection Pool.",
    "Retry cố định mỗi 5 giây không có backoff khiến hệ thống đối tác vừa khởi động lại bị dội bão request (Thundering Herd) và sập tiếp.",
    "Không có Dead-Letter Queue nên các bản ghi lỗi vĩnh viễn cứ lặp đi lặp lại mãi mãi làm nghẽn toàn bộ các sự kiện mới."
  ],
  "checklist": [
    "Migration tạo bảng `outbox_events` (có index trên `(status, next_retry_at)`) và `outbox_dlq`.",
    "OutboxDispatcher Worker sử dụng `SKIP LOCKED`, ký HMAC-SHA256 và Exponential Backoff + Jitter.",
    "Cơ chế chuyển vào DLQ khi vượt quá `max_attempts` kèm cảnh báo.",
    "API/Script Replay lại các sự kiện trong DLQ và job dọn dẹp sự kiện đã giao thành công."
  ]
};

function buildTemplate() {
  const tpl = {};
  for (const item of SKILL_SPEC.inputsRequired) {
    tpl[item.field] = "";
  }
  return tpl;
}

function validateInput(payload) {
  const present = [];
  const missing = [];
  for (const item of SKILL_SPEC.inputsRequired) {
    const val = payload[item.field];
    if (val === undefined || val === null || String(val).trim() === "") missing.push(item.field);
    else present.push(item.field);
  }
  const total = SKILL_SPEC.inputsRequired.length;
  const score = total > 0 ? Math.round((present.length / total) * 1000) / 10 : 100;
  return { slug: SKILL_SPEC.slug, ready: missing.length === 0, readinessPercent: score, presentFields: present, missingFields: missing };
}

function main() {
  const args = process.argv.slice(2);
  const tplIdx = args.indexOf("--template");
  if (tplIdx !== -1 && args[tplIdx + 1]) {
    const target = path.resolve(args[tplIdx + 1]);
    fs.writeFileSync(target, JSON.stringify(buildTemplate(), null, 2) + "\n", "utf8");
    console.log("Created template:", target);
    return;
  }
  const valIdx = args.indexOf("--validate");
  if (valIdx !== -1 && args[valIdx + 1]) {
    const result = validateInput(JSON.parse(fs.readFileSync(path.resolve(args[valIdx + 1]), "utf8")));
    console.log(JSON.stringify(result, null, 2));
    if (!result.ready) process.exitCode = 2;
    return;
  }
  if (args.includes("--checklist")) {
    SKILL_SPEC.checklist.forEach((item, i) => console.log(`${i + 1}. [ ] ${item}`));
    return;
  }
  console.log(JSON.stringify({
    id: SKILL_SPEC.id,
    slug: SKILL_SPEC.slug,
    title: SKILL_SPEC.title,
    category: SKILL_SPEC.category,
    requiredFields: SKILL_SPEC.inputsRequired.map((x) => x.field),
  }, null, 2));
}

if (require.main === module) {
  main();
}

module.exports = { SKILL_SPEC, buildTemplate, validateInput };

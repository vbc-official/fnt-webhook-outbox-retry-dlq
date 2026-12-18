#!/usr/bin/env python3
"""Python runner and input validator for fnt-webhook-outbox-retry-dlq."""

import argparse
import json
import sys
from pathlib import Path
from typing import Any, Dict, List

SKILL_SPEC: Dict[str, Any] = json.loads(r"""{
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
}""")


def build_template() -> Dict[str, str]:
    """Create starter JSON keyed by every required field."""
    return {item["field"]: "" for item in SKILL_SPEC["inputsRequired"]}


def validate_payload(payload: Dict[str, Any]) -> Dict[str, Any]:
    """Validate input JSON against required fields."""
    missing: List[str] = []
    present: List[str] = []
    for item in SKILL_SPEC["inputsRequired"]:
        field = item["field"]
        val = payload.get(field)
        if val is None or (isinstance(val, str) and not val.strip()):
            missing.append(field)
        else:
            present.append(field)
    total = len(SKILL_SPEC["inputsRequired"])
    score = round((len(present) / total) * 100, 1) if total else 100.0
    return {
        "skill": SKILL_SPEC["slug"],
        "ready": len(missing) == 0,
        "readinessPercent": score,
        "presentFields": present,
        "missingFields": missing,
    }


def render_runbook(payload: Dict[str, Any]) -> str:
    """Render structured Markdown runbook from supplied inputs."""
    lines = [
        f"# Runbook: [{SKILL_SPEC['id']}] {SKILL_SPEC['title']}",
        f"- Category: {SKILL_SPEC['category']}",
        "",
        "## Provided Inputs",
    ]
    for item in SKILL_SPEC["inputsRequired"]:
        field = item["field"]
        lines.append(f"- **{field}**: {payload.get(field, '<missing>')}")
    lines.append("")
    lines.append("## Workflow Steps")
    for idx, step in enumerate(SKILL_SPEC["workflowSteps"], start=1):
        lines.append(f"{idx}. **{step['stepTitle']}**")
        for act in step["actions"]:
            lines.append(f"   - {act}")
    lines.append("")
    lines.append("## Checklist")
    for chk in SKILL_SPEC["checklist"]:
        lines.append(f"- [ ] {chk}")
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description=f"Runner for {SKILL_SPEC['slug']}")
    parser.add_argument("--info", action="store_true")
    parser.add_argument("--checklist", action="store_true")
    parser.add_argument("--template", metavar="FILE")
    parser.add_argument("--validate", metavar="FILE")
    parser.add_argument("--runbook", metavar="FILE")
    args = parser.parse_args()

    if args.template:
        out_path = Path(args.template)
        out_path.write_text(json.dumps(build_template(), indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        print(f"Wrote starter input template to {out_path}")
        return 0
    if args.validate:
        data = json.loads(Path(args.validate).read_text(encoding="utf-8"))
        report = validate_payload(data)
        print(json.dumps(report, indent=2, ensure_ascii=False))
        return 0 if report["ready"] else 2
    if args.runbook:
        data = json.loads(Path(args.runbook).read_text(encoding="utf-8"))
        print(render_runbook(data))
        return 0
    if args.checklist:
        for idx, chk in enumerate(SKILL_SPEC["checklist"], start=1):
            print(f"{idx}. [ ] {chk}")
        return 0

    print(json.dumps({
        "id": SKILL_SPEC["id"],
        "slug": SKILL_SPEC["slug"],
        "title": SKILL_SPEC["title"],
        "category": SKILL_SPEC["category"],
        "requiredInputCount": len(SKILL_SPEC["inputsRequired"]),
        "workflowStepCount": len(SKILL_SPEC["workflowSteps"]),
    }, indent=2, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())

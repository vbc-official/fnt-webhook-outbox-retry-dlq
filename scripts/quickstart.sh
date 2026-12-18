#!/usr/bin/env bash
set -euo pipefail

SKILL_ID="425"
SKILL_SLUG="fnt-webhook-outbox-retry-dlq"
REPO_URL="https://github.com/vbc-official/fnt-webhook-outbox-retry-dlq.git"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

show_help() {
  cat <<EOF
Usage: bash scripts/quickstart.sh [--info | --inputs | --checklist | --template FILE | --validate FILE | --install DIR]
Skill: [${SKILL_ID}] ${SKILL_SLUG}
EOF
}

show_info() {
  printf 'Skill ID: %s\n' "${SKILL_ID}"
  printf 'Slug:     %s\n' "${SKILL_SLUG}"
  printf 'Repo:     %s\n' "${REPO_URL}"
}

show_inputs() {
  printf 'Required inputs for %s:\n' "${SKILL_SLUG}"
  printf '  - %s: %s\n' "Danh sách sự kiện Outbox" "Các loại sự kiện cần phát đi (`order.paid`, `shipment.updated`, `invoice.issued`) và payload chuẩn JSON."
  printf '  - %s: %s\n' "Chính sách Retry & Timeout" "Số lần thử lại tối đa (ví dụ 8-10 lần trong 24h), timeout mỗi lần gọi HTTP (5-10 giây) và công thức backoff."
  printf '  - %s: %s\n' "Cơ chế Worker tiêu thụ" "Polling Worker dùng `SELECT ... FOR UPDATE SKIP LOCKED` hoặc Debezium CDC kết hợp BullMQ / Redis / RabbitMQ."
  printf '  - %s: %s\n' "Ngưỡng kích hoạt Dead-Letter Queue" "Điều kiện đẩy vào DLQ (vượt quá max_attempts hoặc gặp lỗi 400/404/410 vĩnh viễn)."
}

show_checklist() {
  printf 'Verification checklist for %s:\n' "${SKILL_SLUG}"
  printf '%s\n' "1. [ ] Migration tạo bảng `outbox_events` (có index trên `(status, next_retry_at)`) và `outbox_dlq`."
  printf '%s\n' "2. [ ] OutboxDispatcher Worker sử dụng `SKIP LOCKED`, ký HMAC-SHA256 và Exponential Backoff + Jitter."
  printf '%s\n' "3. [ ] Cơ chế chuyển vào DLQ khi vượt quá `max_attempts` kèm cảnh báo."
  printf '%s\n' "4. [ ] API/Script Replay lại các sự kiện trong DLQ và job dọn dẹp sự kiện đã giao thành công."
}

MODE="${1:---info}"
case "${MODE}" in
  --help|-h) show_help ;;
  --info) show_info ;;
  --inputs) show_inputs ;;
  --checklist) show_checklist ;;
  --template)
    OUT_FILE="${2:-input-template.json}"
    if command -v python >/dev/null 2>&1; then python "${SCRIPT_DIR}/run_skill.py" --template "${OUT_FILE}"; else node "${SCRIPT_DIR}/validate_skill.js" --template "${OUT_FILE}"; fi
    ;;
  --validate)
    IN_FILE="${2:?Missing input JSON file path}"
    if command -v python >/dev/null 2>&1; then python "${SCRIPT_DIR}/run_skill.py" --validate "${IN_FILE}"; else node "${SCRIPT_DIR}/validate_skill.js" --validate "${IN_FILE}"; fi
    ;;
  --install)
    TARGET_DIR="${2:-.agents/skills/${SKILL_SLUG}}"
    git clone "${REPO_URL}" "${TARGET_DIR}"
    ;;
  *)
    show_help
    exit 1
    ;;
esac

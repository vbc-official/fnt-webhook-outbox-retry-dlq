<#
.SYNOPSIS
PowerShell runner for standalone skill repository fnt-webhook-outbox-retry-dlq.
#>
[CmdletBinding()]
param(
    [ValidateSet('Info', 'Checklist', 'Template', 'Validate', 'InstallLocal', 'Playbook')]
    [string]$Mode = 'Info',
    [string]$Path = '',
    [string]$TargetDir = '.agents/skills/fnt-webhook-outbox-retry-dlq'
)

$ErrorActionPreference = 'Stop'
$SkillId = '425'
$SkillSlug = 'fnt-webhook-outbox-retry-dlq'
$RepoUrl = 'https://github.com/vbc-official/fnt-webhook-outbox-retry-dlq.git'

$RequiredInputs = @(
    @{ Field = 'Danh sách sự kiện Outbox'; Detail = 'Các loại sự kiện cần phát đi (`order.paid`, `shipment.updated`, `invoice.issued`) và payload chuẩn JSON.' },
    @{ Field = 'Chính sách Retry & Timeout'; Detail = 'Số lần thử lại tối đa (ví dụ 8-10 lần trong 24h), timeout mỗi lần gọi HTTP (5-10 giây) và công thức backoff.' },
    @{ Field = 'Cơ chế Worker tiêu thụ'; Detail = 'Polling Worker dùng `SELECT ... FOR UPDATE SKIP LOCKED` hoặc Debezium CDC kết hợp BullMQ / Redis / RabbitMQ.' },
    @{ Field = 'Ngưỡng kích hoạt Dead-Letter Queue'; Detail = 'Điều kiện đẩy vào DLQ (vượt quá max_attempts hoặc gặp lỗi 400/404/410 vĩnh viễn).' }
)
$Checklist = @(
    'Migration tạo bảng `outbox_events` (có index trên `(status, next_retry_at)`) và `outbox_dlq`.',
    'OutboxDispatcher Worker sử dụng `SKIP LOCKED`, ký HMAC-SHA256 và Exponential Backoff + Jitter.',
    'Cơ chế chuyển vào DLQ khi vượt quá `max_attempts` kèm cảnh báo.',
    'API/Script Replay lại các sự kiện trong DLQ và job dọn dẹp sự kiện đã giao thành công.'
)

$WorkflowSteps = @(
    @{ Step = 'Triển khai bảng Outbox trong cùng DB Transaction nghiệp vụ'; Actions = @('Tạo bảng `outbox_events` (id, aggregate_type, aggregate_id, event_type, payload, status, attempts, next_retry_at, last_error, created_at).', 'Trong mọi service nghiệp vụ (như chốt đơn hàng), chèn bản ghi vào `outbox_events` trong cùng Transaction với lệnh UPDATE bảng `orders` để đảm bảo tính nguyên tử.') },
    @{ Step = 'Xây dựng Dispatcher Worker an toàn đa luồng (SKIP LOCKED)'; Actions = @('Worker định kỳ lấy batch sự kiện đến hạn bằng `SELECT * FROM outbox_events WHERE status = ''PENDING'' AND next_retry_at <= NOW() ORDER BY created_at LIMIT 50 FOR UPDATE SKIP LOCKED`.', 'Ký payload bằng HMAC-SHA256 kèm timestamp (`t=...,v1=...`) và gửi HTTP POST với timeout 5-10 giây; chỉ coi mã HTTP 2xx là thành công.') },
    @{ Step = 'Áp dụng Exponential Backoff + Jitter và phân loại lỗi'; Actions = @('Nếu gặp lỗi mạng, timeout hoặc HTTP 429/5xx: tăng `attempts`, tính `next_retry_at = now + min(max_delay, base * 2^attempts) + random_jitter`.', 'Nếu gặp lỗi 400/401/403/404/410 (lỗi cấu hình vĩnh viễn, trừ trường hợp đặc biệt), không cần retry vô ích quá nhiều lần mà chuyển sớm sang DLQ và cảnh báo.') },
    @{ Step = 'Đẩy vào Dead-Letter Queue (DLQ) và Cảnh báo vận hành'; Actions = @('Khi `attempts >= max_attempts`, chuyển trạng thái bản ghi sang `DEAD_LETTER` (hoặc chuyển sang bảng `outbox_dlq`) để giữ bảng chính luôn gọn nhẹ.', 'Gửi cảnh báo qua Slack/Telegram/Email khi số lượng DLQ tăng đột biến hoặc một endpoint đối tác lỗi liên tục (Circuit Breaker).') },
    @{ Step = 'Cung cấp API/UI Replay và Dọn dẹp định kỳ'; Actions = @('Xây dựng công cụ cho phép kỹ thuật viên xem chi tiết lỗi (HTTP status, response body) của bản ghi DLQ và bấm ''Replay'' một hoặc hàng loạt bản ghi sau khi đã sửa lỗi.', 'Lập lịch dọn dẹp (archive/delete) các sự kiện `DELIVERED` cũ hơn 14-30 ngày để tránh phình to dung lượng DB.') }
)
$Rules = @(
    'Công thức Exponential Backoff with Jitter: `delay_sec = Math.min(3600, 15 * Math.pow(2, attempts)) + Math.floor(Math.random() * 15)`.',
    'Truy vấn lấy việc đa worker bắt buộc dùng `FOR UPDATE SKIP LOCKED` để nhiều worker chạy song song không xử lý trùng cùng 1 sự kiện.',
    'Bất biến Dual-Write: Không bao giờ gọi HTTP Webhook hoặc đẩy message queue trực tiếp bên ngoài DB Transaction mà không qua Outbox.'
)

switch ($Mode) {
    'Info' {
        [PSCustomObject]@{
            Id = $SkillId
            Slug = $SkillSlug
            Title = 'Thiết kế hàng đợi Outbox Pattern, Retry và Dead-Letter Queue cho Webhook'
            Category = 'Tích hợp Web/App & Fintech Việt Nam'
            RequiredInputs = $RequiredInputs.Count
            ChecklistItems = $Checklist.Count
            CloneCommand = "git clone $RepoUrl $TargetDir"
        } | Format-List
    }
    'Checklist' {
        for ($i = 0; $i -lt $Checklist.Count; $i++) {
            Write-Output ("{0}. [ ] {1}" -f ($i + 1), $Checklist[$i])
        }
    }
    'Playbook' {
        Write-Output "Playbook for $SkillSlug ($SkillId)"
        for ($i = 0; $i -lt $WorkflowSteps.Count; $i++) {
            Write-Output ("{0}. {1}" -f ($i + 1), $WorkflowSteps[$i].Step)
            foreach ($act in $WorkflowSteps[$i].Actions) { Write-Output "   - $act" }
        }
        Write-Output "Rules:"
        foreach ($r in $Rules) { Write-Output "  * $r" }
    }
    'Template' {
        $outPath = if ($Path) { $Path } else { "$SkillSlug-input.json" }
        $tpl = [ordered]@{}
        foreach ($item in $RequiredInputs) { $tpl[$item.Field] = '' }
        $tpl | ConvertTo-Json -Depth 4 | Set-Content -Path $outPath -Encoding UTF8
        Write-Output "Created template at $outPath"
    }
    'Validate' {
        if (-not $Path -or -not (Test-Path $Path)) { throw "Provide an existing JSON file via -Path." }
        $payload = Get-Content -Path $Path -Raw -Encoding UTF8 | ConvertFrom-Json
        $missing = @()
        $present = @()
        foreach ($item in $RequiredInputs) {
            $f = $item.Field
            $val = $payload.$f
            if ($null -eq $val -or [string]::IsNullOrWhiteSpace([string]$val)) { $missing += $f } else { $present += $f }
        }
        [PSCustomObject]@{ Skill = $SkillSlug; Ready = ($missing.Count -eq 0); Present = $present; Missing = $missing } | ConvertTo-Json -Depth 4
        if ($missing.Count -gt 0) { exit 2 }
    }
    'InstallLocal' {
        git clone $RepoUrl $TargetDir
    }
}

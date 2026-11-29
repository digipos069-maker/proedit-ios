import Foundation

/// 0:42, 1:15, 1:02:03
func formatDuration(_ ms: Int64) -> String {
    let totalSec = Int64((Double(max(0, ms)) / 1000).rounded())
    let h = totalSec / 3600
    let m = (totalSec % 3600) / 60
    let s = totalSec % 60
    return h > 0 ? String(format: "%lld:%02lld:%02lld", h, m, s) : String(format: "%lld:%02lld", m, s)
}

/// 0:03.4 — used where tenths matter (trim, sliders).
func formatPrecise(_ ms: Int64) -> String {
    let c = max(0, ms)
    return String(format: "%lld:%02lld.%lld", c / 60_000, (c % 60_000) / 1000, (c % 1000) / 100)
}

func formatEdited(_ updatedAt: Int64, now: Int64 = nowMs()) -> String {
    let days = (now - updatedAt) / 86_400_000
    if days <= 0 { return "Edited today" }
    if days == 1 { return "Edited yesterday" }
    return "Edited \(days) days ago"
}

func formatTimeLeft(_ seconds: Int) -> String {
    if seconds < 5 { return "almost done" }
    if seconds < 60 { return "about \(seconds) seconds left" }
    if seconds < 120 { return "about 1 minute left" }
    return "about \(seconds / 60) minutes left"
}

/// 0.5x, 1x, 1.25x
func formatSpeed(_ v: Float) -> String {
    if v.truncatingRemainder(dividingBy: 1) == 0 { return "\(Int(v))x" }
    var s = String(format: "%.2f", v)
    while s.hasSuffix("0") { s.removeLast() }
    if s.hasSuffix(".") { s.removeLast() }
    return s + "x"
}

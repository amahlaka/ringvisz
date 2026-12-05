import CoreGraphics
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
for w in list where (w[kCGWindowOwnerName as String] as? String) == "RingVisz" {
    let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
    if let wd = b["Width"] as? Double, wd > 100 { print(w[kCGWindowNumber as String]!); break }
}

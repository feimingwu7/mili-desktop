import AppKit

struct WindowVisits {
    private struct Corner {
        var visits: Int
        var fraction: CGFloat
        var visitedAt: TimeInterval
    }

    private var corners: [CGWindowID: Corner] = [:]
    private var knownWindows: [CGWindowID: TimeInterval] = [:]
    private var isInitialized = false
    private var pending: [CGWindowID: TimeInterval] = [:]

    mutating func see(_ windows: Set<CGWindowID>, at time: TimeInterval) {
        if isInitialized {
            for window in windows where knownWindows[window] == nil {
                pending[window] = time
            }
        }
        isInitialized = true
        for window in windows { knownWindows[window] = time }
        if knownWindows.count > 1024 {
            let oldest = knownWindows.filter { !windows.contains($0.key) }.sorted { $0.value < $1.value }
            for (id, _) in oldest.prefix(knownWindows.count - 1024) { knownWindows.removeValue(forKey: id) }
        }
        pending = pending.filter { windows.contains($0.key) && time - $0.value <= 32 }
    }

    func inspections(at time: TimeInterval) -> Set<CGWindowID> {
        Set(pending.filter { (1.2...32).contains(time - $0.value) }.map(\.key))
    }

    mutating func inspected(_ window: CGWindowID) { pending.removeValue(forKey: window) }

    mutating func visit(_ ledge: WindowLedge, center: CGFloat, at time: TimeInterval) {
        let lower = ledge.centers.lowerBound
        let width = ledge.centers.upperBound - lower
        let fraction = min(1, max(0, (center - lower) / max(1, width)))
        let prior = corners[ledge.window]
        let count = min(8, (prior?.visits ?? 0) + 1)
        let weighted = prior.map { (2 * $0.fraction + fraction) / 3 } ?? fraction
        if prior == nil && corners.count >= 48,
           let oldest = corners.min(by: { $0.value.visitedAt < $1.value.visitedAt })?.key {
            corners.removeValue(forKey: oldest)
        }
        corners[ledge.window] = Corner(visits: count, fraction: weighted, visitedAt: time)
    }

    func rememberedCenter(_ ledge: WindowLedge) -> CGFloat? {
        corners[ledge.window].map { corner in
            let fraction: CGFloat = corner.fraction < 0.50 ? 0.18 : 0.82
            let lower = ledge.centers.lowerBound
            return lower + (ledge.centers.upperBound - lower) * fraction
        }
    }

    func favorite(in ledges: [WindowLedge], from position: CGPoint, awayFrom cursor: CGPoint) -> (ledge: WindowLedge, familiarity: Double)? {
        let favorites = ledges.compactMap { ledge -> (WindowLedge, Double, CGFloat)? in
            guard let corner = corners[ledge.window], corner.visits >= 2, let x = rememberedCenter(ledge),
                  hypot(x - cursor.x, ledge.y - cursor.y) >= 164,
                  hypot(x - position.x, ledge.y - position.y) >= 110 else { return nil }
            let familiarity = min(1, Double(corner.visits) / 4)
            let score = CGFloat(familiarity) * 600 - hypot(x - position.x, ledge.y - position.y) * 0.44
            return (ledge, familiarity, score)
        }
        return favorites.max { $0.2 < $1.2 }.map { ($0.0, $0.1) }
    }
}

struct ReturnGreeting {
    private var away = false
    private var returnedAt: TimeInterval?

    mutating func observe(idle: TimeInterval, at time: TimeInterval) {
        if idle >= 100 { away = true; returnedAt = nil }
        if away && idle <= 3 {
            away = false
            returnedAt = time
        }
    }

    func available(at time: TimeInterval) -> Bool {
        returnedAt.map { (0...27).contains(time - $0) } ?? false
    }

    mutating func greeted() { returnedAt = nil }
}

struct CursorSweep {
    let from: CGPoint
    let to: CGPoint
    let seconds: TimeInterval

    func threatens(_ tail: CGPoint) -> Bool {
        let dx = to.x - from.x, dy = to.y - from.y
        let width = hypot(dx, dy)
        guard seconds > 0, seconds < 0.13, width >= 24, width / seconds >= 1180 else { return false }
        let offsetX = tail.x - from.x, offsetY = tail.y - from.y
        let fraction = (offsetX * dx + offsetY * dy) / (width * width)
        guard (0...1.12).contains(fraction) else { return false }
        let closest = CGPoint(x: from.x + min(1, fraction) * dx, y: from.y + min(1, fraction) * dy)
        return hypot(tail.x - closest.x, tail.y - closest.y) <= 27
    }
}

struct CatDash {
    let start: CGPoint
    let goal: CGPoint
    let began: TimeInterval
    let duration: TimeInterval

    func motion(at time: TimeInterval) -> (point: CGPoint, pace: CGFloat, done: Bool) {
        let t = min(1, max(0, (time - began) / duration))
        let trail = t * t * (3 - 2 * t)
        let x = start.x + (goal.x - start.x) * trail
        let y = start.y + (goal.y - start.y) * trail
        let pace = max(0, sin(t * .pi))
        return (CGPoint(x: x, y: y), pace, t >= 1)
    }
}

enum JumpCaution {
    static func considers(from: CGPoint, to: CGPoint, fatigue: Double) -> Bool {
        to.y - from.y > 85 || abs(to.x - from.x) > 230 || fatigue > 0.48
    }

    static func backsOff(from: CGPoint, to: CGPoint, fatigue: Double, draw: Double) -> Bool {
        let rise = max(0, to.y - from.y)
        let difficulty = min(0.58, max(0, fatigue - 0.43) * 0.48 + Double(rise) / 3200)
        return draw < difficulty
    }
}

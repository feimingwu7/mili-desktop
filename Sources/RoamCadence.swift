import Foundation

/// Times self-directed movement independently of the social activity model.
struct RoamCadence {
    enum Move {
        case run
        case hop
    }

    private var nextMove: TimeInterval = .infinity
    private var nextHop: TimeInterval = .infinity
    private var ranSinceHop = false

    mutating func reset(at time: TimeInterval, draw: Double = Double.random(in: 0...1)) {
        nextMove = time + 3.5 + min(1, max(0, draw)) * 2
        nextHop = time + 8
        ranSinceHop = false
    }

    func isDue(at time: TimeInterval) -> Bool {
        time >= nextMove
    }

    func prefersHop(at time: TimeInterval) -> Bool {
        isDue(at: time) && ranSinceHop && time >= nextHop
    }

    mutating func noteMovement(_ move: Move, at time: TimeInterval, draw: Double = Double.random(in: 0...1)) {
        nextMove = time + 7 + min(1, max(0, draw)) * 5
        switch move {
        case .run:
            ranSinceHop = true
        case .hop:
            nextHop = time + 13
            ranSinceHop = false
        }
    }

    mutating func retry(at time: TimeInterval) {
        if isDue(at: time) { nextMove = time + 2 }
    }

    /// Chooses a satisfying horizontal run that does not cross the user's pointer.
    /// A cat already near the pointer may move directly away from it.
    static func floorDestination(from cat: CGPoint, cursor: CGPoint, range: ClosedRange<CGFloat>,
                                 distance: CGFloat) -> CGFloat? {
        let currentClearance = hypot(cat.x - cursor.x, cat.y - cursor.y)
        let options: [CGFloat] = [-distance, distance].map {
            min(max(cat.x + $0, range.lowerBound), range.upperBound)
        }.filter { target in
            abs(target - cat.x) >= 54 &&
                clearsPointer(from: cat, to: CGPoint(x: target, y: cat.y), cursor: cursor, radius: 119)
        }
        return options.max { left, right in
            func score(_ target: CGFloat) -> CGFloat {
                let clearance = hypot(target - cursor.x, cat.y - cursor.y)
                return abs(target - cat.x) + min(275, clearance) * (currentClearance < 175 ? 0.48 : 0.20)
            }
            return score(left) < score(right)
        }
    }

    static func hopIsClear(from cat: CGPoint, to destination: CGPoint, cursor: CGPoint) -> Bool {
        guard hypot(destination.x - cursor.x, destination.y - cursor.y) >= 158 else { return false }
        return clearsPointer(from: cat, to: destination, cursor: cursor, radius: 113)
    }

    private static func clearsPointer(from start: CGPoint, to end: CGPoint, cursor: CGPoint,
                                      radius: CGFloat) -> Bool {
        let dx = end.x - start.x, dy = end.y - start.y
        let squaredLength = dx * dx + dy * dy
        guard squaredLength > 0 else { return false }
        let x = cursor.x - start.x, y = cursor.y - start.y
        let projection = (x * dx + y * dy) / squaredLength
        if hypot(x, y) < radius {
            // If we start under the cursor, never first take a step towards it.
            return projection <= 0 && hypot(cursor.x - end.x, cursor.y - end.y) >= radius
        }
        let t = min(1, max(0, projection))
        return hypot(x - dx * t, y - dy * t) >= radius
    }
}

import AppKit

fileprivate struct VisibleWindow {
    let id: CGWindowID
    let owner: pid_t
    let frame: CGRect

    static func list(in area: CGRect) -> [Self] {
        guard let primary = NSScreen.screens.first,
              let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                   kCGNullWindowID) as? [[String: Any]] else { return [] }
        let normal = Int(CGWindowLevelForKey(.normalWindow))
        let selfPID = ProcessInfo.processInfo.processIdentifier
        return raw.compactMap { entry in
            guard entry[kCGWindowLayer as String] as? Int == normal,
                  let owner = entry[kCGWindowOwnerPID as String] as? pid_t, owner != selfPID,
                  let id = entry[kCGWindowNumber as String] as? CGWindowID,
                  let dictionary = entry[kCGWindowBounds as String] as? NSDictionary,
                  let quartz = CGRect(dictionaryRepresentation: dictionary),
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0.08 else { return nil }
            let frame = CGRect(x: quartz.minX, y: primary.frame.maxY - quartz.maxY,
                               width: quartz.width, height: quartz.height)
            return frame.intersects(area) ? Self(id: id, owner: owner, frame: frame) : nil
        }
    }
}

private func exposedIntervals(_ range: ClosedRange<CGFloat>, excluding covers: [ClosedRange<CGFloat>])
    -> [ClosedRange<CGFloat>] {
    covers.reduce([range]) { segments, cover in
        segments.flatMap { segment -> [ClosedRange<CGFloat>] in
            if cover.upperBound <= segment.lowerBound || cover.lowerBound >= segment.upperBound {
                return [segment]
            }
            var remaining: [ClosedRange<CGFloat>] = []
            if cover.lowerBound > segment.lowerBound { remaining.append(segment.lowerBound...cover.lowerBound) }
            if cover.upperBound < segment.upperBound { remaining.append(cover.upperBound...segment.upperBound) }
            return remaining
        }
    }
}

struct WindowLedge {
    let window: CGWindowID
    let owner: pid_t
    let y: CGFloat
    let left: CGFloat
    let centers: ClosedRange<CGFloat>

    func center(near x: CGFloat) -> CGFloat {
        min(max(x, centers.lowerBound), centers.upperBound)
    }

    static func visible(in area: CGRect) -> [Self] {
        visible(in: area, windows: VisibleWindow.list(in: area))
    }

    fileprivate static func visible(in area: CGRect, windows: [VisibleWindow]) -> [Self] {
        var foreground: [CGRect] = []
        var ledges: [Self] = []
        for window in windows {
            let rect = window.frame
            defer { foreground.append(rect) }
            let y = rect.maxY
            guard rect.width >= 120, rect.height >= 96,
                  y > area.minY + 54, y < area.maxY - WaterCatMetrics.ledgeClearance else { continue }

            let span = rect.intersection(area)
            let covers = foreground.filter { $0.minY <= y + 54 && $0.maxY >= y - 2 }
                .map { $0.minX...$0.maxX }
            for section in exposedIntervals(span.minX...span.maxX, excluding: covers) {
                let lower = max(section.lowerBound + 58, area.minX + WaterCatMetrics.panelSize.width / 2)
                let upper = min(section.upperBound - 58, area.maxX - WaterCatMetrics.panelSize.width / 2)
                if lower <= upper {
                    ledges.append(Self(window: window.id, owner: window.owner, y: y, left: rect.minX, centers: lower...upper))
                }
            }
        }
        return ledges
    }
}

struct WindowCling {
    let window: CGWindowID
    let owner: pid_t
    let onLeft: Bool
    let origin: CGPoint
    let span: ClosedRange<CGFloat>
    let edge: CGFloat
    let windowFrame: CGRect

    func at(y: CGFloat) -> Self {
        let clamped = min(max(y, span.lowerBound), span.upperBound)
        return Self(window: window, owner: owner, onLeft: onLeft, origin: CGPoint(x: origin.x, y: clamped),
                    span: span, edge: edge, windowFrame: windowFrame)
    }

    func topCorner(in area: CGRect) -> (ledge: WindowLedge, center: CGFloat)? {
        topCorner(on: WindowLedge.visible(in: area))
    }

    func topCorner(on ledges: [WindowLedge]) -> (ledge: WindowLedge, center: CGFloat)? {
        let corners = ledges.filter { ledge in
            ledge.window == window && (0...142).contains(ledge.y - span.upperBound) &&
            abs(ledge.center(near: edge) - edge) <= 116
        }
        guard let ledge = corners.min(by: {
            abs($0.center(near: edge) - edge) < abs($1.center(near: edge) - edge)
        }) else { return nil }
        return (ledge, onLeft ? ledge.centers.lowerBound : ledge.centers.upperBound)
    }

    static func updated(_ old: WindowCling, in area: CGRect) -> Self? {
        updated(old, among: visible(in: area))
    }

    static func updated(_ old: WindowCling, among available: [Self]) -> Self? {
        let moved = available.filter { $0.window == old.window && $0.owner == old.owner && $0.onLeft == old.onLeft }
        guard let first = moved.first else { return nil }
        let desiredY = old.origin.y + first.windowFrame.minY - old.windowFrame.minY
        let nearest = moved.map { $0.at(y: desiredY) }
            .min { abs($0.origin.y - desiredY) < abs($1.origin.y - desiredY) }
        return nearest.flatMap { abs($0.origin.y - desiredY) <= 88 ? $0 : nil }
    }

    static func visible(in area: CGRect) -> [Self] {
        visible(in: area, windows: VisibleWindow.list(in: area))
    }

    fileprivate static func visible(in area: CGRect, windows: [VisibleWindow]) -> [Self] {
        var earlier: [CGRect] = []
        var results: [Self] = []
        let panelWidth = WaterCatMetrics.panelSize.width
        for window in windows {
            let areaOnScreen = window.frame.intersection(area)
            defer { earlier.append(window.frame) }
            guard areaOnScreen.width >= 145, areaOnScreen.height >= 122 else { continue }

            // These limits are panel origins, so the sprite can hug a corner without its
            // visible paws falling below the window or its head clipping past the screen.
            let lower = max(area.minY + 12, areaOnScreen.minY - 8)
            let upper = min(area.maxY - 124, areaOnScreen.maxY - 88)
            guard lower <= upper else { continue }
            let defaultY = max(areaOnScreen.minY + areaOnScreen.height * 0.28, area.minY + 38)
            for onLeft in [true, false] {
                let edge = onLeft ? areaOnScreen.minX : areaOnScreen.maxX
                let desired = onLeft ? edge - 51 : edge - panelWidth + 51
                let x = min(max(desired, area.minX - 46), area.maxX - panelWidth + 46)
                let center = x + panelWidth / 2
                let covers = earlier.filter { cover in
                    (cover.minX <= center + 28 && cover.maxX >= center - 28)
                    || (cover.minX <= edge + 4 && cover.maxX >= edge - 4)
                }.map { ($0.minY - 112)...($0.maxY - 16) }
                for span in exposedIntervals(lower...upper, excluding: covers) {
                    let y = min(max(defaultY, span.lowerBound), span.upperBound)
                    results.append(Self(window: window.id, owner: window.owner, onLeft: onLeft,
                                        origin: CGPoint(x: x, y: y), span: span, edge: edge, windowFrame: window.frame))
                }
            }
        }
        return results
    }
}

enum WindowEdgeDrop {
    case top(WindowLedge, center: CGFloat)
    case side(WindowCling)

    static func near(pointer: CGPoint, panel: CGRect, in area: CGRect) -> Self? {
        let windows = VisibleWindow.list(in: area)
        return near(pointer: pointer, panel: panel,
                    ledges: WindowLedge.visible(in: area, windows: windows),
                    sides: WindowCling.visible(in: area, windows: windows))
    }

    static func near(pointer: CGPoint, panel: CGRect, ledges: [WindowLedge], sides: [WindowCling]) -> Self? {
        let foot = panel.minY + WaterCatMetrics.feet
        var choices: [(target: Self, score: CGFloat)] = []
        for ledge in ledges {
            let feetDistance = abs(foot - ledge.y)
            let pointerDistance = abs(pointer.y - ledge.y) + 12
            let center = ledge.center(near: panel.midX)
            let horizontal = min(abs(center - panel.midX), abs(ledge.center(near: pointer.x) - pointer.x) + 16)
            let vertical = min(feetDistance, pointerDistance)
            guard vertical <= 60, horizontal <= 72 else { continue }
            choices.append((.top(ledge, center: center), vertical + horizontal * 0.28))
        }

        for side in sides {
            let paws = panel.midX + (side.onLeft ? -49 : 49)
            let furDistance = abs(abs(panel.midX - side.edge) - 62) + 25
            let horizontal = min(abs(pointer.x - side.edge) + 6, abs(panel.midX - side.edge) + 13,
                                 abs(paws - side.edge) + 11, furDistance)
            guard horizontal <= 65 else { continue }

            let fromBody = side.at(y: panel.minY)
            let pointerY = pointer.y - 61
            let fromPointer = side.at(y: pointerY)
            let bodyDistance = abs(fromBody.origin.y - panel.minY)
            let pointerDistance = abs(fromPointer.origin.y - pointerY) + 13
            let vertical = min(bodyDistance, pointerDistance)
            guard vertical <= 58 else { continue }
            let target = bodyDistance <= pointerDistance ? fromBody : fromPointer
            choices.append((.side(target), horizontal + vertical * 0.55))
        }
        return choices.min { $0.score < $1.score }?.target
    }
}

struct CatJump {
    let start: CGPoint
    let end: CGPoint
    let ledge: WindowLedge?
    let duration: TimeInterval
    let lift: CGFloat

    func point(at progress: CGFloat) -> CGPoint {
        let peak = max(start.y, end.y) + lift
        let peakTime = min(0.79, max(0.21, sqrt(peak - start.y) /
            max(1, sqrt(peak - start.y) + sqrt(peak - end.y))))
        let y: CGFloat
        if progress < peakTime {
            let remaining = 1 - progress / peakTime
            y = peak - (peak - start.y) * remaining * remaining
        } else {
            let fall = (progress - peakTime) / (1 - peakTime)
            y = peak - (peak - end.y) * fall * fall
        }
        return CGPoint(x: start.x + (end.x - start.x) * progress, y: y)
    }
}

import AppKit

private struct PettingGesture {
    private var began: TimeInterval = -.infinity
    private var lastMotion: TimeInterval = -.infinity
    private var distance: CGFloat = 0
    private var nextAllowed: TimeInterval = -.infinity

    mutating func cancel() {
        began = -.infinity
        lastMotion = -.infinity
        distance = 0
    }

    mutating func record(_ sweep: CursorSweep?, at tick: TimeInterval, onFur: Bool) -> Bool {
        guard onFur, tick >= nextAllowed, let sweep, (0.001...0.12).contains(sweep.seconds) else {
            cancel()
            return false
        }
        let step = hypot(sweep.to.x - sweep.from.x, sweep.to.y - sweep.from.y)
        if step / sweep.seconds > 280 || tick - lastMotion > 0.24 || tick - began > 1.1 {
            cancel()
        }
        guard step >= 0.45, step / sweep.seconds <= 280 else { return false }
        if distance == 0 { began = tick - sweep.seconds }
        distance += step
        lastMotion = tick
        guard distance >= 25, tick - began >= 0.17 else { return false }
        cancel()
        nextAllowed = tick + 3.2
        return true
    }
}

final class WatercolorCat: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum Arrival {
        case idle, peek(TimeInterval), cling(WindowCling, TimeInterval), inspect(WindowTarget)
        case nuzzle(facingRight: Bool), sleep
    }
    private enum WindowTarget { case top(WindowLedge), side(WindowCling) }
    private enum EdgeTravel {
        case attach(from: CGPoint, began: TimeInterval)
        case ledge(fraction: CGFloat)
        case side(fraction: CGFloat, roundingCorner: Bool)
        case corner(from: CGPoint, ledge: WindowLedge, center: CGFloat, began: TimeInterval)
        case rest(until: TimeInterval)
    }
    private struct PendingTouch {
        let action: TouchChoice
        let when: TimeInterval
        let asleep: Bool
        let pointer: CGPoint
    }

    private let view: WaterCatView
    private let nestView: NestView
    private let sound: NSSound?
    private let model = MiliModel.bundled()
    private let temperament: TemperamentModel?
    private var panel: WaterCatPanel!
    private var nestPanel: WaterCatPanel!
    private var status: NSStatusItem!
    private var timer: Timer?
    private var peekMenu: NSMenuItem!
    private var stopMenu: NSMenuItem!
    private var napMenu: NSMenuItem!

    private var memory = ActivityMemory()
    private var aware = UserDefaults.standard.object(forKey: "activityReactions") as? Bool ?? true
    private var paused = false
    private var hidden = false
    private var desktopOnly = false
    private var quietNap = false
    private var nestRest = false
    private var leavingNest = false
    private var touchMemory = TouchMemory()
    private var pendingTouch: PendingTouch?
    private var petting = PettingGesture()
    private var lastActivity: ActivitySample?
    private var hoveredSince: TimeInterval?
    private var walkAwayAt: TimeInterval = .infinity
    private var fatigue = 0.22
    private var tossBegan: TimeInterval = -.infinity
    private var catVoice: WaterVoice?
    private var right = true
    private var pose: WaterPose = .idle
    private var began: TimeInterval = 0
    private var deadline: TimeInterval = 0
    private var lastTick: TimeInterval = 0
    private var nextSample: TimeInterval = 0
    private var nextDecision: TimeInterval = 0
    private var nextBlink: TimeInterval = 0
    private var blinkStarted: TimeInterval = -.infinity
    private var lastMeow: TimeInterval = -.infinity
    private var followingUntil: TimeInterval = 0
    private var nextAim: TimeInterval = 0
    private var lastAimCursor: CGPoint?
    private var approachGoal: CGPoint?
    private var speed: CGFloat = 0
    private var precisePosition: CGPoint = .zero
    private var strollTarget: CGFloat = 0
    private var strollToNap = false
    private var pointerStart: CGPoint?
    private var dragStart: CGPoint = .zero
    private var dragging = false
    private var flight: CatJump?
    private var arrival: Arrival = .idle
    private var perch: WindowLedge?
    private var clinging: WindowCling?
    private var edgeTravel: EdgeTravel?
    private var edgeDropAnchor: CGPoint = .zero
    private var edgeStayUntil: TimeInterval?
    private var roamCadence = RoamCadence()
    private var nextPerchCheck: TimeInterval = 0
    private var windowVisits = WindowVisits()
    private var returnGreeting = ReturnGreeting()
    private var lastCursorPosition: CGPoint?
    private var nextDodge: TimeInterval = 0
    private var nextZoom: TimeInterval = 0
    private var nextInspect: TimeInterval = 0
    private var dash: CatDash?
    private var zoomGoals: [CGPoint] = []
    private var strollVelocity: CGFloat = 0
    private var followVelocity: CGFloat = 0
    private var mayRethinkJump = false

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var midpoint: CGPoint { CGPoint(x: panel.frame.midX, y: panel.frame.minY + 40) }

    init(art: WatercolorArt, assets: URL) {
        view = WaterCatView(art: art)
        nestView = NestView(bed: art.nest)
        sound = NSSound(contentsOf: assets.appendingPathComponent("Meow.wav"), byReference: false)
        temperament = TemperamentModel(at: assets.appendingPathComponent("Temperament.json"))
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        panel = WaterCatPanel(contentRect: view.bounds, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        panel.title = "米粒 · 水粉"
        panel.contentView = view
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
        panel.ignoresMouseEvents = true
        view.cat = self

        nestPanel = WaterCatPanel(contentRect: nestView.bounds, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
        nestPanel.title = "米粒的小窝"
        nestPanel.contentView = nestView
        nestPanel.isOpaque = false
        nestPanel.backgroundColor = .clear
        nestPanel.hasShadow = false
        nestPanel.hidesOnDeactivate = false
        nestPanel.level = .floating
        nestPanel.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
        nestPanel.ignoresMouseEvents = true
        nestView.requestNap = { [weak self] in self?.requestNap() }
        placeNest()
        nestPanel.orderFrontRegardless()
        moveToFloor(at: screenBounds.midX + screenBounds.width * 0.13)
        nextBlink = now + 1.15
        roamCadence.reset(at: now)
        nextZoom = now + Double.random(in: 50...78)
        panel.orderFrontRegardless()
        makeMenu()
        startTimer()
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #if WATER_TESTING
        if CommandLine.arguments.contains("--smoke-test") { smokeTest() }
        if CommandLine.arguments.contains("--touch-test") { touchTest() }
        if CommandLine.arguments.contains("--habits-test") { habitsTest() }
        if let i = CommandLine.arguments.firstIndex(of: "--edge-test") {
            edgeTest(ids: CommandLine.arguments.dropFirst(i + 1).compactMap(CGWindowID.init))
        }
        if let i = CommandLine.arguments.firstIndex(of: "--window-test") {
            windowTest(ids: CommandLine.arguments.dropFirst(i + 1).compactMap(CGWindowID.init))
        }
        #endif
    }

    private var screenBounds: CGRect {
        (panel.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1024, height: 768)
    }

    private func makeMenu() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "cat", accessibilityDescription: "米粒水粉桌宠")
            ?? NSImage(systemSymbolName: "pawprint", accessibilityDescription: "米粒水粉桌宠")
        status.button?.toolTip = "米粒 · 水粉"
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: "叫米粒来蹭蹭", action: #selector(invite), keyEquivalent: "")
        peekMenu = menu.addItem(withTitle: "试试扒窗沿", action: #selector(peekOnDemand), keyEquivalent: "")
        stopMenu = menu.addItem(withTitle: "停止跟随鼠标", action: #selector(stopFollowing), keyEquivalent: "")
        napMenu = menu.addItem(withTitle: "让米粒睡觉", action: #selector(toggleNap), keyEquivalent: "")
        menu.addItem(.separator())
        let ai = menu.addItem(withTitle: "本地 AI 行为", action: #selector(toggleAI(_:)), keyEquivalent: "")
        ai.state = aware && model != nil ? .on : .off
        if model == nil { ai.action = nil }
        menu.addItem(withTitle: "暂停米粒", action: #selector(togglePause(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "隐藏米粒", action: #selector(toggleVisibility(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "只在桌面显示", action: #selector(toggleDesktop(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出水粉版米粒", action: #selector(quit), keyEquivalent: "q")
        menu.items.filter { !$0.isSeparatorItem }.forEach { $0.target = self }
        status.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        let target = windowTarget(cursor: NSEvent.mouseLocation)
        if nestRest {
            peekMenu.title = "米粒正在休息"
        } else if target == nil {
            peekMenu.title = "附近没有空着的窗边"
        } else if case .side = target {
            peekMenu.title = "从窗口侧边探头"
        } else {
            peekMenu.title = perch == nil ? "跳上窗沿" : "跳到另一个窗口"
        }
        peekMenu.action = target == nil || desktopOnly || nestRest ? nil : #selector(peekOnDemand)
        stopMenu.action = followingUntil > now ? #selector(stopFollowing) : nil
        napMenu.title = nestRest || pose == .sleep ? "叫醒米粒" : "让米粒回窝"
    }

    @objc private func invite() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) { [weak self] in
            guard let self, !self.hidden, !self.nestRest, self.pose != .sleep, self.pointerStart == nil else { return }
            self.stopFollowing()
            _ = self.nuzzle(at: NSEvent.mouseLocation)
        }
    }

    @objc private func peekOnDemand() {
        if !nestRest, !desktopOnly, let target = windowTarget(cursor: NSEvent.mouseLocation) {
            stopFollowing()
            observeWindow(target, duration: 6)
        }
    }

    @objc private func stopFollowing() {
        followingUntil = 0
        approachGoal = nil
        lastAimCursor = nil
        if pose == .follow { start(.idle, for: 1.5) }
    }

    @objc private func toggleNap() {
        if nestRest || pose == .sleep {
            wake()
        } else {
            requestNap()
        }
    }

    @objc private func toggleDesktop(_ item: NSMenuItem) {
        desktopOnly.toggle()
        item.state = desktopOnly ? .on : .off
        let level: NSWindow.Level = desktopOnly
            ? NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1) : .floating
        nestPanel.level = level
        panel.level = NSWindow.Level(rawValue: level.rawValue + 1)
        if desktopOnly && !nestRest { followEndAndReset() }
        if !hidden {
            nestPanel.orderFrontRegardless()
            panel.orderFrontRegardless()
        }
    }

    @objc private func toggleAI(_ item: NSMenuItem) {
        aware.toggle()
        memory = ActivityMemory()
        touchMemory = TouchMemory()
        pendingTouch = nil
        item.state = aware ? .on : .off
        UserDefaults.standard.set(aware, forKey: "activityReactions")
    }

    @objc private func togglePause(_ item: NSMenuItem) {
        paused.toggle()
        item.title = paused ? "继续让米粒活动" : "暂停米粒"
        if paused, flight == nil, !nestRest {
            let moving = pose == .stroll || pose == .zoom || pose == .startled || pose == .turn
            stopFollowing()
            clearDash()
            if edgeTravel == nil && moving { start(.idle) }
        } else if !paused {
            roamCadence.reset(at: now)
        }
    }

    @objc private func toggleVisibility(_ item: NSMenuItem) {
        hidden.toggle()
        item.title = hidden ? "显示米粒" : "隐藏米粒"
        if hidden {
            stopFollowing()
            clearDash()
            if pose == .zoom || pose == .startled || pose == .turn { start(.idle) }
            timer?.invalidate()
            timer = nil
            pointerStart = nil
            pendingTouch = nil
            panel.orderOut(nil)
            nestPanel.orderOut(nil)
        } else {
            roamCadence.reset(at: now)
            startTimer()
            nestPanel.orderFrontRegardless()
            panel.orderFrontRegardless()
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func screensChanged() {
        guard !NSScreen.screens.isEmpty else { return }
        placeNest()
        if nestRest {
            flight = nil
            place(napPosition)
            beginSleep(inNest: true)
        } else {
            followEndAndReset()
        }
    }

    private func followEndAndReset() {
        stopFollowing()
        moveToFloor(at: panel.frame.midX)
    }

    private func startTimer() {
        lastTick = now
        lastCursorPosition = nil
        let loop = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.update() }
        loop.tolerance = 0.0015
        timer = loop
        RunLoop.main.add(loop, forMode: .common)
    }

    private func start(_ pose: WaterPose, for duration: TimeInterval = 5, voice: WaterVoice? = nil) {
        self.pose = pose
        catVoice = voice
        began = now
        if pose == .stroll || pose == .follow || pose == .zoom || pose == .edgeCrawl {
            roamCadence.noteMovement(.run, at: began)
        } else if pose == .leap {
            roamCadence.noteMovement(.hop, at: began)
        }
        deadline = began + duration
        speed = 0
        strollVelocity = 0
        if pose != .follow && pose != .turn { followVelocity = 0 }
    }

    private func place(_ point: CGPoint) {
        precisePosition = point
        let scale = panel.screen?.backingScaleFactor ?? 1
        let aligned = CGPoint(x: (point.x * scale).rounded() / scale, y: (point.y * scale).rounded() / scale)
        if panel.frame.origin != aligned { panel.setFrameOrigin(aligned) }
    }

    private func clamped(_ p: CGPoint, in area: CGRect) -> CGPoint {
        CGPoint(x: min(max(p.x, area.minX), max(area.minX, area.maxX - panel.frame.width)),
                y: min(max(p.y, area.minY), max(area.minY, area.maxY - panel.frame.height)))
    }

    private func placeNest() {
        let screen = nestPanel.screen ?? NSScreen.main ?? NSScreen.screens.first
        let area = screen?.visibleFrame ?? screenBounds
        let box = CGPoint(x: area.maxX - nestPanel.frame.width - 23, y: area.minY + 9)
        nestPanel.setFrameOrigin(box)
    }

    private var napPosition: CGPoint {
        let area = nestPanel.screen?.visibleFrame ?? screenBounds
        let x = nestPanel.frame.midX - panel.frame.width / 2
        let y = nestPanel.frame.minY + nestView.cushionY - WaterCatMetrics.feet
        return clamped(CGPoint(x: x, y: y), in: area)
    }

    private var nestFrameInCat: CGRect? {
        let inNest = nestRest && (pose == .sleep || pose == .nestKnead || pose == .nestTurn)
        guard inNest || leavingNest && pose == .glance else { return nil }
        return nestView.imageRect.offsetBy(dx: nestPanel.frame.minX - panel.frame.minX,
                                            dy: nestPanel.frame.minY - panel.frame.minY)
    }

    private func requestNap(quiet: Bool = true) {
        guard !hidden else { return }
        if nestRest {
            if quiet { quietNap = true; if pose == .sleep { deadline = .infinity } }
            return
        }
        stopFollowing()
        clearDash()
        pendingTouch = nil
        quietNap = quiet
        nestRest = true
        leavingNest = false
        nestView.inUse = true
        clearEdgePatrol()
        perch = nil
        clinging = nil
        flight = nil
        let destination = napPosition
        let distance = abs(precisePosition.x - destination.x)
        if abs(precisePosition.y - destination.y) > 25 {
            takeOff(to: destination, then: .sleep)
        } else if distance > 18 {
            strollTarget = destination.x
            strollToNap = true
            right = strollTarget > precisePosition.x
            start(.stroll, for: max(2, Double(distance) / 100 + 1))
        } else if abs(precisePosition.y - destination.y) > 4 {
            takeOff(to: destination, then: .sleep)
        } else {
            place(destination)
            prepareSleep()
        }
    }

    private func prepareSleep() {
        if fatigue > 0.91 && Double.random(in: 0..<1) < 0.34 {
            beginSleep(inNest: true)
        } else {
            start(.nestKnead, for: quietNap ? 0.62 : 0.92)
        }
    }

    private func beginSleep(inNest: Bool) {
        nestRest = inNest
        strollToNap = false
        tossBegan = -.infinity
        nestView.inUse = inNest
        let duration = quietNap ? .infinity : Double.random(in: 27...49)
        start(.sleep, for: duration)
    }

    private func wake() {
        guard nestRest || pose == .sleep else { return }
        leavingNest = nestRest && (pose == .sleep || pose == .nestKnead || pose == .nestTurn)
        nestRest = false
        quietNap = false
        nestView.inUse = false
        strollToNap = false
        flight = nil
        nextDecision = now + 14
        roamCadence.reset(at: now)
        start(.glance, for: 1.45)
    }

    private func moveToFloor(at center: CGFloat) {
        clearEdgePatrol()
        perch = nil
        clinging = nil
        leavingNest = false
        flight = nil
        clearDash()
        let area = screenBounds
        place(clamped(CGPoint(x: center - panel.frame.width / 2, y: area.minY + 8), in: area))
        start(.idle)
    }

    private func closestLedge(owner: pid_t? = nil) -> WindowLedge? {
        guard !hidden, !desktopOnly, pointerStart == nil, flight == nil else { return nil }
        let mid = midpoint
        let visible = WindowLedge.visible(in: screenBounds)
        let preferred = visible.filter { ledge in
            if let owner { return ledge.owner == owner }
            return ledge.window != perch?.window
        }
        let choices = preferred
        func distance(_ ledge: WindowLedge) -> CGFloat {
            abs(ledge.center(near: mid.x) - mid.x) + abs(ledge.y - mid.y) * 0.7
        }
        return choices.min { distance($0) < distance($1) }
    }

    private func windowTarget(owner: pid_t? = nil, cursor: CGPoint) -> WindowTarget? {
        if let ledge = closestLedge(owner: owner) { return .top(ledge) }
        guard !hidden, !desktopOnly, pointerStart == nil, flight == nil else { return nil }
        let candidates = WindowCling.visible(in: screenBounds).filter {
            (owner == nil || $0.owner == owner) && (owner != nil || $0.window != clinging?.window)
        }
        func awayFromPointer(_ side: WindowCling) -> CGFloat {
            hypot(side.origin.x + panel.frame.width / 2 - cursor.x, side.origin.y + 48 - cursor.y)
        }
        return candidates.max { awayFromPointer($0) < awayFromPointer($1) }.map(WindowTarget.side)
    }

    private func observeWindow(_ target: WindowTarget, duration: TimeInterval, spontaneous: Bool = false) {
        switch target {
        case .top(let ledge): peek(on: ledge, duration: duration, spontaneous: spontaneous)
        case .side(let side):
            if clinging?.window == side.window && clinging?.onLeft == side.onLeft {
                start(.cling, for: duration)
            } else {
                takeOff(to: side.origin, then: .cling(side, duration), windowJump: true, spontaneous: spontaneous)
            }
        }
    }

    private func takeOff(to point: CGPoint, on ledge: WindowLedge? = nil, then ending: Arrival,
                         windowJump: Bool = false, spontaneous: Bool = false) {
        clearDash()
        clearEdgePatrol()
        let from = precisePosition
        let to = point
        let dist = hypot(to.x - from.x, to.y - from.y)
        let room = max(0, screenBounds.maxY - WaterCatMetrics.ledgeClearance - max(from.y, to.y))
        let lift = min(room, min(158, 29 + dist * 0.32))
        if abs(to.x - from.x) > 8 { right = to.x > from.x }
        flight = CatJump(start: from, end: to, ledge: ledge, duration: min(1.35, 0.36 + Double(dist) / 730), lift: lift)
        arrival = ending
        let consider = windowJump && JumpCaution.considers(from: from, to: to, fatigue: fatigue)
        mayRethinkJump = consider && spontaneous
        if consider {
            start(.consider, for: spontaneous ? Double.random(in: 0.43...0.74) : 0.36)
        } else {
            start(.ready, for: 0.21)
        }
    }

    private func peek(on ledge: WindowLedge, duration: TimeInterval, spontaneous: Bool = false, center: CGFloat? = nil) {
        if perch?.window == ledge.window, center.map({ abs($0 - midpoint.x) < 65 }) ?? true {
            start(.peek, for: duration)
            return
        }
        let middle = (ledge.centers.lowerBound + ledge.centers.upperBound) / 2
        let near = ledge.center(near: midpoint.x)
        let anchor = center ?? windowVisits.rememberedCenter(ledge) ?? (2 * near + middle) / 3
        let x = ledge.center(near: anchor) - panel.frame.width / 2
        takeOff(to: CGPoint(x: x, y: ledge.y - WaterCatMetrics.feet), on: ledge,
                then: .peek(duration), windowJump: true, spontaneous: spontaneous)
    }

    private func inspectWindow(_ target: WindowTarget) {
        switch target {
        case .top(let ledge):
            let width = ledge.centers.upperBound - ledge.centers.lowerBound
            let corner = midpoint.x < (ledge.centers.lowerBound + ledge.centers.upperBound) / 2
                ? ledge.centers.lowerBound + width * 0.16 : ledge.centers.upperBound - width * 0.16
            let destination = CGPoint(x: corner - panel.frame.width / 2, y: ledge.y - WaterCatMetrics.feet)
            takeOff(to: destination, on: ledge, then: .inspect(target), windowJump: true, spontaneous: true)
        case .side(let side):
            takeOff(to: side.origin, then: .inspect(target), windowJump: true, spontaneous: true)
        }
    }

    @discardableResult
    private func nuzzle(at cursor: CGPoint) -> Bool {
        let area = screenBounds
        guard area.contains(cursor), flight == nil else { return false }
        let offset: CGFloat = cursor.x < area.midX ? 70 : -70
        let to = clamped(CGPoint(x: cursor.x + offset - panel.frame.width / 2, y: cursor.y - 52), in: area)
        takeOff(to: to, then: .nuzzle(facingRight: cursor.x >= to.x + panel.frame.width / 2))
        return true
    }

    private func updateFlight(_ flight: CatJump, tick: TimeInterval) {
        if pose == .consider {
            guard tick >= deadline else { return }
            if mayRethinkJump && JumpCaution.backsOff(from: flight.start, to: flight.end, fatigue: fatigue,
                                                       draw: Double.random(in: 0..<1)) {
                self.flight = nil
                mayRethinkJump = false
                nextDecision = tick + 7
                right.toggle()
                start(.turn, for: 0.37)
                return
            }
            if let ledge = flight.ledge,
               !WindowLedge.visible(in: screenBounds).contains(where: {
                   $0.window == ledge.window && abs($0.y - ledge.y) <= 4
                       && $0.centers.contains(flight.end.x + panel.frame.width / 2)
               }) {
                self.flight = nil
                start(.idle)
                return
            }
            let side: WindowCling?
            switch arrival {
            case .cling(let target, _), .inspect(.side(let target)): side = target
            default: side = nil
            }
            if let side,
               !WindowCling.visible(in: screenBounds).contains(where: {
                   $0.window == side.window && $0.onLeft == side.onLeft
                       && hypot($0.origin.x - side.origin.x, $0.origin.y - side.origin.y) <= 5
               }) {
                self.flight = nil
                start(.idle)
                return
            }
            start(.ready, for: 0.19)
            return
        }
        if pose == .ready {
            if tick >= deadline {
                perch = nil
                clinging = nil
                start(.leap, for: flight.duration)
            }
            return
        }
        let progress = min(1, max(0, (tick - began) / flight.duration))
        place(flight.point(at: progress))
        guard progress >= 1 else { return }
        self.flight = nil
        perch = flight.ledge
        nextPerchCheck = tick + 0.23
        start(.landing, for: 0.18)
    }

    private func finishLanding() {
        switch arrival {
        case .idle: start(.idle)
        case .peek(let duration):
            if let perch { windowVisits.visit(perch, center: midpoint.x, at: now) }
            start(.peek, for: duration)
        case .cling(let side, let duration):
            clinging = side
            right = !side.onLeft
            start(.cling, for: duration)
        case .inspect(.top(let ledge)):
            windowVisits.inspected(ledge.window)
            windowVisits.visit(ledge, center: midpoint.x, at: now)
            start(.sniff, for: 1.95)
        case .inspect(.side(let side)):
            windowVisits.inspected(side.window)
            clinging = side
            right = !side.onLeft
            start(.sniff, for: 1.95)
        case .nuzzle(let facingRight):
            right = facingRight
            start(.nuzzle, for: 2.10, voice: .trill)
        case .sleep: prepareSleep()
        }
    }

    private func keepOnLedge(at tick: TimeInterval) {
        guard let old = perch, tick >= nextPerchCheck else { return }
        nextPerchCheck = tick + 0.7
        let choices = WindowLedge.visible(in: screenBounds).filter { $0.window == old.window }
        let center = midpoint.x
        guard let current = choices.min(by: {
            abs($0.center(near: center) - center) < abs($1.center(near: center) - center)
        }) else {
            perch = nil
            descend()
            return
        }
        perch = current
        let to = current.center(near: center + current.left - old.left)
        place(CGPoint(x: to - panel.frame.width / 2, y: current.y - WaterCatMetrics.feet))
    }

    private func keepOnSide(at tick: TimeInterval) {
        guard let old = clinging, tick >= nextPerchCheck else { return }
        nextPerchCheck = tick + 0.7
        if let updated = WindowCling.updated(old, in: screenBounds) {
            clinging = updated
            place(updated.origin)
        } else {
            clinging = nil
            descend()
        }
    }

    private func clearEdgePatrol() {
        edgeTravel = nil
        edgeStayUntil = nil
    }

    @discardableResult
    private func settleDrop(at cursor: CGPoint) -> Bool {
        let area = NSScreen.screens.first(where: { $0.frame.contains(cursor) })?.visibleFrame ?? screenBounds
        guard !desktopOnly, let drop = WindowEdgeDrop.near(pointer: cursor, panel: panel.frame, in: area) else {
            return false
        }
        switch drop {
        case .top(let ledge, let center):
            perch = ledge
            clinging = nil
            edgeDropAnchor = CGPoint(x: center - panel.frame.width / 2, y: ledge.y - WaterCatMetrics.feet)
            right = center <= (ledge.centers.lowerBound + ledge.centers.upperBound) / 2
            windowVisits.visit(ledge, center: center, at: now)
        case .side(let side):
            perch = nil
            clinging = side
            edgeDropAnchor = side.origin
            right = !side.onLeft
        }
        edgeStayUntil = now + 23
        nextPerchCheck = now + 0.22
        start(clinging == nil ? .peek : .cling)
        if paused {
            place(edgeDropAnchor)
            edgeTravel = .rest(until: now)
        } else {
            edgeTravel = .attach(from: precisePosition, began: now)
        }
        return true
    }

    private func edgeFraction(at value: CGFloat, on span: ClosedRange<CGFloat>) -> CGFloat {
        let width = span.upperBound - span.lowerBound
        return width < 1 ? 0.5 : min(1, max(0, (value - span.lowerBound) / width))
    }

    private func fractionValue(_ fraction: CGFloat, on span: ClosedRange<CGFloat>) -> CGFloat {
        span.lowerBound + (span.upperBound - span.lowerBound) * fraction
    }

    private func beginEdgeLeg() {
        if let ledge = perch {
            let span = ledge.centers
            let x = panel.frame.midX
            let available = right ? span.upperBound - x : x - span.lowerBound
            let opposite = right ? x - span.lowerBound : span.upperBound - x
            if available < 27 && opposite > available { right.toggle() }
            let destination = ledge.center(near: x + (right ? 112 : -112))
            guard abs(destination - x) >= 8 else {
                pauseOnEdge(for: 2.1)
                return
            }
            edgeTravel = .ledge(fraction: edgeFraction(at: destination, on: span))
            start(.stroll)
        } else if let side = clinging {
            let y = precisePosition.y
            let roomAbove = side.span.upperBound - y
            let roomBelow = y - side.span.lowerBound
            let canRound = roomAbove <= 138 && side.topCorner(in: screenBounds) != nil
            let destination = canRound ? side.span.upperBound
                : side.at(y: y + (roomAbove >= 43 || roomAbove >= roomBelow ? 97 : -97)).origin.y
            if abs(destination - y) < 8 {
                if canRound && beginEdgeCorner(from: side, at: now) { return }
                pauseOnEdge(for: 2.1)
                return
            }
            edgeTravel = .side(fraction: edgeFraction(at: destination, on: side.span), roundingCorner: canRound)
            right = !side.onLeft
            start(.edgeCrawl)
        } else {
            clearEdgePatrol()
        }
    }

    private func pauseOnEdge(for duration: TimeInterval) {
        start(clinging == nil ? .peek : .cling, for: duration)
        edgeTravel = .rest(until: now + duration)
    }

    @discardableResult
    private func beginEdgeCorner(from side: WindowCling, at tick: TimeInterval) -> Bool {
        guard let (ledge, center) = side.topCorner(in: screenBounds) else { return false }
        let target = CGPoint(x: center - panel.frame.width / 2, y: ledge.y - WaterCatMetrics.feet)
        guard hypot(target.x - precisePosition.x, target.y - precisePosition.y) < 135 else { return false }
        edgeTravel = .corner(from: precisePosition, ledge: ledge, center: center, began: tick)
        start(.edgeCrawl)
        return true
    }

    private func edgeStep(to target: CGFloat, from value: CGFloat, elapsed: TimeInterval, limit: CGFloat) -> CGFloat {
        let distance = abs(target - value)
        let rate = min(limit, max(28, distance * 3.8))
        strollVelocity += (rate - strollVelocity) * min(1, elapsed * 11)
        let step = min(distance, strollVelocity * elapsed)
        speed = min(0.72, strollVelocity / 145)
        return step == distance ? target : value + (target >= value ? step : -step)
    }

    private func interpolateEdge(from: CGPoint, to: CGPoint, progress: CGFloat) -> CGPoint {
        let p = max(0, min(1, progress))
        let eased = p * p * (3 - 2 * p)
        return CGPoint(x: from.x + (to.x - from.x) * eased, y: from.y + (to.y - from.y) * eased)
    }

    private func updateEdgePatrol(at tick: TimeInterval, elapsed: TimeInterval) {
        guard let travel = edgeTravel else { return }
        if paused {
            if pose == .edgeCrawl || pose == .stroll || pose == .idle {
                pauseOnEdge(for: 0.25)
            }
            keepOnLedge(at: tick)
            keepOnSide(at: tick)
            return
        }
        switch travel {
        case .attach(let from, let began):
            let progress = (tick - began) / 0.175
            place(interpolateEdge(from: from, to: edgeDropAnchor, progress: progress))
            if progress >= 1 { beginEdgeLeg() }
        case .ledge(let fraction):
            keepOnLedge(at: tick)
            guard let ledge = perch else { return }
            let goal = fractionValue(fraction, on: ledge.centers)
            let value = edgeStep(to: goal, from: panel.frame.midX, elapsed: elapsed, limit: 102)
            place(CGPoint(x: value - panel.frame.width / 2, y: ledge.y - WaterCatMetrics.feet))
            if value == goal { pauseOnEdge(for: Double.random(in: 1.55...2.6)) }
        case .side(let fraction, let roundingCorner):
            keepOnSide(at: tick)
            guard let side = clinging else { return }
            let goal = fractionValue(fraction, on: side.span)
            let value = edgeStep(to: goal, from: precisePosition.y, elapsed: elapsed, limit: 86)
            let moved = side.at(y: value)
            clinging = moved
            place(moved.origin)
            if value == goal {
                if roundingCorner && beginEdgeCorner(from: moved, at: tick) { return }
                pauseOnEdge(for: Double.random(in: 1.55...2.6))
            }
        case .corner(let from, let ledge, let center, let began):
            let progress = (tick - began) / 0.46
            let target = CGPoint(x: center - panel.frame.width / 2, y: ledge.y - WaterCatMetrics.feet)
            place(interpolateEdge(from: from, to: target, progress: progress))
            speed = 0.53
            if progress >= 1 {
                perch = ledge
                clinging = nil
                right = center <= (ledge.centers.lowerBound + ledge.centers.upperBound) / 2
                nextPerchCheck = tick
                windowVisits.visit(ledge, center: center, at: tick)
                beginEdgeLeg()
            }
        case .rest(let until):
            keepOnLedge(at: tick)
            keepOnSide(at: tick)
            guard edgeTravel != nil, tick >= until else { return }
            if tick >= (edgeStayUntil ?? 0) {
                edgeTravel = nil
                if clinging == nil { start(.idle) }
            } else {
                beginEdgeLeg()
            }
        }
    }

    private func descend() {
        let area = screenBounds
        let ground = clamped(CGPoint(x: precisePosition.x + (right ? 22 : -22), y: area.minY + 8), in: area)
        takeOff(to: ground, then: .idle)
    }

    private func stroll(awayFrom cursor: CGPoint? = nil) {
        if perch != nil || clinging != nil { descend(); return }
        let area = screenBounds
        let a = precisePosition.x
        let distance = CGFloat.random(in: 105...224)
        let sign: CGFloat
        if let cursor {
            sign = cursor.x > midpoint.x ? -1 : 1
        } else {
            sign = Bool.random() ? 1 : -1
        }
        func bounded(_ x: CGFloat) -> CGFloat { clamped(CGPoint(x: x, y: precisePosition.y), in: area).x }
        let first = bounded(a + sign * distance)
        let other = bounded(a - sign * distance)
        if abs(first - a) >= 45 {
            strollTarget = first
        } else if let cursor, abs(other + panel.frame.width / 2 - cursor.x) < 125 {
            start(.groom, for: 2.6)
            return
        } else {
            strollTarget = other
        }
        strollToNap = false
        right = strollTarget > a
        start(.stroll, for: 7)
    }

    private let reactions: [(WaterPose, TimeInterval)] = [
        (.nuzzle, 1.8), (.knead, 3.0), (.bat, 2.3), (.roll, 2.25), (.scratch, 2.4),
        (.groom, 2.8), (.play, 1.25), (.tailFlick, 2.1), (.stretch, 2.0), (.yawn, 1.9)
    ]

    private func ownPlay(awayFrom cursor: CGPoint? = nil) {
        switch Int.random(in: 0..<12) {
        case 0, 1: start(.groom, for: 2.6)
        case 2: start(.stretch, for: 2.2)
        case 3: start(.tailFlick, for: 1.8)
        case 4: start(.scratch, for: 2.4)
        case 5: start(.roll, for: 2.3)
        case 6: start(.bat, for: 2.1)
        default: stroll(awayFrom: cursor)
        }
    }

    private func clearDash() {
        dash = nil
        zoomGoals.removeAll()
    }

    private func startDash(to point: CGPoint, pose: WaterPose, duration: TimeInterval) {
        let from = precisePosition
        if abs(point.x - from.x) > 3 { right = point.x > from.x }
        start(pose, for: duration + 0.05)
        dash = CatDash(start: from, goal: point, began: now, duration: duration)
    }

    private func nextZoomLeg() {
        if zoomGoals.isEmpty {
            start(.sit, for: 2.6)
            return
        }
        let target = zoomGoals.removeFirst()
        let seconds = min(0.95, max(0.30, hypot(target.x - precisePosition.x, target.y - precisePosition.y) / 410))
        startDash(to: target, pose: .zoom, duration: seconds)
    }

    @discardableResult
    private func beginZoom(awayFrom cursor: CGPoint) -> Bool {
        let area = screenBounds
        guard perch == nil, clinging == nil, precisePosition.y <= area.minY + 28 else { return false }
        let origin = precisePosition
        let sign: CGFloat = cursor.x >= midpoint.x ? -1 : 1
        let requested = clamped(CGPoint(x: origin.x + 235 * sign, y: origin.y), in: area)
        let alternate = clamped(CGPoint(x: origin.x - 235 * sign, y: origin.y), in: area)
        let end = abs(requested.x - origin.x) >= 125 ? requested : alternate
        guard abs(end.x - origin.x) >= 125 else { return false }
        stopFollowing()
        zoomGoals = [end, origin, CGPoint(x: origin.x + (end.x - origin.x) * 0.32, y: origin.y)]
        nextZoomLeg()
        return true
    }

    private func updateDash(_ dash: CatDash, at tick: TimeInterval) {
        let motion = dash.motion(at: tick)
        place(motion.point)
        speed = motion.pace * (pose == .zoom ? 0.96 : 0.70)
        if motion.done {
            self.dash = nil
            if pose == .zoom && !zoomGoals.isEmpty {
                start(.turn, for: 0.24)
            } else if pose == .zoom {
                start(.sit, for: 2.6)
            } else {
                start(.glance, for: 0.66)
            }
        }
    }

    private func reactToSweep(_ sweep: CursorSweep?, at tick: TimeInterval) {
        guard aware, !paused, !hidden, !nestRest, !leavingNest, flight == nil, dash == nil,
              followingUntil <= tick, pendingTouch == nil, edgeTravel == nil, tick >= nextDodge,
              pose == .idle || pose == .sit || pose == .loaf || pose == .stroll else { return }
        let tail = CGPoint(x: midpoint.x + (right ? -53 : 53), y: panel.frame.minY + 25)
        guard let sweep, sweep.threatens(tail) else { return }
        nextDodge = tick + Double.random(in: 31...48)
        if perch != nil || clinging != nil {
            start(.startled, for: 0.55)
            return
        }
        let sign: CGFloat = tail.x <= midpoint.x ? 1 : -1
        let area = screenBounds
        let target = clamped(CGPoint(x: precisePosition.x + 88 * sign, y: precisePosition.y), in: area)
        if hypot(target.x - precisePosition.x, target.y - precisePosition.y) < 18 {
            start(.startled, for: 0.55)
        } else {
            startDash(to: target, pose: .startled, duration: 0.32)
        }
    }

    private func ambientRoam(at tick: TimeInterval, cursor: CGPoint) {
        guard !hidden, !paused, !nestRest, !leavingNest, pointerStart == nil,
              flight == nil, dash == nil, pendingTouch == nil, edgeTravel == nil,
              tick >= (edgeStayUntil ?? 0), followingUntil <= tick, roamCadence.isDue(at: tick),
              pose == .idle || pose == .sit || pose == .loaf || pose == .peek || pose == .cling,
              tick - began >= 0.55 else { return }
        let origin = midpoint
        let area = screenBounds
        let wantsHop = roamCadence.prefersHop(at: tick)
        if wantsHop && !desktopOnly {
            let ledges = WindowLedge.visible(in: area).compactMap { ledge -> (WindowLedge, CGFloat, CGFloat)? in
                guard ledge.window != perch?.window else { return nil }
                let center = ledge.center(near: origin.x)
                let arrival = CGPoint(x: center, y: ledge.y - WaterCatMetrics.feet + 40)
                let distance = hypot(arrival.x - origin.x, arrival.y - origin.y)
                guard (76...610).contains(distance), RoamCadence.hopIsClear(from: origin, to: arrival, cursor: cursor) else {
                    return nil
                }
                return (ledge, center, distance)
            }
            if let (ledge, center, _) = ledges.min(by: { $0.2 < $1.2 }) {
                peek(on: ledge, duration: Double.random(in: 3.4...5.2), center: center)
                return
            }
        }

        if perch != nil || clinging != nil {
            guard hypot(origin.x - cursor.x, origin.y - cursor.y) >= 220 else {
                roamCadence.retry(at: tick)
                return
            }
            edgeStayUntil = tick + 7
            beginEdgeLeg()
            roamCadence.retry(at: tick)
            return
        }

        let inset = panel.frame.width / 2
        let left = area.minX + inset
        let rightmost = max(left, area.maxX - inset)
        guard precisePosition.y <= area.minY + 31,
              let target = RoamCadence.floorDestination(from: origin, cursor: cursor, range: left...rightmost,
                                                          distance: wantsHop ? 139 : CGFloat.random(in: 142...228)) else {
            roamCadence.retry(at: tick)
            return
        }
        let destination = CGPoint(x: target - inset, y: precisePosition.y)
        if wantsHop, RoamCadence.hopIsClear(from: origin, to: CGPoint(x: target, y: origin.y + 36), cursor: cursor) {
            takeOff(to: destination, then: .idle)
        } else {
            strollTarget = destination.x
            strollToNap = false
            right = target > origin.x
            start(.stroll, for: 6)
        }
    }

    private func think(at tick: TimeInterval, cursor: CGPoint) {
        guard aware, !hidden, let model, tick >= nextSample else { return }
        nextSample = tick + 1.5
        guard let sample = ActivitySample.current() else { return }
        lastActivity = sample
        memory.observe(sample, at: tick)
        returnGreeting.observe(idle: sample.idle, at: tick)
        let ledges = desktopOnly || paused ? [] : WindowLedge.visible(in: screenBounds)
        let sides = desktopOnly || paused ? [] : WindowCling.visible(in: screenBounds)
        if !desktopOnly && !paused {
            windowVisits.see(Set(ledges.map(\.window)).union(sides.map(\.window)), at: tick)
        }
        let restingAwake = sample.canPlay && (pose == .sit || pose == .loaf) && tick - began >= 1.2
        guard !paused, !nestRest, !desktopOnly, tick >= nextDecision, pointerStart == nil,
              pose == .idle || restingAwake || (pose == .cling && edgeStayUntil != nil),
              flight == nil, pendingTouch == nil, edgeTravel == nil, tick >= (edgeStayUntil ?? 0),
              followingUntil <= tick else { return }
        nextDecision = tick + (sample.canPlay ? 3 : 5)
        var eligible = memory.eligible(now: tick, sample: sample)
        if fatigue > 0.55 { eligible.append(.rest) }
        let target = eligible.contains(.peek) ? windowTarget(owner: sample.pid, cursor: cursor) : nil
        if target == nil { eligible.removeAll { $0 == .peek } }

        let calm = (sample.kind == .other && (3...93).contains(sample.idle))
            || (sample.kind == .work && (12...93).contains(sample.idle))
        let favorite = calm ? windowVisits.favorite(in: ledges, from: midpoint, awayFrom: cursor) : nil
        if favorite != nil { eligible.append(.favoritePerch) }

        var inspection: WindowTarget?
        if tick >= nextInspect && (calm || sample.kind == .chat && sample.idle >= 4) {
            let pending = windowVisits.inspections(at: tick)
            let top = ledges.filter {
                pending.contains($0.window) && hypot($0.center(near: cursor.x) - cursor.x, $0.y - cursor.y) >= 145
            }.min { abs($0.center(near: midpoint.x) - midpoint.x) < abs($1.center(near: midpoint.x) - midpoint.x) }
            if let top {
                inspection = .top(top)
            } else if let side = sides.first(where: {
                pending.contains($0.window) && hypot($0.origin.x + 100 - cursor.x, $0.origin.y + 44 - cursor.y) >= 172
            }) {
                inspection = .side(side)
            }
        }
        if inspection != nil { eligible.append(.inspectWindow) }

        let returning = sample.idle < 23 && returnGreeting.available(at: tick)
        if returning { eligible.append(.greet) }
        let energy = max(0, 1 - fatigue)
        let canZoom = calm && tick >= nextZoom && energy >= 0.69 && screenBounds.width >= 540
            && perch == nil && clinging == nil && precisePosition.y <= screenBounds.minY + 28
        if canZoom { eligible.append(.zoomies) }

        let proximity = max(0, 1 - hypot(midpoint.x - cursor.x, midpoint.y - cursor.y) / 700)
        let context = memory.features(now: tick, idle: sample.idle, ledge: target != nil, proximity: proximity) + [fatigue]
        let signals = MiliHabitSignals(favoritePerch: favorite?.familiarity ?? 0, newWindow: inspection != nil,
                                       returning: returning, zoomEnergy: canZoom ? energy : 0)
        let decision = model.choose(context, among: eligible, draw: Double.random(in: 0..<1), habits: signals)
        switch decision {
        case .quiet: return
        case .nuzzle:
            guard nuzzle(at: cursor) else { return }
        case .peek:
            guard let target else { return }
            observeWindow(target, duration: sample.kind.peekDuration ?? Double.random(in: 3.7...6.4), spontaneous: true)
        case .play: ownPlay(awayFrom: cursor)
        case .rest: requestNap(quiet: false)
        case .favoritePerch:
            guard let favorite else { return }
            peek(on: favorite.ledge, duration: Double.random(in: 6.0...10.0), spontaneous: true,
                 center: windowVisits.rememberedCenter(favorite.ledge))
        case .inspectWindow:
            guard let inspection else { return }
            nextInspect = tick + 20
            inspectWindow(inspection)
        case .greet:
            returnGreeting.greeted()
            right = cursor.x >= midpoint.x
            start(.greet, for: 2.0)
        case .zoomies:
            guard beginZoom(awayFrom: cursor) else { return }
            nextZoom = tick + Double.random(in: 128...218)
        }
        memory.record(decision, at: tick)
    }

    private func updateFatigue(_ elapsed: TimeInterval) {
        let rate: Double
        switch pose {
        case .sleep: rate = -0.023
        case .zoom: rate = 0.079
        case .leap, .play, .bat: rate = 0.016
        case .stroll, .follow, .roll, .edgeCrawl: rate = 0.011
        case .cling, .peek, .nuzzle: rate = 0.0022
        default: rate = 0.00065
        }
        fatigue = max(0.04, min(1, fatigue + elapsed * rate))
    }

    private func follow(_ cursor: CGPoint, elapsed: TimeInterval, at tick: TimeInterval) {
        if pose == .turn && tick < deadline { return }
        if pose == .turn && approachGoal != nil { start(.follow) }
        if tick >= nextAim {
            nextAim = tick + Double.random(in: 0.68...1.05)
            let moved = lastAimCursor.map { hypot(cursor.x - $0.x, cursor.y - $0.y) >= 70 } ?? true
            let distance = hypot(cursor.x - midpoint.x, cursor.y - midpoint.y)
            if moved, distance > 82, screenBounds.contains(cursor) {
                let heading = cursor.x >= midpoint.x
                let reversing = pose == .follow && speed > 0.34 && heading != right
                right = heading
                lastAimCursor = cursor
                let offset: CGFloat = right ? -63 : 63
                let goal = CGPoint(x: cursor.x + offset - panel.frame.width / 2, y: cursor.y - 44)
                approachGoal = clamped(goal, in: screenBounds)
                if reversing {
                    start(.turn, for: 0.18)
                    return
                }
                if pose != .follow { start(.follow) }
            }
        }
        guard let target = approachGoal else { return }
        let dx = target.x - precisePosition.x, dy = target.y - precisePosition.y
        let distance = hypot(dx, dy)
        if distance < 9 {
            approachGoal = nil
            start(.idle, for: 1.3)
            return
        }
        let targetRate = min(375, max(48, distance * 3.3))
        followVelocity += (targetRate - followVelocity) * min(1, elapsed * 12)
        let step = min(distance, followVelocity * elapsed)
        let mix = step / distance
        speed = min(1, followVelocity / 340)
        place(CGPoint(x: precisePosition.x + dx * mix, y: precisePosition.y + dy * mix))
    }

    private func blinking(at tick: TimeInterval) -> CGFloat {
        if tick >= nextBlink {
            blinkStarted = tick
            nextBlink = tick + Double.random(in: 3.6...6.9)
        }
        let elapsed = tick - blinkStarted
        let quick = max(0, min(1, min(elapsed / 0.065, (0.26 - elapsed) / 0.13)))
        if pose != .nuzzle { return quick }
        let age = tick - began
        let slow = max(0, min(1, min((age - 0.07) / 0.23, (1.20 - age) / 0.33)))
        return max(quick, slow)
    }

    private func update() {
        let tick = now
        let delta = tick - lastTick
        let elapsed = min(0.08, delta)
        lastTick = tick
        let cursor = NSEvent.mouseLocation
        let sweep = lastCursorPosition.map { CursorSweep(from: $0, to: cursor, seconds: delta) }
        lastCursorPosition = cursor
        let near = view.hitsCat(panel.convertPoint(fromScreen: cursor))
        if near, hoveredSince == nil { hoveredSince = tick }
        if !near { hoveredSince = nil }
        updateFatigue(elapsed)
        if let stroke = pettingPoint(sweep, at: tick, overFur: near, buttonsDown: NSEvent.pressedMouseButtons != 0) {
            reactToTouch(.stroke, at: stroke, time: tick)
        }
        if pointerStart == nil {
            performPendingTouch(at: tick)
            reactToSweep(sweep, at: tick)
            if let dash {
                updateDash(dash, at: tick)
            } else if let flight {
                updateFlight(flight, tick: tick)
            } else if edgeTravel != nil {
                updateEdgePatrol(at: tick, elapsed: elapsed)
            } else if pose == .landing {
                if tick >= deadline { finishLanding() }
            } else if pose == .sleep {
                if !nestRest { keepOnLedge(at: tick) }
                if !quietNap && tick >= deadline { wake() }
            } else if pose == .nestKnead {
                if tick >= deadline { start(.nestTurn, for: quietNap ? 0.53 : 0.71) }
            } else if pose == .nestTurn {
                if tick >= deadline { beginSleep(inNest: true) }
            } else if pose == .turn && !zoomGoals.isEmpty {
                if tick >= deadline { nextZoomLeg() }
            } else if followingUntil > tick {
                follow(cursor, elapsed: elapsed, at: tick)
                if approachGoal == nil && tick >= deadline { start(.idle, for: 1.4) }
            } else {
                if followingUntil != 0 { stopFollowing() }
                keepOnLedge(at: tick)
                keepOnSide(at: tick)
                if pose == .stroll {
                    let dx = strollTarget - precisePosition.x
                    let targetRate = min(strollToNap ? 186 : 104, max(26, abs(dx) * 3.5))
                    strollVelocity += (targetRate - strollVelocity) * min(1, elapsed * 9)
                    let step = min(abs(dx), strollVelocity * elapsed)
                    speed = min(0.77, strollVelocity / 220)
                    place(CGPoint(x: precisePosition.x + (dx >= 0 ? step : -step), y: precisePosition.y))
                    if step == abs(dx) {
                        if strollToNap {
                            strollToNap = false
                            takeOff(to: napPosition, then: .sleep)
                        } else {
                            start(.idle)
                        }
                    }
                }
                if tick >= deadline && !nestRest {
                    switch pose {
                    case .cling:
                        if edgeStayUntil != nil {
                            start(.cling, for: 4.5)
                        } else {
                            clinging = nil
                            descend()
                        }
                    case .glance where leavingNest:
                        leavingNest = false
                        let floor = CGPoint(x: precisePosition.x - 78, y: screenBounds.minY + 8)
                        takeOff(to: clamped(floor, in: screenBounds), then: .idle)
                    case .tailFlick where tick >= walkAwayAt:
                        walkAwayAt = .infinity
                        if paused {
                            start(.idle)
                        } else if perch != nil || clinging != nil {
                            descend()
                        } else {
                            let x = precisePosition.x + (right ? 126 : -126)
                            strollTarget = clamped(CGPoint(x: x, y: precisePosition.y), in: screenBounds).x
                            start(.stroll, for: 2.0)
                        }
                    case .idle, .nuzzle:
                        if !paused, flight == nil, perch == nil, clinging == nil, precisePosition.y > screenBounds.minY + 32 {
                            descend()
                        } else if flight == nil && !paused && (desktopOnly || !aware || model == nil) && pose == .idle {
                            ownPlay()
                        } else if flight == nil {
                            start(.idle)
                        }
                    case .peek: start(.sit, for: 2.9)
                    case .sniff:
                        if clinging != nil { start(.cling, for: 2.65) } else { start(.peek, for: 3.30) }
                    default:
                        if flight == nil { start(.idle) }
                    }
                }
            }
        }
        ambientRoam(at: tick, cursor: cursor)
        think(at: tick, cursor: cursor)

        let tossAge = tick - tossBegan
        let toss: CGFloat = tossAge < 1.25 ? sin(tossAge * 6.6) * 0.13 * max(0, 1 - tossAge / 1.25) : 0
        view.show(pose, age: max(0, tick - began), facingRight: right, pace: speed, blink: blinking(at: tick),
                  voice: catVoice, toss: toss, nestFrame: nestFrameInCat, motionTime: tick)
        let hit = view.hitsCat(panel.convertPoint(fromScreen: cursor))
        let pass = pose == .leap || (pointerStart == nil && !hit)
        if panel.ignoresMouseEvents != pass { panel.ignoresMouseEvents = pass }
        let tray = nestView.hitsNest(at: nestPanel.convertPoint(fromScreen: cursor))
        if nestPanel.ignoresMouseEvents == tray { nestPanel.ignoresMouseEvents = !tray }
    }

    func press(at cursor: CGPoint) {
        guard pose != .leap, view.hitsCat(panel.convertPoint(fromScreen: cursor)) else { return }
        petting.cancel()
        pointerStart = cursor
        dragStart = panel.frame.origin
        dragging = false
    }

    func drag(to cursor: CGPoint) {
        guard let pointerStart, !nestRest, pose != .sleep else { return }
        let dx = cursor.x - pointerStart.x, dy = cursor.y - pointerStart.y
        guard dragging || hypot(dx, dy) >= 8 else { return }
        if !dragging {
            flight = nil
            clearEdgePatrol()
            perch = nil
            clinging = nil
            pendingTouch = nil
            stopFollowing()
            clearDash()
            start(.idle)
            dragging = true
        }
        let area = NSScreen.screens.first(where: { $0.frame.contains(cursor) })?.visibleFrame ?? screenBounds
        place(clamped(CGPoint(x: dragStart.x + dx, y: dragStart.y + dy), in: area))
    }

    func release(at cursor: CGPoint) {
        guard pointerStart != nil else { return }
        pointerStart = nil
        if dragging {
            dragging = false
            if !settleDrop(at: cursor) {
                start(.idle, for: 1.5)
            }
        } else {
            reactToTouch(.tap, at: cursor, time: now)
        }
    }

    private func pettingPoint(_ sweep: CursorSweep?, at tick: TimeInterval, overFur: Bool, buttonsDown: Bool) -> CGPoint? {
        let canPet = !hidden && pointerStart == nil && !buttonsDown && !nestRest && pose != .sleep
            && !leavingNest && flight == nil && pose != .landing
        let onFur = canPet && overFur && sweep.map { view.hitsCat(panel.convertPoint(fromScreen: $0.from)) } == true
        guard petting.record(sweep, at: tick, onFur: onFur), let point = sweep?.to,
              NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == panel.windowNumber else { return nil }
        return point
    }

    private func reactToTouch(_ input: TouchInput, at pointer: CGPoint, time tick: TimeInterval,
                              draw: Double = Double.random(in: 0..<1)) {
        if leavingNest || (pose == .tailFlick && walkAwayAt.isFinite) { return }
        let asleep = nestRest || pose == .sleep
        let depth = asleep ? max(0.17, 0.79 - max(0, tick - began - 5) / 105) : 0
        let working = lastActivity.map { $0.kind == .work && $0.keyboardIdle < 9 } ?? false
        let values = touchMemory.contact(at: tick, asleep: asleep, depth: depth, paused: paused,
                                         working: working, moving: pose == .follow || pose == .stroll,
                                         meowAgo: tick - lastMeow, hover: tick - (hoveredSince ?? tick))
        var allowed: [TouchChoice]
        if asleep {
            allowed = [.ignore, .doze, .wake]
        } else if input == .stroke {
            allowed = [.ignore, .glance, .nuzzle]
        } else {
            allowed = [.ignore, .glance, .nuzzle, .annoyed]
            if tick - lastMeow >= 11 { allowed.append(.meow) }
            if !paused, clinging == nil { allowed.append(contentsOf: [.approach, .play]) }
        }
        let choice: TouchChoice
        if aware, let temperament {
            choice = temperament.decide(values, allowed: allowed, input: input, draw: draw)
        } else {
            choice = TouchMemory.fallback(values, allowed: allowed, input: input, draw: draw)
        }
        guard choice != .ignore else { return }
        if let queued = pendingTouch, queued.asleep == asleep {
            guard choice == .annoyed, queued.action != .annoyed else { return }
            pendingTouch = PendingTouch(action: choice, when: queued.when, asleep: asleep, pointer: pointer)
        } else {
            let due = tick + Double.random(in: 0.09...0.23)
            pendingTouch = PendingTouch(action: choice, when: due, asleep: asleep, pointer: pointer)
        }
    }

    private func performPendingTouch(at tick: TimeInterval) {
        guard let waiting = pendingTouch, tick >= waiting.when else { return }
        guard waiting.asleep == (nestRest || pose == .sleep) else { pendingTouch = nil; return }
        guard flight == nil, pose != .landing else { return }
        pendingTouch = nil
        apply(waiting.action, pointer: waiting.pointer, at: tick)
    }

    private func apply(_ action: TouchChoice, pointer: CGPoint, at tick: TimeInterval, audible: Bool = true) {
        touchMemory.responded(action, at: tick)
        if action != .ignore && action != .doze {
            if action != .approach { stopFollowing() }
            clearDash()
            if edgeTravel != nil { edgeTravel = .rest(until: tick + 2.05) }
        }
        switch action {
        case .ignore: return
        case .doze:
            if pose == .sleep { tossBegan = tick }
        case .wake: wake()
        case .glance:
            if clinging == nil { right = pointer.x >= midpoint.x }
            start(clinging == nil ? .glance : .cling, for: 1.2)
        case .nuzzle:
            if clinging == nil { right = pointer.x >= midpoint.x }
            start(clinging == nil ? .nuzzle : .cling, for: 1.8)
        case .meow:
            if audible, let sound {
                sound.volume = 0.58
                sound.stop()
                sound.play()
            }
            lastMeow = tick
            start(clinging == nil ? .glance : .cling, for: 1.1, voice: .meow)
        case .approach:
            guard !paused else { return }
            clearEdgePatrol()
            perch = nil
            clinging = nil
            nextAim = tick + 0.16
            followingUntil = tick + Double.random(in: 3...7)
            lastAimCursor = nil
            approachGoal = nil
            start(.glance, for: 1.1)
        case .annoyed:
            if clinging != nil {
                pauseOnEdge(for: 2.6)
                return
            }
            right = pointer.x < midpoint.x
            walkAwayAt = tick + 0.8
            start(.tailFlick, for: 1.10)
        case .play:
            let response = reactions.randomElement()!
            start(response.0, for: response.1)
        }
    }

    #if WATER_TESTING
    private func touchTest() {
        timer?.invalidate()
        roamCadence.reset(at: .infinity)
        moveToFloor(at: screenBounds.midX)
        view.show(.idle, age: 0, facingRight: true, pace: 0, blink: 0, voice: nil, toss: 0)
        view.displayIfNeeded()
        panel.ignoresMouseEvents = false

        let fur = CGPoint(x: 104, y: 43)
        let inside = panel.convertPoint(toScreen: fur)
        func event(_ kind: NSEvent.EventType, at point: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: now,
                               windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                               clickCount: 1, pressure: 0)!
        }
        view.mouseDown(with: event(.leftMouseDown, at: CGPoint(x: 2, y: 145)))
        precondition(pointerStart == nil)
        view.mouseDown(with: event(.leftMouseDown, at: fur))
        precondition(pointerStart == inside)
        view.mouseDragged(with: event(.leftMouseDragged, at: CGPoint(x: fur.x + 3, y: fur.y)))
        precondition(!dragging)
        view.mouseUp(with: event(.leftMouseUp, at: fur))
        precondition(pointerStart == nil)
        let origin = precisePosition
        view.mouseDown(with: event(.leftMouseDown, at: fur))
        view.mouseDragged(with: event(.leftMouseDragged, at: CGPoint(x: fur.x + 30, y: fur.y + 25)))
        precondition(dragging && precisePosition.x - origin.x >= 29)
        view.mouseUp(with: event(.leftMouseUp, at: fur))
        precondition(pointerStart == nil && !dragging && pendingTouch == nil)
        moveToFloor(at: screenBounds.midX)
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12))

        let tick = now
        let path = (0...10).map { panel.convertPoint(toScreen: CGPoint(x: 90 + $0 * 3, y: 43)) }
        func stroke(from start: TimeInterval, seconds: TimeInterval, button: Bool = false,
                    stationary: Bool = false) -> CGPoint? {
            for i in 1..<path.count {
                let cursor = stationary ? path[0] : path[i]
                let last = stationary ? path[0] : path[i - 1]
                let segment = CursorSweep(from: last, to: cursor, seconds: seconds)
                let overFur = view.hitsCat(panel.convertPoint(fromScreen: cursor))
                if let point = pettingPoint(segment, at: start + Double(i) * seconds,
                                            overFur: overFur, buttonsDown: button) { return point }
            }
            return nil
        }
        precondition(stroke(from: tick, seconds: 0.025, stationary: true) == nil)
        precondition(stroke(from: tick + 1, seconds: 0.006) == nil)
        precondition(stroke(from: tick + 2, seconds: 0.025, button: true) == nil)
        guard let pet = stroke(from: tick + 3, seconds: 0.025) else {
            let hits = path.map { view.hitsCat(panel.convertPoint(fromScreen: $0)) }
            let windows = path.map { NSWindow.windowNumber(at: $0, belowWindowWithWindowNumber: 0) }
            preconditionFailure("Intentional stroke should hit live cat panel \(panel.windowNumber), got \(hits) / \(windows)")
        }
        precondition(stroke(from: tick + 4, seconds: 0.025) == nil)

        aware = true
        precondition(temperament != nil)
        touchMemory = TouchMemory()
        reactToTouch(.stroke, at: pet, time: tick + 4, draw: 0.96)
        precondition(pendingTouch?.action == .nuzzle)
        performPendingTouch(at: tick + 4.3)
        precondition(pose == .nuzzle)

        aware = false
        touchMemory = TouchMemory()
        start(.idle)
        reactToTouch(.tap, at: pet, time: tick + 8, draw: 0.55)
        guard let due = pendingTouch?.when else { preconditionFailure("Tap should respond without AI") }
        reactToTouch(.tap, at: pet, time: tick + 8.015, draw: 0)
        precondition(pendingTouch?.when == due)
        for i in 2...7 {
            reactToTouch(.tap, at: pet, time: tick + 8 + Double(i) * 0.016, draw: 0.999)
        }
        precondition(pendingTouch?.action == .annoyed && pendingTouch?.when == due)
        performPendingTouch(at: due)
        precondition(pose == .tailFlick)

        walkAwayAt = .infinity
        beginSleep(inNest: false)
        precondition(stroke(from: tick + 13, seconds: 0.025) == nil)
        reactToTouch(.tap, at: pet, time: tick + 13, draw: 0)
        precondition(pose == .sleep && pendingTouch == nil)
        print("PASS: live AppKit event coordinates, soft strokes, pass-through, drag threshold, AI and fallback response, rapid taps and deep sleep")
        NSApp.terminate(nil)
    }

    private func smokeTest() {
        roamCadence.reset(at: .infinity)
        precondition(panel.isVisible && !panel.isOpaque && !panel.canBecomeKey && nestPanel.isVisible)
        precondition(!view.hitsCat(CGPoint(x: 2, y: 145)) && sound != nil)
        precondition(view.hitsCat(CGPoint(x: 104, y: 43)))
        let before = precisePosition
        let target = CGPoint(x: screenBounds.minX + 90, y: screenBounds.midY)
        apply(.ignore, pointer: target, at: now, audible: false)
        precondition(pose == .idle && followingUntil == 0)
        apply(.approach, pointer: target, at: now, audible: false)
        precondition((2.98...7).contains(followingUntil - now))
        follow(target, elapsed: 0.07, at: now + 0.30)
        let aimed = approachGoal
        precondition(aimed != nil && hypot(before.x - precisePosition.x, before.y - precisePosition.y) > 5)
        follow(CGPoint(x: target.x + 300, y: target.y), elapsed: 0.05, at: now + 0.32)
        precondition(approachGoal == aimed)
        stopFollowing()
        precondition(followingUntil == 0 && pose == .idle)

        place(napPosition)
        let trayClick = NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: now,
                                          windowNumber: nestPanel.windowNumber, context: nil,
                                          eventNumber: 0, clickCount: 1, pressure: 0)!
        nestView.mouseUp(with: trayClick)
        precondition(quietNap && pose == .nestKnead && nestFrameInCat != nil && nestView.inUse)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.35))
        precondition(pose == .sleep)
        // Even bringing the bed to the front within its own level cannot cover the cat.
        nestPanel.orderFrontRegardless()
        precondition(panel.level.rawValue == nestPanel.level.rawValue + 1)
        let activeWindows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let ids = activeWindows.compactMap { $0[kCGWindowNumber as String] as? Int }
        guard let catOrder = ids.firstIndex(of: panel.windowNumber),
              let nestOrder = ids.firstIndex(of: nestPanel.windowNumber) else {
            preconditionFailure("Missing visible cat or bed panels during sleep")
        }
        precondition(catOrder < nestOrder)
        let startTime = tossBegan
        apply(.doze, pointer: target, at: now, audible: false)
        precondition(quietNap && pose == .sleep && tossBegan != startTime)
        apply(.wake, pointer: target, at: now, audible: false)
        precondition(!quietNap && pose == .glance && !nestView.inUse)
        let sleepBox = nestView.imageRect
        precondition(sleepBox.width > 119 && nestFrameInCat?.width == sleepBox.width)
        apply(.annoyed, pointer: target, at: now, audible: false)
        precondition(pose == .tailFlick && followingUntil == 0)

        let mode = NSMenuItem()
        toggleDesktop(mode)
        precondition(desktopOnly && panel.level.rawValue < Int(CGWindowLevelForKey(.normalWindow)))
        precondition(panel.level.rawValue == nestPanel.level.rawValue + 1)
        toggleDesktop(mode)
        print("PASS: click hit areas and meow, 3–7s intermittent follow, nest layout, doze, wake and annoyed reactions, desktop-only mode")
        NSApp.terminate(nil)
    }

    private func habitsTest() {
        var visits = WindowVisits()
        visits.see([11], at: 1)
        precondition(visits.inspections(at: 3).isEmpty)
        visits.see([11, 12], at: 4)
        precondition(visits.inspections(at: 4.8).isEmpty)
        precondition(visits.inspections(at: 5.4) == [12])
        visits.inspected(12)
        visits.see([11], at: 6)
        visits.see([11, 12], at: 7)
        precondition(visits.inspections(at: 10).isEmpty)

        let left = WindowLedge(window: 11, owner: 9, y: 570, left: 12, centers: 100...475)
        visits.visit(left, center: 420, at: 11)
        precondition(visits.favorite(in: [left], from: .zero, awayFrom: .zero) == nil)
        visits.visit(left, center: 405, at: 12)
        precondition(visits.rememberedCenter(left)! > 375)
        precondition(visits.favorite(in: [left], from: .zero, awayFrom: .zero)?.ledge.window == 11)
        precondition(visits.favorite(in: [left], from: .zero, awayFrom: CGPoint(x: 410, y: 570)) == nil)

        var greeting = ReturnGreeting()
        greeting.observe(idle: 25, at: 50)
        greeting.observe(idle: 0, at: 52)
        precondition(!greeting.available(at: 54))
        greeting.observe(idle: 120, at: 200)
        greeting.observe(idle: 1, at: 202)
        precondition(greeting.available(at: 206))
        greeting.greeted()
        precondition(!greeting.available(at: 206))

        let tail = CGPoint(x: 100, y: 100)
        precondition(CursorSweep(from: CGPoint(x: 70, y: 100), to: CGPoint(x: 138, y: 100), seconds: 0.03).threatens(tail))
        precondition(!CursorSweep(from: CGPoint(x: 70, y: 100), to: CGPoint(x: 138, y: 100), seconds: 0.2).threatens(tail))
        precondition(!CursorSweep(from: CGPoint(x: 70, y: 143), to: CGPoint(x: 138, y: 143), seconds: 0.03).threatens(tail))
        precondition(JumpCaution.considers(from: .zero, to: CGPoint(x: 20, y: 290), fatigue: 0.6))
        precondition(JumpCaution.backsOff(from: .zero, to: CGPoint(x: 20, y: 290), fatigue: 0.8, draw: 0.10))
        precondition(!JumpCaution.backsOff(from: .zero, to: CGPoint(x: 20, y: 290), fatigue: 0.8, draw: 0.92))

        let area = screenBounds
        moveToFloor(at: area.midX)
        let direction = right ? -1.0 : 1.0
        let currentTail = CGPoint(x: midpoint.x + 53 * direction, y: panel.frame.minY + 25)
        let passing = CursorSweep(from: CGPoint(x: currentTail.x - 52, y: currentTail.y),
                                  to: CGPoint(x: currentTail.x + 24, y: currentTail.y), seconds: 0.035)
        aware = true
        reactToSweep(passing, at: now)
        precondition(pose == .startled && dash != nil)
        let dodge = dash!
        updateDash(dodge, at: dodge.began + dodge.duration + 0.03)
        precondition(pose == .glance)
        precondition(abs(precisePosition.x - dodge.start.x) >= 18)
        moveToFloor(at: area.midX)
        precondition(beginZoom(awayFrom: .zero) && pose == .zoom)
        for leg in 0..<3 {
            let active = dash!
            precondition(area.contains(CGPoint(x: active.goal.x + 100, y: active.goal.y + 30)))
            updateDash(active, at: active.began + active.duration + 0.025)
            if leg < 2 {
                precondition(pose == .turn)
                nextZoomLeg()
            }
        }
        precondition(dash == nil && zoomGoals.isEmpty && pose == .sit)
        print("PASS: preferred corner memory, one inspection per window, one return greeting, cursor dodge, considered jump and a bounded three-leg zoom")
        NSApp.terminate(nil)
    }

    private func edgeTest(ids: [CGWindowID]) {
        guard ids.count >= 2 else { preconditionFailure("Provide a top fixture and side fixture") }
        aware = false
        let area = screenBounds
        guard let ledge = WindowLedge.visible(in: area).first(where: { $0.window == ids[0] }),
              let side = WindowCling.visible(in: area).first(where: { $0.window == ids[1] && $0.onLeft }) else {
            preconditionFailure("Missing window edge fixtures")
        }
        let center = (ledge.centers.lowerBound + ledge.centers.upperBound) / 2
        let topDrop = CGPoint(x: center, y: ledge.y + 43)
        let width = panel.frame.width
        place(CGPoint(x: center - width / 2, y: ledge.y - WaterCatMetrics.feet - 40))
        precondition(settleDrop(at: topDrop) && perch?.window == ledge.window && flight == nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.82))
        precondition(pose == .stroll || pose == .peek)
        precondition(abs(precisePosition.y + WaterCatMetrics.feet - ledge.y) < 2)
        precondition(abs(midpoint.x - center) >= 25 && perch?.window == ledge.window && flight == nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.82))
        precondition(perch?.window == ledge.window && flight == nil)

        moveToFloor(at: area.midX)
        let y = side.span.lowerBound + min(65, (side.span.upperBound - side.span.lowerBound) * 0.25)
        let cursor = CGPoint(x: side.edge + 14, y: y + 61)
        place(CGPoint(x: side.edge - width / 2 + 14, y: y))
        precondition(settleDrop(at: cursor) && clinging?.window == side.window && flight == nil)
        let caught = edgeDropAnchor
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.91))
        precondition(pose == .edgeCrawl || pose == .cling || pose == .stroll)
        precondition(hypot(precisePosition.x - caught.x, precisePosition.y - caught.y) >= 24)
        precondition((clinging?.window == side.window || perch?.window == side.window) && flight == nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 2.7))
        precondition((clinging?.window == side.window || perch?.window == side.window) && flight == nil)
        print("PASS: drop near titlebar and window side, supported movement after release, and sustained window hold")

        moveToFloor(at: area.midX)
        let floorStart = precisePosition
        let safeCursor = CGPoint(x: area.minX, y: area.maxY - 12)
        roamCadence.reset(at: now - 30, draw: 0)
        ambientRoam(at: now + 0.8, cursor: safeCursor)
        precondition(pose == .stroll && abs(strollTarget - floorStart.x) >= 54)
        print("PASS: independent floor roaming during active keyboard context")
        NSApp.terminate(nil)
    }

    private func windowTest(ids: [CGWindowID]) {
        roamCadence.reset(at: .infinity)
        precondition(ids.count == 2 || ids.count == 3)
        aware = false
        guard let ledge = WindowLedge.visible(in: screenBounds).first(where: { $0.window == ids[1] }) else {
            preconditionFailure("No visible ledge for fixture")
        }
        peek(on: ledge, duration: 5)
        precondition(pose == .consider)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 2.45))
        precondition(pose == .peek && perch?.window == ledge.window)
        precondition(abs(panel.frame.minY + WaterCatMetrics.feet - ledge.y) <= 1)
        let cursor = CGPoint(x: screenBounds.midX - 120, y: screenBounds.midY)
        precondition(nuzzle(at: cursor))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 2.1))
        precondition(pose == .nuzzle && panel.frame.contains(cursor))
        requestNap(quiet: false)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 3.75))
        precondition(pose == .sleep && !quietNap && nestView.inUse)
        precondition(hypot(precisePosition.x - napPosition.x, precisePosition.y - napPosition.y) < 1)
        wake()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 3.65))
        let sideID = ids.last!
        guard let candidate = WindowCling.visible(in: screenBounds).first(where: { $0.window == sideID }) else {
            preconditionFailure("Missing fixture side")
        }
        let side: WindowCling
        if ids.count == 3 {
            guard case .side(let actual) = windowTarget(owner: candidate.owner, cursor: cursor) else {
                preconditionFailure("Maximized fixture should use the side")
            }
            side = actual
        } else {
            side = candidate
        }
        observeWindow(.side(side), duration: 5)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 2.4))
        precondition(pose == .cling && clinging?.window == side.window)
        print("PASS: real top and side landings, considered jump, cursor nuzzle, and settled return to bed")
        NSApp.terminate(nil)
    }
    #endif
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let directory: URL
#if WATER_TESTING
if let i = CommandLine.arguments.firstIndex(of: "--assets"), CommandLine.arguments.count > i + 1 {
    directory = URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true)
} else {
    directory = Bundle.main.resourceURL!
}
#else
directory = Bundle.main.resourceURL!
#endif
guard let watercolor = WatercolorArt(directory: directory) else {
    fputs("Watercolor artwork missing from app resources.\n", stderr)
    exit(1)
}
let cat = WatercolorCat(art: watercolor, assets: directory)
application.delegate = cat
application.run()

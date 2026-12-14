import AppKit
import CoreAudio

enum CatActivity: Equatable {
    case work, chat, mail, video, other

    var peekDuration: TimeInterval? {
        switch self {
        case .chat: return 3.6
        case .mail: return 2.7
        case .video: return 7.0
        case .work, .other: return nil
        }
    }
}

struct ActivitySample {
    let pid: pid_t
    let kind: CatActivity
    let idle: TimeInterval
    let keyboardIdle: TimeInterval

    init(pid: pid_t, kind: CatActivity, idle: TimeInterval, keyboardIdle: TimeInterval? = nil) {
        self.pid = pid
        self.kind = kind
        self.idle = idle
        self.keyboardIdle = keyboardIdle ?? idle
    }

    var canPlay: Bool {
        guard idle < 145 else { return false }
        switch kind {
        case .other: return idle >= 2 && keyboardIdle >= 4
        case .video: return idle >= 3.5 && keyboardIdle >= 7
        case .work, .chat, .mail: return idle >= 6 && keyboardIdle >= 9
        }
    }

    private static let chatApps: Set<String> = [
        "com.apple.ichat", "ru.keepcoder.telegram", "org.telegram.desktop", "com.tencent.xinwechat",
        "com.tinyspeck.slackmacgap", "com.hnc.discord", "org.whispersystems.signal-desktop",
        "com.whatsapp", "com.whatsapp.whatsapp", "com.microsoft.teams2", "com.microsoft.teams", "us.zoom.xos"
    ]
    private static let mailApps: Set<String> = [
        "com.apple.mail", "com.microsoft.outlook", "org.mozilla.thunderbird", "com.readdle.smartemail-mac",
        "com.mimestream.mimestream", "com.superhuman.superhuman"
    ]
    private static let videoApps: Set<String> = [
        "com.apple.quicktimeplayerx", "com.apple.tv", "org.videolan.vlc", "com.colliderli.iina"
    ]
    private static let browsers: Set<String> = [
        "com.apple.safari", "com.google.chrome", "com.microsoft.edgemac", "org.mozilla.firefox",
        "com.brave.browser", "company.thebrowser.browser", "com.kagi.kagimac"
    ]
    private static let idleApps: Set<String> = ["com.apple.finder", "com.apple.loginwindow"]

    static func current() -> Self? {
        guard let app = NSWorkspace.shared.frontmostApplication, let identifier = app.bundleIdentifier?.lowercased(),
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }

        func since(_ event: CGEventType) -> TimeInterval {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: event)
        }
        let keyboardIdle = since(.keyDown)
        let idle = min(keyboardIdle, since(.mouseMoved), since(.leftMouseDown), since(.rightMouseDown), since(.scrollWheel))
        let kind: CatActivity
        if chatApps.contains(identifier) {
            kind = .chat
        } else if mailApps.contains(identifier) {
            kind = .mail
        } else if videoApps.contains(identifier) {
            kind = .video
        } else if browsers.contains(identifier), keyboardIdle >= 5, #available(macOS 14.2, *),
                  hasBrowserAudio(pid: app.processIdentifier, bundle: identifier) {
            kind = .video
        } else {
            kind = idleApps.contains(identifier) ? .other : .work
        }
        return Self(pid: app.processIdentifier, kind: kind, idle: idle, keyboardIdle: keyboardIdle)
    }

    @available(macOS 14.2, *)
    private static func hasBrowserAudio(pid: pid_t, bundle: String) -> Bool {
        func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                       mElement: kAudioObjectPropertyElementMain)
        }
        let system = AudioObjectID(kAudioObjectSystemObject)
        var listAddress = address(kAudioHardwarePropertyProcessObjectList)
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &listAddress, 0, nil, &bytes) == noErr,
              bytes >= MemoryLayout<AudioObjectID>.size else { return false }
        var processes = [AudioObjectID](repeating: 0, count: Int(bytes) / MemoryLayout<AudioObjectID>.size)
        let status = processes.withUnsafeMutableBufferPointer {
            AudioObjectGetPropertyData(system, &listAddress, 0, nil, &bytes, $0.baseAddress!)
        }
        guard status == noErr else { return false }

        for process in processes {
            var outputAddress = address(kAudioProcessPropertyIsRunningOutput)
            var output: UInt32 = 0
            var size = UInt32(MemoryLayout.size(ofValue: output))
            guard AudioObjectGetPropertyData(process, &outputAddress, 0, nil, &size, &output) == noErr,
                  output != 0 else { continue }
            var pidAddress = address(kAudioProcessPropertyPID)
            var processID: pid_t = 0
            size = UInt32(MemoryLayout.size(ofValue: processID))
            if AudioObjectGetPropertyData(process, &pidAddress, 0, nil, &size, &processID) == noErr,
               processID == pid { return true }

            var bundleAddress = address(kAudioProcessPropertyBundleID)
            var result: Unmanaged<CFString>?
            size = UInt32(MemoryLayout.size(ofValue: result))
            if AudioObjectGetPropertyData(process, &bundleAddress, 0, nil, &size, &result) == noErr,
               let result {
                let helper = (result.takeRetainedValue() as String).lowercased()
                if helper.hasPrefix(bundle + ".") { return true }
            }
        }
        return false
    }
}

struct ActivityMemory {
    private var lastSample: TimeInterval?
    private var lastWork: TimeInterval = -.infinity
    private var workTime: TimeInterval = 0
    private var pid: pid_t = 0
    private var kind: CatActivity = .other
    private var contextSince: TimeInterval = 0
    private var peekedInContext = false
    private var lastAction: TimeInterval = -.infinity
    private var lastPeek: TimeInterval = -.infinity

    mutating func observe(_ sample: ActivitySample, at now: TimeInterval) {
        let elapsed = min(3, max(0, now - (lastSample ?? now)))
        lastSample = now
        if pid != sample.pid || kind != sample.kind {
            pid = sample.pid
            kind = sample.kind
            contextSince = now
            peekedInContext = false
        }
        if now - lastWork > 6 * 60 { workTime = 0 }
        if kind == .work, sample.idle < 28 {
            workTime += elapsed
            lastWork = now
        }
    }

    func eligible(now: TimeInterval, sample: ActivitySample) -> [MiliAction] {
        var actions: [MiliAction] = [.quiet]
        guard now - contextSince >= 4 else { return actions }
        let gap = now - lastAction
        if gap >= 28, workTime >= 6 * 60, (20...145).contains(sample.idle), kind == .work || kind == .other {
            actions.append(.nuzzle)
        }
        let peekGap: TimeInterval = peekedInContext ? 115 : 41
        let aNaturalPause = kind.peekDuration != nil || (9...100).contains(sample.idle)
        if now - lastPeek >= peekGap, gap >= 14, sample.idle < 115, aNaturalPause {
            actions.append(.peek)
        }
        if gap >= 12, sample.canPlay { actions.append(.play) }
        return actions
    }

    func features(now: TimeInterval, idle: TimeInterval, ledge: Bool, proximity: Double) -> [Double] {
        [kind == .work ? 1 : 0,
         (kind == .chat || kind == .mail) ? 1 : 0,
         kind == .video ? 1 : 0,
         min(idle / 150, 1), min(workTime / 1200, 1),
         min((now - contextSince) / 28, 1), min((now - lastAction) / 90, 1),
         ledge ? 1 : 0, proximity]
    }

    mutating func record(_ action: MiliAction, at now: TimeInterval) {
        guard action != .quiet else { return }
        lastAction = now
        if action == .nuzzle { workTime = 0 }
        if action == .peek {
            peekedInContext = true
            lastPeek = now
        }
    }
}

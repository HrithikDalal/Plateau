import AppKit

/// `plateau://` links, which Shortcuts' "Open URL" can use. Any app or web page can open one, so a link that
/// changes charging asks first.
extension AppModel {
    /// What a `plateau://` link would do, in words, or nil when it runs without asking: one that only
    /// puts things back to normal (resume, keep awake off, stopping a discharge or Top up you started), or keeps
    /// the Mac awake for a set time.
    /// `limitRange`: the limits that can be set (`limitInputRange`), so the question names the limit that
    /// will really be set. `byMacOS`: macOS's Charge Limit takes it.
    /// `calibrating`: a calibration is running, which `stop` would end.
    /// `automaticDischarge`: one is running, and `stop` would switch the setting off.
    static func linkDescription(_ parts: [String], limitRange: ClosedRange<Int>? = nil, step: Int = 1, byMacOS: Bool = false,
                                calibrating: Bool = false, automaticDischarge: Bool = false) -> String? {
        let value = parts.count > 1 ? Int(parts[1]) : nil
        switch parts.first ?? "" {
        case "limit":
            return value.map { v in
                guard let range = limitRange else { return "Set the charge limit to \(v)%" }
                let set = LimitInput.snap(Double(v), range: range, step: step)
                if set == v { return "Set the charge limit to \(v)%" }
                let whose = byMacOS ? "macOS's Charge Limit" : "the limit"
                if range.contains(v) { return "Set the charge limit to \(set)% (asked for \(v)%; \(whose) goes in steps of \(step)%)" }
                return "Set the charge limit to \(set)% (asked for \(v)%; \(whose) goes from \(range.lowerBound)% to \(range.upperBound)%)"
            }
        case "discharge": return value.map { "Discharge the battery to \($0)%" }
        case "topup": return "Top up to 100%"
        case "calibrate": return "Start a calibration run (charge to 100%, discharge, charge again)"
        case "pause": return "Pause charging \(pauseLasts)"
        case "lowpower": return value == 1 ? "Turn Low Power Mode on" : "Turn Low Power Mode off"
        // Matched the way `handle` acts on them, so the same link with more after these words asks too.
        case "stop":
            if calibrating { return "Stop the calibration that is running (it can't be resumed)" }
            return automaticDischarge ? "Stop the discharge and switch Automatic discharge off" : nil
        case "awake":
            return parts.count > 1 && parts[1] == "on" ? "Keep the Mac awake until turned off (it won't sleep when idle, on battery too)" : nil
        default: return nil
        }
    }

    /// The question a link asks, as plain values. The alert is built from this and nothing else, so a
    /// test can read the question without a window on screen.
    struct LinkQuestion: Equatable {
        var title: String
        var text: String
        /// In the alert's order. The first one allows the link.
        var buttons: [String]
        /// The button Return presses.
        var defaultButton: String
        /// The key a button answers to: Return for the default one, none for any other. Set on every
        /// button, because an alert left to itself gives Return to the first one.
        func key(for button: String) -> String { button == defaultButton ? "\r" : "" }
    }

    /// Cancel is the default: a link can arrive while you're typing, and Return must never allow it.
    static func linkQuestion(_ what: String) -> LinkQuestion {
        LinkQuestion(title: "\(what)?", text: "Another app or a web page opened a Plateau link asking for this.",
                     buttons: ["Allow", "Cancel"], defaultButton: "Cancel")
    }

    private func confirmed(_ what: String) -> Bool {
        if let confirmLink { return confirmLink(what) }
        guard hooks == nil else { return false }          // tests that don't answer get "no"
        NSApp.activate(ignoringOtherApps: true)
        let question = Self.linkQuestion(what)
        let alert = NSAlert()
        alert.messageText = question.title
        alert.informativeText = question.text
        for title in question.buttons { alert.addButton(withTitle: title).keyEquivalent = question.key(for: title) }
        // Return is Cancel's only key, so Escape, which everyone presses to say no, would do nothing.
        let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53, event.window === alert.window else { return event }
            alert.buttons[1].performClick(nil)
            return nil
        }
        defer { if let escape { NSEvent.removeMonitor(escape) } }
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// The link that opened Plateau comes before the helper's first answer, and would be refused as if there
    /// were no helper. It waits for the first answers, `linkWait` at most.
    func openLink(_ url: URL) {
        waitingLinks.append(url)
        followWaitingLinks()
    }
    static let linkWait: TimeInterval = 5

    func followWaitingLinks() {
        // Not before `start`: a second copy never gets there.
        guard let deadline = linksWaitUntil, !waitingLinks.isEmpty else { return }
        let ready = snapshot != nil && (simulation || (link.known && systemLimit != nil))
        guard ready || currentDate() >= deadline else {
            guard hooks == nil else { return }      // tests ask again themselves
            // A timer, not the main queue: a link's question would hold that up, and the helper's answers with it.
            let again = Timer(timeInterval: 0.25, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.followWaitingLinks() } }
            RunLoop.main.add(again, forMode: .common)
            return
        }
        let links = waitingLinks
        waitingLinks = []
        for link in links { handle(url: link) }
    }

    func handle(url: URL) {
        guard url.scheme == "plateau" else { return }
        let parts = [url.host ?? ""] + url.pathComponents.filter { $0 != "/" }
        let value = parts.count > 1 ? Int(parts[1]) : nil
        // Said at once: without its number a link did nothing, with no word, and `lowpower/on` asked to turn it off.
        if ["limit", "discharge"].contains(parts[0]), value == nil {
            say("\(parts[0] == "limit" ? "Limit" : "Discharge") links end in a whole number, as in plateau://\(parts[0])/80: \(Self.shortLink(url))"); return
        }
        if parts[0] == "lowpower", value != 0, value != 1 { say("Low Power Mode links take 1 (on) or 0 (off): \(Self.shortLink(url))"); return }
        // A limit that can't be changed here is said at once, not after asking.
        if parts[0] == "limit", let why = limitChangeBlocked { say(why); return }
        if parts[0] == "pause" {
            if controller.pausedAt != nil { return }
            if let why = pauseBlocker?.full { sayPauseRefused(why); return }
        }
        if let what = Self.linkDescription(parts, limitRange: limitInputRange, step: limitInputStep, byMacOS: canSetMacOSLimit,
                                           calibrating: controller.calibration != nil, automaticDischarge: automaticDischargeRunning), !confirmed(what) {
            say("Link not followed: \(Self.shortLink(url))")
            return
        }
        switch parts[0] {
        case "limit":
            // Asked, then nothing changed, with no word. Say why instead.
            if let why = limitChangeBlocked { say(why) } else if let v = value { setLimit(v) }
        // The same checks as the buttons: a link can't start what the button wouldn't.
        case "discharge":
            guard let v = value else { break }
            if let why = startDischarge(to: v) { say("Discharge didn't start: \(why.lowercasedFirst).") }
        case "topup":
            if let why = startTopUp() { say("Top up didn't start: \(why.lowercasedFirst).") }
        case "calibrate": startCalibration()
        case "pause": if let why = startPause() { sayPauseRefused(why) }
        case "resume": stopPause()
        case "stop": stopDischarge(); controller.stopTopUp(); stopCalibration()
        case "lowpower": setLowPowerMode(value == 1)
        case "awake":
            let arg = parts.count > 1 ? parts[1] : ""
            if arg == "off" { sleepControl.stop() }
            else if arg == "on" { sleepControl.start(.untilTurnedOff, now: currentDate()) }
            else if let d = value.flatMap(SleepControl.Duration.init(minutes:)) { sleepControl.start(d, now: currentDate()) }
            else { say("Keep-awake links take 30, 60, 180, on or off: \(Self.shortLink(url))") }
        default: say("Unknown link: \(Self.shortLink(url))")
        }
    }

    /// A link as echoed in a message: at most 60 characters, so a long one can't fill the window.
    nonisolated static func shortLink(_ url: URL, limit: Int = 60) -> String {
        let text = url.absoluteString
        return text.count <= limit ? text : String(text.prefix(limit - 1)) + "\u{2026}"
    }
}

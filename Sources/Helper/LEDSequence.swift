import Foundation

/// The MagSafe light sequence, used by `--verify-led` and by the helper's setup check: shows green,
/// orange and off for `showSeconds` each, reading every write back, then restores the byte the light
/// had before and reads that back too. Whether the colours looked right is the person's call
/// (`confirmLED`); this only proves the writes and the restore.
///
/// It refuses (nothing written) while any Plateau change other than its own held macOS limit is on
/// record (call 1). A read-back that doesn't match, a failed write or a stop ends the colours; the
/// restore always runs.
enum LEDSequence {
    static let colours: [(name: String, led: LEDState)] = [("green", .green), ("orange", .orange), ("off", .off)]
    static let showSeconds: TimeInterval = 4
    static let pollSeconds: TimeInterval = 0.25
    /// The setup check's reason for a failure, shown in the app on its own (the log lines aren't).
    static let notTaken = "The light didn't take every colour Plateau wrote, so Plateau leaves it to macOS."

    /// True only when every colour was written and read back and the original byte read back at the end.
    static func run(ctl: SMCController, stop: StopRequest, wait: (TimeInterval) -> Void, log: (String) -> Void) -> Bool {
        guard ctl.probe.magsafeLED else { log("No MagSafe LED key on this Mac."); return false }
        let other = ctl.outstandingChanges(ignoringMacOSLimit: true)
        guard other.isEmpty else {
            log("Refused: Plateau has a change in force (\(other.joined(separator: ", "))). Nothing was written.")
            return false
        }
        do { try ctl.recordLEDOriginalIfNeeded() } catch {
            log("The light's current value couldn't be recorded (\(error)). Nothing was written.")
            return false
        }
        guard let original = ctl.recordedLEDOriginal else {
            log("The light's current value couldn't be read. Nothing was written.")
            return false
        }
        log("ACLC reads \(hex([original])) before the sequence")
        var allShown = true
        colours: for (name, led) in colours {
            let byte = SMCKeys.ledByte(led)
            do {
                try ctl.recordForVerification(.led)
                try ctl.smc.write(SMCKeys.aclc, bytes: [byte])
            } catch {
                log("\(name): the write failed (\(error))")
                allShown = false
                break
            }
            let back = try? ctl.smc.read(SMCKeys.aclc).bytes
            guard back == [byte] else {
                log("\(name): read back \(back.map(hex) ?? "nothing"), not \(hex([byte]))")
                allShown = false
                break
            }
            log("\(name): \(hex([byte])) written and read back")
            for _ in 0..<Int(showSeconds / pollSeconds) {
                if let why = stop.reason {
                    log("stopped (\(why))")
                    allShown = false
                    break colours
                }
                wait(pollSeconds)
            }
        }
        ctl.rollBack(why: "LED sequence finished")
        let now = try? ctl.smc.read(SMCKeys.aclc).bytes
        guard now == [original] else {
            log("ACLC reads \(now.map(hex) ?? "nothing") after the restore, not the original \(hex([original]))")
            return false
        }
        log("original value \(hex([original])) restored and read back")
        return allShown
    }
}

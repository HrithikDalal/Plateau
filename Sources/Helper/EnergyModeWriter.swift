import Foundation

/// Sets Energy Mode with the `pmset` setting this Mac has: `powermode`, or `lowpowermode` on a Mac that
/// reports nothing else. Which one it is doesn't change while the helper runs, so it's looked up once.
final class EnergyModeWriter: @unchecked Sendable {
    /// The look-up's time limit. With `HelperDaemonLimits.pmsetTimeout` for the change itself, the first
    /// change still answers within `HelperClient.defaultTimeout`.
    static let lookUpTimeout: TimeInterval = 0.4

    private let read: () -> EnergyModeReading?
    private let run: ([String]) throws -> Int32
    private let lock = NSLock()
    private var onlyLowPower: Bool?

    init(read: @escaping () -> EnergyModeReading?, run: @escaping ([String]) throws -> Int32) {
        self.read = read
        self.run = run
    }

    /// Nothing is sent when the setting can't be told: `powermode` on a Mac without it might report success
    /// and change nothing. The next change looks again.
    func set(_ mode: EnergyMode, _ scope: PowerSourceScope) throws -> Int32 {
        guard let onlyLowPower = hasOnlyLowPower() else {
            throw HelperError.unsupported("macOS's Energy Mode couldn't be read")
        }
        guard let arguments = PowerSourceScope.pmsetArguments(energyMode: mode, scope: scope, onlyLowPower: onlyLowPower) else {
            throw HelperError.unsupported("This Mac has no High Power Mode")
        }
        return try run(arguments)
    }

    /// A reading made elsewhere (the Energy Mode check's own, which has longer to finish) answers it too.
    func learn(from reading: EnergyModeReading?) {
        lock.lock(); defer { lock.unlock() }
        keep(reading)
    }

    /// nil: not known, since the reading failed or named no mode.
    private func hasOnlyLowPower() -> Bool? {
        lock.lock(); defer { lock.unlock() }
        if onlyLowPower == nil { keep(read()) }
        return onlyLowPower
    }

    private func keep(_ reading: EnergyModeReading?) {
        guard let reading, reading.namesAMode else { return }
        onlyLowPower = reading.onlyLowPower
    }
}

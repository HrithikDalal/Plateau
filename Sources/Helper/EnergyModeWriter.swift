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

    func set(_ mode: EnergyMode, _ scope: PowerSourceScope) throws -> Int32 {
        guard let arguments = PowerSourceScope.pmsetArguments(energyMode: mode, scope: scope, onlyLowPower: hasOnlyLowPower()) else {
            throw HelperError.unsupported("This Mac has no High Power Mode")
        }
        return try run(arguments)
    }

    /// A reading that failed or named no mode isn't kept: `powermode` is tried, and the next change looks again.
    private func hasOnlyLowPower() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let onlyLowPower { return onlyLowPower }
        guard let reading = read(), reading.battery != nil || reading.charger != nil else { return false }
        onlyLowPower = reading.onlyLowPower
        return reading.onlyLowPower
    }
}

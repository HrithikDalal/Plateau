import Foundation
import Testing

/// The rollback record's exact bytes on disk (`helper-state.json`), as `HelperStateStore.save` writes
/// them. The installed helper, `--reset` from an older copy and the uninstall script all read this file:
/// a renamed field or mechanism name would leave a change on record that nothing recognises. Frozen
/// before the mechanism names became an enum; change only with a migration.
///
/// Foundation's JSONEncoder on this macOS writes an object's keys in no fixed order (two runs of the same
/// code wrote `{"dirty":[],"schema":1}` and `{"schema":1,"dirty":[]}`), and a set has no order of its
/// own. So "the same bytes" is judged on the canonical form: keys sorted, the mechanism list sorted.
/// Everything a reader sees (key names, value types, mechanism names, what's left out) is frozen.
@Suite("Encodings frozen: the rollback record on disk")
struct RollbackRecordGoldenTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-golden-\(UUID().uuidString)").path

    /// What `HelperStateStore.save` wrote, in canonical form.
    func bytes(_ s: HelperState) throws -> String {
        let store = HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false)
        try store.save(s)
        return Self.canonical(try Data(contentsOf: URL(fileURLWithPath: store.path)))
    }

    static func canonical(_ data: Data) -> String {
        var obj = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        if let dirty = obj["dirty"] as? [String] { obj["dirty"] = dirty.sorted() }
        return String(decoding: try! JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }

    @Test func eachRecordIsWrittenExactlyAsFrozen() throws {
        let cases: [(HelperState, String)] = [
            (HelperState(), #"{"dirty":[],"schema":1}"#),
            (HelperState(dirty: ["adapter"]), #"{"dirty":["adapter"],"schema":1}"#),
            (HelperState(dirty: ["macoslimit"], macOSLimitOriginal: MCLValues(featureState: 1, limit: 80),
                         macOSLimitWritten: MCLValues(featureState: 1, limit: 100)),
             #"{"dirty":["macoslimit"],"macOSLimitOriginal":{"featureState":1,"limit":80},"macOSLimitWritten":{"featureState":1,"limit":100},"schema":1}"#),
            (HelperState(dirty: [], macOSLimitOriginal: MCLValues(featureState: nil, limit: nil)),
             #"{"dirty":[],"macOSLimitOriginal":{},"schema":1}"#),
            (HelperState(dirty: ["macoslimit"], macOSLimitOriginal: MCLValues(featureState: 1, limit: 80),
                         macOSLimitWritten: MCLValues(featureState: 1, limit: 90),
                         checkRestore: MCLValues(featureState: 1, limit: 80)),
             #"{"checkRestore":{"featureState":1,"limit":80},"dirty":["macoslimit"],"macOSLimitOriginal":{"featureState":1,"limit":80},"macOSLimitWritten":{"featureState":1,"limit":90},"schema":1}"#),
        ]
        for (state, golden) in cases {
            let actual = try bytes(state)
            #expect(actual == golden)
        }
        // Only while a write isn't confirmed.
        var unconfirmed = HelperState(dirty: ["macoslimit"], macOSLimitOriginal: MCLValues(featureState: 1, limit: 80),
                                      macOSLimitWritten: MCLValues(featureState: 1, limit: 90))
        unconfirmed.macOSLimitReplaced = MCLValues(featureState: 1, limit: 61)
        let golden = #"{"dirty":["macoslimit"],"macOSLimitOriginal":{"featureState":1,"limit":80},"macOSLimitReplaced":{"featureState":1,"limit":61},"macOSLimitWritten":{"featureState":1,"limit":90},"schema":1}"#
        #expect(try bytes(unconfirmed) == golden)
        #expect(try JSONDecoder().decode(HelperState.self, from: Data(golden.utf8)) == unconfirmed)
    }

    @Test func twoMechanismsAreBothListed() throws {
        #expect(try bytes(HelperState(dirty: ["macoslimit", "adapter"])) == #"{"dirty":["adapter","macoslimit"],"schema":1}"#)
    }

    /// The names are an enum in the code, spelled exactly as before on disk.
    @Test func mechanismNamesAreSpelledAsOnDisk() throws {
        #expect(Mechanism.allCases.map(\.rawValue) == ["adapter", "macoslimit"])
        #expect(Mechanism.allCases.map(\.description) == ["adapter", "macoslimit"], "log lines unchanged")
        var s = HelperState()
        for m in Mechanism.allCases { s.dirty.insert(m) }
        #expect(try bytes(s) == #"{"dirty":["adapter","macoslimit"],"schema":1}"#)
        #expect(HelperState.assumedFromUnreadable.dirty == ["adapter"])
    }

    /// A name this helper doesn't know (from a newer one) still loads, survives a rewrite, and keeps
    /// counting as outstanding: the whole record isn't lost over one name.
    @Test func anUnknownMechanismNameSurvivesAndCountsAsOutstanding() throws {
        let store = HelperStateStore(path: dir + "/helper-state.json", requireRootOwner: false)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try Data(#"{"schema":1,"dirty":["adapter","fan"]}"#.utf8).write(to: URL(fileURLWithPath: store.path))
        let loaded = store.read()
        #expect(!loaded.unreadable && loaded.state.dirty == ["adapter", "fan"])
        try store.update { $0.dirty.remove(.adapter) }
        #expect(store.read().state.dirty == ["fan"])
        #expect(HelperExit.reset(outstanding: ["fan"]) == 1, "an unknown change blocks a clean reset")
        #expect(HelperExit.reset(outstanding: ["fan", "macoslimit"]) == 1)
    }

    /// Records written before this test existed (by hand, from the code at 88ad051) still load the same,
    /// less the MagSafe light, which was removed: its name and byte are dropped. So is the pause key's
    /// name (`inhibit`, frozen here until b66e8e4), with its guess.
    @Test func earlierRecordsDecodeTheSame() throws {
        let earlier = #"{"schema":1,"dirty":["led","adapter"],"ledOriginal":2,"macOSLimitOriginal":{"featureState":1,"limit":80},"macOSLimitWritten":{"featureState":1,"limit":100}}"#
        let s = try JSONDecoder().decode(HelperState.self, from: Data(earlier.utf8))
        #expect(s == HelperState(dirty: ["adapter"],
                                 macOSLimitOriginal: MCLValues(featureState: 1, limit: 80),
                                 macOSLimitWritten: MCLValues(featureState: 1, limit: 100)))
        for (old, now) in [(#"{"dirty":["inhibit"],"schema":1}"#, HelperState()),
                           (#"{"dirty":["adapter","inhibit"],"schema":1}"#, HelperState(dirty: ["adapter"])),
                           (#"{"assumed":["adapter","inhibit"],"dirty":["adapter","inhibit"],"schema":1}"#,
                            HelperState(dirty: ["adapter"], assumed: ["adapter"]))] {
            #expect(try JSONDecoder().decode(HelperState.self, from: Data(old.utf8)) == now, "\(old)")
        }
    }
}

import Foundation
import Testing

/// The rollback record's exact bytes on disk (`helper-state.json`), as `HelperStateStore.save` writes
/// them. The installed helper, `--reset` from an older copy and the uninstall script all read this file:
/// a renamed field or mechanism name would leave a change on record that nothing recognises. Frozen
/// before the mechanism names became an enum (architect 13); change only with a migration.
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
            (HelperState(dirty: ["inhibit"]), #"{"dirty":["inhibit"],"schema":1}"#),
            (HelperState(dirty: ["led"], ledOriginal: 2), #"{"dirty":["led"],"ledOriginal":2,"schema":1}"#),
            (HelperState(dirty: ["macoslimit"], macOSLimitOriginal: MCLValues(featureState: 1, limit: 80),
                         macOSLimitWritten: MCLValues(featureState: 1, limit: 100)),
             #"{"dirty":["macoslimit"],"macOSLimitOriginal":{"featureState":1,"limit":80},"macOSLimitWritten":{"featureState":1,"limit":100},"schema":1}"#),
            (HelperState(dirty: [], macOSLimitOriginal: MCLValues(featureState: nil, limit: nil)),
             #"{"dirty":[],"macOSLimitOriginal":{},"schema":1}"#),
        ]
        for (state, golden) in cases {
            let actual = try bytes(state)
            #expect(actual == golden)
        }
    }

    @Test func twoMechanismsAreBothListed() throws {
        #expect(try bytes(HelperState(dirty: ["inhibit", "adapter"])) == #"{"dirty":["adapter","inhibit"],"schema":1}"#)
    }

    /// Records written before this test existed (by hand, from the code at 88ad051) still load the same.
    @Test func earlierRecordsDecodeTheSame() throws {
        let earlier = #"{"schema":1,"dirty":["led","adapter"],"ledOriginal":2,"macOSLimitOriginal":{"featureState":1,"limit":80},"macOSLimitWritten":{"featureState":1,"limit":100}}"#
        let s = try JSONDecoder().decode(HelperState.self, from: Data(earlier.utf8))
        #expect(s == HelperState(dirty: ["led", "adapter"], ledOriginal: 2,
                                 macOSLimitOriginal: MCLValues(featureState: 1, limit: 80),
                                 macOSLimitWritten: MCLValues(featureState: 1, limit: 100)))
    }
}

import Foundation
import Testing

/// Architecture audit 11: one atomic write for every root-owned file the helper keeps (the policy, the
/// check records, the rollback record), instead of two that differed.
@Suite("Atomic file writes")
struct AtomicWriteTests {
    let folder: String

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("plateau-write-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    func mode(_ path: String) -> mode_t {
        var st = stat()
        return lstat(path, &st) == 0 ? st.st_mode : 0
    }

    @Test func replacesTheFileAndLeavesNothingBehind() throws {
        let path = folder + "/a.json"
        try FileTrust.writeAtomically(Data("one".utf8), to: path, ownedByRoot: false)
        try FileTrust.writeAtomically(Data("two".utf8), to: path, ownedByRoot: false)
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "two")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder) == ["a.json"])
        #expect(mode(path) & 0o7777 == 0o644 && mode(path) & S_IFMT == S_IFREG)
    }

    /// A link planted at the path is replaced by the new file; what it pointed at is never written.
    @Test func aSymbolicLinkAtThePathIsReplacedNotFollowed() throws {
        let victim = folder + "/victim", path = folder + "/a.json"
        try Data("untouched".utf8).write(to: URL(fileURLWithPath: victim))
        #expect(symlink(victim, path) == 0)
        try FileTrust.writeAtomically(Data("new".utf8), to: path, ownedByRoot: false)
        #expect(try String(contentsOfFile: victim, encoding: .utf8) == "untouched")
        #expect(mode(path) & S_IFMT == S_IFREG)
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "new")
    }

    @Test func aMissingFolderIsAnErrorThatNamesTheFile() {
        let path = folder + "/none/a.json"
        #expect(throws: FileWriteError.self) { try FileTrust.writeAtomically(Data("x".utf8), to: path, ownedByRoot: false) }
        do { try FileTrust.writeAtomically(Data("x".utf8), to: path, ownedByRoot: false) }
        catch { #expect("\(error)".contains(path)) }
    }

    /// Without root, making the file root's must fail, and nothing may be left where the file goes.
    @Test func ownershipThatCantBeSetWritesNothing() throws {
        guard getuid() != 0 else { return }
        let path = folder + "/a.json"
        #expect(throws: FileWriteError.self) { try FileTrust.writeAtomically(Data("x".utf8), to: path, ownedByRoot: true) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder).isEmpty)
    }
}

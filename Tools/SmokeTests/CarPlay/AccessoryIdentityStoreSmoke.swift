import Foundation

@main
enum AccessoryIdentityStoreSmoke {
    static func main() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        let bundle = root.appendingPathComponent("Bundle/Identity", isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let fallback = documents.appendingPathComponent("Identity", isDirectory: true)
        try manager.createDirectory(at: bundle, withIntermediateDirectories: true)
        do {
            _ = try AccessoryIdentityStore.directory(bundled: bundle, documents: documents)
            fatalError("missing identity accepted")
        } catch {
            precondition(manager.fileExists(atPath: fallback.path), "user-visible folder must be created")
        }
        for name in AccessoryIdentityStore.fileNames {
            try Data([1, 2, 3]).write(to: fallback.appendingPathComponent(name))
        }
        let selectedFallback = try AccessoryIdentityStore.directory(bundled: bundle, documents: documents)
        precondition(selectedFallback == fallback, "empty unsigned bundle must use documents")
        let absentBundle = try AccessoryIdentityStore.directory(bundled: nil, documents: documents)
        precondition(absentBundle == fallback)
        try Data([4]).write(to: bundle.appendingPathComponent("certificate.p7b"))
        do {
            _ = try AccessoryIdentityStore.directory(bundled: bundle, documents: documents)
            fatalError("partial bundle identity must not mix with documents")
        } catch { }
        for name in AccessoryIdentityStore.fileNames {
            try Data([4]).write(to: bundle.appendingPathComponent(name))
        }
        let selectedBundle = try AccessoryIdentityStore.directory(bundled: bundle, documents: documents)
        precondition(selectedBundle == bundle, "bundle identity must take priority")
        do {
            _ = try AccessoryIdentityStore.load(from: selectedBundle)
            fatalError("invalid identity must fail validation")
        } catch { }
        print("PASS: identity bundle priority, documents fallback, missing-file checks and invalid certificate rejection")
    }
}

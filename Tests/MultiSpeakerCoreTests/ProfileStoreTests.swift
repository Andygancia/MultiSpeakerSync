import XCTest
@testable import MultiSpeakerCore

final class ProfileStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProfileStoreTests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var fileURL: URL { directory.appendingPathComponent("profiles.json") }

    private func settings() -> [OutputSettings] {
        [OutputSettings(deviceUID: "jbl", deviceName: "JBL", delayMs: 0, volume: 1, isMuted: false),
         OutputSettings(deviceUID: "boom", deviceName: "UE BOOM", delayMs: 70, volume: 0.5, isMuted: false),
         OutputSettings(deviceUID: "mega", deviceName: "UE MEGABOOM", delayMs: 30, volume: 0.8, isMuted: true)]
    }

    func testRoundTrip() throws {
        let store = ProfileStore(directory: directory)
        try store.upsert(name: "Festa soggiorno", outputs: settings())
        let reloaded = ProfileStore(directory: directory)
        try reloaded.load()
        XCTAssertEqual(reloaded.profiles.count, 1)
        XCTAssertEqual(reloaded.profiles[0].name, "Festa soggiorno")
        XCTAssertEqual(reloaded.profiles[0].outputs, settings())
        XCTAssertEqual(reloaded.profiles[0].id, store.profiles[0].id)
        XCTAssertEqual(reloaded.profiles[0].updatedAt.timeIntervalSince1970,
                       store.profiles[0].updatedAt.timeIntervalSince1970, accuracy: 1)
    }

    func testUpsertByNameIsCaseInsensitiveAndKeepsID() throws {
        let store = ProfileStore(directory: directory)
        let first = try store.upsert(name: "Festa soggiorno", outputs: settings())
        let second = try store.upsert(name: "  festa SOGGIORNO ", outputs: [settings()[0]])
        XCTAssertEqual(store.profiles.count, 1)
        XCTAssertEqual(second.id, first.id)
        XCTAssertEqual(store.profiles[0].outputs, [settings()[0]])
        XCTAssertEqual(store.profiles[0].name, "festa SOGGIORNO")
    }

    func testInvalidNameRejected() {
        let store = ProfileStore(directory: directory)
        XCTAssertThrowsError(try store.upsert(name: "   ", outputs: [])) {
            XCTAssertEqual($0 as? ProfileStoreError, .invalidName)
        }
    }

    func testCorruptedFileIsBackedUp() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try "{not json".write(to: fileURL, atomically: true, encoding: .utf8)
        let store = ProfileStore(directory: directory)
        XCTAssertThrowsError(try store.load()) { error in
            guard case ProfileStoreError.corruptedFileBackedUp(let backup) = error else {
                return XCTFail("unexpected \(error)")
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
            XCTAssertTrue(backup.lastPathComponent.hasPrefix("profiles.corrupt-"))
            XCTAssertTrue(backup.lastPathComponent.hasSuffix(".json"))
        }
        XCTAssertEqual(store.profiles, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        // Still usable afterwards.
        try store.upsert(name: "Nuovo", outputs: [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testFutureVersionIsTreatedAsCorrupted() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try #"{"version": 2, "profiles": []}"#.write(to: fileURL, atomically: true, encoding: .utf8)
        let store = ProfileStore(directory: directory)
        XCTAssertThrowsError(try store.load()) {
            guard case ProfileStoreError.corruptedFileBackedUp = $0 else { return XCTFail("unexpected \($0)") }
        }
        XCTAssertEqual(store.profiles, [])
    }

    func testValuesClampedOnLoad() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let json = """
        {"version": 1, "profiles": [{"id": "\(UUID().uuidString)", "name": "X", "updatedAt": "2026-01-01T10:00:00Z",
          "outputs": [{"deviceUID": "a", "deviceName": "A", "delayMs": 5000, "volume": 1.5, "isMuted": false},
                      {"deviceUID": "b", "deviceName": "B", "delayMs": -3, "volume": -2, "isMuted": false}]}]}
        """
        try json.write(to: fileURL, atomically: true, encoding: .utf8)
        let store = ProfileStore(directory: directory)
        try store.load()
        XCTAssertEqual(store.profiles[0].outputs[0].delayMs, 2000)
        XCTAssertEqual(store.profiles[0].outputs[0].volume, 1)
        XCTAssertEqual(store.profiles[0].outputs[1].delayMs, 0)
        XCTAssertEqual(store.profiles[0].outputs[1].volume, 0)
    }

    func testMissingDirectoryIsCreated() throws {
        let nested = directory.appendingPathComponent("annidata/inesistente")
        let store = ProfileStore(directory: nested)
        try store.load()
        try store.upsert(name: "A", outputs: [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: nested.appendingPathComponent("profiles.json").path))
    }

    func testMissingFileLoadsEmpty() throws {
        let store = ProfileStore(directory: directory)
        try store.load()
        XCTAssertEqual(store.profiles, [])
        XCTAssertNil(store.lastUsedProfileID)
    }

    func testLastUsedPersists() throws {
        let store = ProfileStore(directory: directory)
        let profile = try store.upsert(name: "A", outputs: [])
        try store.markUsed(id: profile.id)
        let reloaded = ProfileStore(directory: directory)
        try reloaded.load()
        XCTAssertEqual(reloaded.lastUsedProfileID, profile.id)
        try reloaded.markUsed(id: nil)
        let again = ProfileStore(directory: directory)
        try again.load()
        XCTAssertNil(again.lastUsedProfileID)
    }

    func testDeleteAndRename() throws {
        let store = ProfileStore(directory: directory)
        let a = try store.upsert(name: "A", outputs: [])
        let b = try store.upsert(name: "B", outputs: [])
        try store.rename(id: a.id, to: "Zeta")
        XCTAssertEqual(store.profiles.map(\.name), ["B", "Zeta"])
        XCTAssertThrowsError(try store.rename(id: a.id, to: "  ")) {
            XCTAssertEqual($0 as? ProfileStoreError, .invalidName)
        }
        try store.markUsed(id: b.id)
        try store.delete(id: b.id)
        XCTAssertEqual(store.profiles.map(\.name), ["Zeta"])
        XCTAssertNil(store.lastUsedProfileID)
        XCTAssertThrowsError(try store.delete(id: UUID())) {
            XCTAssertEqual($0 as? ProfileStoreError, .notFound)
        }
        XCTAssertThrowsError(try store.rename(id: UUID(), to: "Q")) {
            XCTAssertEqual($0 as? ProfileStoreError, .notFound)
        }
    }

    func testProfilesSortedByName() throws {
        let store = ProfileStore(directory: directory)
        try store.upsert(name: "Festa 10", outputs: [])
        try store.upsert(name: "Festa 2", outputs: [])
        try store.upsert(name: "Cena", outputs: [])
        XCTAssertEqual(store.profiles.map(\.name), ["Cena", "Festa 2", "Festa 10"])
    }

    func testUnreadableFileBlocksWrites() throws {
        // A directory named profiles.json cannot be read as a file.
        try FileManager.default.createDirectory(at: fileURL, withIntermediateDirectories: true)
        let marker = fileURL.appendingPathComponent("keep.txt")
        try "x".write(to: marker, atomically: true, encoding: .utf8)
        let store = ProfileStore(directory: directory)
        XCTAssertThrowsError(try store.load()) {
            if case ProfileStoreError.corruptedFileBackedUp = $0 { XCTFail("must not be a corruption") }
        }
        XCTAssertThrowsError(try store.upsert(name: "A", outputs: [])) {
            XCTAssertEqual($0 as? ProfileStoreError, .storeUnavailable)
        }
        XCTAssertThrowsError(try store.markUsed(id: nil)) {
            XCTAssertEqual($0 as? ProfileStoreError, .storeUnavailable)
        }
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    }

    func testRenameClashWithOtherProfileRejected() throws {
        let store = ProfileStore(directory: directory)
        try store.upsert(name: "Festa", outputs: [])
        let b = try store.upsert(name: "Cena", outputs: [])
        XCTAssertThrowsError(try store.rename(id: b.id, to: "  FESTA ")) {
            XCTAssertEqual($0 as? ProfileStoreError, .invalidName)
        }
        try store.rename(id: b.id, to: "CENA") // same profile, case change is fine
        XCTAssertEqual(store.profiles.map(\.name), ["CENA", "Festa"])
    }

    func testUpsertStoresMasterVolume() throws {
        let store = ProfileStore(directory: directory)
        try store.upsert(name: "A", outputs: [], masterVolume: 0.6)
        let reloaded = ProfileStore(directory: directory)
        try reloaded.load()
        XCTAssertEqual(reloaded.profiles.first?.masterVolume, 0.6)
    }

    func testUpsertClampsMasterVolumeAndReplacesIncludingNil() throws {
        let store = ProfileStore(directory: directory)
        XCTAssertEqual(try store.upsert(name: "A", outputs: [], masterVolume: 1.7).masterVolume, 1)
        XCTAssertEqual(try store.upsert(name: "A", outputs: [], masterVolume: -2).masterVolume, 0)
        XCTAssertEqual(try store.upsert(name: "A", outputs: [], masterVolume: .nan).masterVolume, 0)
        try store.upsert(name: "A", outputs: [], masterVolume: 0.4)
        try store.upsert(name: "a", outputs: [])
        XCTAssertEqual(store.profiles.count, 1)
        XCTAssertNil(store.profiles[0].masterVolume)
    }

    func testLegacyProfileWithoutMasterLoads() throws {
        let store = ProfileStore(directory: directory)
        try store.upsert(name: "A", outputs: settings(), masterVolume: 0.6)
        let data = try Data(contentsOf: fileURL)
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var profiles = try XCTUnwrap(root["profiles"] as? [[String: Any]])
        XCTAssertNotNil(profiles[0]["masterVolume"])
        profiles[0].removeValue(forKey: "masterVolume")
        root["profiles"] = profiles
        try JSONSerialization.data(withJSONObject: root).write(to: fileURL)

        let reloaded = ProfileStore(directory: directory)
        XCTAssertNoThrow(try reloaded.load())
        XCTAssertEqual(reloaded.profiles.count, 1)
        XCTAssertNil(reloaded.profiles[0].masterVolume)
    }

    func testErrorDescriptionsAreItalian() {
        XCTAssertEqual(ProfileStoreError.invalidName.localizedDescription, "Inserisci un nome.")
        XCTAssertEqual(ProfileStoreError.notFound.localizedDescription, "Profilo non trovato.")
        XCTAssertEqual(ProfileStoreError.corruptedFileBackedUp(URL(fileURLWithPath: "/tmp/p.json")).localizedDescription,
                       "Il file dei profili era danneggiato; copia salvata in /tmp/p.json.")
        XCTAssertEqual(ProfileStoreError.storeUnavailable.localizedDescription, "Il file dei profili non è leggibile.")
    }
}

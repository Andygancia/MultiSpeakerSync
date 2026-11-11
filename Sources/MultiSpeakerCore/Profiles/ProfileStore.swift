import Foundation

public enum ProfileStoreError: Error, Equatable {
    case invalidName, notFound, corruptedFileBackedUp(URL)
}

/// Saved profiles in `<directory>/profiles.json`:
/// `{ "version": 1, "profiles": [...], "lastUsedProfileID": "..." }`, ISO 8601 dates.
///
/// Not thread-safe: use from one thread (the main actor in the app).
public final class ProfileStore {
    static let currentVersion = 1

    private struct FileContents: Codable {
        var version: Int
        var profiles: [Profile]
        var lastUsedProfileID: UUID?
    }

    public let directory: URL
    private var fileURL: URL { directory.appendingPathComponent("profiles.json") }

    /// Sorted by name (`localizedStandardCompare`).
    public private(set) var profiles: [Profile] = []
    public private(set) var lastUsedProfileID: UUID?

    /// `~/Library/Application Support/MultiSpeakerSync`.
    public static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("MultiSpeakerSync", isDirectory: true)
    }

    public init(directory: URL) {
        self.directory = directory
    }

    /// Reads the file. Missing → empty. Unreadable JSON or a `version` newer than 1 → the
    /// file is renamed to `profiles.corrupt-<yyyyMMdd-HHmmss>.json`, the store starts empty
    /// and `corruptedFileBackedUp` is thrown. Delay and volume are clamped in memory; the
    /// file is only rewritten by the next mutation.
    public func load() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        profiles = []
        lastUsedProfileID = nil
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let contents = try? decoder.decode(FileContents.self, from: data),
              contents.version <= Self.currentVersion else {
            throw ProfileStoreError.corruptedFileBackedUp(try backUpCorruptedFile())
        }
        profiles = contents.profiles.map { profile in
            var profile = profile
            profile.outputs = profile.outputs.map(Self.clamped)
            return profile
        }
        sortProfiles()
        lastUsedProfileID = contents.lastUsedProfileID
    }

    @discardableResult
    public func upsert(name: String, outputs: [OutputSettings]) throws -> Profile {
        let trimmed = try Self.validated(name)
        let previous = (profiles, lastUsedProfileID)
        let profile: Profile
        if let i = profiles.firstIndex(where: { Self.sameName($0.name, trimmed) }) {
            profiles[i].name = trimmed
            profiles[i].outputs = outputs
            profiles[i].updatedAt = Date()
            profile = profiles[i]
        } else {
            profile = Profile(name: trimmed, outputs: outputs)
            profiles.append(profile)
        }
        sortProfiles()
        try commit(restoring: previous)
        return profile
    }

    public func rename(id: UUID, to name: String) throws {
        let trimmed = try Self.validated(name)
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { throw ProfileStoreError.notFound }
        let previous = (profiles, lastUsedProfileID)
        profiles[i].name = trimmed
        profiles[i].updatedAt = Date()
        sortProfiles()
        try commit(restoring: previous)
    }

    public func delete(id: UUID) throws {
        guard profiles.contains(where: { $0.id == id }) else { throw ProfileStoreError.notFound }
        let previous = (profiles, lastUsedProfileID)
        profiles.removeAll { $0.id == id }
        if lastUsedProfileID == id { lastUsedProfileID = nil }
        try commit(restoring: previous)
    }

    public func markUsed(id: UUID?) throws {
        if let id, !profiles.contains(where: { $0.id == id }) { throw ProfileStoreError.notFound }
        let previous = (profiles, lastUsedProfileID)
        lastUsedProfileID = id
        try commit(restoring: previous)
    }

    // MARK: - Private

    private static func validated(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { throw ProfileStoreError.invalidName }
        return trimmed
    }

    private static func sameName(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.caseInsensitive]) == .orderedSame
    }

    private static func clamped(_ settings: OutputSettings) -> OutputSettings {
        var settings = settings
        settings.delayMs = DelayMath.clampDelayMs(settings.delayMs)
        settings.volume = settings.volume.isNaN ? 1 : min(max(settings.volume, 0), 1)
        return settings
    }

    private func sortProfiles() {
        profiles.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Writes the file; when that fails the in-memory state goes back to `previous`.
    private func commit(restoring previous: ([Profile], UUID?)) throws {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(FileContents(version: Self.currentVersion, profiles: profiles,
                                                       lastUsedProfileID: lastUsedProfileID))
            try data.write(to: fileURL, options: .atomic)
        } catch {
            (profiles, lastUsedProfileID) = previous
            throw error
        }
    }

    private func backUpCorruptedFile() throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        var backup = directory.appendingPathComponent("profiles.corrupt-\(stamp).json")
        var n = 0
        while FileManager.default.fileExists(atPath: backup.path) {
            n += 1
            backup = directory.appendingPathComponent("profiles.corrupt-\(stamp)-\(n).json")
        }
        try FileManager.default.moveItem(at: fileURL, to: backup)
        return backup
    }
}

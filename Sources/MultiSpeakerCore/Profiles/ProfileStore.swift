import Foundation

public enum ProfileStoreError: Error, Equatable {
    case invalidName, notFound, corruptedFileBackedUp(URL)
    /// The last `load()` failed without the file being backed up: writing would overwrite it.
    case storeUnavailable
}

extension ProfileStoreError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidName: return "Inserisci un nome."
        case .notFound: return "Profilo non trovato."
        case .corruptedFileBackedUp(let url): return "Il file dei profili era danneggiato; copia salvata in \(url.path)."
        case .storeUnavailable: return "Il file dei profili non è leggibile."
        }
    }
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
    /// True after a `load()` that failed before the old file was read or backed up.
    private var loadFailed = false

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
        loadFailed = true
        profiles = []
        lastUsedProfileID = nil
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            loadFailed = false
            return
        }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let contents = try? decoder.decode(FileContents.self, from: data),
              contents.version <= Self.currentVersion else {
            let backup = try backUpCorruptedFile()
            loadFailed = false // the bad file is safe; starting empty is fine
            throw ProfileStoreError.corruptedFileBackedUp(backup)
        }
        profiles = contents.profiles.map { profile in
            var profile = profile
            profile.outputs = profile.outputs.map(Self.clamped)
            profile.masterVolume = profile.masterVolume.map { $0.isNaN ? 0 : min(max($0, 0), 1) }
            return profile
        }
        sortProfiles()
        lastUsedProfileID = contents.lastUsedProfileID
        loadFailed = false
    }

    @discardableResult
    public func upsert(name: String, outputs: [OutputSettings], masterVolume: Float? = nil) throws -> Profile {
        try requireAvailable()
        let trimmed = try Self.validated(name)
        let previous = (profiles, lastUsedProfileID)
        let master = masterVolume.map { $0.isNaN ? 0 : min(max($0, 0), 1) }
        let profile: Profile
        if let i = profiles.firstIndex(where: { Self.sameName($0.name, trimmed) }) {
            profiles[i].name = trimmed
            profiles[i].outputs = outputs
            profiles[i].masterVolume = master
            profiles[i].updatedAt = Date()
            profile = profiles[i]
        } else {
            profile = Profile(name: trimmed, outputs: outputs, masterVolume: master)
            profiles.append(profile)
        }
        sortProfiles()
        try commit(restoring: previous)
        return profile
    }

    public func rename(id: UUID, to name: String) throws {
        try requireAvailable()
        let trimmed = try Self.validated(name)
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { throw ProfileStoreError.notFound }
        if profiles.contains(where: { $0.id != id && Self.sameName($0.name, trimmed) }) {
            throw ProfileStoreError.invalidName
        }
        let previous = (profiles, lastUsedProfileID)
        profiles[i].name = trimmed
        profiles[i].updatedAt = Date()
        sortProfiles()
        try commit(restoring: previous)
    }

    public func delete(id: UUID) throws {
        try requireAvailable()
        guard profiles.contains(where: { $0.id == id }) else { throw ProfileStoreError.notFound }
        let previous = (profiles, lastUsedProfileID)
        profiles.removeAll { $0.id == id }
        if lastUsedProfileID == id { lastUsedProfileID = nil }
        try commit(restoring: previous)
    }

    public func markUsed(id: UUID?) throws {
        try requireAvailable()
        if let id, !profiles.contains(where: { $0.id == id }) { throw ProfileStoreError.notFound }
        let previous = (profiles, lastUsedProfileID)
        lastUsedProfileID = id
        try commit(restoring: previous)
    }

    // MARK: - Private

    private func requireAvailable() throws {
        if loadFailed { throw ProfileStoreError.storeUnavailable }
    }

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

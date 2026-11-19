import Foundation

/// One speaker's saved settings inside a profile.
public struct OutputSettings: Codable, Equatable, Sendable {
    public var deviceUID: String
    public var deviceName: String
    public var delayMs: Double
    public var volume: Float
    public var isMuted: Bool

    public init(deviceUID: String, deviceName: String, delayMs: Double, volume: Float, isMuted: Bool) {
        self.deviceUID = deviceUID
        self.deviceName = deviceName
        self.delayMs = delayMs
        self.volume = volume
        self.isMuted = isMuted
    }
}

/// A named set of speakers with their delay, volume and mute.
public struct Profile: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var outputs: [OutputSettings]
    public var updatedAt: Date
    /// Master volume 0…1; nil for profiles saved before the master existed.
    public var masterVolume: Float?

    public init(id: UUID = UUID(), name: String, outputs: [OutputSettings], updatedAt: Date = Date(),
                masterVolume: Float? = nil) {
        self.id = id
        self.name = name
        self.outputs = outputs
        self.updatedAt = updatedAt
        self.masterVolume = masterVolume
    }
}

import Foundation

/// Supplies the virtual capture device and the output other apps play to.
public protocol VirtualDeviceProvider: AnyObject {
    /// "MultiSpeaker Sync"
    var displayName: String { get }
    /// nil = driver missing.
    func captureDeviceUID(in devices: [AudioDeviceInfo]) -> String?
    func publishedOutputUID(in devices: [AudioDeviceInfo]) -> String?
    /// UID visible to other apps.
    func ensurePublishedOutput() throws -> String
    /// To be excluded from the speaker outputs.
    func internalUIDs(in devices: [AudioDeviceInfo]) -> Set<String>
}

public enum BlackHoleConstants {
    public static let captureUID = "BlackHole2ch_UID"
    public static let aggregateUID = "com.multispeakersync.virtual"
    public static let aggregateName = "MultiSpeaker Sync"
}

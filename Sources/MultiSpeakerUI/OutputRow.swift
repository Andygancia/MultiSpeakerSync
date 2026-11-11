import Foundation
import MultiSpeakerCore

public enum ConnectionStatus: Equatable {
    case available, active, disconnected, unsupported(FormatIssue)
}

public enum CaptureStatus: Equatable {
    case ready(rate: Double), missingDriver, permissionDenied
}

/// One speaker output as shown in the list. Delay, volume and mute hold the values
/// the user last set (clamped), not values read back from the pipeline.
public struct OutputRow: Identifiable, Equatable {
    public var id: String { uid }
    public let uid: String
    public var name: String
    public var transport: AudioDeviceInfo.Transport
    public var status: ConnectionStatus
    public var isSelected: Bool
    public var delayMs: Double
    public var volume: Float
    public var isMuted: Bool
    /// 0…1 for the UI (dBFS -60…0 mapped linearly, 20 dB/s decay).
    public var level: Float
    public var sampleRate: Double

    public init(uid: String, name: String, transport: AudioDeviceInfo.Transport, status: ConnectionStatus,
                isSelected: Bool = false, delayMs: Double = 0, volume: Float = 1, isMuted: Bool = false,
                level: Float = 0, sampleRate: Double) {
        self.uid = uid
        self.name = name
        self.transport = transport
        self.status = status
        self.isSelected = isSelected
        self.delayMs = delayMs
        self.volume = volume
        self.isMuted = isMuted
        self.level = level
        self.sampleRate = sampleRate
    }
}

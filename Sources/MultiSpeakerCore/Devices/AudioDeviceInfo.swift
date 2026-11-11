import Foundation

/// Snapshot of one audio device as seen by the HAL.
public struct AudioDeviceInfo: Identifiable, Hashable, Sendable {
    public enum Transport: String, Sendable { case builtIn, bluetooth, usb, aggregate, virtual, airPlay, other }

    public var id: String { uid }
    public let uid: String, name: String, transport: Transport
    public let inputChannels: Int, outputChannels: Int
    public let nominalSampleRate: Double
    /// Latency + safety offset + buffer, informational only.
    public let outputLatencyMs: Double

    public init(uid: String, name: String, transport: Transport,
                inputChannels: Int, outputChannels: Int,
                nominalSampleRate: Double, outputLatencyMs: Double) {
        self.uid = uid
        self.name = name
        self.transport = transport
        self.inputChannels = inputChannels
        self.outputChannels = outputChannels
        self.nominalSampleRate = nominalSampleRate
        self.outputLatencyMs = outputLatencyMs
    }
}

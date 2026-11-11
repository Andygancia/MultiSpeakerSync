@testable import MultiSpeakerCore

extension AudioDeviceInfo {
    /// Test-only factory with neutral defaults.
    static func fake(uid: String = "x", name: String = "X", transport: Transport = .usb,
                     in inputChannels: Int = 0, out outputChannels: Int = 2,
                     rate: Double = 48_000, latency: Double = 0) -> AudioDeviceInfo {
        AudioDeviceInfo(uid: uid, name: name, transport: transport,
                        inputChannels: inputChannels, outputChannels: outputChannels,
                        nominalSampleRate: rate, outputLatencyMs: latency)
    }
}

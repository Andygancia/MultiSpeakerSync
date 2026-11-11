import Foundation

public enum FormatIssue: Equatable {
    case noOutputChannels
    case handsFreeMode(rate: Double)
    case rateTooHigh(rate: Double)
    /// The device refused to start in 32-bit float PCM.
    case unsupportedStreamFormat
}

/// Decides which devices are usable as speaker outputs.
public enum FormatValidator {
    /// Below this rate a Bluetooth device is in hands-free (HFP) mode.
    static let minimumRate: Double = 32_000
    static let maximumRate: Double = 192_000

    /// nil = ok.
    public static func validateOutput(_ d: AudioDeviceInfo) -> FormatIssue? {
        if d.outputChannels <= 0 { return .noOutputChannels }
        if d.nominalSampleRate < minimumRate { return .handsFreeMode(rate: d.nominalSampleRate) }
        if d.nominalSampleRate > maximumRate { return .rateTooHigh(rate: d.nominalSampleRate) }
        return nil
    }

    /// Devices with outputs, internal ones excluded; Bluetooth first, then the rest, each group by name.
    public static func outputCandidates(_ all: [AudioDeviceInfo], internalUIDs: Set<String>) -> [AudioDeviceInfo] {
        all.filter { $0.outputChannels > 0 && !internalUIDs.contains($0.uid) }
            .sorted { a, b in
                let aBT = a.transport == .bluetooth, bBT = b.transport == .bluetooth
                if aBT != bBT { return aBT }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }
}

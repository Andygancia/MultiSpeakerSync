import Observation

/// Meter levels (0…1: dBFS -60…0 mapped linearly, 20 dB/s decay), kept apart from
/// `AppModel.outputs` on purpose: they change at 20 Hz, and if they lived in the rows
/// SwiftUI would rebuild the speaker list that often and interrupt slider drags.
/// Only the small meter views read this object.
@MainActor @Observable
public final class LevelMeters {
    public private(set) var inputLevel: Float = 0
    public private(set) var outputLevels: [String: Float] = [:]

    public init() {}

    public func level(for uid: String) -> Float { outputLevels[uid] ?? 0 }

    func setLevel(_ level: Float, for uid: String) {
        if outputLevels[uid, default: 0] != level { outputLevels[uid] = level }
    }

    func setInputLevel(_ level: Float) {
        if inputLevel != level { inputLevel = level }
    }

    func reset(_ uid: String) { setLevel(0, for: uid) }

    func resetAll() {
        if inputLevel != 0 { inputLevel = 0 }
        if outputLevels.values.contains(where: { $0 != 0 }) { outputLevels = [:] }
    }
}

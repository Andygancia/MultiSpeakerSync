import Foundation
import MultiSpeakerCore

/// Diagnostic CLI: `list` prints the devices, `tone <uid> [seconds]` plays a 440 Hz sine,
/// `publish` creates (or reuses) the "MultiSpeaker Sync" output.

private final class SineState {
    var phase: Double = 0
    var framesRendered = 0
    let increment: Double
    init(frequency: Double, sampleRate: Double) { increment = 2 * Double.pi * frequency / sampleRate }
}

private func printUsage() {
    FileHandle.standardError.write(Data("usage: msync-diag list | tone <uid> [seconds] | publish\n".utf8))
}

private func list(_ system: CoreAudioSystem) {
    for d in system.devices() {
        let latency = String(format: "%.1f ms", d.outputLatencyMs)
        print("\(d.uid) | \(d.name) | \(d.transport.rawValue) | \(d.inputChannels)/\(d.outputChannels) | \(Int(d.nominalSampleRate)) Hz | \(latency)")
    }
}

private func tone(_ system: CoreAudioSystem, uid: String, seconds: Double) -> Int32 {
    guard let device = system.devices().first(where: { $0.uid == uid }) else {
        FileHandle.standardError.write(Data("device not found: \(uid)\n".utf8))
        return 1
    }
    let sine = SineState(frequency: 440, sampleRate: device.nominalSampleRate > 0 ? device.nominalSampleRate : 48_000)
    do {
        let handle = try system.startOutput(uid: uid) { data, frames, channels in
            for f in 0..<frames {
                let sample = Float(sin(sine.phase) * 0.2)
                sine.phase += sine.increment
                if sine.phase > 2 * Double.pi { sine.phase -= 2 * Double.pi }
                for c in 0..<channels { data[f * channels + c] = sample }
            }
            sine.framesRendered += frames
        }
        Thread.sleep(forTimeInterval: seconds)
        system.stop(handle)
        print("played \(sine.framesRendered) frames on \(device.name)")
        return sine.framesRendered > 0 ? 0 : 1
    } catch {
        FileHandle.standardError.write(Data("tone failed: \(error)\n".utf8))
        return 1
    }
}

private func publish(_ system: CoreAudioSystem) -> Int32 {
    let provider = BlackHoleVirtualDevice(system: system)
    do {
        let uid = try provider.ensurePublishedOutput()
        print("published output: \(provider.displayName) (\(uid))")
        return 0
    } catch AudioSystemError.deviceNotFound(let missing) {
        FileHandle.standardError.write(Data("BlackHole 2ch is missing (device \(missing) not found). Install BlackHole 2ch from https://existential.audio/blackhole/ and retry.\n".utf8))
        return 1
    } catch {
        FileHandle.standardError.write(Data("publish failed: \(error)\n".utf8))
        return 1
    }
}

let arguments = CommandLine.arguments.dropFirst()
let system = CoreAudioSystem()
switch arguments.first {
case "list":
    list(system)
case "tone":
    let rest = Array(arguments.dropFirst())
    guard let uid = rest.first else { printUsage(); exit(2) }
    let seconds = rest.count > 1 ? (Double(rest[1]) ?? 2) : 2
    exit(tone(system, uid: uid, seconds: seconds))
case "publish":
    exit(publish(system))
default:
    printUsage()
    exit(2)
}

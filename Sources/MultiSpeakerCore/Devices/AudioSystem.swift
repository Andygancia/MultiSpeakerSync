import CoreAudio
import Foundation

public enum AudioSystemEvent: Equatable, Sendable {
    case devicesChanged
    case defaultOutputChanged(uid: String?)
    case deviceDied(uid: String)
    case sampleRateChanged(uid: String, rate: Double)
    /// The device's own output volume changed outside the app (Impostazioni › Suono,
    /// buttons on a Bluetooth speaker). Only reported for devices with running I/O.
    case hardwareVolumeChanged(uid: String, volume: Float)
}

/// Identifies one running I/O stream started through an `AudioSystem`.
public struct IOHandle: Hashable, Sendable {
    public let id: Int
    public let uid: String

    public init(id: Int, uid: String) {
        self.id = id
        self.uid = uid
    }
}

/// Real-time callbacks: always float32 interleaved. Called on the device IO thread.
public typealias InputCallback  = (_ data: UnsafePointer<Float>, _ frames: Int, _ channels: Int) -> Void
public typealias OutputCallback = (_ data: UnsafeMutablePointer<Float>, _ frames: Int, _ channels: Int) -> Void

public enum AudioSystemError: Error, Equatable {
    case deviceNotFound(String)
    case osStatus(Int32, String)
    case permissionDenied
    /// The device's stream is not 32-bit float linear PCM; the payload describes it.
    case unsupportedStreamFormat(String)

    /// The device cannot run in the app's float32 format (the row is unusable, not a transient failure).
    public var isUnsupportedFormat: Bool {
        switch self {
        case .unsupportedStreamFormat: return true
        case .osStatus(let code, _): return code == Int32(kAudioDeviceUnsupportedFormatError)
        default: return false
        }
    }
}

extension AudioSystemError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .deviceNotFound(let uid): return "Dispositivo non trovato (\(uid))."
        case .osStatus(let code, let operation): return "Errore CoreAudio \(code) durante \(operation)."
        case .permissionDenied: return "Accesso al microfono negato."
        case .unsupportedStreamFormat(let detail): return "Formato audio non supportato: \(detail)."
        }
    }
}

/// The only way the rest of the app talks to audio hardware.
public protocol AudioSystem: AnyObject {
    /// Always invoked on the main queue.
    var eventHandler: ((AudioSystemEvent) -> Void)? { get set }
    func devices() -> [AudioDeviceInfo]
    func defaultOutputUID() -> String?
    func setDefaultOutput(uid: String) throws
    func startInput(uid: String, callback: @escaping InputCallback) throws -> IOHandle
    func startOutput(uid: String, callback: @escaping OutputCallback) throws -> IOHandle
    /// Device-less source (click test without BlackHole).
    func startGenerator(sampleRate: Double, callback: @escaping InputCallback) throws -> IOHandle
    func stop(_ handle: IOHandle)
    /// The device's own output volume 0…1 (the one in Impostazioni › Suono), or nil when
    /// the device has no volume the app can set.
    func hardwareVolume(uid: String) -> Float?
    /// Sets the device's own output volume (clamped 0…1) and, above 0, clears its own mute.
    /// Returns false when the device has no settable volume.
    @discardableResult func setHardwareVolume(uid: String, _ volume: Float) -> Bool
}

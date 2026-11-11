import Foundation

public enum AudioSystemEvent: Equatable, Sendable {
    case devicesChanged
    case defaultOutputChanged(uid: String?)
    case deviceDied(uid: String)
    case sampleRateChanged(uid: String, rate: Double)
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
}

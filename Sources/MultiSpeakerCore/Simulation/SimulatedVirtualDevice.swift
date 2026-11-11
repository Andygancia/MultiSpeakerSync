import Foundation

/// `VirtualDeviceProvider` over the simulated system: same logic as `BlackHoleVirtualDevice`,
/// limited to the two known UIDs. It never mutates the simulated device list.
public final class SimulatedVirtualDevice: VirtualDeviceProvider {
    private let system: SimulatedAudioSystem

    public init(system: SimulatedAudioSystem) { self.system = system }

    public var displayName: String { BlackHoleConstants.aggregateName }

    public func captureDeviceUID(in devices: [AudioDeviceInfo]) -> String? {
        devices.contains { $0.uid == BlackHoleConstants.captureUID } ? BlackHoleConstants.captureUID : nil
    }

    public func publishedOutputUID(in devices: [AudioDeviceInfo]) -> String? {
        devices.contains { $0.uid == BlackHoleConstants.aggregateUID } ? BlackHoleConstants.aggregateUID : nil
    }

    public func ensurePublishedOutput() throws -> String {
        let devices = system.devices()
        if let uid = publishedOutputUID(in: devices) { return uid }
        guard captureDeviceUID(in: devices) != nil else {
            throw AudioSystemError.deviceNotFound(BlackHoleConstants.captureUID)
        }
        return BlackHoleConstants.aggregateUID
    }

    public func internalUIDs(in devices: [AudioDeviceInfo]) -> Set<String> {
        let known: Set<String> = [BlackHoleConstants.captureUID, BlackHoleConstants.aggregateUID]
        return Set(devices.map(\.uid)).intersection(known)
    }
}

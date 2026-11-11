import CoreAudio
import Foundation

/// Virtual output backed by BlackHole 2ch, published as a public aggregate device
/// named "MultiSpeaker Sync" (UID `com.multispeakersync.virtual`).
///
/// Extension point: a future `NativePluginVirtualDevice` implements `VirtualDeviceProvider` too,
/// returning the same UID both as the capture device and as the published output.
public final class BlackHoleVirtualDevice: VirtualDeviceProvider {
    private let system: CoreAudioSystem

    public init(system: CoreAudioSystem) { self.system = system }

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
        let blackHole = BlackHoleConstants.captureUID
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey as String: BlackHoleConstants.aggregateName,
            kAudioAggregateDeviceUIDKey as String: BlackHoleConstants.aggregateUID,
            kAudioAggregateDeviceSubDeviceListKey as String: [[kAudioSubDeviceUIDKey as String: blackHole]],
            kAudioAggregateDeviceMainSubDeviceKey as String: blackHole,
            kAudioAggregateDeviceIsPrivateKey as String: 0,
            kAudioAggregateDeviceIsStackedKey as String: 0,
        ]
        var newID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &newID)
        guard status == noErr else {
            throw AudioSystemError.osStatus(status, "AudioHardwareCreateAggregateDevice")
        }
        return BlackHoleConstants.aggregateUID
    }

    public func internalUIDs(in devices: [AudioDeviceInfo]) -> Set<String> {
        var result: Set<String> = []
        for device in devices {
            switch device.uid {
            case BlackHoleConstants.captureUID, BlackHoleConstants.aggregateUID:
                result.insert(device.uid)
            default:
                if device.transport == .aggregate, Self.subDeviceUIDs(ofAggregate: device.uid).contains(BlackHoleConstants.captureUID) {
                    result.insert(device.uid)
                }
            }
        }
        return result
    }

    /// UIDs of the sub-devices of the aggregate with the given UID (empty if unreadable).
    private static func subDeviceUIDs(ofAggregate uid: String) -> [String] {
        guard let id = HAL.allDeviceIDs().first(where: { HAL.string($0, kAudioDevicePropertyDeviceUID) == uid }) else { return [] }
        // The full sub-device list holds UID strings (the active list holds device IDs).
        var address = HAL.address(kAudioAggregateDevicePropertyFullSubDeviceList)
        var size = UInt32(MemoryLayout<CFArray?>.size)
        var list: Unmanaged<CFArray>?
        let status = withUnsafeMutablePointer(to: &list) {
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let list else { return [] }
        return (list.takeRetainedValue() as? [String]) ?? []
    }
}

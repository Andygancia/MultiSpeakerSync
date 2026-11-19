import AVFoundation
import CoreAudio
import Foundation
import os

let coreAudioLog = Logger(subsystem: "com.multispeakersync.app", category: "coreaudio")

/// `AudioSystem` backed by the CoreAudio HAL.
///
/// `startInput` may block waiting for the microphone permission prompt, so call it off the main thread.
public final class CoreAudioSystem: AudioSystem {
    /// Always invoked on the main queue.
    public var eventHandler: ((AudioSystemEvent) -> Void)?

    /// `IOHandle.uid` of streams started with `startGenerator`.
    public static let generatorUID = "generator"

    private let lock = NSLock()
    private var nextHandleID = 1
    private var running: [IOHandle: RunningIO] = [:]
    private var generators: [IOHandle: TimerDrivenInput] = [:]
    private var watches: [AudioDeviceID: DeviceWatch] = [:]
    private var systemListeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    public init() {
        addSystemListener(kAudioHardwarePropertyDevices) { [weak self] in
            self?.emit(.devicesChanged)
        }
        addSystemListener(kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in
            guard let self else { return }
            self.emit(.defaultOutputChanged(uid: self.defaultOutputUID()))
        }
    }

    deinit {
        lock.lock()
        let handles = Array(running.keys) + Array(generators.keys)
        lock.unlock()
        handles.forEach(stop)
        for (address, block) in systemListeners {
            var address = address
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
        }
    }

    // MARK: - Enumeration

    public func devices() -> [AudioDeviceInfo] {
        HAL.allDeviceIDs().compactMap(Self.info(for:))
    }

    public func defaultOutputUID() -> String? {
        guard let id = HAL.uint32(AudioObjectID(kAudioObjectSystemObject),
                                  kAudioHardwarePropertyDefaultOutputDevice),
              id != kAudioObjectUnknown else { return nil }
        return HAL.string(id, kAudioDevicePropertyDeviceUID)
    }

    public func setDefaultOutput(uid: String) throws {
        guard var deviceID = Self.deviceID(forUID: uid) else { throw AudioSystemError.deviceNotFound(uid) }
        var address = HAL.address(kAudioHardwarePropertyDefaultOutputDevice)
        let status = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                                UInt32(MemoryLayout<AudioDeviceID>.size), &deviceID)
        try check(status, "set default output")
    }

    // MARK: - I/O

    public func startInput(uid: String, callback: @escaping InputCallback) throws -> IOHandle {
        try ensureMicrophonePermission()
        return try startIO(uid: uid, kind: .input(callback))
    }

    public func startOutput(uid: String, callback: @escaping OutputCallback) throws -> IOHandle {
        try startIO(uid: uid, kind: .output(callback))
    }

    public func startGenerator(sampleRate: Double, callback: @escaping InputCallback) throws -> IOHandle {
        guard sampleRate.isFinite, sampleRate > 0 else { throw AudioSystemError.deviceNotFound(Self.generatorUID) }
        let generator = TimerDrivenInput(sampleRate: sampleRate, callback: callback)
        lock.lock()
        let handle = IOHandle(id: nextHandleID, uid: Self.generatorUID)
        nextHandleID += 1
        generators[handle] = generator
        lock.unlock()
        generator.start()
        return handle
    }

    public func stop(_ handle: IOHandle) {
        lock.lock()
        let io = running.removeValue(forKey: handle)
        let generator = generators.removeValue(forKey: handle)
        lock.unlock()
        generator?.stop()
        guard let io else { return }
        AudioDeviceStop(io.deviceID, io.procID)
        AudioDeviceDestroyIOProcID(io.deviceID, io.procID)
        io.state.freeScratch()
        unwatch(io.deviceID)
    }

    private func startIO(uid: String, kind: IOState.Kind) throws -> IOHandle {
        guard let deviceID = Self.deviceID(forUID: uid) else { throw AudioSystemError.deviceNotFound(uid) }
        let scope = kind.isInput ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput
        let channels = HAL.channelCount(deviceID, scope: scope)
        guard channels > 0 else { throw AudioSystemError.deviceNotFound(uid) }
        try checkFloat32(deviceID, scope: scope)

        let maxFrames = max(HAL.bufferFrameSizeMax(deviceID), EngineConfig.maxIOFrames)
        let state = IOState(kind: kind, capacitySamples: maxFrames * channels)
        var procID: AudioDeviceIOProcID?
        var status = AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, nil) { _, inInput, _, outOutput, _ in
            state.process(input: inInput, output: outOutput)
        }
        guard status == noErr, let procID else {
            state.freeScratch()
            throw AudioSystemError.osStatus(status, "create IOProc")
        }
        // A new IOProc runs every stream of the device. Turn off the other direction, so an
        // output with a microphone (AirPods, speakerphones) never opens it (no HFP switch).
        let unusedScope = kind.isInput ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeInput
        Self.disableStreams(deviceID, procID: procID, scope: unusedScope)
        status = AudioDeviceStart(deviceID, procID)
        guard status == noErr else {
            AudioDeviceDestroyIOProcID(deviceID, procID)
            state.freeScratch()
            throw AudioSystemError.osStatus(status, "start device")
        }

        lock.lock()
        let handle = IOHandle(id: nextHandleID, uid: uid)
        nextHandleID += 1
        running[handle] = RunningIO(deviceID: deviceID, procID: procID, state: state)
        lock.unlock()
        let aliveStatus = watch(deviceID, uid: uid)
        if aliveStatus != noErr, !kind.isInput {
            // Without the IsAlive listener a vanished speaker would never be reported.
            stop(handle)
            throw AudioSystemError.osStatus(aliveStatus, "add IsAlive listener")
        }
        return handle
    }

    /// Sets `kAudioDevicePropertyIOProcStreamUsage` so `procID` uses none of the device's
    /// streams in `scope`. Failure is logged, not fatal.
    private static func disableStreams(_ deviceID: AudioDeviceID, procID: AudioDeviceIOProcID,
                                       scope: AudioObjectPropertyScope) {
        let count = HAL.streamIDs(deviceID, scope: scope).count
        guard count > 0 else { return }
        // Variable-length struct: mIOProc, mNumberStreams, then mNumberStreams UInt32 flags.
        let size = MemoryLayout<AudioHardwareIOProcStreamUsage>.size + (count - 1) * MemoryLayout<UInt32>.size
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size,
                                                   alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: size)
        let usage = raw.bindMemory(to: AudioHardwareIOProcStreamUsage.self, capacity: 1)
        usage.pointee.mIOProc = unsafeBitCast(procID, to: UnsafeMutableRawPointer.self)
        usage.pointee.mNumberStreams = UInt32(count)
        let flagsOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)
            ?? MemoryLayout<UnsafeMutableRawPointer>.size + MemoryLayout<UInt32>.size
        let flags = (raw + flagsOffset).assumingMemoryBound(to: UInt32.self)
        for i in 0..<count { flags[i] = 0 }
        var address = HAL.address(kAudioDevicePropertyIOProcStreamUsage, scope: scope)
        let status = AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(size), raw)
        if status != noErr {
            let direction = scope == kAudioObjectPropertyScopeInput ? "input" : "output"
            coreAudioLog.error("IOProc stream usage (\(direction, privacy: .public)) failed on device \(deviceID): \(status)")
        }
    }

    private func checkFloat32(_ deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) throws {
        guard let stream = HAL.streamIDs(deviceID, scope: scope).first,
              let format = HAL.streamFormat(stream) else { return }
        let isFloat = format.mFormatID == kAudioFormatLinearPCM
            && format.mFormatFlags & kAudioFormatFlagIsFloat != 0
            && format.mBitsPerChannel == 32
        if !isFloat {
            let kind = format.mFormatFlags & kAudioFormatFlagIsFloat != 0 ? "float" : "intero"
            throw AudioSystemError.unsupportedStreamFormat(
                "\(Self.fourCC(format.mFormatID)) \(format.mBitsPerChannel) bit \(kind)")
        }
    }

    private static func fourCC(_ code: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> UInt32($0)) & 0xFF) }
        guard bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) else { return String(code) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func ensureMicrophonePermission() throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return
        case .notDetermined:
            assert(!Thread.isMainThread, "startInput must be called off the main thread")
            let granted = RTAtomicBool(false)
            let done = DispatchSemaphore(value: 0)
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                granted.store(ok)
                done.signal()
            }
            if done.wait(timeout: .now() + 60) == .timedOut || !granted.load() {
                throw AudioSystemError.permissionDenied
            }
        default:
            throw AudioSystemError.permissionDenied
        }
    }

    private func check(_ status: OSStatus, _ operation: String) throws {
        if status != noErr { throw AudioSystemError.osStatus(status, operation) }
    }

    // MARK: - Listeners

    private func emit(_ event: AudioSystemEvent) {
        if Thread.isMainThread {
            eventHandler?(event)
        } else {
            DispatchQueue.main.async { [weak self] in self?.eventHandler?(event) }
        }
    }

    private func addSystemListener(_ selector: AudioObjectPropertySelector, _ action: @escaping () -> Void) {
        var address = HAL.address(selector)
        let block: AudioObjectPropertyListenerBlock = { _, _ in action() }
        let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
        if status == noErr {
            systemListeners.append((address, block))
        } else {
            coreAudioLog.error("System listener \(selector) registration failed: \(status)")
        }
    }

    /// Adds IsAlive / NominalSampleRate listeners the first time a device gets a running IOProc.
    /// Failures are logged; returns the IsAlive registration status (`noErr` if already watched).
    @discardableResult
    private func watch(_ deviceID: AudioDeviceID, uid: String) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        if let existing = watches[deviceID] {
            existing.refCount += 1
            return noErr
        }
        let watch = DeviceWatch()
        let alive: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            if HAL.uint32(deviceID, kAudioDevicePropertyDeviceIsAlive) ?? 0 == 0 {
                self?.emit(.deviceDied(uid: uid))
            }
        }
        let rate: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            let value = HAL.float64(deviceID, kAudioDevicePropertyNominalSampleRate) ?? 0
            self?.emit(.sampleRateChanged(uid: uid, rate: value))
        }
        var aliveStatus = noErr
        for (selector, block) in [(kAudioDevicePropertyDeviceIsAlive, alive), (kAudioDevicePropertyNominalSampleRate, rate)] {
            var address = HAL.address(selector)
            let status = AudioObjectAddPropertyListenerBlock(deviceID, &address, .main, block)
            if status == noErr {
                watch.listeners.append((address, block))
            } else {
                coreAudioLog.error("Listener \(selector) registration failed on device \(deviceID): \(status)")
                if selector == kAudioDevicePropertyDeviceIsAlive { aliveStatus = status }
            }
        }
        // The device's own volume and mute, so the app's slider follows changes made in
        // Impostazioni › Suono or with a speaker's buttons. Best effort: failures are logged.
        let volume: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let value = Self.currentHardwareVolume(deviceID) else { return }
            self?.emit(.hardwareVolumeChanged(uid: uid, volume: value))
        }
        var volumeAddresses = HAL.settableVolumeElements(deviceID).map {
            AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                       mScope: kAudioObjectPropertyScopeOutput, mElement: $0)
        }
        if !volumeAddresses.isEmpty {
            volumeAddresses.append(HAL.address(kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput))
        }
        for var address in volumeAddresses {
            var probe = address
            guard AudioObjectHasProperty(deviceID, &probe) else { continue }
            let status = AudioObjectAddPropertyListenerBlock(deviceID, &address, .main, volume)
            if status == noErr {
                watch.listeners.append((address, volume))
            } else {
                coreAudioLog.error("Volume listener registration failed on device \(deviceID): \(status)")
            }
        }
        // Registered even when IsAlive failed, so `stop` → `unwatch` balances the refcount.
        watches[deviceID] = watch
        return aliveStatus
    }

    private func unwatch(_ deviceID: AudioDeviceID) {
        lock.lock()
        defer { lock.unlock() }
        guard let watch = watches[deviceID] else { return }
        watch.refCount -= 1
        guard watch.refCount == 0 else { return }
        watches[deviceID] = nil
        for (address, block) in watch.listeners {
            var address = address
            AudioObjectRemovePropertyListenerBlock(deviceID, &address, .main, block)
        }
    }

    // MARK: - Device's own volume

    public func hardwareVolume(uid: String) -> Float? {
        guard let id = Self.deviceID(forUID: uid) else { return nil }
        return Self.currentHardwareVolume(id)
    }

    @discardableResult
    public func setHardwareVolume(uid: String, _ volume: Float) -> Bool {
        guard let id = Self.deviceID(forUID: uid) else { return false }
        let elements = HAL.settableVolumeElements(id)
        guard !elements.isEmpty else { return false }
        let value = volume.isFinite ? min(max(volume, 0), 1) : 0
        for element in elements { HAL.setVolumeScalar(id, element: element, value) }
        if value > 0 { HAL.setMuted(id, false) }
        return true
    }

    /// Volume of a device that has one the app can set; a muted device reads as 0.
    static func currentHardwareVolume(_ id: AudioDeviceID) -> Float? {
        let values = HAL.settableVolumeElements(id).compactMap { HAL.volumeScalar(id, element: $0) }
        guard !values.isEmpty else { return nil }
        if HAL.isMuted(id) { return 0 }
        return values.reduce(0, +) / Float(values.count)
    }

    // MARK: - Device info

    private static func deviceID(forUID uid: String) -> AudioDeviceID? {
        HAL.allDeviceIDs().first { HAL.string($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    private static func info(for id: AudioDeviceID) -> AudioDeviceInfo? {
        guard let uid = HAL.string(id, kAudioDevicePropertyDeviceUID) else { return nil }
        let rate = HAL.float64(id, kAudioDevicePropertyNominalSampleRate) ?? 0
        return AudioDeviceInfo(
            uid: uid,
            name: HAL.string(id, kAudioObjectPropertyName) ?? uid,
            transport: transport(HAL.uint32(id, kAudioDevicePropertyTransportType) ?? 0),
            inputChannels: HAL.channelCount(id, scope: kAudioObjectPropertyScopeInput),
            outputChannels: HAL.channelCount(id, scope: kAudioObjectPropertyScopeOutput),
            nominalSampleRate: rate,
            outputLatencyMs: outputLatencyMs(id, rate: rate))
    }

    private static func transport(_ type: UInt32) -> AudioDeviceInfo.Transport {
        switch type {
        case kAudioDeviceTransportTypeBuiltIn: return .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return .bluetooth
        case kAudioDeviceTransportTypeUSB: return .usb
        case kAudioDeviceTransportTypeAggregate: return .aggregate
        case kAudioDeviceTransportTypeVirtual: return .virtual
        case kAudioDeviceTransportTypeAirPlay: return .airPlay
        default: return .other
        }
    }

    /// (device latency + safety offset + buffer size + first output stream latency) / rate, output scope.
    private static func outputLatencyMs(_ id: AudioDeviceID, rate: Double) -> Double {
        guard rate > 0 else { return 0 }
        let out = kAudioObjectPropertyScopeOutput
        var frames = Double(HAL.uint32(id, kAudioDevicePropertyLatency, scope: out) ?? 0)
        frames += Double(HAL.uint32(id, kAudioDevicePropertySafetyOffset, scope: out) ?? 0)
        frames += Double(HAL.uint32(id, kAudioDevicePropertyBufferFrameSize, scope: out) ?? 0)
        if let stream = HAL.streamIDs(id, scope: out).first {
            frames += Double(HAL.uint32(stream, kAudioStreamPropertyLatency) ?? 0)
        }
        return frames / rate * 1000
    }
}

// MARK: - Per-IOProc state

private struct RunningIO {
    let deviceID: AudioDeviceID
    let procID: AudioDeviceIOProcID
    let state: IOState
}

private final class DeviceWatch {
    var refCount = 1
    var listeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
}

/// Everything the IOProc touches. `process` runs on the device IO thread: pointer copies and the
/// stored callback only — no allocation, locks or Swift collections.
private final class IOState {
    enum Kind {
        case input(InputCallback)
        case output(OutputCallback)

        var isInput: Bool {
            if case .input = self { return true }
            return false
        }
    }

    private let inputCallback: InputCallback?
    private let outputCallback: OutputCallback?
    private var scratch: UnsafeMutablePointer<Float>?
    private let capacitySamples: Int

    init(kind: Kind, capacitySamples: Int) {
        switch kind {
        case .input(let cb): inputCallback = cb; outputCallback = nil
        case .output(let cb): inputCallback = nil; outputCallback = cb
        }
        self.capacitySamples = capacitySamples
        scratch = .allocate(capacity: capacitySamples)
        scratch?.initialize(repeating: 0, count: capacitySamples)
    }

    /// Call only after the IOProc has been stopped and destroyed.
    func freeScratch() {
        scratch?.deallocate()
        scratch = nil
    }

    deinit { freeScratch() }

    func process(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        if let inputCallback {
            processInput(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)), inputCallback)
        } else if let outputCallback {
            processOutput(UnsafeMutableAudioBufferListPointer(output), outputCallback)
        }
    }

    private func processInput(_ list: UnsafeMutableAudioBufferListPointer, _ callback: InputCallback) {
        let count = list.count
        guard count > 0 else { return }
        let first = list[0]
        guard first.mNumberChannels > 0, let firstData = first.mData else { return }
        var frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * Int(first.mNumberChannels))
        if count == 1 {
            callback(UnsafePointer(firstData.assumingMemoryBound(to: Float.self)), frames, Int(first.mNumberChannels))
            return
        }
        guard let scratch else { return }
        var total = 0
        for i in 0..<count { total += Int(list[i].mNumberChannels) }
        frames = min(frames, capacitySamples / total)
        var base = 0
        for i in 0..<count {
            let buffer = list[i]
            let nch = Int(buffer.mNumberChannels)
            if let data = buffer.mData {
                let src = data.assumingMemoryBound(to: Float.self)
                for f in 0..<frames {
                    for c in 0..<nch { scratch[f * total + base + c] = src[f * nch + c] }
                }
            } else {
                for f in 0..<frames {
                    for c in 0..<nch { scratch[f * total + base + c] = 0 }
                }
            }
            base += nch
        }
        callback(UnsafePointer(scratch), frames, total)
    }

    private func processOutput(_ list: UnsafeMutableAudioBufferListPointer, _ callback: OutputCallback) {
        let count = list.count
        guard count > 0 else { return }
        let first = list[0]
        guard first.mNumberChannels > 0, let firstData = first.mData else { return }
        var frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * Int(first.mNumberChannels))
        if count == 1 {
            callback(firstData.assumingMemoryBound(to: Float.self), frames, Int(first.mNumberChannels))
            return
        }
        guard let scratch else { return }
        var total = 0
        for i in 0..<count { total += Int(list[i].mNumberChannels) }
        frames = min(frames, capacitySamples / total)
        callback(scratch, frames, total)
        var base = 0
        for i in 0..<count {
            let buffer = list[i]
            let nch = Int(buffer.mNumberChannels)
            if let data = buffer.mData {
                let dst = data.assumingMemoryBound(to: Float.self)
                for f in 0..<frames {
                    for c in 0..<nch { dst[f * nch + c] = scratch[f * total + base + c] }
                }
            }
            base += nch
        }
    }
}

// MARK: - HAL property helpers

enum HAL {
    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func scalar<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                          scope: AudioObjectPropertyScope, initial: T) -> T? {
        var address = address(selector, scope: scope)
        guard AudioObjectHasProperty(id, &address) else { return nil }
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)
        }
        return status == noErr ? value : nil
    }

    static func uint32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        scalar(id, selector, scope: scope, initial: UInt32(0))
    }

    static func float64(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Float64? {
        scalar(id, selector, scope: scope, initial: Float64(0))
    }

    static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    static func array<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                         scope: AudioObjectPropertyScope, of _: T.Type, zero: T) -> [T] {
        var address = address(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var values = [T](repeating: zero, count: Int(size) / MemoryLayout<T>.stride)
        let status = values.withUnsafeMutableBufferPointer {
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0.baseAddress!)
        }
        return status == noErr ? Array(values.prefix(Int(size) / MemoryLayout<T>.stride)) : []
    }

    // Output volume of a device: one control on the main element, or one per channel.

    static func settableVolumeElements(_ id: AudioDeviceID) -> [AudioObjectPropertyElement] {
        func settable(_ element: AudioObjectPropertyElement) -> Bool {
            var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                                     mScope: kAudioObjectPropertyScopeOutput, mElement: element)
            guard AudioObjectHasProperty(id, &address) else { return false }
            var isSettable: DarwinBoolean = false
            return AudioObjectIsPropertySettable(id, &address, &isSettable) == noErr && isSettable.boolValue
        }
        if settable(kAudioObjectPropertyElementMain) { return [kAudioObjectPropertyElementMain] }
        let channels = channelCount(id, scope: kAudioObjectPropertyScopeOutput)
        return channels > 0 ? (1...UInt32(channels)).filter(settable) : []
    }

    static func volumeScalar(_ id: AudioDeviceID, element: AudioObjectPropertyElement) -> Float? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                                 mScope: kAudioObjectPropertyScopeOutput, mElement: element)
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    static func setVolumeScalar(_ id: AudioDeviceID, element: AudioObjectPropertyElement, _ value: Float) {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                                 mScope: kAudioObjectPropertyScopeOutput, mElement: element)
        var scalar = Float32(value)
        let status = AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &scalar)
        if status != noErr { coreAudioLog.error("Setting volume on device \(id) failed: \(status)") }
    }

    static func isMuted(_ id: AudioDeviceID) -> Bool {
        (uint32(id, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput) ?? 0) != 0
    }

    static func setMuted(_ id: AudioDeviceID, _ muted: Bool) {
        var address = address(kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput)
        var isSettable: DarwinBoolean = false
        guard AudioObjectHasProperty(id, &address),
              AudioObjectIsPropertySettable(id, &address, &isSettable) == noErr, isSettable.boolValue else { return }
        var value: UInt32 = muted ? 1 : 0
        let status = AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
        if status != noErr { coreAudioLog.error("Setting mute on device \(id) failed: \(status)") }
    }

    static func allDeviceIDs() -> [AudioDeviceID] {
        array(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices,
              scope: kAudioObjectPropertyScopeGlobal, of: AudioDeviceID.self, zero: 0)
    }

    static func streamIDs(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> [AudioStreamID] {
        array(id, kAudioDevicePropertyStreams, scope: scope, of: AudioStreamID.self, zero: 0)
    }

    static func streamFormat(_ stream: AudioStreamID) -> AudioStreamBasicDescription? {
        scalar(stream, kAudioStreamPropertyVirtualFormat, scope: kAudioObjectPropertyScopeGlobal,
               initial: AudioStreamBasicDescription())
    }

    static func channelCount(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var address = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size),
                                                   alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let listPointer = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, listPointer) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(listPointer).reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func bufferFrameSizeMax(_ id: AudioDeviceID) -> Int {
        let range = scalar(id, kAudioDevicePropertyBufferFrameSizeRange, scope: kAudioObjectPropertyScopeGlobal,
                           initial: AudioValueRange(mMinimum: 0, mMaximum: 0))
        return Int(range?.mMaximum ?? 0)
    }
}

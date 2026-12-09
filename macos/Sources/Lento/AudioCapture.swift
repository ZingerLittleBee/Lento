import CoreAudio
import Foundation

struct AudioInputDevice: Identifiable, Hashable, Sendable {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

enum AudioDevices {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func inputDevices() -> [AudioInputDevice] {
        objects(system, kAudioHardwarePropertyDevices).compactMap { id in
            guard !objects(id, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).isEmpty,
                  let uid = string(id, kAudioDevicePropertyDeviceUID),
                  let name = string(id, kAudioObjectPropertyName)
            else { return nil }
            return AudioInputDevice(id: id, uid: uid, name: name)
        }
    }

    static func defaultInputID() -> AudioDeviceID? {
        var id = AudioDeviceID(0)
        guard read(system, kAudioHardwarePropertyDefaultInputDevice, into: &id), id != 0 else { return nil }
        return id
    }

    static func defaultInputName() -> String? {
        defaultInputID().flatMap { string($0, kAudioObjectPropertyName) }
    }

    static func resolve(uid: String?) -> AudioDeviceID? {
        if let uid, let pinned = inputDevices().first(where: { $0.uid == uid })?.id, isAlive(pinned) {
            return pinned
        }
        return defaultInputID()
    }

    static func isAlive(_ id: AudioDeviceID) -> Bool {
        var alive = UInt32(0)
        return read(id, kAudioDevicePropertyDeviceIsAlive, into: &alive) && alive != 0
    }

    static func nominalSampleRate(_ id: AudioDeviceID) -> Double? {
        var rate = Double(0)
        guard read(id, kAudioDevicePropertyNominalSampleRate, into: &rate), rate.isFinite, rate > 0 else { return nil }
        return rate
    }

    static func inputStreamFormats(_ id: AudioDeviceID) -> [AudioStreamBasicDescription]? {
        var formats: [AudioStreamBasicDescription] = []
        for stream in objects(id, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput) {
            var format = AudioStreamBasicDescription()
            guard read(stream, kAudioStreamPropertyVirtualFormat, into: &format) else { return nil }
            formats.append(format)
        }
        return formats.isEmpty ? nil : formats
    }

    static func objects(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func read<T>(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        into value: inout T
    ) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer)
        } == noErr
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var value: Unmanaged<CFString>?
        guard read(id, selector, into: &value), let value else { return nil }
        return value.takeRetainedValue() as String
    }
}

enum AudioResampler {
    static let targetRate: Double = 16_000

    static func resample(_ mono: [Float], from sourceRate: Double) -> [Float] {
        guard !mono.isEmpty, sourceRate.isFinite, sourceRate > 0 else { return [] }
        if abs(sourceRate - targetRate) < 1 {
            return mono
        }
        let ratio = sourceRate / targetRate
        let outputCount = Int((Double(mono.count) / ratio).rounded(.down))
        guard outputCount > 0 else { return [] }
        var output = [Float]()
        output.reserveCapacity(outputCount)
        if ratio > 1.25 {
            for index in 0..<outputCount {
                let start = Int((Double(index) * ratio).rounded(.down))
                let end = min(mono.count, max(start + 1, Int((Double(index + 1) * ratio).rounded(.up))))
                var sum: Float = 0
                for sample in start..<end {
                    sum += mono[sample]
                }
                output.append(sum / Float(end - start))
            }
        } else {
            let last = mono.count - 1
            for index in 0..<outputCount {
                let position = Double(index) * ratio
                let lower = min(last, Int(position))
                let upper = min(last, lower + 1)
                let fraction = Float(position - Double(lower))
                output.append(mono[lower] * (1 - fraction) + mono[upper] * fraction)
            }
        }
        return output
    }
}

private final class DeviceTap: @unchecked Sendable {
    let deviceID: AudioDeviceID
    let sampleRate: Double
    private let nominalRate: Double
    private let listenerQueue: DispatchQueue
    private let ioQueue = DispatchQueue(label: "app.lento.audio.io", qos: .userInteractive)
    private var rateListener: AudioObjectPropertyListenerBlock?
    private var procID: AudioDeviceIOProcID?

    private static var rateAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    init(deviceID: AudioDeviceID, queue: DispatchQueue, changed: @escaping @Sendable () -> Void) throws {
        var address = DeviceTap.rateAddress
        let listener: AudioObjectPropertyListenerBlock = { _, _ in changed() }
        let watching = AudioObjectAddPropertyListenerBlock(deviceID, &address, queue, listener) == noErr
        guard let nominalRate = AudioDevices.nominalSampleRate(deviceID),
              let formats = AudioDevices.inputStreamFormats(deviceID),
              formats.allSatisfy(DeviceTap.isFloat32)
        else {
            if watching {
                AudioObjectRemovePropertyListenerBlock(deviceID, &address, queue, listener)
            }
            throw LentoError(message: "这个麦克风的音频格式不受支持")
        }
        let streamRate = formats[0].mSampleRate
        self.deviceID = deviceID
        self.sampleRate = streamRate.isFinite && streamRate > 0 ? streamRate : nominalRate
        self.nominalRate = nominalRate
        self.listenerQueue = queue
        self.rateListener = watching ? listener : nil
    }

    deinit {
        stop()
    }

    var rateChanged: Bool {
        guard let rate = AudioDevices.nominalSampleRate(deviceID) else { return true }
        return abs(rate - nominalRate) > 1
    }

    func start(_ deliver: @escaping @Sendable ([Float]) -> Void) throws {
        var created: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&created, deviceID, ioQueue) { _, input, _, _, _ in
            let samples = DeviceTap.mono(from: input)
            if !samples.isEmpty {
                deliver(samples)
            }
        }
        guard status == noErr, let created else {
            throw LentoError(message: "麦克风无法打开（\(status)）")
        }
        Self.leaveOutputUnused(by: created, on: deviceID)
        let started = AudioDeviceStart(deviceID, created)
        guard started == noErr else {
            AudioDeviceDestroyIOProcID(deviceID, created)
            throw LentoError(message: "麦克风无法启动（\(started)）")
        }
        procID = created
    }

    func stop() {
        if let rateListener {
            var address = Self.rateAddress
            AudioObjectRemovePropertyListenerBlock(deviceID, &address, listenerQueue, rateListener)
            self.rateListener = nil
        }
        if let procID {
            AudioDeviceStop(deviceID, procID)
            AudioDeviceDestroyIOProcID(deviceID, procID)
            self.procID = nil
        }
    }

    private static func isFloat32(_ format: AudioStreamBasicDescription) -> Bool {
        format.mFormatID == kAudioFormatLinearPCM
            && format.mFormatFlags & kAudioFormatFlagIsFloat != 0
            && format.mBitsPerChannel == 32
            && format.mChannelsPerFrame > 0
    }

    private static func mono(from input: UnsafePointer<AudioBufferList>) -> [Float] {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        var frames = Int.max
        var channels = 0
        for buffer in buffers {
            let count = Int(buffer.mNumberChannels)
            guard count > 0, buffer.mData != nil else { continue }
            frames = min(frames, Int(buffer.mDataByteSize) / (count * MemoryLayout<Float>.size))
            channels += count
        }
        guard channels > 0, frames > 0 else { return [] }
        var mono = [Float](repeating: 0, count: frames)
        for buffer in buffers {
            let count = Int(buffer.mNumberChannels)
            guard count > 0, let data = buffer.mData else { continue }
            let samples = data.assumingMemoryBound(to: Float.self)
            for frame in 0..<frames {
                var sum: Float = 0
                for channel in 0..<count {
                    sum += samples[frame * count + channel]
                }
                mono[frame] += sum
            }
        }
        if channels > 1 {
            let scale = 1 / Float(channels)
            for frame in 0..<frames {
                mono[frame] *= scale
            }
        }
        return mono
    }

    private static func leaveOutputUnused(by proc: AudioDeviceIOProcID, on deviceID: AudioDeviceID) {
        let streams = AudioDevices.objects(deviceID, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
        guard !streams.isEmpty,
              let countOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mNumberStreams),
              let flagsOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)
        else { return }
        let size = flagsOffset + streams.count * MemoryLayout<UInt32>.size
        let usage = UnsafeMutableRawPointer.allocate(
            byteCount: size,
            alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment
        )
        defer { usage.deallocate() }
        usage.initializeMemory(as: UInt8.self, repeating: 0, count: size)
        usage.storeBytes(of: proc, as: AudioDeviceIOProcID.self)
        usage.storeBytes(of: UInt32(streams.count), toByteOffset: countOffset, as: UInt32.self)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyIOProcStreamUsage,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(size), usage)
    }
}

private final class PCMSink: @unchecked Sendable {
    private static let maxPreRollSamples = 16_000
    private let lock = NSLock()
    private var consumer: (@Sendable ([Float]) -> Void)?
    private var preRoll: [Float] = []
    private var active = true

    init(consumer: (@Sendable ([Float]) -> Void)?) {
        self.consumer = consumer
    }

    func consume(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard active else { return }
        if let consumer {
            consumer(samples)
        } else {
            preRoll.append(contentsOf: samples)
            if preRoll.count > Self.maxPreRollSamples {
                preRoll.removeFirst(preRoll.count - Self.maxPreRollSamples)
            }
        }
    }

    func promote(to consumer: @escaping @Sendable ([Float]) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        if !preRoll.isEmpty {
            consumer(preRoll)
            preRoll.removeAll(keepingCapacity: false)
        }
        self.consumer = consumer
    }

    func invalidate() {
        lock.lock()
        defer { lock.unlock() }
        active = false
        consumer = nil
        preRoll.removeAll(keepingCapacity: false)
    }
}

final class AudioCapture: @unchecked Sendable {
    private static let watchedSelectors = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice]

    private let queue = DispatchQueue(label: "app.lento.audio", qos: .userInteractive)
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var systemListener: AudioObjectPropertyListenerBlock?
    private var sink: PCMSink?
    private var tap: DeviceTap?
    private var tapSerial: UInt64 = 0
    private var pending: [Float] = []
    private var deviceUID: String?
    private var onError: (@Sendable (String) -> Void)?

    init() {
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.reconcile()
        }
        for selector in Self.watchedSelectors {
            var address = Self.systemAddress(selector)
            AudioObjectAddPropertyListenerBlock(AudioDevices.system, &address, queue, listener)
        }
        systemListener = listener
    }

    deinit {
        if let systemListener {
            for selector in Self.watchedSelectors {
                var address = Self.systemAddress(selector)
                AudioObjectRemovePropertyListenerBlock(AudioDevices.system, &address, queue, systemListener)
            }
        }
        tap?.stop()
    }

    func startPreRoll(deviceUID: String?) {
        let gen = nextGeneration()
        queue.async { [self] in
            guard currentGeneration() == gen else { return }
            try? startEngine(deviceUID: deviceUID, consumer: nil, onError: nil)
        }
    }

    func stream(
        deviceUID: String?,
        to consumer: @escaping @Sendable ([Float]) -> Void,
        onError: @escaping @Sendable (String) -> Void
    ) {
        let gen = currentGeneration()
        queue.async { [self] in
            guard currentGeneration() == gen else { return }
            if tap != nil, let sink, self.deviceUID == deviceUID {
                self.onError = onError
                sink.promote(to: consumer)
                return
            }
            do {
                try startEngine(deviceUID: deviceUID, consumer: consumer, onError: onError)
            } catch {
                onError(error.localizedDescription)
            }
        }
    }

    func stop(then completion: (@Sendable () -> Void)? = nil) {
        _ = nextGeneration()
        queue.async { [self] in
            stopEngine()
            completion?()
        }
    }

    private static func systemAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private func nextGeneration() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        generation &+= 1
        return generation
    }

    private func currentGeneration() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    private func startEngine(
        deviceUID: String?,
        consumer: (@Sendable ([Float]) -> Void)?,
        onError: (@Sendable (String) -> Void)?
    ) throws {
        stopEngine()
        self.deviceUID = deviceUID
        self.onError = onError
        sink = PCMSink(consumer: consumer)
        do {
            try openTap()
        } catch {
            stopEngine()
            throw error
        }
    }

    private func openTap() throws {
        guard let deviceID = AudioDevices.resolve(uid: deviceUID) else {
            throw LentoError(message: "没有可用的麦克风")
        }
        tapSerial &+= 1
        let serial = tapSerial
        let tap = try DeviceTap(deviceID: deviceID, queue: queue) { [weak self] in
            self?.reconcile()
        }
        do {
            try tap.start { [weak self] samples in
                guard let self else { return }
                self.queue.async {
                    self.receive(samples, serial: serial)
                }
            }
        } catch {
            tap.stop()
            throw error
        }
        self.tap = tap
    }

    private func receive(_ samples: [Float], serial: UInt64) {
        guard serial == tapSerial, let tap, let sink else { return }
        pending.append(contentsOf: samples)
        let block = max(1, Int((tap.sampleRate / 50).rounded()))
        var offset = 0
        while pending.count - offset >= block {
            sink.consume(AudioResampler.resample(Array(pending[offset..<offset + block]), from: tap.sampleRate))
            offset += block
        }
        if offset > 0 {
            pending.removeFirst(offset)
        }
    }

    private func reconcile() {
        guard sink != nil else { return }
        if let tap {
            if AudioDevices.resolve(uid: deviceUID) == tap.deviceID, !tap.rateChanged { return }
            closeTap()
        }
        do {
            try openTap()
        } catch {
            onError?(error.localizedDescription)
        }
    }

    private func closeTap() {
        guard let tap else { return }
        tap.stop()
        if let sink, !pending.isEmpty {
            sink.consume(AudioResampler.resample(pending, from: tap.sampleRate))
        }
        pending.removeAll(keepingCapacity: true)
        tapSerial &+= 1
        self.tap = nil
    }

    private func stopEngine() {
        closeTap()
        sink?.invalidate()
        sink = nil
        deviceUID = nil
        onError = nil
    }
}

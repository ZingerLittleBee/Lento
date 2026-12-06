import AVFoundation
import CLentoCore
import CoreAudio

struct AudioInputDevice: Identifiable, Hashable, Sendable {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

enum AudioDevices {
    static func inputDevices() -> [AudioInputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids.compactMap { id in
            guard hasInputStreams(id),
                  let uid = stringProperty(id, kAudioDevicePropertyDeviceUID),
                  let name = stringProperty(id, kAudioObjectPropertyName)
            else { return nil }
            return AudioInputDevice(id: id, uid: uid, name: name)
        }
    }

    static func defaultInputName() -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        guard status == noErr, id != 0 else { return nil }
        return stringProperty(id, kAudioObjectPropertyName)
    }

    static func deviceID(forUID uid: String) -> AudioDeviceID? {
        inputDevices().first { $0.uid == uid }?.id
    }

    private static func hasInputStreams(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func stringProperty(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}

enum AudioResampler {
    static let targetRate: Double = 16_000

    static func monoSamples(from buffer: AVAudioPCMBuffer) -> [Float] {
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frames > 0, channels > 0 else { return [] }
        var mono = [Float](repeating: 0, count: frames)
        let scale = 1 / Float(channels)
        let interleaved = buffer.format.isInterleaved

        if let data = buffer.floatChannelData {
            if interleaved {
                let samples = data[0]
                for frame in 0..<frames {
                    var sum: Float = 0
                    for channel in 0..<channels {
                        sum += samples[frame * channels + channel]
                    }
                    mono[frame] = sum * scale
                }
            } else {
                for channel in 0..<channels {
                    let samples = data[channel]
                    for frame in 0..<frames {
                        mono[frame] += samples[frame] * scale
                    }
                }
            }
            return mono
        }

        if let data = buffer.int16ChannelData {
            let intScale = scale / 32768
            if interleaved {
                let samples = data[0]
                for frame in 0..<frames {
                    var sum: Float = 0
                    for channel in 0..<channels {
                        sum += Float(samples[frame * channels + channel])
                    }
                    mono[frame] = sum * intScale
                }
            } else {
                for channel in 0..<channels {
                    let samples = data[channel]
                    for frame in 0..<frames {
                        mono[frame] += Float(samples[frame]) * intScale
                    }
                }
            }
            return mono
        }

        if let data = buffer.int32ChannelData {
            let intScale = scale / 2_147_483_648
            if interleaved {
                let samples = data[0]
                for frame in 0..<frames {
                    var sum: Float = 0
                    for channel in 0..<channels {
                        sum += Float(samples[frame * channels + channel])
                    }
                    mono[frame] = sum * intScale
                }
            } else {
                for channel in 0..<channels {
                    let samples = data[channel]
                    for frame in 0..<frames {
                        mono[frame] += Float(samples[frame]) * intScale
                    }
                }
            }
            return mono
        }

        return []
    }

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

private final class PCMSink: @unchecked Sendable {
    private static let maxPreRollSamples = 16_000
    private let lock = NSLock()
    private var consumer: (@Sendable ([Float]) -> Void)?
    private var preRoll: [Float] = []
    private var active = true

    init(consumer: (@Sendable ([Float]) -> Void)?) {
        self.consumer = consumer
    }

    func consume(_ buffer: AVAudioPCMBuffer) {
        let rate = buffer.format.sampleRate
        guard rate.isFinite, rate > 0, buffer.frameLength > 0 else { return }
        let samples = AudioResampler.resample(AudioResampler.monoSamples(from: buffer), from: rate)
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
    private let queue = DispatchQueue(label: "app.lento.audio", qos: .userInteractive)
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var engine: AVAudioEngine?
    private var sink: PCMSink?

    func startPreRoll(deviceUID: String?) {
        let gen = nextGeneration()
        queue.async { [self] in
            guard currentGeneration() == gen else { return }
            try? startEngine(deviceUID: deviceUID, consumer: nil, generation: gen)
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
            if engine != nil, let sink {
                sink.promote(to: consumer)
                return
            }
            do {
                try startEngine(deviceUID: deviceUID, consumer: consumer, generation: gen)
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
        generation gen: UInt64
    ) throws {
        stopEngine()
        guard currentGeneration() == gen else { return }
        guard AVCaptureDevice.default(for: .audio) != nil else {
            throw LentoError(message: "没有可用的麦克风")
        }

        let engine = AVAudioEngine()
        let sink = PCMSink(consumer: consumer)
        var startError: Error?
        var exception: NSError?

        let succeeded = lento_objc_try({
            let input = engine.inputNode
            if let deviceUID, let deviceID = AudioDevices.deviceID(forUID: deviceUID), let unit = input.audioUnit {
                var id = deviceID
                AudioUnitSetProperty(
                    unit,
                    kAudioOutputUnitProperty_CurrentDevice,
                    kAudioUnitScope_Global,
                    0,
                    &id,
                    UInt32(MemoryLayout<AudioDeviceID>.size)
                )
            }
            let format = input.inputFormat(forBus: 0)
            guard format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0 else {
                startError = LentoError(message: "没有可用的麦克风")
                return
            }
            input.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
                sink.consume(buffer)
            }
            engine.prepare()
            do {
                try engine.start()
            } catch {
                input.removeTap(onBus: 0)
                startError = error
            }
        }, &exception)

        if !succeeded {
            teardown(engine)
            throw LentoError(message: exception?.localizedDescription ?? "麦克风启动失败")
        }
        if let startError {
            throw startError
        }
        if currentGeneration() != gen {
            sink.invalidate()
            teardown(engine)
            return
        }
        self.engine = engine
        self.sink = sink
    }

    private func stopEngine() {
        sink?.invalidate()
        sink = nil
        guard let engine else { return }
        teardown(engine)
        self.engine = nil
    }

    private func teardown(_ engine: AVAudioEngine) {
        _ = lento_objc_try({
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }, nil)
    }
}

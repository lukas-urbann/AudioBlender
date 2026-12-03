import CoreAudio
import Foundation

/// Ztlumí zvuk jedné aplikace (může mít víc procesů, např. Chrome + jeho helpery).
///
/// Jak to funguje (Core Audio "process taps", macOS 14.2+):
/// 1. Vytvoříme *tap* na procesy aplikace s `muteBehavior = .mutedWhenTapped`.
///    macOS pak zvuk aplikace přestane posílat do reproduktorů a místo toho ho dá nám.
/// 2. Vytvoříme soukromé *agregátní zařízení*, které spojí tap (vstup) s aktuálním
///    výstupním zařízením (reproduktory/sluchátka).
/// 3. V IO callbacku (běží v real-time audio vlákně) zkopírujeme vzorky z tapu
///    na výstup a vynásobíme je hlasitostí.
///
/// Když tap zrušíme, macOS automaticky vrátí zvuk aplikace do původního stavu.
final class ProcessTap {
    let processObjectIDs: [AudioObjectID]

    /// [0] = cílová hlasitost, [1] = aktuální (plynule se dorovnává, aby slider "necvakal").
    /// Ukazatel místo Swift property, protože se čte z real-time vlákna.
    private let gain: UnsafeMutablePointer<Float>

    private var tapID = AudioObjectID.unknown
    private var aggregateID = AudioObjectID.unknown
    private var ioProcID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "AudioBlender.ProcessTap", qos: .userInteractive)

    init(processObjectIDs: [AudioObjectID], volume: Float) {
        self.processObjectIDs = processObjectIDs
        gain = .allocate(capacity: 2)
        gain[0] = volume
        gain[1] = volume
    }

    deinit {
        stop()
        gain.deallocate()
    }

    var volume: Float {
        get { gain[0] }
        set { gain[0] = max(0, min(newValue, 1)) }
    }

    func start(outputDeviceID: AudioDeviceID) throws {
        stop()
        do {
            try createTap()
            try createAggregate(outputDeviceID: outputDeviceID)
            try startIO()
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if aggregateID.isValid, let ioProcID {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        ioProcID = nil
        if aggregateID.isValid {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = .unknown
        }
        if tapID.isValid {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = .unknown
        }
    }

    // MARK: - Kroky

    private var tapUUID = UUID()

    private func createTap() throws {
        let description = CATapDescription(stereoMixdownOfProcesses: processObjectIDs.map { NSNumber(value: $0) })
        tapUUID = UUID()
        description.uuid = tapUUID
        description.name = "AudioBlender tap"
        description.isPrivate = true                 // tap vidí jen naše aplikace
        description.muteBehavior = .mutedWhenTapped  // původní zvuk aplikace se ztlumí, dokud tap čteme

        var newTapID = AudioObjectID.unknown
        // Tady macOS při prvním spuštění zobrazí dotaz na oprávnění "nahrávání zvuku".
        try check(AudioHardwareCreateProcessTap(description, &newTapID), "Vytvoření process tapu")
        tapID = newTapID
    }

    private func createAggregate(outputDeviceID: AudioDeviceID) throws {
        let outputUID = try outputDeviceID.deviceUID()
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AudioBlender",
            kAudioAggregateDeviceUIDKey: "AudioBlender-" + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tapUUID.uuidString,
                ]
            ],
        ]
        var newID = AudioObjectID.unknown
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &newID), "Vytvoření agregátního zařízení")
        aggregateID = newID
    }

    private func startIO() throws {
        let gain = self.gain
        var procID: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { _, inInputData, _, outOutputData, _ in
            let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
            let output = UnsafeMutableAudioBufferListPointer(outOutputData)
            ProcessTap.render(input: input, output: output, gain: gain)
        }, "Vytvoření IO callbacku")
        ioProcID = procID
        try check(AudioDeviceStart(aggregateID, procID), "Spuštění zvuku")
    }

    // MARK: - Real-time zpracování (žádné alokace, zámky ani print!)

    private struct Channel {
        var pointer: UnsafeMutablePointer<Float>
        var stride: Int
        var frames: Int
    }

    private static func channel(_ buffer: AudioBuffer, offset: Int) -> Channel? {
        guard let data = buffer.mData else { return nil }
        let channels = max(Int(buffer.mNumberChannels), 1)
        guard offset < channels else { return nil }
        let base = data.assumingMemoryBound(to: Float.self)
        return Channel(pointer: base + offset,
                       stride: channels,
                       frames: Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels))
    }

    static func render(input: UnsafeMutableAudioBufferListPointer,
                       output: UnsafeMutableAudioBufferListPointer,
                       gain: UnsafeMutablePointer<Float>) {
        // Nejdřív výstup vynulujeme (ticho na všech kanálech).
        for buffer in output {
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        }
        guard input.count > 0, output.count > 0 else { return }

        // Zdroj = tap. V agregátu je to poslední vstupní stream (před ním mohou být
        // vstupy výstupního zařízení, např. mikrofon u USB zvukovky).
        let last = input[input.count - 1]
        let srcL: Channel?
        let srcR: Channel?
        if last.mNumberChannels >= 2 {
            srcL = channel(last, offset: 0)
            srcR = channel(last, offset: 1)
        } else if input.count >= 2 {
            // Neprokládaný formát: levý a pravý kanál v samostatných bufferech.
            srcL = channel(input[input.count - 2], offset: 0)
            srcR = channel(last, offset: 0)
        } else {
            srcL = channel(last, offset: 0)
            srcR = srcL
        }
        guard let srcL, let srcR else { return }

        // Cíl = první dva kanály výstupního zařízení.
        let first = output[0]
        let dstL: Channel?
        let dstR: Channel?
        if first.mNumberChannels >= 2 {
            dstL = channel(first, offset: 0)
            dstR = channel(first, offset: 1)
        } else {
            dstL = channel(first, offset: 0)
            dstR = output.count >= 2 ? channel(output[1], offset: 0) : nil
        }
        guard let dstL else { return }

        var frames = min(srcL.frames, srcR.frames, dstL.frames)
        if let dstR { frames = min(frames, dstR.frames) }
        guard frames > 0 else { return }

        let target = gain[0]
        let current = gain[1]
        let step = (target - current) / Float(frames)

        for frame in 0..<frames {
            let g = current + step * Float(frame + 1)
            let l = srcL.pointer[frame * srcL.stride]
            let r = srcR.pointer[frame * srcR.stride]
            if let dstR {
                dstL.pointer[frame * dstL.stride] = l * g
                dstR.pointer[frame * dstR.stride] = r * g
            } else {
                dstL.pointer[frame * dstL.stride] = (l + r) * 0.5 * g // mono výstup
            }
        }
        gain[1] = target
    }
}

import CoreAudio
import Foundation

// Lowers the volume of one app (one or more processes) using a Core Audio process tap:
// tap the app (macOS mutes its original output) -> aggregate device -> multiply by gain -> speakers.
final class ProcessTap {
    private(set) var processObjectIDs: [AudioObjectID]

    private let sharedGain: SharedGain

    private var tapID = AudioObjectID.unknown
    private var tapUUID = UUID()
    private var aggregateDeviceID = AudioObjectID.unknown
    private var ioProcID: AudioDeviceIOProcID?
    private let audioQueue = DispatchQueue(label: "AudioBlender.ProcessTap", qos: .userInteractive)

    init(processObjectIDs: [AudioObjectID], gain: Float) {
        self.processObjectIDs = processObjectIDs
        sharedGain = SharedGain(gain)
    }

    deinit {
        stop()
        sharedGain.deallocate()
    }

    var gain: Float {
        get { sharedGain.targetGain }
        set { sharedGain.setTargetGain(max(0, min(newValue, 1))) }
    }

    // MARK: - Lifecycle

    func start(outputDeviceID: AudioDeviceID) throws {
        stop()

        do {
            try createTap()
            try createAggregateDevice(outputDeviceID: outputDeviceID)
            try startAudioCallback()
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        stopAudioCallback()
        destroyAggregateDevice()
        destroyTap()
    }

    // MARK: - Tap

    // Changes the tapped processes of a running tap, so the app never plays unmuted in between.
    func updateProcesses(_ newProcessObjectIDs: [AudioObjectID]) throws {
        guard tapID.isValid else { return }

        var description = makeTapDescription(processObjectIDs: newProcessObjectIDs)
        var address = AudioObjectID.propertyAddress(kAudioTapPropertyDescription)
        let size = UInt32(MemoryLayout<CATapDescription>.size)

        let status = withUnsafeMutablePointer(to: &description) { pointer in
            AudioObjectSetPropertyData(tapID, &address, 0, nil, size, pointer)
        }
        try throwIfFailed(status, "Updating process tap")

        processObjectIDs = newProcessObjectIDs
    }

    private func createTap() throws {
        tapUUID = UUID()
        let description = makeTapDescription(processObjectIDs: processObjectIDs)

        // The first call shows the system audio recording permission prompt.
        var newTapID = AudioObjectID.unknown
        let status = AudioHardwareCreateProcessTap(description, &newTapID)
        try throwIfFailed(status, "Creating process tap")

        tapID = newTapID
    }

    private func makeTapDescription(processObjectIDs: [AudioObjectID]) -> CATapDescription {
        let description = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        description.uuid = tapUUID
        description.name = "AudioBlender tap"
        description.isPrivate = true
        description.muteBehavior = CATapMuteBehavior.mutedWhenTapped
        return description
    }

    private func destroyTap() {
        guard tapID.isValid else { return }

        AudioHardwareDestroyProcessTap(tapID)
        tapID = .unknown
    }

    // MARK: - Aggregate device

    private func createAggregateDevice(outputDeviceID: AudioDeviceID) throws {
        let outputUID = try outputDeviceID.deviceUID()
        let description = makeAggregateDescription(outputUID: outputUID)

        var newDeviceID = AudioObjectID.unknown
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &newDeviceID)
        try throwIfFailed(status, "Creating aggregate device")

        aggregateDeviceID = newDeviceID
    }

    private func makeAggregateDescription(outputUID: String) -> [String: Any] {
        let outputDevice: [String: Any] = [
            kAudioSubDeviceUIDKey: outputUID,
        ]

        let tap: [String: Any] = [
            kAudioSubTapDriftCompensationKey: true,
            kAudioSubTapUIDKey: tapUUID.uuidString,
        ]

        return [
            kAudioAggregateDeviceNameKey: "AudioBlender",
            kAudioAggregateDeviceUIDKey: "AudioBlender-" + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [outputDevice],
            kAudioAggregateDeviceTapListKey: [tap],
        ]
    }

    private func destroyAggregateDevice() {
        guard aggregateDeviceID.isValid else { return }

        AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
        aggregateDeviceID = .unknown
    }

    // MARK: - Audio callback

    private func startAudioCallback() throws {
        let sharedGain = self.sharedGain
        var newProcID: AudioDeviceIOProcID?

        let createStatus = AudioDeviceCreateIOProcIDWithBlock(
            &newProcID,
            aggregateDeviceID,
            audioQueue
        ) { _, inputData, _, outputData, _ in
            let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
            let output = UnsafeMutableAudioBufferListPointer(outputData)
            TapRenderer.render(input: input, output: output, gain: sharedGain)
        }
        try throwIfFailed(createStatus, "Creating audio callback")
        ioProcID = newProcID

        let startStatus = AudioDeviceStart(aggregateDeviceID, newProcID)
        try throwIfFailed(startStatus, "Starting audio")
    }

    private func stopAudioCallback() {
        guard aggregateDeviceID.isValid, let ioProcID else {
            self.ioProcID = nil
            return
        }

        AudioDeviceStop(aggregateDeviceID, ioProcID)
        AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
        self.ioProcID = nil
    }
}

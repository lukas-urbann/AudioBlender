import CoreAudio
import Foundation

// Lowers the volume of one app (one or more processes) using a Core Audio process tap:
// tap the app (macOS mutes its original output) -> aggregate device -> multiply by gain -> speakers.
final class ProcessTap
{
    let processObjectIDs: [AudioObjectID]

    // [0] = target gain, [1] = current gain. A raw pointer because the audio thread reads it.
    private let gainState: UnsafeMutablePointer<Float>

    private var tapID = AudioObjectID.unknown
    private var tapUUID = UUID()
    private var aggregateDeviceID = AudioObjectID.unknown
    private var ioProcID: AudioDeviceIOProcID?
    private let audioQueue = DispatchQueue(label: "AudioBlender.ProcessTap", qos: .userInteractive)

    init(processObjectIDs: [AudioObjectID], gain: Float)
    {
        self.processObjectIDs = processObjectIDs

        gainState = .allocate(capacity: 2)
        gainState[0] = gain
        gainState[1] = gain
    }

    deinit
    {
        stop()
        gainState.deallocate()
    }

    var gain: Float
    {
        get
        {
            return gainState[0]
        }
        set
        {
            gainState[0] = max(0, min(newValue, 1))
        }
    }

    // MARK: - Lifecycle

    func start(outputDeviceID: AudioDeviceID) throws
    {
        stop()

        do
        {
            try createTap()
            try createAggregateDevice(outputDeviceID: outputDeviceID)
            try startAudioCallback()
        }
        catch
        {
            stop()
            throw error
        }
    }

    func stop()
    {
        stopAudioCallback()
        destroyAggregateDevice()
        destroyTap()
    }

    // MARK: - Tap

    private func createTap() throws
    {
        let description = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        tapUUID = UUID()
        description.uuid = tapUUID
        description.name = "AudioBlender tap"
        description.isPrivate = true
        description.muteBehavior = CATapMuteBehavior.mutedWhenTapped

        // The first call shows the system audio recording permission prompt.
        var newTapID = AudioObjectID.unknown
        let status = AudioHardwareCreateProcessTap(description, &newTapID)
        try throwIfFailed(status, "Creating process tap")

        tapID = newTapID
    }

    private func destroyTap()
    {
        if tapID.isValid
        {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = .unknown
        }
    }

    // MARK: - Aggregate device

    private func createAggregateDevice(outputDeviceID: AudioDeviceID) throws
    {
        let outputUID = try outputDeviceID.deviceUID()
        let description = makeAggregateDescription(outputUID: outputUID)

        var newDeviceID = AudioObjectID.unknown
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &newDeviceID)
        try throwIfFailed(status, "Creating aggregate device")

        aggregateDeviceID = newDeviceID
    }

    private func makeAggregateDescription(outputUID: String) -> [String: Any]
    {
        let outputDevice: [String: Any] = [
            kAudioSubDeviceUIDKey: outputUID,
        ]

        let tap: [String: Any] = [
            kAudioSubTapDriftCompensationKey: true,
            kAudioSubTapUIDKey: tapUUID.uuidString,
        ]

        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AudioBlender",
            kAudioAggregateDeviceUIDKey: "AudioBlender-" + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [outputDevice],
            kAudioAggregateDeviceTapListKey: [tap],
        ]
        return description
    }

    private func destroyAggregateDevice()
    {
        if aggregateDeviceID.isValid
        {
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = .unknown
        }
    }

    // MARK: - Audio callback

    private func startAudioCallback() throws
    {
        let gainState = self.gainState
        var newProcID: AudioDeviceIOProcID?

        let createStatus = AudioDeviceCreateIOProcIDWithBlock(&newProcID, aggregateDeviceID, audioQueue)
        { _, inputData, _, outputData, _ in
            let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
            let output = UnsafeMutableAudioBufferListPointer(outputData)
            TapRenderer.render(input: input, output: output, gainState: gainState)
        }
        try throwIfFailed(createStatus, "Creating audio callback")
        ioProcID = newProcID

        let startStatus = AudioDeviceStart(aggregateDeviceID, newProcID)
        try throwIfFailed(startStatus, "Starting audio")
    }

    private func stopAudioCallback()
    {
        guard aggregateDeviceID.isValid, let ioProcID else
        {
            self.ioProcID = nil
            return
        }

        AudioDeviceStop(aggregateDeviceID, ioProcID)
        AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
        self.ioProcID = nil
    }
}

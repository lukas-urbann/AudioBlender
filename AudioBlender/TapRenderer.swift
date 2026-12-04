import CoreAudio
import Foundation

// Real-time audio processing. Runs on the audio thread: no allocations, locks or printing here.
enum TapRenderer
{
    // One audio channel inside a buffer (interleaved buffers use stride > 1).
    struct Channel
    {
        var samples: UnsafeMutablePointer<Float>
        var stride: Int
        var frameCount: Int

        func read(_ frame: Int) -> Float
        {
            return samples[frame * stride]
        }

        func write(_ value: Float, at frame: Int)
        {
            samples[frame * stride] = value
        }
    }

    static func render(
        input: UnsafeMutableAudioBufferListPointer,
        output: UnsafeMutableAudioBufferListPointer,
        gainState: UnsafeMutablePointer<Float>
    )
    {
        fillWithSilence(output)

        guard let source = sourceChannels(input) else
        {
            return
        }

        guard let target = targetChannels(output) else
        {
            return
        }

        let (sourceLeft, sourceRight) = source
        let (targetLeft, targetRight) = target

        var frameCount = min(sourceLeft.frameCount, sourceRight.frameCount, targetLeft.frameCount)
        if let targetRight
        {
            frameCount = min(frameCount, targetRight.frameCount)
        }

        if frameCount == 0
        {
            return
        }

        // Ramp from the current gain to the target gain over this buffer to avoid clicks.
        let targetGain = gainState[0]
        let startGain = gainState[1]
        let gainStep = (targetGain - startGain) / Float(frameCount)

        for frame in 0..<frameCount
        {
            let gain = startGain + gainStep * Float(frame + 1)
            let left = sourceLeft.read(frame) * gain
            let right = sourceRight.read(frame) * gain

            if let targetRight
            {
                targetLeft.write(left, at: frame)
                targetRight.write(right, at: frame)
            }
            else
            {
                let mono = (left + right) * 0.5
                targetLeft.write(mono, at: frame)
            }
        }

        gainState[1] = targetGain
    }

    // MARK: - Helpers

    private static func fillWithSilence(_ buffers: UnsafeMutableAudioBufferListPointer)
    {
        for buffer in buffers
        {
            if let data = buffer.mData
            {
                memset(data, 0, Int(buffer.mDataByteSize))
            }
        }
    }

    // The tap is the last input stream (output device inputs, e.g. a USB mic, come first).
    private static func sourceChannels(_ input: UnsafeMutableAudioBufferListPointer) -> (Channel, Channel)?
    {
        if input.count == 0
        {
            return nil
        }

        let lastBuffer = input[input.count - 1]
        let left: Channel?
        let right: Channel?

        if lastBuffer.mNumberChannels >= 2
        {
            left = channel(in: lastBuffer, index: 0)
            right = channel(in: lastBuffer, index: 1)
        }
        else if input.count >= 2
        {
            left = channel(in: input[input.count - 2], index: 0)
            right = channel(in: lastBuffer, index: 0)
        }
        else
        {
            left = channel(in: lastBuffer, index: 0)
            right = left
        }

        guard let left, let right else
        {
            return nil
        }

        return (left, right)
    }

    // Left and right channel of the output device; right is nil for a mono device.
    private static func targetChannels(_ output: UnsafeMutableAudioBufferListPointer) -> (Channel, Channel?)?
    {
        if output.count == 0
        {
            return nil
        }

        let firstBuffer = output[0]
        let left: Channel?
        let right: Channel?

        if firstBuffer.mNumberChannels >= 2
        {
            left = channel(in: firstBuffer, index: 0)
            right = channel(in: firstBuffer, index: 1)
        }
        else if output.count >= 2
        {
            left = channel(in: firstBuffer, index: 0)
            right = channel(in: output[1], index: 0)
        }
        else
        {
            left = channel(in: firstBuffer, index: 0)
            right = nil
        }

        guard let left else
        {
            return nil
        }

        return (left, right)
    }

    private static func channel(in buffer: AudioBuffer, index: Int) -> Channel?
    {
        guard let data = buffer.mData else
        {
            return nil
        }

        let channelCount = max(Int(buffer.mNumberChannels), 1)
        if index >= channelCount
        {
            return nil
        }

        let bytesPerFrame = MemoryLayout<Float>.size * channelCount
        let frameCount = Int(buffer.mDataByteSize) / bytesPerFrame
        let firstSample = data.assumingMemoryBound(to: Float.self) + index

        return Channel(samples: firstSample, stride: channelCount, frameCount: frameCount)
    }
}

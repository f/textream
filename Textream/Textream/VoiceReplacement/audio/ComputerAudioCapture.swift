import CoreAudio
import Darwin
import Foundation

final class ComputerAudioCapture: VoiceCapture {
    private let store = SampleStore()
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    private var started = false
    private var rate = 0.0
    private var output = AudioObjectID(kAudioObjectUnknown)

    // The tap follows the output device, so its rate can change while it runs.
    var isInterrupted: Bool {
        started && (tapFormat()?.mSampleRate != rate || AudioInputDevice.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) != output)
    }

    func start() throws {
        do {
            try startTap()
        } catch {
            _ = stop()
            throw error
        }
    }

    private func startTap() throws {
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: Self.ownAudioProcess())
        description.name = "Textream Voice Computer Audio"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr else {
            throw VoiceFailure("Cannot create the computer audio input.")
        }

        guard let format = tapFormat(), format.mChannelsPerFrame == 1, format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mBytesPerFrame == MemoryLayout<Float>.size,
              format.mSampleRate.isFinite, format.mSampleRate >= 8000 else {
            throw VoiceFailure("Unsupported computer audio format.")
        }
        rate = format.mSampleRate
        output = AudioInputDevice.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)

        let properties: [String: Any] = [
            kAudioAggregateDeviceNameKey: description.name,
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        guard AudioHardwareCreateAggregateDevice(properties as CFDictionary, &device) == noErr,
              AudioDeviceCreateIOProcIDWithBlock(&ioProc, device, nil, Self.readAudio(store)) == noErr,
              let ioProc, AudioDeviceStart(device, ioProc) == noErr else {
            throw VoiceFailure("Cannot start computer audio. Check System Audio Recording access in System Settings.")
        }
        started = true
    }

    private func tapFormat() -> AudioStreamBasicDescription? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        return AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format) == noErr ? format : nil
    }

    func drain() -> Recording { Recording(samples: store.drain(), rate: rate) }

    func stop() -> Recording {
        if let ioProc {
            if started { AudioDeviceStop(device, ioProc) }
            AudioDeviceDestroyIOProcID(device, ioProc)
            self.ioProc = nil
        }
        started = false
        if device != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(device)
            device = AudioObjectID(kAudioObjectUnknown)
        }
        if tap != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tap)
            tap = AudioObjectID(kAudioObjectUnknown)
        }
        return drain()
    }

    private static func ownAudioProcess() -> [AudioObjectID] {
        var pid = getpid()
        var process = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &process)
        return status == noErr && process != kAudioObjectUnknown ? [process] : []
    }

    private nonisolated static func readAudio(_ store: SampleStore) -> AudioDeviceIOBlock {
        { _, list, _, _, _ in
            guard list.pointee.mNumberBuffers == 1 else { return }
            let buffer = list.pointee.mBuffers
            guard buffer.mNumberChannels == 1, let data = buffer.mData else { return }
            store.append([UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self),
                                              count: Int(buffer.mDataByteSize) / MemoryLayout<Float>.size)])
        }
    }
}

import Testing
@testable import MicroSIPCore

@Suite("AudioDeviceManager & System Services")
struct AudioDeviceManagerTests {
    private let builtInMic = AudioDeviceInfo(
        id: "BuiltInMicrophoneDevice",
        name: "MacBook Pro Microphone",
        hasInput: true,
        hasOutput: false,
        isDefaultInput: true,
        isDefaultOutput: false
    )

    private let builtInSpeakers = AudioDeviceInfo(
        id: "BuiltInSpeakerDevice",
        name: "MacBook Pro Speakers",
        hasInput: false,
        hasOutput: true,
        isDefaultInput: false,
        isDefaultOutput: true
    )

    private let airPods = AudioDeviceInfo(
        id: "BT-AirPods-Pro-UID",
        name: "AirPods Pro",
        hasInput: true,
        hasOutput: true,
        isDefaultInput: false,
        isDefaultOutput: false
    )

    @Test("Resolves saved headset UIDs for Input/Output and speakers for Ringtone")
    func testResolvesSavedHeadsetUIDs() {
        let manager = AudioDeviceManager()
        let available = [builtInMic, builtInSpeakers, airPods]

        let resolution = manager.resolveSelection(
            savedInputUID: airPods.id,
            savedOutputUID: airPods.id,
            savedRingtoneUID: builtInSpeakers.id,
            available: available
        )

        #expect(resolution.captureDevice == airPods)
        #expect(resolution.playbackDevice == airPods)
        #expect(resolution.ringtoneDevice == builtInSpeakers)
        #expect(resolution.fellBackToDefault == false)
        #expect(resolution.fallbackReason == nil)
    }

    @Test("Nil or empty saved UIDs select System Default without marking fallback")
    func testSystemDefaultSelectionDoesNotFlagFallback() {
        let manager = AudioDeviceManager()
        let available = [builtInMic, builtInSpeakers, airPods]

        let resolution = manager.resolveSelection(
            savedInputUID: nil,
            savedOutputUID: "",
            savedRingtoneUID: "   ",
            available: available
        )

        #expect(resolution.captureDevice == builtInMic)
        #expect(resolution.playbackDevice == builtInSpeakers)
        #expect(resolution.ringtoneDevice == builtInSpeakers)
        #expect(resolution.fellBackToDefault == false)
        #expect(resolution.fallbackReason == nil)
    }

    @Test("Hot-unplugged headset falls back cleanly to System Default with reason")
    func testHotUnplugFallsBackToSystemDefault() {
        let manager = AudioDeviceManager()
        // AirPods Pro disconnected — only built-in devices remain.
        let availableAfterUnplug = [builtInMic, builtInSpeakers]

        let resolution = manager.resolveSelection(
            savedInputUID: airPods.id,
            savedOutputUID: airPods.id,
            savedRingtoneUID: builtInSpeakers.id,
            available: availableAfterUnplug
        )

        #expect(resolution.captureDevice == builtInMic)
        #expect(resolution.playbackDevice == builtInSpeakers)
        #expect(resolution.ringtoneDevice == builtInSpeakers)
        #expect(resolution.fellBackToDefault == true)
        #expect(resolution.fallbackReason != nil)
        #expect(resolution.fallbackReason?.isEmpty == false)
        #expect(resolution.fallbackReason?.contains("Input") == true)
        #expect(resolution.fallbackReason?.contains("Output") == true)
    }

    @Test("Matches PJSIP device index by exact name, contains fallback, and direction")
    func testMatchesPjsipDeviceIndexByNameAndDirection() {
        let manager = AudioDeviceManager()
        let pjsipDevices: [PjsipAudioDevice] = [
            PjsipAudioDevice(index: 0, name: "MacBook Pro Microphone", inputChannels: 1, outputChannels: 0),
            PjsipAudioDevice(index: 1, name: "MacBook Pro Speakers", inputChannels: 0, outputChannels: 2),
            PjsipAudioDevice(index: 2, name: "AirPods Pro", inputChannels: 1, outputChannels: 0),
            PjsipAudioDevice(index: 3, name: "AirPods Pro", inputChannels: 0, outputChannels: 2),
            PjsipAudioDevice(index: 4, name: "Jabra Link 380 Headset", inputChannels: 1, outputChannels: 2)
        ]

        // Exact match respecting input vs output channels
        #expect(manager.matchPjsipDeviceIndex(for: airPods, in: pjsipDevices, isInput: true) == 2)
        #expect(manager.matchPjsipDeviceIndex(for: airPods, in: pjsipDevices, isInput: false) == 3)
        #expect(manager.matchPjsipDeviceIndex(for: builtInMic, in: pjsipDevices, isInput: true) == 0)
        #expect(manager.matchPjsipDeviceIndex(for: builtInSpeakers, in: pjsipDevices, isInput: false) == 1)

        // Direction mismatch returns default (-1)
        #expect(manager.matchPjsipDeviceIndex(for: builtInSpeakers, in: pjsipDevices, isInput: true) == -1)

        // Case-insensitive contains fallback
        let jabra = AudioDeviceInfo(
            id: "USB-Jabra-380",
            name: "jabra link 380",
            hasInput: true,
            hasOutput: true
        )
        #expect(manager.matchPjsipDeviceIndex(for: jabra, in: pjsipDevices, isInput: true) == 4)
        #expect(manager.matchPjsipDeviceIndex(for: jabra, in: pjsipDevices, isInput: false) == 4)

        // Nil or unknown device returns PJSIP default (-1)
        #expect(manager.matchPjsipDeviceIndex(for: nil, in: pjsipDevices, isInput: true) == -1)
        let missing = AudioDeviceInfo(id: "missing", name: "Unknown USB DAC", hasInput: false, hasOutput: true)
        #expect(manager.matchPjsipDeviceIndex(for: missing, in: pjsipDevices, isInput: false) == -1)
    }

    @Test("Live CoreAudio enumeration completes without crashing")
    func testLiveCoreAudioEnumerationDoesNotCrash() {
        let manager = AudioDeviceManager()
        let devices = manager.currentDevices()

        for device in devices {
            #expect(!device.id.isEmpty)
            #expect(!device.name.isEmpty)
            #expect(device.hasInput || device.hasOutput)
        }
    }

    @Test("NotificationService and NetworkMonitor handle test environment safely")
    func testSystemServicesSafeInTestEnvironment() {
        let notifications = NotificationService()
        notifications.requestAuthorization()
        notifications.showIncomingCallNotification(
            callID: 1,
            callerName: "Alice",
            remoteURI: "sip:101@pbx.local"
        )
        notifications.removeCallNotification(callID: 1)

        let monitor = NetworkMonitor()
        monitor.start()
        monitor.stop()
    }
}

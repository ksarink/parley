import AVFoundation
import MumbleAudio
import SwiftUI

/// Toolbar button with the transmit mode and the audio settings: microphone, output and echo
/// cancellation.
struct AudioButton: View {
    @Environment(AppModel.self) private var appModel
    @State private var isShown = false
    @State private var previewID = UUID()

    var body: some View {
        Button {
            isShown.toggle()
        } label: {
            Label("Transmit & Audio", systemImage: "waveform")
        }
        .help("Transmit mode, microphone and output")
        .popover(isPresented: $isShown, arrowEdge: .bottom) {
            AudioPanel()
                .environment(appModel)
        }
        .onChange(of: isShown) { _, shown in
            if shown {
                appModel.beginAudioPreview(previewID)
            } else {
                appModel.endAudioPreview(previewID)
            }
        }
    }
}

private struct AudioPanel: View {
    @State private var transmitWidth: CGFloat = 0

    var body: some View {
        AudioControls { transmitWidth = $0 }
            .padding(16)
            // At least 340 pt; wider if the transmit modes need it (plus the padding).
            .frame(width: max(340, transmitWidth + 32))
    }
}

/// Transmit mode, microphone and output: the same in the toolbar panel and in Settings › Audio.
struct AudioControls: View {
    /// Called with the width the transmit modes need.
    var onTransmitWidth: (CGFloat) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TransmitSection(onWidth: onTransmitWidth)
            Divider()
            MicrophoneSection()
            Divider()
            OutputSection()
        }
    }
}

// MARK: - Transmit

private struct TransmitSection: View {
    let onWidth: (CGFloat) -> Void
    @Environment(AppModel.self) private var appModel

    var body: some View {
        @Bindable var appModel = appModel
        VStack(alignment: .leading, spacing: 8) {
            Text("Transmit").font(.headline)
            // Full width in Settings; never squeezed: the toolbar panel grows to fit the modes.
            FillingSegmentedPicker(selection: $appModel.transmitMode, options: TransmitMode.allCases, title: \.title)
                .accessibilityLabel("Transmit")
                .background {
                    FillingSegmentedPicker(selection: $appModel.transmitMode, options: TransmitMode.allCases, title: \.title)
                        .fixedSize()
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { onWidth($0) }
                }
            if appModel.transmitMode == .pushToTalk {
                PushToTalkAccessWarning()
            }
        }
    }
}

// MARK: - Microphone

private struct MicrophoneSection: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        @Bindable var appModel = appModel
        VStack(alignment: .leading, spacing: 12) {
            Text("Microphone").font(.headline)
            DevicePicker(
                title: "Microphone", selection: $appModel.microphoneID,
                devices: appModel.microphones, systemDefault: appModel.defaultMicrophone
            )

            VolumeSlider(
                value: Binding { Double(appModel.microphoneVolume) } set: { appModel.microphoneVolume = Float($0) },
                range: Double(AppModel.microphoneVolumeRange.lowerBound)...Double(AppModel.microphoneVolumeRange.upperBound),
                step: 1, reset: 0, valueText: decibelText
            )

            VStack(alignment: .leading, spacing: 4) {
                Text("Level").font(.caption).foregroundStyle(.secondary)
                TimelineView(.animation(minimumInterval: 1.0 / 20)) { _ in
                    LevelMeter(
                        level: appModel.microphoneLevel,
                        threshold: usesVoiceActivation ? Float(appModel.voiceActivationThreshold) : nil,
                        isSpeech: appModel.isVoiceDetected
                    )
                }
            }

            if usesVoiceActivation {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Activation Level")
                        Spacer()
                        Text("\(Int(appModel.voiceActivationThreshold)) dB").monospacedDigit().foregroundStyle(.secondary)
                    }
                    Slider(value: $appModel.voiceActivationThreshold, in: AppModel.voiceActivationRange, step: 1) {
                        Text("Activation Level")
                    } minimumValueLabel: {
                        Text("Sensitive").font(.caption2)
                    } maximumValueLabel: {
                        Text("Loud").font(.caption2)
                    }
                    .labelsHidden()
                    .onTapGesture(count: 2) { appModel.voiceActivationThreshold = -35 }
                    Text("Parley sends while your voice reaches the line on the meter.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if appModel.isEchoCancelling {
                // Voice Isolation etc. only exist while Apple's voice processing runs.
                Button("Microphone Mode…") {
                    AVCaptureDevice.showSystemUserInterface(.microphoneModes)
                }
                .help("Voice Isolation filters out background noise (macOS Control Center)")
            }

            MicrophoneTestButton(test: appModel.microphoneTest)
            Text(hint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var usesVoiceActivation: Bool { appModel.transmitMode == .voiceActivation }

    private var decibelText: String {
        let value = Int(appModel.microphoneVolume)
        return value > 0 ? "+\(value) dB" : "\(value) dB"
    }

    private var hint: String {
        if appModel.connection?.ownUser?.isSelfDeafened == true { return "You are deafened, so you won't hear the test." }
        return """
            Records 5 seconds, then plays them back as others hear you. Speech should mostly \
            reach the green part of the meter. Double-click a slider to reset it.
            """
    }
}

// MARK: - Output

struct OutputSection: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        @Bindable var appModel = appModel
        VStack(alignment: .leading, spacing: 12) {
            Text("Output").font(.headline)
            DevicePicker(
                title: "Output", selection: $appModel.outputID,
                devices: appModel.outputs, systemDefault: appModel.defaultOutput
            )

            VolumeSlider(
                value: $appModel.outputVolume, range: AppModel.outputVolumeRange,
                step: 5, reset: 100, valueText: "\(Int(appModel.outputVolume)) %"
            )

            Picker("Echo Cancellation", selection: $appModel.echoCancellation) {
                ForEach(EchoCancellationMode.allCases) { Text($0.title).tag($0) }
            }
            Text(echoHint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var echoHint: String {
        let state = appModel.isEchoCancelling ? "On" : "Off"
        let reason = switch appModel.echoCancellation {
        case .automatic where appModel.isEchoCancelling: "your speakers can reach the microphone."
        case .automatic: "headphones don't echo."
        case .always, .never: "set by you."
        }
        return """
            \(state) now: \(reason) Removes your speakers' sound and background noise from \
            your microphone, but lowers other apps' volume a little.
            """
    }
}

// MARK: - Shared controls

/// Segmented control that stretches to the width it gets (SwiftUI's keeps its own width and
/// centres), but never below the width its titles need.
struct FillingSegmentedPicker<Value: Hashable>: NSViewRepresentable {
    @Binding var selection: Value
    let options: [Value]
    let title: (Value) -> String

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            labels: options.map(title), trackingMode: .selectOne,
            target: context.coordinator, action: #selector(Coordinator.changed(_:))
        )
        control.segmentDistribution = .fill
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.parent = self
        control.selectedSegment = options.firstIndex(of: selection) ?? -1
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView control: NSSegmentedControl, context: Context) -> CGSize? {
        let natural = control.intrinsicContentSize
        return CGSize(width: max(proposal.width ?? natural.width, natural.width), height: natural.height)
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor final class Coordinator: NSObject {
        var parent: FillingSegmentedPicker

        init(parent: FillingSegmentedPicker) { self.parent = parent }

        @objc func changed(_ control: NSSegmentedControl) {
            guard parent.options.indices.contains(control.selectedSegment) else { return }
            parent.selection = parent.options[control.selectedSegment]
        }
    }
}

/// "System Default (name)", then every device, then the chosen one if it's unplugged.
private struct DevicePicker: View {
    let title: String
    @Binding var selection: String?
    let devices: [AudioDevice]
    let systemDefault: AudioDevice?

    var body: some View {
        Picker(title, selection: $selection) {
            Text(systemDefault.map { "System Default (\($0.name))" } ?? "System Default").tag(String?.none)
            Divider()
            ForEach(devices) { device in
                Text(device.name).tag(Optional(device.id))
            }
            if let chosen = selection, !devices.contains(where: { $0.id == chosen }) {
                Text("Not Connected").tag(Optional(chosen))
            }
        }
    }
}

/// Volume slider with its value; double-click resets it.
private struct VolumeSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let reset: Double
    let valueText: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Volume")
                Spacer()
                Text(valueText).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, step: step) {
                Text("Volume")
            } minimumValueLabel: {
                Image(systemName: "speaker.fill")
            } maximumValueLabel: {
                Image(systemName: "speaker.wave.3.fill")
            }
            .labelsHidden()
            .onTapGesture(count: 2) { value = reset }
        }
    }
}

private struct MicrophoneTestButton: View {
    let test: MicrophoneTest?

    var body: some View {
        if let test {
            switch test.phase {
            case .idle:
                Button("Test Microphone", systemImage: "record.circle") { test.start() }
            case .recording(let until):
                HStack {
                    Image(systemName: "record.circle.fill").foregroundStyle(.red)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let seconds = max(0, Int(until.timeIntervalSince(context.date).rounded(.up)))
                        Text("Speak now… \(seconds) s").monospacedDigit()
                    }
                    Spacer()
                    Button("Play", systemImage: "play.fill") { test.playNow() }
                        .help("Stop recording and play it back now")
                    Button("Stop") { test.cancel() }
                }
            case .playing:
                HStack {
                    Image(systemName: "speaker.wave.2.fill").foregroundStyle(.tint)
                    Text("Playing back…")
                    Spacer()
                    Button("Stop") { test.cancel() }
                }
            }
        }
    }
}

/// Horizontal level bar: grey below speech, green for good speech levels, orange when loud.
/// With voice activation, a line marks the threshold and the bar is green only while speech
/// is detected.
private struct LevelMeter: View {
    let level: Float
    var threshold: Float?
    var isSpeech = false

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(color)
                    .frame(width: geometry.size.width * Self.fraction(level))
                if let threshold {
                    Rectangle()
                        .fill(.primary)
                        .frame(width: 2, height: 12)
                        .offset(x: geometry.size.width * Self.fraction(threshold) - 1)
                }
            }
        }
        .frame(height: 8)
        .accessibilityLabel("Microphone level")
        .accessibilityValue("\(Int(level)) dB")
    }

    /// −60 dBFS … 0 dBFS.
    private static func fraction(_ decibels: Float) -> CGFloat {
        CGFloat(max(0, min(1, (decibels + 60) / 60)))
    }

    private var color: Color {
        if threshold != nil {
            return isSpeech ? (level < -8 ? .green : .orange) : .gray
        }
        return switch level {
        case ..<(-30): .gray
        case ..<(-8): .green
        default: .orange
        }
    }
}

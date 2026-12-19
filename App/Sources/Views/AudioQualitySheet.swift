import MumbleAudio
import SwiftUI

/// Settings › Audio row: the current quality and a button that opens `AudioQualitySheet`.
struct AudioQualityRow: View {
    @Environment(AppModel.self) private var appModel
    @State private var isOpen = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Audio Quality").font(.headline)
                Text(AudioQualityText.short(appModel.audioQuality))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Audio Quality…") { isOpen = true }
        }
        .sheet(isPresented: $isOpen) {
            AudioQualitySheet().environment(appModel)
        }
    }
}

/// Presets for how our voice is encoded, and the exact bitrate and packet length (editable
/// with Custom, greyed out otherwise).
struct AudioQualitySheet: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var appModel = appModel
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Audio Quality").font(.headline)
                FillingSegmentedPicker(
                    selection: $appModel.audioQuality.preset, options: AudioQualityPreset.allCases, title: \.title
                )
                .accessibilityLabel("Preset")
                Text(appModel.audioQuality.preset.summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top], 20)

            Form {
                Section {
                    BitrateField(kbps: bitrateBinding)
                    Picker("Audio per packet", selection: packetBinding) {
                        ForEach(VoiceQuality.packetLengths, id: \.self) { Text("\($0) ms").tag($0) }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text("""
                        A higher bitrate sounds better. Shorter packets lower the delay, but each \
                        packet adds about 40 bytes of headers.
                        """)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .disabled(!isCustom)

                Section {
                    LabeledContent("On the network") {
                        Text("about \(AudioQualityText.kbit(appModel.audioQuality.quality.networkBitrate))")
                            .monospacedDigit()
                    }
                    if let limit = serverLimitText {
                        LabeledContent("This server") { Text(limit) }
                    }
                } footer: {
                    Text("""
                        This is the quality others hear from you. What you hear from others \
                        depends on their settings.
                        """)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 460)
    }

    private var isCustom: Bool { appModel.audioQuality.preset == .custom }

    /// The shown values: the preset's, or the custom ones (only those can change).
    private var bitrateBinding: Binding<Int> {
        Binding {
            appModel.audioQuality.quality.bitrate / 1000
        } set: {
            var custom = appModel.audioQuality.custom
            custom.bitrate = $0 * 1000
            appModel.audioQuality.custom = custom.valid
        }
    }

    private var packetBinding: Binding<Int> {
        Binding { appModel.audioQuality.quality.packetMilliseconds } set: { appModel.audioQuality.custom.packetMilliseconds = $0 }
    }

    /// Only when connected and the server's limit lowers the bitrate.
    private var serverLimitText: String? {
        guard let connection = appModel.connection, let limit = connection.serverInfo.maxBandwidth else { return nil }
        let sent = connection.sentVoiceQuality
        guard sent.bitrate < appModel.audioQuality.quality.bitrate else { return nil }
        return "Allows \(AudioQualityText.kbit(Int(limit))): sending \(sent.bitrate / 1000) kbps"
    }
}

/// Bitrate in kbps: slider for quick changes, a field with stepper for exact ones.
private struct BitrateField: View {
    @Binding var kbps: Int

    private static let range = (VoiceQuality.bitrateRange.lowerBound / 1000)...(VoiceQuality.bitrateRange.upperBound / 1000)

    var body: some View {
        LabeledContent("Bitrate") {
            HStack(spacing: 8) {
                // No `step`: with 120 steps the slider draws a tick mark for each.
                Slider(
                    value: Binding { Double(kbps) } set: { kbps = Int($0.rounded()) },
                    in: Double(Self.range.lowerBound)...Double(Self.range.upperBound)
                ) {
                    Text("Bitrate")
                }
                .labelsHidden()
                TextField("Bitrate", value: $kbps, format: .number)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 44)
                Stepper("Bitrate", value: $kbps, in: Self.range, step: 1)
                    .labelsHidden()
                Text("kbps").foregroundStyle(.secondary)
            }
        }
    }
}

enum AudioQualityText {
    static func short(_ choice: AudioQualityChoice) -> String {
        "\(choice.preset.title): \(choice.quality.bitrate / 1000) kbps, \(choice.quality.packetMilliseconds) ms packets"
    }

    static func kbit(_ bitsPerSecond: Int) -> String {
        "\(bitsPerSecond / 1000) kbit/s"
    }
}

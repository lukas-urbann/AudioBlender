import SwiftUI

// Fixed sizes so nothing in the popup moves while the volume changes.
enum MixerLayout {
    static let width: CGFloat = 320
    static let padding: CGFloat = 14
    static let spacing: CGFloat = 10
    static let rowHeight: CGFloat = 44
    static let appIconSize: CGFloat = 36
    static let speakerIconSize: CGFloat = 22
    static let percentWidth: CGFloat = 44
}

// Content of the popup that opens on left click.
struct MixerView: View {
    @EnvironmentObject private var model: MixerModel

    var body: some View {
        VStack(alignment: .leading, spacing: MixerLayout.spacing) {
            header

            Divider()

            if model.visibleApps.isEmpty {
                emptyState
            } else {
                appList
            }

            if model.isCaptureDenied {
                permissionSection
            } else if let error = model.lastError {
                errorSection(error)
            }
        }
        .padding(MixerLayout.padding)
        .frame(width: MixerLayout.width, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var header: some View {
        HStack {
            Text("AudioBlender")
                .font(.headline)

            Spacer()

            Button(action: model.resetAllVolumes) {
                Image(systemName: "arrow.counterclockwise")
            }
            .buttonStyle(.borderless)
            .help("Reset all apps to 100 %")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "speaker.slash")
                .font(.title2)
                .foregroundStyle(.secondary)

            Text("Nothing is playing")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
    }

    private var appList: some View {
        ForEach(model.visibleApps) { app in
            AppVolumeRow(app: app)
        }
    }

    private var permissionSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()

            Text("AudioBlender needs permission to change app volumes. Allow it under Screen & System Audio Recording.")
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)

            Button("Open Privacy & Security", action: model.openPrivacySettings)
                .font(.caption)
                .buttonStyle(.link)
        }
    }

    private func errorSection(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()

            Text(error)
                .font(.caption)
                .foregroundStyle(.red)
        }
    }
}

// One row: app icon, name, mute button, slider and percentage.
struct AppVolumeRow: View {
    @EnvironmentObject private var model: MixerModel
    let app: AudioApp

    private var isMuted: Bool {
        model.isMuted(app.id)
    }

    private var percent: Int {
        let slider = model.sliderValue(for: app.id)
        return Int((slider * 100).rounded())
    }

    private var sliderBinding: Binding<Double> {
        Binding(
            get: { Double(model.sliderValue(for: app.id)) },
            set: { model.setSliderValue(Float($0), for: app.id) }
        )
    }

    var body: some View {
        HStack(spacing: MixerLayout.spacing) {
            appIcon

            VStack(alignment: .leading, spacing: 2) {
                Text(app.name)
                    .lineLimit(1)
                    .truncationMode(.tail)

                volumeControls
            }
        }
        .frame(height: MixerLayout.rowHeight)
    }

    private var appIcon: some View {
        Group {
            if let icon = app.icon {
                Image(nsImage: icon)
                    .resizable()
            } else {
                Image(systemName: "app.dashed")
                    .resizable()
            }
        }
        .frame(width: MixerLayout.appIconSize, height: MixerLayout.appIconSize)
        .opacity(app.isPlaying ? 1 : 0.5)
    }

    private var volumeControls: some View {
        HStack(spacing: 6) {
            muteButton

            Slider(value: sliderBinding, in: 0...1)
                .controlSize(.small)
                .disabled(isMuted)

            Text("\(percent) %")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .frame(width: MixerLayout.percentWidth, alignment: .trailing)
        }
    }

    // Left-aligned fixed box: the speaker stays put, only the waves grow to the right.
    private var muteButton: some View {
        Button(action: toggleMute) {
            Image(systemName: speakerSymbolName)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(isMuted ? Color.red : Color.primary)
                .frame(
                    width: MixerLayout.speakerIconSize,
                    height: MixerLayout.speakerIconSize,
                    alignment: .leading
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(isMuted ? "Unmute" : "Mute")
    }

    private var speakerSymbolName: String {
        if isMuted {
            return "speaker.slash.fill"
        }

        switch percent {
        case 0:
            return "speaker.fill"
        case 1..<34:
            return "speaker.wave.1.fill"
        case 34..<67:
            return "speaker.wave.2.fill"
        default:
            return "speaker.wave.3.fill"
        }
    }

    private func toggleMute() {
        model.toggleMute(app.id)
    }
}

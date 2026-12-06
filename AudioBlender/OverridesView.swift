import SwiftUI

// Every app with a saved volume below 100 % or muted, also apps that are not running right now.
struct OverridesView: View {
    @EnvironmentObject private var model: MixerModel

    // Rows stay until the window is reopened, so unmuting or resetting an app doesn't remove it.
    @State private var listedAppIDs: Set<String> = []

    var body: some View {
        let apps = model.apps(withIDs: listedAppIDs.union(model.overriddenAppIDs))

        VStack(alignment: .leading, spacing: MixerLayout.spacing) {
            if apps.isEmpty {
                emptyState
            } else {
                ForEach(apps) { app in
                    overrideRow(app)
                }
            }
        }
        .padding(MixerLayout.padding)
        .frame(width: MixerLayout.width, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            listedAppIDs = model.overriddenAppIDs
        }
        .onChange(of: model.overriddenAppIDs) { _, newAppIDs in
            listedAppIDs.formUnion(newAppIDs)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "checkmark.circle")
                .font(.title2)
                .foregroundStyle(.secondary)

            Text("All apps play at 100 %")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
    }

    private func overrideRow(_ app: AudioApp) -> some View {
        HStack(spacing: 6) {
            AppVolumeRow(app: app)

            Button {
                model.resetVolume(for: app.id)
            } label: {
                Image(systemName: "arrow.counterclockwise")
            }
            .buttonStyle(.borderless)
            .help("Reset to 100 %")
        }
    }
}

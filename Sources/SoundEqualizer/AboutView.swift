import AppKit
import SwiftUI

struct AboutView: View {
    @ObservedObject var updater: UpdateChecker
    @ObservedObject var model: EQModel
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button(action: onBack) {
                    Label("Back", systemImage: "chevron.left")
                }
                .buttonStyle(.link)
                Spacer()
            }

            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 80, height: 80)
                .accessibilityHidden(true)

            VStack(spacing: 2) {
                Text("Sound Equalizer").font(.title3.weight(.semibold))
                Text("Version \(AppInfo.version)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("A free, open-source, system-wide equalizer for macOS.")
                .font(.callout)
                .multilineTextAlignment(.center)

            starBox

            HStack(spacing: 16) {
                Button("Source code") { NSWorkspace.shared.open(AppInfo.repoURL) }
                Button("Report an issue") { NSWorkspace.shared.open(AppInfo.issuesURL) }
                Button("Privacy settings") { model.openPrivacySettings() }
            }
            .buttonStyle(.link)
            .font(.caption)

            Divider()

            updateSection
        }
    }

    private var starBox: some View {
        VStack(spacing: 8) {
            Text("Enjoying Sound Equalizer? Please give it a star on GitHub. It helps other people find the project and keeps it free.")
                .font(.caption)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                NSWorkspace.shared.open(AppInfo.repoURL)
            } label: {
                Label("Star on GitHub", systemImage: "star.fill")
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
    }

    @ViewBuilder
    private var updateSection: some View {
        switch updater.state {
        case .idle:
            checkButton(note: nil)
        case .upToDate:
            checkButton(note: "You're running the latest version.")
        case .checking:
            progress("Checking for updates…")
        case .installing:
            progress("Downloading update… Sound Equalizer will relaunch.")
        case .failed(let message):
            VStack(spacing: 6) {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                checkButton(note: nil)
            }
        case .available(let release):
            VStack(spacing: 8) {
                Text("Sound Equalizer \(release.version) is available (you have \(AppInfo.version)).")
                    .font(.caption)
                HStack {
                    Button("Release notes") { NSWorkspace.shared.open(release.pageURL) }
                    Button(release.zipURL == nil ? "Download" : "Install & Relaunch") {
                        Task { await updater.install(release) }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func checkButton(note: String?) -> some View {
        HStack {
            if let note {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Check for Updates") {
                Task { await updater.check() }
            }
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).font(.caption)
            Spacer()
        }
    }
}

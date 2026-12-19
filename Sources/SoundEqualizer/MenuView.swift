import AppKit
import SwiftUI

struct MenuView: View {
    @ObservedObject var model: EQModel
    @ObservedObject var updater: UpdateChecker
    @StateObject private var inspector = InspectorModel()
    // Plain ObservableObject instead of @State: on newer SDKs @State is a macro whose plugin
    // is not always available to command-line (SwiftPM) builds.
    @StateObject private var navigation = PanelNavigation()

    private var showAbout: Bool {
        get { navigation.showAbout }
        nonmutating set { navigation.showAbout = newValue }
    }

    var body: some View {
        // The main panel always stays laid out, so the window keeps the same size; About is drawn
        // on top of it. Swapping views instead makes MenuBarExtra resize the window incorrectly.
        ZStack(alignment: .top) {
            mainContent
                .opacity(showAbout ? 0 : 1)
                .disabled(showAbout)
                .accessibilityHidden(showAbout)
            if showAbout {
                AboutView(updater: updater, model: model) { showAbout = false }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .padding(14)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { updater.checkIfDue() }
        .onDisappear { showAbout = false }
    }

    private var mainContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if case .available(let release) = updater.state {
                updateBanner(release)
            }

            Card {
                SoundInspectorView(inspector: inspector,
                                   isEnabled: model.isEnabled,
                                   sampleRate: model.engine?.sampleRate ?? 0)
            }

            Card {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Preset")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text("↑ ↓ to switch")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    PresetSelector(model: model)
                    Divider()
                    bands
                    options
                }
            }

            if let error = model.errorMessage {
                errorBox(error)
            }

            footer
        }
        .onAppear { inspector.start(model: model) }
        .onDisappear { inspector.stop() }
    }

    // MARK: - Sections

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 30, height: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Sound Equalizer").font(.headline)
                Label(model.outputDeviceName, systemImage: "hifispeaker")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Toggle("Equalizer", isOn: Binding(get: { model.isEnabled }, set: { model.setEnabled($0) }))
                .toggleStyle(.switch)
                .labelsHidden()
                .help(model.isEnabled ? "Turn the equalizer off" : "Turn the equalizer on")
        }
        .padding(.horizontal, 2)
    }

    private var bands: some View {
        VStack(spacing: 4) {
            // Current gain per band
            HStack(spacing: 0) {
                Color.clear.frame(width: Layout.scaleWidth, height: 1)
                ForEach(EQModel.frequencies.indices, id: \.self) { index in
                    Text(formatGain(model.gains[index]))
                        .font(.system(size: 9.5).monospacedDigit())
                        .foregroundStyle(model.gains[index] == 0 ? .tertiary : .secondary)
                        .frame(maxWidth: .infinity)
                }
            }

            // dB scale + sliders over grid lines
            HStack(spacing: 0) {
                DBScale(range: EQModel.gainRange)
                    .frame(width: Layout.scaleWidth, height: Layout.sliderHeight)
                ZStack {
                    GridLines(range: EQModel.gainRange)
                    HStack(spacing: 0) {
                        ForEach(EQModel.frequencies.indices, id: \.self) { index in
                            VerticalSlider(value: Binding(get: { model.gains[index] },
                                                          set: { model.setGain($0, at: index) }),
                                           range: EQModel.gainRange)
                                .frame(maxWidth: .infinity)
                                .accessibilityLabel("\(EQModel.bandLabels[index]) Hz")
                        }
                    }
                }
                .frame(height: Layout.sliderHeight)
            }

            // Frequency labels
            HStack(spacing: 0) {
                Text("Hz")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .frame(width: Layout.scaleWidth)
                ForEach(EQModel.bandLabels.indices, id: \.self) { index in
                    Text(EQModel.bandLabels[index])
                        .font(.system(size: 10, weight: .medium))
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .opacity(model.isEnabled ? 1 : 0.5)
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Toggle("Prevent clipping", isOn: $model.preventClipping)
                    .help("Lowers the overall level by the largest boost so loud parts never distort.")
                Toggle("Boost +20%", isOn: $model.boost)
                    .help("Makes everything 20% louder.")
                Toggle("Spatial Sound", isOn: $model.spatial)
                    .help("Widens the stereo image for a roomier, more immersive sound. Voices in the centre stay put.")
                Spacer()
            }
            .toggleStyle(.checkbox)

            if model.boost {
                Label("Boost can reduce sound quality: loud passages may distort.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Text("Preamp \(formatGain(model.preampDb)) dB")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Reset") { model.select(presetID: Preset.flatID) }
                    .controlSize(.small)
            }
        }
        .font(.caption)
    }

    private func errorBox(_ message: String) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                Text("No sound or no effect? Allow Sound Equalizer under System Settings › Privacy & Security › Screen & System Audio Recording (System Audio Recording Only).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Privacy Settings") { model.openPrivacySettings() }
                    .controlSize(.small)
            }
        }
    }

    private var footer: some View {
        HStack {
            Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin },
                                                    set: { model.setLaunchAtLogin($0) }))
                .toggleStyle(.checkbox)
            Spacer()
            Button("About") { showAbout = true }
            Button("Quit") { model.quit() }
                .keyboardShortcut("q")
        }
        .font(.caption)
        .controlSize(.small)
        .padding(.horizontal, 2)
    }

    private func updateBanner(_ release: UpdateChecker.Release) -> some View {
        HStack {
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
            Text("Sound Equalizer \(release.version) is available")
                .font(.caption)
            Spacer()
            Button("Details") { showAbout = true }
                .controlSize(.small)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.1)))
    }

    private func formatGain(_ value: Float) -> String {
        value == 0 ? "0" : String(format: "%+.1f", value)
    }

    private enum Layout {
        static let sliderHeight: CGFloat = 140
        static let scaleWidth: CGFloat = 26
    }
}

// MARK: - Building blocks

@MainActor
final class PanelNavigation: ObservableObject {
    @Published var showAbout = false
}

/// Rounded section container used throughout the panel.
struct Card<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.7))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
            )
    }
}

/// Maps a gain to the same vertical position VerticalSlider uses for its thumb.
private func sliderY(for gain: Float, range: ClosedRange<Float>, height: CGFloat) -> CGFloat {
    let inset = VerticalSlider.thumbSize / 2
    let fraction = CGFloat((gain - range.lowerBound) / (range.upperBound - range.lowerBound))
    return inset + (1 - fraction) * (height - 2 * inset)
}

private let gridMarks: [Float] = [12, 6, 0, -6, -12]

private struct GridLines: View {
    let range: ClosedRange<Float>

    var body: some View {
        GeometryReader { geo in
            Path { path in
                for mark in gridMarks {
                    let y = sliderY(for: mark, range: range, height: geo.size.height)
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: geo.size.width, y: y))
                }
            }
            .stroke(Color.secondary.opacity(0.18), style: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
        }
        .allowsHitTesting(false)
    }
}

private struct DBScale: View {
    let range: ClosedRange<Float>

    var body: some View {
        GeometryReader { geo in
            ForEach(gridMarks, id: \.self) { mark in
                Text(mark > 0 ? "+\(Int(mark))" : "\(Int(mark))")
                    .font(.system(size: 8.5).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .position(x: geo.size.width / 2,
                              y: sliderY(for: mark, range: range, height: geo.size.height))
            }
        }
    }
}

/// Shows the current preset; ↑/↓ (or ←/→) step through presets while it has keyboard focus.
struct PresetSelector: View {
    @ObservedObject var model: EQModel
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            stepButton("chevron.left", help: "Previous preset (↑)") { model.selectAdjacentPreset(-1) }

            // Position in the list, so it is obvious when the selection wraps back to 1.
            Text(model.selectedPresetNumber.map { "\($0)/\(Preset.builtIn.count)" } ?? "Custom")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .frame(minWidth: 44, minHeight: 18)
                .background(Capsule().fill(Color.secondary.opacity(0.12)))
                .help("Preset \(model.selectedPresetNumber ?? 0) of \(Preset.builtIn.count)")

            Menu {
                Picker("Preset", selection: Binding(get: { model.selectedPresetID },
                                                    set: { model.select(presetID: $0) })) {
                    ForEach(Array(Preset.builtIn.enumerated()), id: \.element.id) { index, preset in
                        Text("\(index + 1). \(preset.name)").tag(preset.id)
                    }
                    if model.selectedPresetID == Preset.customID {
                        Divider()
                        Text("Custom").tag(Preset.customID)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Text(model.selectedPresetName)
                    .font(.body.weight(.medium))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .frame(maxWidth: .infinity)

            stepButton("chevron.right", help: "Next preset (↓)") { model.selectAdjacentPreset(1) }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(isFocused ? Color.accentColor : Color(nsColor: .separatorColor),
                              lineWidth: isFocused ? 1.5 : 0.5)
        )
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .leftArrow]) { _ in
            model.selectAdjacentPreset(-1)
            return .handled
        }
        .onKeyPress(keys: [.downArrow, .rightArrow]) { _ in
            model.selectAdjacentPreset(1)
            return .handled
        }
        .simultaneousGesture(TapGesture().onEnded { isFocused = true })
        .onAppear {
            // Focus the selector when the panel opens so the arrow keys work right away.
            DispatchQueue.main.async { isFocused = true }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preset: \(model.selectedPresetName)")
    }

    private func stepButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(help)
    }
}

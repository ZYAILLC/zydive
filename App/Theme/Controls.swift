import SwiftUI

// Common controls of the windows (settings, onboarding, history) and the
// island. They take already-localized text; none of them holds its own.

// MARK: - Window buttons

/// Window button: `.plain` on a field background, `.primary` in the accent colour.
struct ZyButtonStyle: ButtonStyle {
    enum Kind { case plain, primary }
    var kind: Kind = .plain

    func makeBody(configuration: Configuration) -> some View {
        ZyButtonBody(kind: kind, configuration: configuration)
    }
}

private struct ZyButtonBody: View {
    let kind: ZyButtonStyle.Kind
    let configuration: ButtonStyle.Configuration
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ZyMetrics.buttonCornerRadius, style: .continuous)
        configuration.label
            .font(ZyFont.button)
            .lineLimit(1)
            .foregroundStyle(kind == .primary ? SurfaceColors.onAccent : SurfaceColors.ink)
            .padding(.horizontal, ZyMetrics.buttonPadding)
            .frame(minHeight: ZyMetrics.buttonHeight)
            .background(kind == .primary ? SurfaceColors.accent : SurfaceColors.field, in: shape)
            .overlay(shape.strokeBorder(kind == .primary ? SurfaceColors.accent : SurfaceColors.line))
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
            .contentShape(shape)
    }
}

extension ButtonStyle where Self == ZyButtonStyle {
    static var zyPlain: ZyButtonStyle { ZyButtonStyle(kind: .plain) }
    static var zyPrimary: ZyButtonStyle { ZyButtonStyle(kind: .primary) }
}

// MARK: - Island buttons

/// Island button that shares a row with another one: neutral (refuse,
/// close, an answer option) or primary (the affirmative choice, always on
/// the right).
struct IslandButtonStyle: ButtonStyle {
    enum Kind { case neutral, primary }
    var kind: Kind = .neutral

    func makeBody(configuration: Configuration) -> some View {
        IslandButtonBody(kind: kind, configuration: configuration)
    }
}

private struct IslandButtonBody: View {
    let kind: IslandButtonStyle.Kind
    let configuration: ButtonStyle.Configuration
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ZyMetrics.islandButtonCornerRadius, style: .continuous)
        configuration.label
            .font(ZyFont.islandButton)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .foregroundStyle(kind == .primary ? Color.white : IslandColors.text)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: ZyMetrics.islandButtonHeight)
            .background(kind == .primary ? IslandColors.primaryButton : IslandColors.neutralButton, in: shape)
            .overlay {
                if contrast == .increased { shape.strokeBorder(IslandColors.contrastBorder) }
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
            .contentShape(shape)
    }
}

/// The island's stop button: a red square and a label on a dark red capsule.
struct StopButton: View {
    let title: String
    let action: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(IslandColors.stop)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(title)
                    .font(ZyFont.islandButton)
                    .lineLimit(1)
            }
            .foregroundStyle(IslandColors.stopButtonText)
            .padding(.horizontal, 12)
            .frame(minHeight: ZyMetrics.islandStopHeight)
            .background(IslandColors.stopButton, in: Capsule())
            .overlay {
                if contrast == .increased { Capsule().strokeBorder(IslandColors.contrastBorder) }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Background of an inner island card, such as the confirmation card.
struct IslandCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(IslandColors.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Switch

/// The settings switch: 42 × 26, accent when on. Only the switch is drawn;
/// the toggle's label is what VoiceOver reads, so give it the row's title:
/// `Toggle(isOn: $on) { Text(title) }.toggleStyle(.zySwitch)`.
struct ZySwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        ZySwitch(configuration: configuration)
    }
}

private struct ZySwitch: View {
    let configuration: ToggleStyle.Configuration
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.25)) {
                configuration.isOn.toggle()
            }
        } label: {
            Capsule()
                .fill(configuration.isOn ? SurfaceColors.accent : SurfaceColors.off)
                .overlay {
                    if contrast == .increased { Capsule().strokeBorder(SurfaceColors.ink.opacity(0.5)) }
                }
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle()
                        .fill(Color.white)
                        .frame(width: ZyMetrics.switchKnob, height: ZyMetrics.switchKnob)
                        .padding(3)
                }
                .frame(width: ZyMetrics.switchSize.width, height: ZyMetrics.switchSize.height)
                .opacity(isEnabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

extension ToggleStyle where Self == ZySwitchStyle {
    static var zySwitch: ZySwitchStyle { ZySwitchStyle() }
}

// MARK: - Chips and segments

/// A small rounded label: `.soft` (information), `.ok` (connected,
/// allowed) or `.warn` (unverified, needs attention).
struct Chip: View {
    enum Kind { case soft, ok, warn }
    let text: String
    var kind: Kind = .soft

    var body: some View {
        Text(text)
            .font(ZyFont.chip)
            .lineLimit(1)
            .foregroundStyle(foreground)
            .padding(.horizontal, 9)
            .padding(.vertical, 2)
            .background(background, in: RoundedRectangle(cornerRadius: ZyMetrics.chipCornerRadius, style: .continuous))
    }

    private var foreground: Color {
        switch kind {
        case .soft: SurfaceColors.softInk
        case .ok: SurfaceColors.ok
        case .warn: SurfaceColors.warn
        }
    }

    private var background: Color {
        switch kind {
        case .soft: SurfaceColors.soft
        case .ok: SurfaceColors.okBackground
        case .warn: SurfaceColors.warnBackground
        }
    }
}

/// A row of mutually exclusive choices with the selected one in the accent colour.
struct SegmentedChoice<Value: Hashable>: View {
    struct Option: Identifiable {
        let value: Value
        let title: String
        var id: Value { value }
    }

    let options: [Option]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                let selected = option.value == selection
                Button {
                    selection = option.value
                } label: {
                    Text(option.title)
                        .font(ZyFont.button)
                        .lineLimit(1)
                        .foregroundStyle(selected ? SurfaceColors.onAccent : SurfaceColors.ink)
                        .padding(.horizontal, 14)
                        .frame(minHeight: ZyMetrics.segmentHeight)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: ZyMetrics.segmentCornerRadius, style: .continuous)
                                    .fill(SurfaceColors.accent)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(
            SurfaceColors.sidebar,
            in: RoundedRectangle(cornerRadius: ZyMetrics.segmentTrackCornerRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ZyMetrics.segmentTrackCornerRadius, style: .continuous)
                .strokeBorder(SurfaceColors.line)
        )
    }
}

// MARK: - Settings layout

/// A titled group of rows.
struct SettingsSection<Content: View>: View {
    let title: String
    var note: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title)
                    .font(ZyFont.sectionTitle)
                    .foregroundStyle(SurfaceColors.ink)
                    .accessibilityAddTraits(.isHeader)
                if let note {
                    Text(note)
                        .font(ZyFont.caption)
                        .foregroundStyle(SurfaceColors.secondaryInk)
                }
            }
            content
        }
    }
}

/// One setting: title, optional description, and the control on the right.
struct SettingsRow<Trailing: View>: View {
    let title: String
    var detail: String?
    var showsDivider = true
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(ZyFont.bodyEmphasized)
                    .foregroundStyle(SurfaceColors.ink)
                if let detail {
                    Text(detail)
                        .font(ZyFont.caption)
                        .foregroundStyle(SurfaceColors.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.vertical, ZyMetrics.rowVerticalPadding)
        .overlay(alignment: .bottom) {
            if showsDivider {
                Rectangle().fill(SurfaceColors.line).frame(height: 1)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

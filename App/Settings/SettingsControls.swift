import AppCore
import SwiftUI

// Controls only the settings pages use. Like the shared ones in App/Theme
// they take already-localized text.

/// A pop-up choice drawn like the design's select button: the current
/// value and a chevron on a field background.
struct PopUpChoice<Value: Hashable>: View {
    struct Option: Identifiable {
        let value: Value
        let title: String
        var disabled = false
        /// A second line, such as "Can't see the screen".
        var note: String?
        var id: Value { value }
    }

    let label: String
    let options: [Option]
    let selection: Value
    let choose: (Value) -> Void
    var placeholder: String?

    var body: some View {
        Menu {
            ForEach(options) { option in
                Button {
                    choose(option.value)
                } label: {
                    if let note = option.note {
                        Text(option.title + " — " + note)
                    } else if option.value == selection {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
                .disabled(option.disabled)
            }
        } label: {
            HStack(spacing: 9) {
                Text(options.first { $0.value == selection }?.title ?? placeholder ?? "")
                    .font(ZyFont.popUp)
                    .lineLimit(1)
                    .foregroundStyle(SurfaceColors.ink)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(SurfaceColors.secondaryInk)
                    .accessibilityHidden(true)
            }
            .padding(.leading, 13)
            .padding(.trailing, 10)
            .frame(minHeight: ZyMetrics.buttonHeight)
            .background(
                SurfaceColors.field, in: RoundedRectangle(cornerRadius: ZyMetrics.buttonCornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ZyMetrics.buttonCornerRadius, style: .continuous)
                    .strokeBorder(SurfaceColors.line))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(Text(label))
    }
}

/// A settings switch with the row's title as its accessibility label.
struct SettingsSwitch: View {
    let title: String
    let isOn: Bool
    let set: @MainActor @Sendable (Bool) -> Void

    var body: some View {
        Toggle(isOn: Binding(get: { isOn }, set: set)) { Text(title) }
            .toggleStyle(.zySwitch)
            .labelsHidden()
    }
}

/// The letter tile in front of a vendor's name.
struct VendorMark: View {
    let letter: String

    var body: some View {
        Text(letter)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(SurfaceColors.softInk)
            .frame(width: 30, height: 30)
            .background(SurfaceColors.soft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A key drawn as a key cap ("Esc").
struct KeyCap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold, design: .monospaced))
            .foregroundStyle(SurfaceColors.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(SurfaceColors.field, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(SurfaceColors.line)
            )
            .overlay(alignment: .bottom) {
                Rectangle().fill(SurfaceColors.line).frame(height: 1).padding(.horizontal, 3)
            }
    }
}

/// One page: its heading and sections, scrolling when taller than the window.
struct SettingsPageScaffold<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(title)
                    .font(ZyFont.pageTitle)
                    .foregroundStyle(SurfaceColors.ink)
                    .accessibilityAddTraits(.isHeader)
                content
            }
            .padding(.horizontal, 32)
            .padding(.top, 22)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// A note under a row: red for a problem, secondary otherwise.
struct RowNote: View {
    enum Kind { case problem, info }
    let text: String
    var kind: Kind = .info

    var body: some View {
        Text(text)
            .font(ZyFont.caption)
            .foregroundStyle(kind == .problem ? Color.red : SurfaceColors.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, 8)
            .accessibilityAddTraits(kind == .problem ? .isStaticText : [])
    }
}

/// The sheet frame used by the add-key form and the notices.
struct SettingsSheet<Content: View, Buttons: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(SurfaceColors.ink)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .font(ZyFont.caption)
                        .foregroundStyle(SurfaceColors.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            content
            HStack(spacing: 10) {
                Spacer()
                buttons
            }
        }
        .padding(24)
        .frame(width: 480)
        .background(SurfaceColors.background)
    }
}

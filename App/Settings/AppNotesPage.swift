import AppCore
import AppKit
import SwiftUI

/// App notes: on the left the apps with notes (icon, name, how many), on
/// the right the selected app's notes, one line each. Notes go to the model
/// only while their app is in front, and never change the safety rules.
struct AppNotesPage: View {
    let services: SettingsServices
    @Environment(L10n.self) private var l10n
    @State private var typed = ""

    var body: some View {
        let p = services.personal
        SettingsPageScaffold(title: l10n("settings.nav.appNotes")) {
            Text(l10n("settings.appNotes.detail"))
                .font(ZyFont.body)
                .foregroundStyle(SurfaceColors.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            if p.notes.apps.isEmpty {
                emptyState
            } else {
                HStack(alignment: .top, spacing: 0) {
                    appList
                        .frame(width: 250)
                    Rectangle().fill(SurfaceColors.line).frame(width: 1)
                    notesPane
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .frame(minHeight: 360, alignment: .top)
                .background(SurfaceColors.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(SurfaceColors.line))
            }
            if let problem = p.problem(in: .appNotes) {
                RowNote(text: PersonalProblemText.text(problem, l10n: l10n), kind: .problem)
            }
        }
    }

    // MARK: parts

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "note.text")
                .font(.system(size: 30))
                .foregroundStyle(SurfaceColors.softInk)
                .accessibilityHidden(true)
            Text(l10n("settings.appNotes.empty"))
                .font(ZyFont.bodyEmphasized)
                .foregroundStyle(SurfaceColors.ink)
                .multilineTextAlignment(.center)
            addAppMenu
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 56)
        .background(SurfaceColors.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(SurfaceColors.line))
    }

    private var appList: some View {
        let p = services.personal
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(p.notes.apps) { app in
                let selected = p.selectedApp == app.id
                Button {
                    p.selectedApp = app.id
                    typed = ""
                } label: {
                    HStack(spacing: 10) {
                        AppIcon(bundleID: app.bundleID)
                        Text(app.name)
                            .font(selected ? ZyFont.bodyEmphasized : ZyFont.body)
                            .foregroundStyle(SurfaceColors.ink)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(l10n("settings.appNotes.count", app.notes.count))
                            .font(ZyFont.caption)
                            .foregroundStyle(SurfaceColors.secondaryInk)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 40)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(SurfaceColors.soft)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 12)
            if p.notes.apps.count < AppNotesBook.maxApps {
                addAppMenu
            } else {
                Text(l10n("settings.appNotes.appsFull", AppNotesBook.maxApps))
                    .font(ZyFont.caption)
                    .foregroundStyle(SurfaceColors.secondaryInk)
            }
        }
        .padding(10)
    }

    @ViewBuilder private var notesPane: some View {
        let p = services.personal
        if let app = p.selectedNotes {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    AppIcon(bundleID: app.bundleID, size: 28)
                    Text(l10n("settings.appNotes.notesFor", app.name))
                        .font(ZyFont.sectionTitle)
                        .foregroundStyle(SurfaceColors.ink)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button(l10n("settings.appNotes.removeApp")) { p.removeApp(app.id) }
                        .buttonStyle(.zyPlain)
                        .accessibilityLabel(Text(l10n("settings.appNotes.removeApp.named", app.name)))
                }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(app.notes.enumerated()), id: \.offset) { index, note in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(note)
                                .font(ZyFont.body)
                                .foregroundStyle(SurfaceColors.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                            Button {
                                p.removeNote(at: index)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 13))
                                    .foregroundStyle(SurfaceColors.secondaryInk)
                                    .frame(width: 26, height: 26)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(l10n("settings.appNotes.deleteNote", note)))
                        }
                        .padding(.vertical, 8)
                        .overlay(alignment: .bottom) { Rectangle().fill(SurfaceColors.line).frame(height: 1) }
                    }
                }
                if app.notes.count < AppNotesBook.maxNotes {
                    HStack(spacing: 8) {
                        TextField(l10n("settings.appNotes.placeholder"), text: $typed)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(addNote)
                            .accessibilityLabel(Text(l10n("settings.appNotes.newNote")))
                        Button(l10n("settings.appNotes.addNote"), action: addNote)
                            .buttonStyle(.zyPlain)
                            .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                Text(l10n("settings.appNotes.limit", AppNotesBook.maxNotes, AppNotesBook.maxNoteChars))
                    .font(ZyFont.caption)
                    .foregroundStyle(SurfaceColors.secondaryInk)
                Label {
                    Text(l10n("settings.appNotes.safety"))
                        .font(ZyFont.caption)
                        .foregroundStyle(SurfaceColors.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "shield")
                        .font(.system(size: 12))
                        .foregroundStyle(SurfaceColors.softInk)
                }
            }
            .padding(18)
        }
    }

    /// The running apps not listed yet, then any app from Applications.
    private var addAppMenu: some View {
        let p = services.personal
        let listed = Set(p.notes.apps.compactMap { $0.bundleID?.lowercased() })
        let running = services.runningApps().filter { !listed.contains($0.bundleID.lowercased()) }
        return Menu {
            ForEach(running) { app in
                Button(app.name) {
                    typed = ""
                    p.addApp(bundleID: app.bundleID, name: app.name)
                }
            }
            if !running.isEmpty { Divider() }
            Button(l10n("settings.appNotes.addApp.other")) {
                guard let id = services.chooseApp() else { return }
                typed = ""
                p.addApp(bundleID: id, name: services.appName(id))
            }
        } label: {
            Label(l10n("settings.appNotes.addApp"), systemImage: "plus")
                .font(ZyFont.button)
        }
        .menuStyle(.button)
        .fixedSize()
        .accessibilityLabel(Text(l10n("settings.appNotes.addApp")))
    }

    private func addNote() {
        if services.personal.addNote(typed) { typed = "" }
    }
}

/// An app's icon from its bundle id; a generic app icon when it is not installed.
private struct AppIcon: View {
    let bundleID: String?
    var size: CGFloat = 22

    var body: some View {
        Image(nsImage: Self.icon(bundleID))
            .resizable()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    @MainActor
    static func icon(_ bundleID: String?) -> NSImage {
        if let bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path(percentEncoded: false))
        }
        return NSWorkspace.shared.icon(for: .application)
    }
}

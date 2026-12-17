import AppKit
import SwiftUI

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

/// Colours from the design.
enum Palette {
    static let island = Color(hex: 0x0A0D12)
    static let text = Color(hex: 0xF4F6F9)
    static let dim = Color(hex: 0xA3ADBA)
    static let secondary = Color(hex: 0xB4BDC9)
    static let stepDone = Color(hex: 0xC6CED8)
    static let faint = Color(hex: 0x8E99A7)
    static let ring = Color(hex: 0x566170)
    static let accent = Color(hex: 0x6EA8FF)
    static let titleBlue = Color(hex: 0x8DBBFF)
    static let wait = Color(hex: 0xFFB938)
    static let waitText = Color(hex: 0xFFC861)
    static let stopDot = Color(hex: 0xFF6B5E)
    static let stopBg = Color(hex: 0x3A1D1C)
    static let stopText = Color(hex: 0xFF9A90)
    static let primary = Color(hex: 0x1F66E5)
    static let card = Color(hex: 0x1B2029)
    static let neutralButton = Color(hex: 0x2C333E)
    static let checkBg = Color(hex: 0x16324F)
    static let fieldBg = Color(hex: 0x151A21)
    static let fieldBorder = Color(hex: 0x39434F)
    static let marker = Color(.sRGB, red: 1, green: 0, blue: 1, opacity: 1)
}

/// The ZyDive mark (`mark-small-on-dark.svg`, viewBox 15 15 74 74), drawn
/// with the same three paths and gradients.
struct MarkView: View {
    var size: CGFloat = 17

    var body: some View {
        Canvas { ctx, sz in
            let k = sz.width / 74
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: (x - 15) * k, y: (y - 15) * k) }
            func poly(_ pts: [CGPoint]) -> Path {
                var path = Path()
                path.addLines(pts)
                path.closeSubpath()
                return path
            }
            ctx.fill(poly([p(19.09, 19.09), p(85.56, 44.55), p(50.91, 50.91)]),
                     with: .linearGradient(Gradient(colors: [.white, Color(hex: 0x86B6FF)]),
                                           startPoint: p(19.09, 19.09), endPoint: p(80.61, 49.50)))
            ctx.fill(poly([p(19.09, 19.09), p(50.91, 50.91), p(44.55, 85.56)]),
                     with: .linearGradient(Gradient(colors: [Color(hex: 0x5C9AFF), Color(hex: 0x1443A6)]),
                                           startPoint: p(21.21, 21.21), endPoint: p(50.91, 79.20)))
            ctx.fill(poly([p(19.09, 19.09), p(43.77, 41.08), p(50.91, 50.91), p(41.08, 43.77)]),
                     with: .linearGradient(Gradient(stops: [.init(color: .white, location: 0), .init(color: .white, location: 0.65),
                                                            .init(color: Color(hex: 0x7FE3FF), location: 1)]),
                                           startPoint: p(19.09, 19.09), endPoint: p(50.91, 50.91)))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Root view of the panel: the island at the top centre of a fixed-size,
/// transparent canvas.
struct IslandRootView: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        let l = model.layout
        ZStack(alignment: .top) {
            Color.clear
            if model.reduceMotion {
                // Reduce Motion: no size or position change is animated; the
                // old island fades out while the new one fades in.
                IslandBody(model: model, state: model.state)
                    .id(model.state)
                    .transition(.opacity)
            } else {
                IslandBody(model: model, state: model.state)
            }
        }
        .padding(.top, l.topInset)
        .frame(width: l.panelSize.width, height: l.panelSize.height, alignment: .top)
        .coordinateSpace(name: "panel")
        .animation(model.reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.35, bounce: 0.15), value: model.state)
        .environment(\.colorScheme, .dark)
    }
}

/// One island: background shape plus the content of `state`.
struct IslandBody: View {
    @ObservedObject var model: IslandModel
    let state: IslandState
    @FocusState private var fieldFocused: Bool

    private var l: IslandLayout { model.layout }
    private var c: Copy { model.copy }

    var body: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: l.isNotch ? 0 : IslandLayout.capsuleRadius,
            bottomLeadingRadius: l.isNotch ? IslandLayout.notchRadius : IslandLayout.capsuleRadius,
            bottomTrailingRadius: l.isNotch ? IslandLayout.notchRadius : IslandLayout.capsuleRadius,
            topTrailingRadius: l.isNotch ? 0 : IslandLayout.capsuleRadius, style: .continuous)
        content
            .padding(.horizontal, IslandLayout.sidePadding)
            .frame(width: l.width(for: state), alignment: .top)
            .overlay(alignment: .bottom) {
                if model.marker {
                    Palette.marker.frame(width: 48, height: 8).padding(.bottom, 3).accessibilityHidden(true)
                }
            }
            .clipShape(shape)
            .background(shape.fill(Palette.island).shadow(color: Color(hex: 0x030A12, opacity: 0.45), radius: 22, y: 18))
            .foregroundStyle(Palette.text)
            .font(.system(size: 14))
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("panel")) }, action: { model.shapeRect = $0 })
    }

    @ViewBuilder private var content: some View {
        switch state {
        case .idle: idle
        case .input: input
        case .listening: listening
        case .acting: acting
        case .confirm: confirm
        }
    }

    // MARK: Header

    /// Top row. Under a notch the middle is left empty so nothing is drawn
    /// behind the notch; each side gets half of the rest.
    private func header<L: View, R: View>(@ViewBuilder left: () -> L, @ViewBuilder right: () -> R) -> some View {
        Group {
            if l.isNotch {
                let side = l.sideWidth(for: state)
                let gap = l.width(for: state) - 2 * IslandLayout.sidePadding - 2 * side
                HStack(spacing: 0) {
                    left().lineLimit(1).minimumScaleFactor(0.7).frame(width: side, alignment: .leading)
                    Color.clear.frame(width: max(0, gap))
                    right().lineLimit(1).fixedSize().frame(width: side, alignment: .trailing)
                }
            } else {
                HStack(spacing: 8) {
                    left().lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    right().lineLimit(1).fixedSize()
                }
            }
        }
        .frame(height: l.headerHeight(for: state))
    }

    private func title(_ text: String, color: Color) -> some View {
        HStack(spacing: 9) {
            MarkView()
            Text(text).font(.system(size: 14, weight: .semibold)).foregroundStyle(color)
        }
    }

    private func elapsedText() -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let s = Int(model.elapsed(at: ctx.date))
            Text(String(format: "%d:%02d", s / 60, s % 60))
                .font(.system(size: 12, design: .monospaced)).foregroundStyle(Palette.dim)
        }
    }

    private var stopButton: some View {
        Button { model.go(.idle) } label: {
            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 2).fill(Palette.stopDot).frame(width: 8, height: 8)
                Text(c.stop).font(.system(size: 13, weight: .semibold))
            }
            .padding(.horizontal, 12)
            .frame(height: l.isNotch ? min(30, l.notchHeight - 4) : 30)
            .background(Capsule().fill(Palette.stopBg))
            .foregroundStyle(Palette.stopText)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(c.stop)
    }

    // MARK: States

    private var idle: some View {
        Button { model.go(.input) } label: {
            header {
                MarkView()
            } right: {
                Image(systemName: "mic").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.dim)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(c.openIsland)
    }

    private var input: some View {
        VStack(spacing: 0) {
            header {
                HStack(spacing: 9) {
                    MarkView()
                    Text(c.modeBackground).font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.dim)
                }
            } right: {
                Text(c.modelPlan).font(.system(size: 12)).foregroundStyle(Palette.dim)
            }
            HStack(spacing: 10) {
                Button { model.go(.listening) } label: {
                    Image(systemName: "mic").font(.system(size: 16, weight: .medium))
                        .frame(width: 44, height: 44).background(Circle().fill(Palette.primary)).foregroundStyle(.white)
                }
                .buttonStyle(.plain).accessibilityLabel(c.talk)
                TextField("", text: $model.fieldText, prompt: Text(c.askPlaceholder).foregroundStyle(Palette.faint))
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($fieldFocused)
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Palette.fieldBg))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.fieldBorder, lineWidth: 1))
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("panel")) }, action: { model.fieldRect = $0 })
                    .onTapGesture { model.focusField() }
                    .onSubmit { model.go(.acting) }
                    .onExitCommand { model.go(.idle) }
                    .accessibilityLabel(c.askPlaceholder)
                Button { model.go(.acting) } label: {
                    Image(systemName: "arrow.up").font(.system(size: 16, weight: .semibold))
                        .frame(width: 44, height: 44).background(Circle().fill(Palette.text)).foregroundStyle(Palette.island)
                }
                .buttonStyle(.plain).accessibilityLabel(c.start)
            }
            .padding(.top, 8).padding(.bottom, 14)
        }
        .onChange(of: model.focusRequest) { fieldFocused = true }
        .onDisappear { model.fieldRect = .null }
    }

    private var listening: some View {
        VStack(alignment: .leading, spacing: 0) {
            header { title(c.listening, color: Palette.titleBlue) } right: { stopButton }
            HStack(spacing: 16) {
                HStack(spacing: 3) {
                    ForEach(Array([10, 22, 32, 18, 28, 12, 20].enumerated()), id: \.offset) { _, h in
                        RoundedRectangle(cornerRadius: 2).fill(Palette.accent).frame(width: 4, height: CGFloat(h))
                    }
                }
                .frame(height: 34).accessibilityHidden(true)
                Button { model.go(.acting) } label: {
                    Text("\(c.transcript)\(Text(c.transcriptTail).foregroundStyle(Palette.faint))")
                        .font(.system(size: 16, weight: .medium)).foregroundStyle(.white)
                        .multilineTextAlignment(.leading).lineSpacing(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 10).padding(.bottom, 18)
        }
    }

    private enum Step { case done(String), current(Color), pending }

    private func stepRow(_ text: String, _ kind: Step) -> some View {
        HStack(spacing: 11) {
            switch kind {
            case .done:
                Circle().fill(Palette.checkBg).frame(width: 18, height: 18)
                    .overlay(Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Palette.titleBlue))
            case .current(let color):
                Circle().strokeBorder(color, lineWidth: 3).frame(width: 18, height: 18)
            case .pending:
                Circle().strokeBorder(Palette.ring, lineWidth: 1.5).frame(width: 18, height: 18)
            }
            Text(text).frame(maxWidth: .infinity, alignment: .leading)
            if case .done(let d) = kind {
                Text(d).font(.system(size: 12, design: .monospaced)).foregroundStyle(Palette.faint)
            }
        }
        .font(.system(size: 14, weight: { if case .current = kind { return .semibold }; return .regular }()))
        .foregroundStyle({ () -> Color in
            switch kind { case .done: Palette.stepDone; case .current: .white; case .pending: Palette.faint }
        }())
        .frame(minHeight: 30)
    }

    private func taskTitle() -> some View {
        Text(c.taskTitle).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
    }

    private var acting: some View {
        VStack(alignment: .leading, spacing: 0) {
            header { title(c.working, color: Palette.titleBlue) } right: {
                HStack(spacing: 10) { elapsedText(); stopButton }
            }
            taskTitle()
            stepRow(c.stepOpened, .done("0.8 s"))
            stepRow(c.stepWriting, .current(Palette.accent))
            stepRow(c.stepSend, .pending)
            stepRow(c.stepCalendar, .pending)
            Color.clear.frame(height: 14)
        }
    }

    private var confirm: some View {
        VStack(alignment: .leading, spacing: 0) {
            header { title(c.waiting, color: Palette.waitText) } right: {
                HStack(spacing: 10) { elapsedText(); stopButton }
            }
            taskTitle()
            stepRow(c.stepOpened, .done("0.8 s"))
            stepRow(c.stepWrote, .done("2.1 s"))
            stepRow(c.stepSend, .current(Palette.wait))
            stepRow(c.stepCalendar, .pending)
            VStack(alignment: .leading, spacing: 0) {
                Text(c.confirmTitle).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                Text(c.confirmBody).font(.system(size: 13)).foregroundStyle(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 3).padding(.bottom, 12)
                HStack(spacing: 10) {
                    // Negative action on the left, positive on the right.
                    Button { model.go(.idle) } label: {
                        Text(c.dontSend).font(.system(size: 14, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 44)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Palette.neutralButton)).foregroundStyle(Palette.text)
                    }
                    .buttonStyle(.plain)
                    Button { model.go(.idle) } label: {
                        Text(c.send).font(.system(size: 14, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 44)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Palette.primary)).foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 16).fill(Palette.card))
            .padding(.top, 10).padding(.bottom, 16)
        }
    }
}

/// Hosting view that takes the first click, so a button on the island works
/// without activating ZyDive first.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

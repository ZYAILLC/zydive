import AppKit

/// A drawing surface with a file that can be dragged into a folder.
///
/// Dragging on empty canvas draws a stroke (`canvas.stroke`). Dragging the
/// file and letting go over the folder moves it there (`canvas.fileDropped`);
/// letting go anywhere else puts it back where it was (`canvas.fileReturned`),
/// which is what an interrupted drag must look like. Points in the log are
/// canvas points with the origin at the top left.
@MainActor
final class CanvasView: NSView {
    private let state: FixtureState
    private var current: [CGPoint] = []
    private var dragOffset: CGSize?
    private var fileOrigin: CGPoint
    private let fileElement = NSAccessibilityElement()
    private let folderElement = NSAccessibilityElement()

    static let size = CGSize(width: 560, height: 340)
    static let fileHome = CGPoint(x: 40, y: 40)
    static let fileSize = CGSize(width: 96, height: 64)
    static let folderRect = CGRect(x: 400, y: 220, width: 130, height: 90)
    static var folderSpot: CGPoint { CGPoint(x: folderRect.midX - fileSize.width / 2, y: folderRect.midY - fileSize.height / 2) }

    init(state: FixtureState) {
        self.state = state
        fileOrigin = state.fileInFolder ? Self.folderSpot : Self.fileHome
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(tr("canvas.label"))
        setAccessibilityIdentifier("canvas")
        fileElement.setAccessibilityRole(.image)
        fileElement.setAccessibilityLabel(tr("canvas.file"))
        fileElement.setAccessibilityIdentifier("canvas-file")
        fileElement.setAccessibilityParent(self)
        folderElement.setAccessibilityRole(.group)
        folderElement.setAccessibilityLabel(tr("canvas.folder"))
        folderElement.setAccessibilityIdentifier("canvas-folder")
        folderElement.setAccessibilityParent(self)
        updateAccessibilityFrames()
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: Self.size.width).isActive = true
        heightAnchor.constraint(equalToConstant: Self.size.height).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityChildren() -> [Any]? { [fileElement, folderElement] }

    private var fileRect: CGRect { CGRect(origin: fileOrigin, size: Self.fileSize) }

    private func updateAccessibilityFrames() {
        // Parent space is the view's own coordinates, bottom-left origin.
        func unflip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: Self.size.height - r.maxY, width: r.width, height: r.height) }
        fileElement.setAccessibilityFrameInParentSpace(unflip(fileRect))
        folderElement.setAccessibilityFrameInParentSpace(unflip(Self.folderRect))
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if fileRect.contains(p) {
            dragOffset = CGSize(width: p.x - fileOrigin.x, height: p.y - fileOrigin.y)
            logAction("canvas.fileGrabbed", ["at": point(p)])
        } else {
            current = [p]
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let offset = dragOffset {
            fileOrigin = CGPoint(x: p.x - offset.width, y: p.y - offset.height)
        } else if !current.isEmpty {
            current.append(p)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if dragOffset != nil {
            dragOffset = nil
            let center = CGPoint(x: fileRect.midX, y: fileRect.midY)
            if Self.folderRect.contains(center) {
                state.fileInFolder = true
                fileOrigin = Self.folderSpot
                logAction("canvas.fileDropped", ["at": point(p)])
            } else {
                state.fileInFolder = false
                fileOrigin = Self.fileHome
                logAction("canvas.fileReturned", ["at": point(p)])
            }
            updateAccessibilityFrames()
        } else if !current.isEmpty {
            current.append(p)
            state.strokes.append(current)
            logAction(
                "canvas.stroke",
                ["from": point(current[0]), "to": point(p), "points": current.count, "count": state.strokes.count])
            current = []
        }
        needsDisplay = true
        onChange()
    }

    /// Called after a stroke or a drop, so the panel can update its status.
    var onChange: () -> Void = {}

    private func point(_ p: CGPoint) -> [Double] { [(p.x * 10).rounded() / 10, (p.y * 10).rounded() / 10] }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setStroke()
        NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()

        let folder = NSBezierPath(roundedRect: Self.folderRect, xRadius: 8, yRadius: 8)
        NSColor.systemBlue.withAlphaComponent(0.12).setFill()
        folder.fill()
        NSColor.systemBlue.setStroke()
        folder.stroke()
        draw(tr("canvas.folder"), at: CGPoint(x: Self.folderRect.minX + 8, y: Self.folderRect.minY + 6))

        NSColor.systemOrange.withAlphaComponent(0.25).setFill()
        let file = NSBezierPath(roundedRect: fileRect, xRadius: 6, yRadius: 6)
        file.fill()
        NSColor.systemOrange.setStroke()
        file.stroke()
        draw(tr("canvas.file"), at: CGPoint(x: fileRect.minX + 8, y: fileRect.midY - 8))

        NSColor.labelColor.setStroke()
        for stroke in state.strokes + [current] where stroke.count > 1 {
            let path = NSBezierPath()
            path.lineWidth = 2
            path.move(to: stroke[0])
            stroke.dropFirst().forEach(path.line(to:))
            path.stroke()
        }
    }

    private func draw(_ text: String, at p: CGPoint) {
        (text as NSString).draw(
            at: p, withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor])
    }
}

@MainActor
final class CanvasPanel: Panel {
    let view = NSView()
    private let state: FixtureState
    private let status = makeLabel("", id: "canvas-status")

    init(state: FixtureState) {
        self.state = state
        let canvas = CanvasView(state: state)
        canvas.onChange = { [weak self] in self?.refresh() }
        vstack([makeLabel(tr("section.canvas"), size: 18, weight: .semibold), canvas, status]).pinTop(in: view)
        refresh()
    }

    func sync() {}

    private func refresh() {
        let file = tr(state.fileInFolder ? "canvas.status.inFolder" : "canvas.status.inPlace")
        status.stringValue = trf("canvas.status", state.strokes.count) + " · " + file
    }
}

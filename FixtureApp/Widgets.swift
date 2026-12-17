import AppKit

/// A push button that runs a closure.
@MainActor
final class ActionButton: NSButton {
    private var handler: () -> Void = {}

    convenience init(_ title: String, id: String, style: NSButton.BezelStyle = .push, handler: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        bezelStyle = style
        setButtonType(.momentaryPushIn)
        setAccessibilityIdentifier(id)
        self.handler = handler
        target = self
        action = #selector(fire)
    }

    /// A radio button; the caller sets its state.
    convenience init(radio title: String, id: String, handler: @escaping () -> Void) {
        self.init(frame: .zero)
        setButtonType(.radio)
        self.title = title
        setAccessibilityIdentifier(id)
        self.handler = handler
        target = self
        action = #selector(fire)
    }

    /// A button that shows only an SF Symbol and has no title, label or
    /// tooltip, so assistive technology reports no name for it.
    convenience init(symbol: String, id: String, handler: @escaping () -> Void) {
        self.init(frame: .zero)
        title = ""
        let picture = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        // Symbol images describe themselves ("archive") unless told otherwise.
        picture?.accessibilityDescription = ""
        image = picture
        imagePosition = .imageOnly
        bezelStyle = .push
        setAccessibilityIdentifier(id)
        self.handler = handler
        target = self
        action = #selector(fire)
    }

    @objc private func fire() { handler() }
}

/// A text field that reports edits and Return.
@MainActor
final class EditField: NSTextField, NSTextFieldDelegate {
    var onChange: (String) -> Void = { _ in }
    var onSubmit: (String) -> Void = { _ in }

    convenience init(placeholder: String, id: String, value: String = "", width: CGFloat = 260) {
        self.init(frame: .zero)
        placeholderString = placeholder
        stringValue = value
        setAccessibilityIdentifier(id)
        delegate = self
        target = self
        action = #selector(submitted)
        // Return sends the action; leaving the field does not.
        cell?.sendsActionOnEndEditing = false
        widthAnchor.constraint(equalToConstant: width).isActive = true
    }

    func controlTextDidChange(_ obj: Notification) { onChange(stringValue) }

    @objc private func submitted() { onSubmit(stringValue) }
}

/// A password field that reports only how many characters it holds.
@MainActor
final class PasswordField: NSSecureTextField, NSTextFieldDelegate {
    var onChange: (Int) -> Void = { _ in }

    convenience init(placeholder: String, id: String, value: String, width: CGFloat = 260) {
        self.init(frame: .zero)
        placeholderString = placeholder
        stringValue = value
        setAccessibilityIdentifier(id)
        delegate = self
        widthAnchor.constraint(equalToConstant: width).isActive = true
    }

    func controlTextDidChange(_ obj: Notification) { onChange(stringValue.count) }
}

/// A non-editable label.
@MainActor
func makeLabel(_ text: String, id: String? = nil, size: CGFloat = 13, weight: NSFont.Weight = .regular,
    wraps: Bool = false) -> NSTextField
{
    let label = wraps ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
    label.font = .systemFont(ofSize: size, weight: weight)
    if let id { label.setAccessibilityIdentifier(id) }
    return label
}

/// A vertical stack with leading alignment.
@MainActor
func vstack(_ views: [NSView], spacing: CGFloat = 10) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = spacing
    return stack
}

/// A horizontal stack centred vertically.
@MainActor
func hstack(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = .horizontal
    stack.alignment = .centerY
    stack.spacing = spacing
    return stack
}

extension NSView {
    /// Pins this view to all edges of `container`, inset by `inset`.
    @MainActor
    func pin(in container: NSView, inset: CGFloat = 0) {
        translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(self)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: inset),
            trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -inset),
            topAnchor.constraint(equalTo: container.topAnchor, constant: inset),
            bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -inset),
        ])
    }

    /// Pins this view to the top and sides of `container`, leaving the rest empty.
    @MainActor
    func pinTop(in container: NSView, inset: CGFloat = 20) {
        translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(self)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: inset),
            trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -inset),
            topAnchor.constraint(equalTo: container.topAnchor, constant: inset),
        ])
    }
}

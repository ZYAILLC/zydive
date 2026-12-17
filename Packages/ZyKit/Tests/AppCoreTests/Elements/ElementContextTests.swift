// Portions derived from Freefall (MIT). See NOTICE.
import Foundation
import Testing

@testable import AppCore

/// What the safety rules learn about an element besides its name: the
/// dialog around it, its nearest named ancestor, and whether it sits in an
/// open menu, popover, sheet or dialog.
@Suite struct ElementContextTests {
    @Test func sheetsDialogsAndAlertsAreDialogsButTitledGroupsAreNot() {
        #expect(ElementContext.isDialog(role: "AXSheet", subrole: "", title: ""))
        #expect(ElementContext.isDialog(role: "AXWindow", subrole: "AXDialog", title: ""))
        #expect(ElementContext.isDialog(role: "AXWindow", subrole: "AXSystemDialog", title: ""))
        #expect(!ElementContext.isDialog(role: "AXGroup", subrole: "", title: "Delete account"))
        #expect(!ElementContext.isDialog(role: "AXGroup", subrole: "", title: ""))
        #expect(ElementContext.isDialog(role: "AXGroup", subrole: "AXApplicationDialog", title: ""))
        #expect(ElementContext.isDialog(role: "AXGroup", subrole: "AXApplicationAlertDialog", title: ""))
        #expect(!ElementContext.isDialog(role: "AXWindow", subrole: "AXStandardWindow", title: "Delete files"))
    }

    @Test func dialogTextIsTitleThenTextsOnOneCappedLine() {
        let t = ElementContext.dialogText(
            title: "", texts: ["Delete “Report 12”?", "This  cannot\nbe undone.", "Delete “Report 12”?"])
        #expect(t == "Delete “Report 12”? This cannot be undone.")
        let long = ElementContext.dialogText(title: "Warning", texts: [String(repeating: "x", count: 500)])
        #expect(long.unicodeScalars.count == ElementContext.dialogLimit)
    }

    @Test func nameFallsBackToHelp() {
        #expect(ElementContext.name(title: "", label: "", placeholder: "", help: "Move to Trash") == "Move to Trash")
        #expect(ElementContext.name(title: "Send", label: "x", placeholder: "", help: "y") == "Send")
        #expect(ElementContext.name(title: " ", label: "", placeholder: "", help: "") == "")
        // Capped by Unicode scalars, not by characters.
        let flags = String(repeating: "\u{1F1E8}\u{1F1F3}", count: 100)
        #expect(ElementContext.name(title: flags, label: "", placeholder: "", help: "").unicodeScalars.count == 120)
    }

    @Test func unnamedElementsInheritTheNearestNamedAncestorButNotAWindowTitle() {
        #expect(ElementContext.ancestor(role: "AXGroup", ownName: "Message actions", inherited: "Toolbar") == "Message actions")
        #expect(ElementContext.ancestor(role: "AXGroup", ownName: "", inherited: "Toolbar") == "Toolbar")
        #expect(ElementContext.ancestor(role: "AXWindow", ownName: "Blog post draft", inherited: "") == "")
        #expect(ElementContext.listsUnnamed(pressable: true, help: "Delete", ancestor: ""))
        #expect(ElementContext.listsUnnamed(pressable: true, help: "", ancestor: "Message actions"))
        #expect(!ElementContext.listsUnnamed(pressable: true, help: "", ancestor: ""))
        #expect(!ElementContext.listsUnnamed(pressable: false, help: "Delete", ancestor: "x"))
    }

    @Test func passwordFieldsAreSecure() {
        #expect(ElementContext.isSecure(role: "AXSecureTextField", subrole: ""))
        #expect(ElementContext.isSecure(role: "AXTextField", subrole: "AXSecureTextField"))
        #expect(!ElementContext.isSecure(role: "AXTextField", subrole: ""))
    }

    @Test func containersThatOpenOnTopHaveALayer() {
        #expect(ElementContext.layer(role: "AXMenu", subrole: "") == .menu)
        #expect(ElementContext.layer(role: "AXPopover", subrole: "") == .popover)
        #expect(ElementContext.layer(role: "AXSheet", subrole: "") == .sheet)
        #expect(ElementContext.layer(role: "AXWindow", subrole: "AXDialog") == .dialog)
        #expect(ElementContext.layer(role: "AXWindow", subrole: "AXSystemDialog") == .dialog)
        #expect(ElementContext.layer(role: "AXGroup", subrole: "AXApplicationDialog") == .dialog)
        #expect(ElementContext.layer(role: "AXWindow", subrole: "AXStandardWindow") == nil)
        #expect(ElementContext.layer(role: "AXMenuBar", subrole: "") == nil)  // the menu bar is always there
        #expect(ElementContext.layer(role: "AXGroup", subrole: "") == nil)
    }

    func entry(_ role: String, _ title: String, y: Int, layer: Layer? = nil, enabled: Bool = true) -> ElementEntry<Int> {
        let info = UIElementInfo(id: 0, role: role, title: title, layer: layer, rect: PixelRect(x: 10, y: y, width: 60, height: 20))
        let snap = ElementSnapshot(role: role, name: title, frame: [10, Double(y), 60, 20], enabled: enabled, pid: 42)
        return ElementEntry(info: info, actionable: role != "AXStaticText", snapshot: snap, ref: y)
    }

    @Test func anOpenPopoverIsListedBeforeTheWindowBehindIt() {
        // Duplicate labels: the window's Archive sits higher on screen, the popover's lower.
        let items = [
            entry("AXButton", "Archive", y: 100),
            entry("AXButton", "Send", y: 100),
            entry("AXButton", "Archive", y: 300, layer: .popover),
            entry("AXButton", "Keep", y: 330, layer: .popover),
            entry("AXStaticText", "More actions", y: 280, layer: .popover),
        ]
        let (out, cut) = ElementOrdering.numbered(items)
        #expect(!cut)
        #expect(out.map(\.info.title) == ["Archive", "Keep", "More actions", "Archive", "Send"])
        #expect(out.map(\.info.layer) == [.popover, .popover, .popover, nil, nil])
        #expect(out.map(\.info.id) == [1, 2, 3, 4, 5])
    }

    @Test func theCapNeverCutsAnOpenMenuForControlsBehindIt() {
        var items = (0..<20).map { entry("AXButton", "Row \($0)", y: 40 + 20 * $0) }
        items.append(entry("AXMenuItem", "Rename", y: 900, layer: .menu))
        items.append(entry("AXMenuItem", "Archive", y: 920, layer: .menu))
        let (out, cut) = ElementOrdering.numbered(items, limit: 5)
        #expect(cut)
        #expect(out.prefix(2).map(\.info.title) == ["Rename", "Archive"])
    }

    @Test func disabledItemsInAMenuStillComeBeforeTheWindow() {
        let items = [entry("AXButton", "Send", y: 10), entry("AXMenuItem", "Paste", y: 50, layer: .menu, enabled: false)]
        #expect(ElementOrdering.numbered(items).0.map(\.info.title) == ["Paste", "Send"])
    }

    /// A popover, menu or sheet is walked from its own entry, not from its
    /// window. It still carries the text of the dialog it sits in, so the
    /// safety rules keep asking before "OK" in "Delete account? This cannot be undone."
    @Test func aPopoverInADialogWindowKeepsTheDialogText() {
        let app = FakeNode("AXApplication")
        let dialog = app.add(FakeNode("AXWindow", subrole: "AXDialog", title: "Delete account?"))
        dialog.add(FakeNode("AXStaticText", value: "This cannot be undone."))
        dialog.add(FakeNode("AXSecureTextField", value: "not-a-real-secret"))
        let popover = dialog.add(FakeNode("AXGroup")).add(FakeNode("AXPopover"))
        popover.add(FakeNode("AXButton", title: "OK"))

        let text = ElementContext.inheritedDialogText(popover)
        #expect(text.contains("Delete account?"))
        #expect(text.contains("This cannot be undone."))
        #expect(!text.contains("not-a-real-secret"))
    }

    @Test func textUnderAPasswordFieldIsNeverRead() {
        let dialog = FakeNode("AXSheet", title: "Sign in")
        let secure = dialog.add(FakeNode("AXSecureTextField"))
        secure.add(FakeNode("AXStaticText", value: "inner-text"))
        dialog.add(FakeNode("AXStaticText", value: "Enter the code"))
        let text = ElementContext.dialogText(of: dialog, title: "Sign in")
        #expect(text == "Sign in Enter the code")
    }

    @Test func aPopoverInAPlainWindowOrAMenuOfTheAppHasNoDialogText() {
        let app = FakeNode("AXApplication")
        let window = app.add(FakeNode("AXWindow", subrole: "AXStandardWindow", title: "Inbox"))
        window.add(FakeNode("AXStaticText", value: "Delete account? This cannot be undone."))
        let popover = window.add(FakeNode("AXPopover"))
        #expect(ElementContext.inheritedDialogText(popover) == "")
        let menu = app.add(FakeNode("AXMenuBar")).add(FakeNode("AXMenu"))
        #expect(ElementContext.inheritedDialogText(menu) == "")
    }

    @Test func aMenuInASheetTakesTheNearestDialog() {
        let app = FakeNode("AXApplication")
        let window = app.add(FakeNode("AXWindow", subrole: "AXDialog", title: "Preferences"))
        let sheet = window.add(FakeNode("AXSheet", title: "Erase disk?"))
        sheet.add(FakeNode("AXStaticText", value: "All data will be lost."))
        let menu = sheet.add(FakeNode("AXMenu"))
        let text = ElementContext.inheritedDialogText(menu)
        #expect(text.contains("Erase disk?"))
        #expect(!text.contains("Preferences"))
    }
}

/// A small accessibility tree for the context rules.
final class FakeNode: ContextNode {
    let role: String, subrole: String, title: String, label: String, value: String?
    var children: [FakeNode] = []
    weak var parent: FakeNode?

    init(_ role: String, subrole: String = "", title: String = "", label: String = "", value: String? = nil) {
        (self.role, self.subrole, self.title, self.label, self.value) = (role, subrole, title, label, value)
    }

    @discardableResult func add(_ child: FakeNode) -> FakeNode {
        child.parent = self
        children.append(child)
        return child
    }
}

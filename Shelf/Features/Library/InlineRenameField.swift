import AppKit
import SwiftUI

/// Finder-grade macOS inline text field:
/// - Automatically focuses and selects all text on appear (optional)
/// - Pressing Return commits immediately
/// - Pressing Escape cancels and reverts to the original text
/// - Clicking ANYWHERE outside the field's bounds immediately commits and lets the click pass through
/// - Losing focus (Tab / window resign) commits cleanly
struct InlineRenameField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String = ""
    var font: NSFont = .systemFont(ofSize: NSFont.systemFontSize)
    var autoFocus: Bool = true
    var selectAllOnFocus: Bool = true
    var onCommit: (String) -> Void
    var onCancel: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = CommitOnOutsideClickTextField(string: text)
        field.placeholderString = placeholder
        field.font = font
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        field.onFocusGained = { [weak coordinator = context.coordinator] in
            coordinator?.handleFocusGained()
        }
        context.coordinator.textField = field
        context.coordinator.initialText = text

        if autoFocus {
            context.coordinator.scheduleAutoFocus()
        }
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.font != font {
            nsView.font = font
        }
        if nsView.placeholderString != placeholder {
            nsView.placeholderString = placeholder
        }
        // Only sync external text changes when the user is not actively typing in this field.
        let isEditingThisField = nsView.window?.firstResponder === nsView.currentEditor()
        if !isEditingThisField && nsView.stringValue != text {
            nsView.stringValue = text
            context.coordinator.initialText = text
        }
    }

    static func dismantleNSView(_ nsView: NSTextField, coordinator: Coordinator) {
        coordinator.teardown()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: InlineRenameField
        weak var textField: NSTextField?
        var initialText: String = ""
        private var clickMonitor: Any?
        private var didFinish = false

        init(parent: InlineRenameField) {
            self.parent = parent
        }

        func scheduleAutoFocus() {
            // Delay by one runloop tick so the hosting view is attached to its NSWindow.
            DispatchQueue.main.async { [weak self] in
                guard let self, let field = self.textField, let window = field.window else { return }
                self.didFinish = false
                self.initialText = field.stringValue
                window.makeFirstResponder(field)
                if self.parent.selectAllOnFocus {
                    field.currentEditor()?.selectAll(nil)
                }
                self.installClickOutsideMonitor()
            }
        }

        func handleFocusGained() {
            didFinish = false
            if let field = textField {
                initialText = field.stringValue
            }
            installClickOutsideMonitor()
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            handleFocusGained()
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = textField else { return }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            removeClickOutsideMonitor()
            guard !didFinish else { return }
            didFinish = true
            let value = textField?.stringValue ?? parent.text
            parent.text = value
            parent.onCommit(value)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            // Respect CJK IME composition (marked text) so Return/Escape confirm or cancel IME first!
            if textView.hasMarkedText() {
                return false
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                commitAndResign()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                cancelAndResign()
                return true
            }
            return false
        }

        private func commitAndResign() {
            guard !didFinish else { return }
            didFinish = true
            removeClickOutsideMonitor()
            let value = textField?.stringValue ?? parent.text
            parent.text = value
            if let window = textField?.window, window.firstResponder === textField?.currentEditor() {
                window.makeFirstResponder(nil)
            }
            parent.onCommit(value)
        }

        private func cancelAndResign() {
            guard !didFinish else { return }
            didFinish = true
            removeClickOutsideMonitor()
            textField?.stringValue = initialText
            parent.text = initialText
            if let window = textField?.window, window.firstResponder === textField?.currentEditor() {
                window.makeFirstResponder(nil)
            }
            if let onCancel = parent.onCancel {
                onCancel()
            } else {
                parent.onCommit(initialText)
            }
        }

        private func installClickOutsideMonitor() {
            guard clickMonitor == nil else { return }
            clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, let field = self.textField, let fieldWindow = field.window else {
                    return event
                }
                // Only intercept clicks while this field is actively editing.
                guard fieldWindow.firstResponder === field.currentEditor() else {
                    self.removeClickOutsideMonitor()
                    return event
                }
                // If click is in a different window or outside this field's hit rect, commit immediately
                // and let the click proceed untouched so the user's target action runs on the first click.
                if event.window !== fieldWindow {
                    self.commitAndResign()
                    return event
                }
                let localPoint = field.convert(event.locationInWindow, from: nil)
                let paddedBounds = field.bounds.insetBy(dx: -4, dy: -4)
                if !paddedBounds.contains(localPoint) {
                    self.commitAndResign()
                }
                return event
            }
        }

        private func removeClickOutsideMonitor() {
            if let monitor = clickMonitor {
                NSEvent.removeMonitor(monitor)
                clickMonitor = nil
            }
        }

        func teardown() {
            removeClickOutsideMonitor()
        }
    }
}

private final class CommitOnOutsideClickTextField: NSTextField {
    var onFocusGained: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            onFocusGained?()
        }
        return ok
    }
}

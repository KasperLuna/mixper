import SwiftUI
import AppKit

enum WorkspaceEditKeyCommand: Equatable {
    case previousEntry
    case nextEntry
    case seekBackward
    case seekForward
    case togglePlayPause
}

enum WorkspaceHotkeys {
    static func command(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        isTextInput: Bool
    ) -> WorkspaceEditKeyCommand? {
        guard !isTextInput else { return nil }
        if modifiers.contains(.command)
            || modifiers.contains(.option)
            || modifiers.contains(.control) {
            return nil
        }
        switch keyCode {
        case 126: return .previousEntry
        case 125: return .nextEntry
        case 123: return .seekBackward
        case 124: return .seekForward
        case 49: return .togglePlayPause
        default: return nil
        }
    }
}

struct WorkspaceHotkeyMonitor: NSViewRepresentable {
    let onCommand: (WorkspaceEditKeyCommand) -> Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.view = view
        context.coordinator.install()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.parent = self
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    final class Coordinator {
        var parent: WorkspaceHotkeyMonitor
        weak var view: NSView?
        private var monitor: Any?

        init(_ parent: WorkspaceHotkeyMonitor) {
            self.parent = parent
        }

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self,
                      let window = self.view?.window,
                      event.window === window,
                      window.attachedSheet == nil else {
                    return event
                }
                let isTextInput = window.firstResponder is NSText
                guard let command = WorkspaceHotkeys.command(
                    keyCode: event.keyCode,
                    modifiers: event.modifierFlags,
                    isTextInput: isTextInput
                ) else {
                    return event
                }
                return self.parent.onCommand(command) ? nil : event
            }
        }

        func uninstall() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
    }
}

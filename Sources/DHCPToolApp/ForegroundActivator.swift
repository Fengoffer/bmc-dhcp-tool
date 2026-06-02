import AppKit
import SwiftUI

struct ForegroundActivator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            activate(view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            activate(nsView.window)
        }
    }

    private func activate(_ window: NSWindow?) {
        guard let app = NSApplication.shared as NSApplication? else { return }
        app.setActivationPolicy(.regular)
        app.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

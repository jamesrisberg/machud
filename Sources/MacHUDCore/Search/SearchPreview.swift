import AppKit
import HUDKit
import QuickLookUI

/// A non-key child keeps the bar's field editor active while Quick Look renders the selection.
@MainActor
final class SearchPreview {
    private var panel: HUDPanelWindow?
    private var view: QLPreviewView?
    var isVisible: Bool { panel?.isVisible == true }

    func show(_ url: URL, beside bar: NSWindow) {
        guard let screen = bar.screen ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame.insetBy(dx: 12, dy: 12)
        let right = bounds.maxX - bar.frame.maxX - 12
        let width = right >= 320 ? min(right, 560) : min(bounds.width, bar.frame.width)
        let height = min(480, bounds.height - 70)
        let x = right >= 320 ? bar.frame.maxX + 12 : bar.frame.midX - width / 2
        let top = bar.frame.maxY - (right >= 320 ? 0 : 58)
        let frame = CGRect(x: x, y: max(bounds.minY, top - height), width: width, height: height)
        let panel = panel ?? HUDPanelWindow(contentRect: frame, keyable: false, level: .floating)
        panel.setFrame(frame, display: true)
        if view == nil {
            let preview = QLPreviewView(frame: CGRect(origin: .zero, size: frame.size), style: .normal)
            panel.contentView = preview
            view = preview
        }
        view?.previewItem = url as NSURL
        if panel.parent == nil { bar.addChildWindow(panel, ordered: .above) }
        panel.orderFront(nil)
        self.panel = panel
    }

    func close() -> Bool {
        guard let panel else { return false }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        view?.close()
        view = nil
        self.panel = nil
        return true
    }
}

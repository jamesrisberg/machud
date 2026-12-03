import AppKit
import HUDKit

/// A non-modal native panel: it asks without activating MacHUD or blocking other controls.
/// Its safe default leaves the windows alone. Dismissed panels cannot answer a newer prompt.
@MainActor
final class DisplayReapplyPopup: DisplayReapplyPrompting {
    private var window: DisplayReapplyPanel?
    private var token: UUID?
    private var completion: ((Bool) -> Void)?
    private let show: @MainActor (NSWindow) -> Void
    private(set) var view: DisplayReapplyView?

    init(show: @escaping @MainActor (NSWindow) -> Void = { $0.orderFrontRegardless() }) { self.show = show }

    func present(_ request: DisplayLoadoutReapply.Request, completion: @escaping (Bool) -> Void) {
        dismiss()
        let token = UUID()
        self.token = token
        self.completion = completion
        let content = DisplayReapplyView(request: request)
        content.onDecision = { [weak self] yes in
            guard let self, self.token == token else { return }
            let done = self.completion
            dismiss()
            done?(yes)
        }
        let window = DisplayReapplyPanel(contentRect: CGRect(origin: .zero, size: content.fittingSize),
                                         keyable: true, level: .floating)
        window.identifier = NSUserInterfaceItemIdentifier("display-reapply")
        window.title = "MacHUD — Displays changed"
        window.isMovableByWindowBackground = true
        window.contentView = content
        window.onCancel = { [weak content] in content?.onDecision?(false) }
        window.defaultButtonCell = content.keepButton.cell as? NSButtonCell
        if let screen = NSScreen.screens.first(where: { DisplayWatcher.id(for: $0) == request.target.id }) {
            let area = screen.visibleFrame
            window.setFrameOrigin(CGPoint(x: area.midX - window.frame.width / 2,
                                          y: area.midY - window.frame.height / 2))
        } else { window.center() }
        self.window = window
        view = content
        show(window)
    }

    func dismiss() {
        token = nil
        completion = nil
        window?.orderOut(nil)
        window = nil
        view = nil
    }
}

private final class DisplayReapplyPanel: HUDPanelWindow {
    var onCancel: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

@MainActor
final class DisplayReapplyView: NSView {
    let heading = NSTextField(wrappingLabelWithString: "")
    let detail = NSTextField(wrappingLabelWithString: "")
    let keepButton = NSButton(title: "Leave Windows As They Are", target: nil, action: nil)
    let reapplyButton = NSButton(title: "Reapply Loadout", target: nil, action: nil)
    var onDecision: ((Bool) -> Void)?

    init(request: DisplayLoadoutReapply.Request) {
        super.init(frame: .zero)
        let glass = HUDGlassView(frame: .zero,
                                 style: HUDGlassView.Style(cornerRadius: 16, borderWidth: 0.5, borderAlpha: 0.3))
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        heading.stringValue = "Displays changed. Reapply “\(request.context.loadout.name)”?"
        heading.font = .systemFont(ofSize: 17, weight: .semibold)
        heading.textColor = .labelColor
        let destination = request.context.loadout.screens?.isEmpty != false ? " on \(request.target.name)" : ""
        detail.stringValue = "This will restore the saved window positions\(destination). It may open apps and restore this loadout’s dock and panel settings."
        detail.font = .systemFont(ofSize: 13)
        detail.textColor = .secondaryLabelColor
        for label in [heading, detail] { label.preferredMaxLayoutWidth = 412 }
        for (index, button) in [keepButton, reapplyButton].enumerated() {
            button.bezelStyle = .rounded
            button.target = self
            button.action = #selector(decide(_:))
            button.tag = index
        }
        keepButton.keyEquivalent = "\r"
        let buttons = NSStackView(views: [keepButton, reapplyButton])
        buttons.orientation = .horizontal
        buttons.spacing = 12
        let stack = NSStackView(views: [heading, detail, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 460),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -24),
            heading.widthAnchor.constraint(equalTo: stack.widthAnchor),
            detail.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    @objc private func decide(_ sender: NSButton) { onDecision?(sender === reapplyButton) }
}

import AppKit
import ImageIO
import SwiftUI

/// The bar's measurements, shared by the window and the snapshot.
enum SearchBarMetrics {
    static let width: CGFloat = 680
    static let fieldHeight: CGFloat = 60
    static let rowHeight: CGFloat = 48
    /// Rows shown before the list scrolls (⌘1–9 reach these).
    static let visibleRows = 9
    static let listPadding: CGFloat = 6
    static let cornerRadius: CGFloat = 20

    /// The bar's height with `rows` results: the field alone when there are none.
    static func height(rows: Int) -> CGFloat {
        guard rows > 0 else { return fieldHeight }
        return fieldHeight + 1 + CGFloat(min(rows, visibleRows)) * rowHeight + 2 * listPadding
    }

    /// The tallest the bar gets.
    static var maxHeight: CGFloat { height(rows: visibleRows) }
}

/// Row icons and image thumbnails: Finder icons cached by path, downsampled image thumbnails
/// cached by path, and SF Symbols for loadouts/symbols.
@MainActor
enum SearchIcons {
    private static let cache = NSCache<NSString, NSImage>()

    struct Resolved {
        let image: NSImage
        let isTemplate: Bool
        let isThumbnail: Bool
    }

    static func resolve(for result: SearchResult) -> Resolved {
        if let imagePath = result.imagePath, let thumb = thumbnail(at: imagePath) {
            return Resolved(image: thumb, isTemplate: false, isThumbnail: true)
        }
        switch result.kind {
        case .app, .file:
            return Resolved(image: fileIcon(at: result.id), isTemplate: false, isThumbnail: false)
        case .command:
            if let bundle = result.appBundlePath, !bundle.isEmpty {
                return Resolved(image: fileIcon(at: bundle), isTemplate: false, isThumbnail: false)
            }
            let sym = NSImage(systemSymbolName: "command", accessibilityDescription: "Command") ?? NSImage()
            return Resolved(image: sym, isTemplate: true, isThumbnail: false)
        case .loadout:
            let sym = NSImage(systemSymbolName: "rectangle.3.group", accessibilityDescription: "Loadout") ?? NSImage()
            return Resolved(image: sym, isTemplate: true, isThumbnail: false)
        case .appResult:
            if let symbol = result.symbolName, !symbol.isEmpty,
               let sym = NSImage(systemSymbolName: symbol, accessibilityDescription: result.displayKindLabel) {
                return Resolved(image: sym, isTemplate: true, isThumbnail: false)
            }
            if let bundle = result.appBundlePath, !bundle.isEmpty {
                return Resolved(image: fileIcon(at: bundle), isTemplate: false, isThumbnail: false)
            }
            let sym = NSImage(systemSymbolName: "doc.text", accessibilityDescription: result.displayKindLabel) ?? NSImage()
            return Resolved(image: sym, isTemplate: true, isThumbnail: false)
        }
    }

    static func fileIcon(at path: String) -> NSImage {
        let key = "icon:\(path)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let icon = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(icon, forKey: key)
        return icon
    }

    /// Downsampled thumbnail (max 96 px) for `HUDSearchResult.image` files, cached by path.
    static func thumbnail(at path: String) -> NSImage? {
        let key = "thumb:\(path)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 96,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(img, forKey: key)
        return img
    }
}

/// The content under the top bar: either the ranked result list, or the inline input / confirm bar.
struct SearchResultsView: View {
    @ObservedObject var model: SearchModel

    var body: some View {
        switch model.mode {
        case .search:
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        if let notice = model.searchNotice {
                            Text(notice).font(.callout).foregroundStyle(.white.opacity(0.8))
                                .padding(.horizontal, 14)
                                .frame(maxWidth: .infinity, minHeight: SearchBarMetrics.rowHeight, alignment: .leading)
                        }
                        ForEach(Array(model.results.enumerated()), id: \.element.key) { index, result in
                            SearchRowView(result: result, index: index, selected: index == model.selection,
                                          canExpand: result.kind == .file && model.canExpand(), query: model.request.text)
                                .id(result.key)
                                .contentShape(Rectangle())
                                .onTapGesture { model.run(row: index, .plain) }
                        }
                    }
                    .padding(SearchBarMetrics.listPadding)
                }
                .onChange(of: model.selection) { _, _ in
                    guard let key = model.selected?.key else { return }
                    proxy.scrollTo(key)
                }
            }
        case .input(let target, _):
            HStack(spacing: 12) {
                Text(target.appName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                if let help = target.command.help, !help.isEmpty {
                    Text(help)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text("⏎ Run   ·   ⎋ Cancel")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .confirm(let target, let input):
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Run \"\(target.command.title)\" in \(target.appName)?")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let detail = input.map({ "Argument: \($0)" }) ?? target.command.help, !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Button("Cancel (⎋)") { model.cancelInline() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white.opacity(0.12)))
                Button("Confirm (⏎)") { model.confirmNow() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.accentColor.opacity(0.85)))
            }
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct SearchRowView: View {
    let result: SearchResult
    let index: Int
    let selected: Bool
    var canExpand = false
    var query = ""

    private var highlightedSubtitle: AttributedString {
        var text = AttributedString(subtitle)
        if result.excerpt != nil, !query.isEmpty,
           let range = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) {
            text[range].foregroundColor = .white
            text[range].inlinePresentationIntent = .stronglyEmphasized
        }
        return text
    }

    /// The selected row says what its modifier keys do.
    private var subtitle: String {
        if let excerpt = result.excerpt {
            return (excerpt.page.map { "p. \($0) · " } ?? "") + excerpt.text
        }
        guard selected else { return result.subtitle }
        switch result.kind {
        case .loadout: return "⏎ Apply   ⌥⏎ Preview   ⇧⏎ Clear + Apply"
        case .file: return "⌘Y Preview   ⌘C Copy   ⌘⏎ Reveal" + (canExpand ? "   ⌘O Sift" : "") + "   ·   " + result.subtitle
        case .command:
            if result.commandTarget?.command.input != nil {
                return "\(result.subtitle)   ·   ⏎ Enter argument"
            }
            if result.commandTarget?.command.confirm == true {
                return "\(result.subtitle)   ·   ⏎ Confirm"
            }
            return result.subtitle
        case .app, .appResult: return result.subtitle
        }
    }

    var body: some View {
        let icon = SearchIcons.resolve(for: result)
        HStack(spacing: 12) {
            if icon.isThumbnail {
                Image(nsImage: icon.image)
                    .resizable()
                    .renderingMode(.original)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                Image(nsImage: icon.image)
                    .resizable()
                    .renderingMode(icon.isTemplate ? .template : .original)
                    .aspectRatio(contentMode: .fit)
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: icon.isTemplate ? 22 : 32, height: 32)
                    .frame(width: 32)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(result.title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(highlightedSubtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            if let shortcut = result.shortcutDisplay, !shortcut.isEmpty {
                Text(shortcut)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(selected ? 0.9 : 0.65))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(.white.opacity(selected ? 0.18 : 0.1))
                    )
            }
            Text(result.displayKindLabel)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.45))
            if index < 9 {
                Text("⌘\(index + 1)")
                    .font(.system(size: 12, design: .rounded))
                    .foregroundStyle(.white.opacity(selected ? 0.8 : 0.4))
                    .frame(width: 28, alignment: .trailing)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: SearchBarMetrics.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.55) : Color.clear)
        )
    }
}

/// The bar's content: leading icon, optional command title chip (in `.input` / `.confirm` mode),
/// text field on top, a hairline, and the rows or inline footer below.
final class SearchBarContentView: NSView {
    static let defaultPlaceholder = "Search apps, commands, files and loadouts"

    let field = NSTextField()
    private let leadingIcon = NSImageView()
    private let chipContainer = NSView()
    private let chipLabel = NSTextField(labelWithString: "")
    private let separator = NSView()
    private let list: NSHostingView<SearchResultsView>

    init(model: SearchModel, frame: CGRect) {
        list = NSHostingView(rootView: SearchResultsView(model: model))
        super.init(frame: frame)
        let m = SearchBarMetrics.self
        let top = frame.height - m.fieldHeight

        leadingIcon.frame = CGRect(x: 20, y: top + (m.fieldHeight - 24) / 2, width: 24, height: 24)
        leadingIcon.imageScaling = .scaleProportionallyUpOrDown
        leadingIcon.autoresizingMask = [.minYMargin]
        addSubview(leadingIcon)

        chipContainer.wantsLayer = true
        chipContainer.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.35).cgColor
        chipContainer.layer?.cornerRadius = 8
        chipContainer.autoresizingMask = [.minYMargin]
        chipContainer.isHidden = true
        chipLabel.font = .systemFont(ofSize: 14, weight: .medium)
        chipLabel.textColor = .white
        chipLabel.lineBreakMode = .byTruncatingTail
        chipContainer.addSubview(chipLabel)
        addSubview(chipContainer)

        field.frame = CGRect(x: 56, y: top + (m.fieldHeight - 32) / 2, width: frame.width - 76, height: 32)
        field.autoresizingMask = [.width, .minYMargin]
        field.font = .systemFont(ofSize: 24, weight: .light)
        field.textColor = .white
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        addSubview(field)

        separator.frame = CGRect(x: 0, y: top - 1, width: frame.width, height: 1)
        separator.autoresizingMask = [.width, .minYMargin]
        separator.wantsLayer = true
        separator.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        addSubview(separator)

        list.frame = CGRect(x: 0, y: 0, width: frame.width, height: max(0, top - 1))
        list.autoresizingMask = [.width, .height]
        addSubview(list)

        applyMode(.search, query: "", inputText: "")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func applyMode(_ mode: SearchModel.Mode, query: String, inputText: String) {
        let m = SearchBarMetrics.self
        let top = bounds.height - m.fieldHeight
        switch mode {
        case .search:
            leadingIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 20, weight: .regular))
            leadingIcon.contentTintColor = NSColor.white.withAlphaComponent(0.6)
            chipContainer.isHidden = true
            field.isHidden = false
            field.isEditable = true
            field.frame = CGRect(x: 56, y: top + (m.fieldHeight - 32) / 2, width: bounds.width - 76, height: 32)
            field.stringValue = query
            setPlaceholder(Self.defaultPlaceholder)
        case .input(let target, let placeholder):
            leadingIcon.image = SearchIcons.fileIcon(at: target.bundlePath)
            leadingIcon.contentTintColor = nil
            chipLabel.stringValue = target.command.title
            chipLabel.sizeToFit()
            let chipW = min(max(chipLabel.frame.width + 18, 60), 260)
            let chipH: CGFloat = 28
            chipContainer.frame = CGRect(x: 54, y: top + (m.fieldHeight - chipH) / 2, width: chipW, height: chipH)
            chipLabel.frame = CGRect(x: 9, y: (chipH - chipLabel.frame.height) / 2, width: chipW - 18, height: chipLabel.frame.height)
            chipContainer.isHidden = false
            let fieldX = chipContainer.frame.maxX + 10
            field.isHidden = false
            field.isEditable = true
            field.frame = CGRect(x: fieldX, y: top + (m.fieldHeight - 32) / 2, width: max(120, bounds.width - fieldX - 20), height: 32)
            field.stringValue = inputText
            setPlaceholder(placeholder ?? "Enter \(target.command.input?.arg ?? "value")")
        case .confirm(let target, _):
            leadingIcon.image = SearchIcons.fileIcon(at: target.bundlePath)
            leadingIcon.contentTintColor = nil
            chipLabel.stringValue = target.command.title
            chipLabel.sizeToFit()
            let chipW = min(max(chipLabel.frame.width + 18, 60), bounds.width - 90)
            let chipH: CGFloat = 28
            chipContainer.frame = CGRect(x: 54, y: top + (m.fieldHeight - chipH) / 2, width: chipW, height: chipH)
            chipLabel.frame = CGRect(x: 9, y: (chipH - chipLabel.frame.height) / 2, width: chipW - 18, height: chipLabel.frame.height)
            chipContainer.isHidden = false
            field.isHidden = true
            field.isEditable = false
        }
    }

    private func setPlaceholder(_ text: String) {
        field.placeholderAttributedString = NSAttributedString(
            string: text,
            attributes: [.foregroundColor: NSColor.white.withAlphaComponent(0.35),
                         .font: NSFont.systemFont(ofSize: 24, weight: .light)])
    }
}

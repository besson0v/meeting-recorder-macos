import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

@MainActor
enum MemoDocument {
    static func url(in meeting: URL) -> URL { meeting.appendingPathComponent("memo.rtfd-data") }
    static func attachments(in meeting: URL) -> URL {
        meeting.appendingPathComponent("Вложения", isDirectory: true)
    }

    static func load(in meeting: URL, legacy: String) -> NSAttributedString {
        if let data = try? Data(contentsOf: url(in: meeting)),
           let styled = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtfd],
                                               documentAttributes: nil) { return styled }
        return styledMarkdown(legacy)
    }

    static func save(_ content: NSAttributedString, in meeting: URL) throws {
        let data = try content.data(from: NSRange(location: 0, length: content.length),
                                    documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
        try data.write(to: url(in: meeting), options: .atomic)
    }

    static func styledMarkdown(_ text: String) -> NSAttributedString {
        guard !text.isEmpty else { return NSAttributedString(string: "") }
        let lines = text.components(separatedBy: .newlines)
        let document = NSMutableAttributedString()
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let header = cells(line)
            if header.count > 1, index + 1 < lines.count {
                let separator = cells(lines[index + 1])
                if separator.count == header.count,
                   separator.allSatisfy({ $0.range(of: "^:?-{3,}:?$", options: .regularExpression) != nil }) {
                    var rows = [header]
                    index += 2
                    while index < lines.count, cells(lines[index]).count > 1 {
                        rows.append(cells(lines[index]))
                        index += 1
                    }
                    appendTable(rows, to: document)
                    continue
                }
            }
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = 6
            if let title = line.firstMatch(of: #/^(#{1,6})\s+(.+)$/#) {
                let size: CGFloat = title.1.count <= 2 ? 20 : 16
                append(String(title.2), font: .boldSystemFont(ofSize: size), style: style, to: document)
            } else {
                let displayed = line.hasPrefix("- ") || line.hasPrefix("* ") ? "• " + String(line.dropFirst(2)) : line
                if displayed.hasPrefix("• ") { style.headIndent = 14 }
                append(displayed, font: .systemFont(ofSize: 13), style: style, to: document)
            }
            index += 1
        }
        return document
    }

    private static func cells(_ line: String) -> [String] {
        let stripped = line.trimmingCharacters(in: .whitespaces)
        guard stripped.hasPrefix("|"), stripped.hasSuffix("|") else { return [] }
        return stripped.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func blankTable() -> NSAttributedString {
        let document = NSMutableAttributedString()
        appendTable([["Столбец 1", "Столбец 2"], ["", ""]], to: document)
        return document
    }

    private static func appendTable(_ rows: [[String]], to document: NSMutableAttributedString) {
        let columns = rows.map(\.count).max() ?? 0
        let table = NSTextTable()
        table.numberOfColumns = columns
        table.layoutAlgorithm = .fixedLayoutAlgorithm
        table.collapsesBorders = true
        table.setValue(100, type: .percentageValueType, for: .width)
        for (row, entries) in rows.enumerated() {
            for column in 0..<columns {
                let block = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                block.setWidth(5, type: .absoluteValueType, for: .padding)
                block.setWidth(0.6, type: .absoluteValueType, for: .border)
                block.setBorderColor(.separatorColor)
                if row == 0 { block.backgroundColor = .controlBackgroundColor }
                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                append(entries.indices.contains(column) ? entries[column] : "", font: row == 0 ? .boldSystemFont(ofSize: 12) :
                       .systemFont(ofSize: 12), style: style, to: document)
            }
        }
        append("", font: .systemFont(ofSize: 10), style: .default, to: document)
    }

    private static func append(_ value: String, font: NSFont, style: NSParagraphStyle, to document: NSMutableAttributedString) {
        var rest = value[...]
        let defaults: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: style, .foregroundColor: NSColor.labelColor]
        while let bold = rest.firstMatch(of: #/\*\*([^*]+)\*\*/#) {
            document.append(NSAttributedString(string: String(rest[..<bold.range.lowerBound]), attributes: defaults))
            var emphasis = defaults
            emphasis[.font] = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
            document.append(NSAttributedString(string: String(bold.1), attributes: emphasis))
            rest = rest[bold.range.upperBound...]
        }
        document.append(NSAttributedString(string: String(rest) + "\n", attributes: defaults))
    }

    static func widestTable(in content: NSAttributedString) -> Int {
        var count = 0
        content.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: content.length)) { style, _, _ in
            for block in (style as? NSParagraphStyle)?.textBlocks ?? [] {
                if let cell = block as? NSTextTableBlock { count = max(count, cell.table.numberOfColumns) }
            }
        }
        return count
    }

    static func exportPDF(_ content: NSAttributedString, to destination: URL) throws {
        let count = widestTable(in: content)
        let width: CGFloat = count >= 5 ? 752 : 515
        let paper = count >= 5 ? NSSize(width: 842, height: 595) : NSSize(width: 595, height: 842)
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 760))
        view.textContainer?.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = true
        let printContent = NSMutableAttributedString(attributedString: content)
        if printContent.length > 0 {
            printContent.addAttribute(.foregroundColor, value: NSColor.black, range: NSRange(location: 0, length: printContent.length))
        }
        view.textStorage?.setAttributedString(printContent)
        view.layoutManager?.ensureLayout(for: view.textContainer!)
        let used = view.layoutManager?.usedRect(for: view.textContainer!).height ?? 0
        view.setFrameSize(NSSize(width: width, height: max(used + 16, 50)))
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: staging) }
        let info = NSPrintInfo()
        info.paperSize = paper
        info.leftMargin = 36
        info.rightMargin = 36
        info.topMargin = 40
        info.bottomMargin = 40
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isVerticallyCentered = false
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = staging
        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        guard operation.run(), FileManager.default.fileExists(atPath: staging.path),
              rename(staging.path, destination.path) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}

@MainActor
final class MemoTextView: NSTextView {
    private var snapshot: MemoHTMLSnapshot?

    func pasteVisual(onFailure: @escaping @MainActor () -> Void) {
        let board = NSPasteboard.general
        if let image = NSImage(pasteboard: board) {
            insertImage(image)
            return
        }
        guard snapshot == nil, let html = board.string(forType: .html), !html.isEmpty else {
            onFailure()
            return
        }
        let original = attributedString().copy() as? NSAttributedString
        let range = selectedRange()
        snapshot = MemoHTMLSnapshot(html: html) { [weak self] image in
            guard let self else { return }
            self.snapshot = nil
            guard self.isEditable, self.attributedString() == original,
                  let image else { onFailure(); return }
            self.insertImage(image, at: range)
        }
    }

    override func paste(_ sender: Any?) {
        let board = NSPasteboard.general
        if board.availableType(from: [.rtfd, .rtf, .html]) == nil,
           let value = board.string(forType: .string),
           value.contains("\n|") || value.hasPrefix("## ") {
            insertText(MemoDocument.styledMarkdown(value), replacementRange: selectedRange())
        } else if board.availableType(from: [.rtfd, .rtf, .html, .string]) == nil,
                  let image = NSImage(pasteboard: board) {
            insertImage(image)
        } else {
            super.paste(sender)
        }
    }

    private func insertImage(_ image: NSImage, at range: NSRange? = nil) {
        let wrapper = image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
            .map(FileWrapper.init(regularFileWithContents:))
        wrapper?.preferredFilename = "\(UUID().uuidString).png"
        let attachment = NSTextAttachment(fileWrapper: wrapper)
        if wrapper == nil { attachment.image = image }
        let width = min(image.size.width, max(420, bounds.width - 32))
        if image.size.width > 0 {
            attachment.bounds = NSRect(x: 0, y: 0, width: width, height: width * image.size.height / image.size.width)
        }
        insertText(NSAttributedString(attachment: attachment), replacementRange: range ?? selectedRange())
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if isEditable, let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL],
           let imageURL = urls.first, let image = NSImage(contentsOf: imageURL) {
            insertImage(image)
            return true
        }
        return super.performDragOperation(sender)
    }

    override func mouseDown(with event: NSEvent) {
        if !isEditable, let manager = layoutManager, let container = textContainer, let storage = textStorage {
            let point = convert(event.locationInWindow, from: nil)
            let origin = textContainerOrigin
            let index = manager.characterIndex(for: NSPoint(x: point.x - origin.x, y: point.y - origin.y),
                                               in: container, fractionOfDistanceBetweenInsertionPoints: nil)
            if index < storage.length,
               let attachment = storage.attribute(.attachment, at: index, effectiveRange: nil) as? NSTextAttachment,
               let image = attachment.image ?? attachment.fileWrapper?.regularFileContents.flatMap(NSImage.init(data:)) {
                let alert = NSAlert()
                alert.messageText = "Изображение"
                let imageView = NSImageView(image: image)
                imageView.imageScaling = .scaleProportionallyUpOrDown
                imageView.frame = NSRect(x: 0, y: 0, width: min(image.size.width, 900), height: min(image.size.height, 650))
                alert.accessoryView = imageView
                alert.addButton(withTitle: "Закрыть")
                alert.runModal()
                return
            }
        }
        super.mouseDown(with: event)
    }
}

@MainActor
private final class MemoHTMLSnapshot: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private var completion: (@MainActor (NSImage?) -> Void)?

    init(html: String, completion: @escaping @MainActor (NSImage?) -> Void) {
        self.completion = completion
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 960, height: 800), configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.loadHTMLString("""
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:">
        <style>body{background:white;color:#181818;font:16px system-ui;margin:16px}img{max-width:100%}</style>
        """ + html, baseURL: nil)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(12))
            self?.finish(nil)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.request.url?.scheme == "about" ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript("Math.ceil(document.documentElement.scrollHeight)") { [weak self] value, _ in
            guard let self, let height = value as? CGFloat, height <= 2400 else { self?.finish(nil); return }
            self.webView.setFrameSize(NSSize(width: 960, height: height))
            let options = WKSnapshotConfiguration()
            options.rect = self.webView.bounds
            self.webView.takeSnapshot(with: options) { [weak self] image, _ in self?.finish(image) }
        }
    }

    private func finish(_ image: NSImage?) {
        let callback = completion
        completion = nil
        callback?(image)
    }
}

@MainActor
final class MemoEditorControls: ObservableObject {
    weak var view: MemoTextView?

    func bold() {
        guard let view else { return }
        let location = view.selectedRange()
        guard let storage = view.textStorage else { return }
        let existing = location.length > 0 ? storage.attribute(.font, at: location.location, effectiveRange: nil) as? NSFont :
            view.typingAttributes[.font] as? NSFont
        let font = existing ?? .systemFont(ofSize: 13)
        let manager = NSFontManager.shared
        let next = manager.traits(of: font).contains(.boldFontMask)
            ? manager.convert(font, toNotHaveTrait: .boldFontMask)
            : manager.convert(font, toHaveTrait: .boldFontMask)
        if location.length > 0 { storage.addAttribute(.font, value: next, range: location); view.didChangeText() }
        else { view.typingAttributes[.font] = next }
        view.window?.makeFirstResponder(view)
    }

    func heading() {
        guard let view, let storage = view.textStorage else { return }
        let range = (view.string as NSString).paragraphRange(for: view.selectedRange())
        if range.length > 0 {
            storage.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 18), range: range)
            view.didChangeText()
        } else {
            view.typingAttributes[.font] = NSFont.boldSystemFont(ofSize: 18)
        }
        view.window?.makeFirstResponder(view)
    }

    func bullet() { insert(NSAttributedString(string: "• ")) }

    func table() { insert(MemoDocument.blankTable()) }

    func pasteVisual(onFailure: @escaping @MainActor () -> Void) { view?.pasteVisual(onFailure: onFailure) }

    private func insert(_ value: NSAttributedString) {
        guard let view else { return }
        view.insertText(value, replacementRange: view.selectedRange())
        view.window?.makeFirstResponder(view)
    }
}

struct MemoSurface: NSViewRepresentable {
    let content: NSAttributedString
    let editing: Bool
    let highlight: NSRange?
    let update: (NSAttributedString) -> Void
    let controls: MemoEditorControls

    func makeCoordinator() -> Coordinator { Coordinator(update: update) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let view = MemoTextView()
        view.isRichText = true
        view.importsGraphics = true
        view.isSelectable = true
        view.allowsUndo = true
        view.drawsBackground = false
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 6, height: 8)
        view.delegate = context.coordinator
        view.registerForDraggedTypes([.fileURL, .tiff, .png])
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? MemoTextView else { return }
        context.coordinator.update = update
        controls.view = view
        view.isEditable = editing
        let columnCount = MemoDocument.widestTable(in: content)
        let width = max(scroll.contentSize.width, CGFloat(columnCount) * 115)
        scroll.hasHorizontalScroller = width > scroll.contentSize.width + 1
        view.autoresizingMask = scroll.hasHorizontalScroller ? [] : [.width]
        if width > 0, abs(view.frame.width - width) > 1 {
            view.setFrameSize(NSSize(width: width, height: max(view.frame.height, scroll.contentSize.height)))
        }
        if view.attributedString() != content { view.textStorage?.setAttributedString(content) }
        if !editing, let highlight, NSMaxRange(highlight) <= view.string.utf16.count,
           context.coordinator.highlight != highlight {
            view.setSelectedRange(highlight)
            view.scrollRangeToVisible(highlight)
        }
        context.coordinator.highlight = highlight
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var update: (NSAttributedString) -> Void
        var highlight: NSRange?
        init(update: @escaping (NSAttributedString) -> Void) { self.update = update }
        func textDidChange(_ notification: Notification) {
            if let text = notification.object as? NSTextView { update(NSAttributedString(attributedString: text.attributedString())) }
        }
    }
}

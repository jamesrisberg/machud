import AppKit
import CoreText
import PDFKit

// Generate only inside a fresh directory. The parent owns cleanup.
let folder = URL(filePath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
let text = "Copperpine café dispatch, ref ZXQ-7293"
for ext in ["txt", "md"] {
    try text.write(to: folder.appendingPathComponent("Letter." + ext), atomically: true, encoding: .utf8)
}
for ext in ["rtf", "docx"] {
    let type: NSAttributedString.DocumentType = ext == "rtf" ? .rtf : .officeOpenXML
    let body = NSAttributedString(string: text)
    let data = try body.data(from: NSRange(location: 0, length: body.length), documentAttributes: [.documentType: type])
    try data.write(to: folder.appendingPathComponent("Notice." + ext))
}
func pdf(_ name: String, _ lines: [String], scanned: Bool = false) {
    var box = CGRect(x: 0, y: 0, width: 450, height: 600)
    let output = folder.appendingPathComponent(name + ".pdf")
    let context = CGContext(output as CFURL, mediaBox: &box, nil)!
    for line in lines {
        context.beginPDFPage(nil)
        let attributed = NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 18)])
        if scanned {
            let image = NSImage(size: box.size)
            image.lockFocus()
            NSColor.white.setFill()
            NSRect(origin: .zero, size: box.size).fill()
            attributed.draw(at: NSPoint(x: 40, y: 400))
            image.unlockFocus()
            context.draw(image.cgImage(forProposedRect: nil, context: nil, hints: nil)!, in: box)
        } else {
            context.textPosition = CGPoint(x: 40, y: 400)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
        }
        context.endPDFPage()
    }
    context.closePDF()
}
pdf("April", ["Cover", "Second sheet", "Copperpine receipt INV-4815 paid"])
pdf("May", ["Copperpine receipt INV-4816 paid"])
pdf("Scan", ["Copperpine receipt INV-4817 paid"], scanned: true)

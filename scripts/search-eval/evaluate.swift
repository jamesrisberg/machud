import AppKit
import Darwin
import NaturalLanguage
import Vision

// Offline comparison. The same extracted text and OCR feed both rankers.
// Use only the installed sentence embedding. No asset requests or user folders.
struct Fixture {
    let split: String
    let text: String
    let query: String
    let id: Int
    var identifier: String { "INV-\(4800 + id)" }
    var screenshot: Bool { id % 2 == 1 }
    var filename: String { String(format: "item-%03d.", id) + (screenshot ? "png" : "txt") }
}

let file = URL(filePath: #filePath).deletingLastPathComponent().appendingPathComponent("fixtures.tsv")
let fixtures = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").enumerated().map { i, line in
    let fields = line.split(separator: "\t").map(String.init)
    return Fixture(split: fields[0], text: fields[1], query: fields[2], id: i)
}
guard let model = NLEmbedding.sentenceEmbedding(for: .english) else { fatalError("English sentence model unavailable") }
let args = CommandLine.arguments
guard args.count == 1 || (args.count == 3 && args[1] == "--export") else {
    fatalError("Usage: evaluate [--export NEW_DIRECTORY]")
}
let export = args.count == 3 ? URL(filePath: args[2]).standardizedFileURL : nil
let corpus = export?.appendingPathComponent("corpus")
if let export, let corpus {
    try FileManager.default.createDirectory(at: export, withIntermediateDirectories: false)
    try FileManager.default.createDirectory(at: corpus, withIntermediateDirectories: false)
    // Keep labels outside the searchable directory. Empty targets need separate false-positive scoring.
    for split in ["tune", "test", "identifiers", "absent"] {
        let rows = fixtures.filter { $0.split == (split == "identifiers" ? "test" : split) }
        let queries: [[String: Any]] = rows.map { fixture in
            ["q": split == "identifiers" ? fixture.identifier : fixture.query,
             "expect": split == "absent" ? [] : [fixture.filename],
             "tag": split == "absent" ? "absent" : fixture.screenshot ? "screenshot" : "text"]
        }
        let data = try JSONSerialization.data(withJSONObject: ["base": corpus.path, "queries": queries],
                                              options: [.prettyPrinted, .sortedKeys])
        try data.write(to: export.appendingPathComponent(split + ".json"))
    }
}
print("OS", ProcessInfo.processInfo.operatingSystemVersionString, "sentence model revision", model.revision,
      "dimensions", model.dimension, "OCR revision", VNRecognizeTextRequest.defaultRevision)
let started = Date()
func ocr(_ text: String, to url: URL?) throws -> String {
    // A window-backed drawing context inherits the current display's profile and scale.
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let bitmap = CGContext(data: nil, width: 3100, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        fatalError("Fixture bitmap creation failed")
    }
    bitmap.scaleBy(x: 2, y: 2)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: 1550, height: 150).fill()
    (text as NSString).draw(at: NSPoint(x: 32, y: 55), withAttributes: [.font: NSFont.systemFont(ofSize: 30),
                                                                        .foregroundColor: NSColor.black])
    NSGraphicsContext.restoreGraphicsState()
    guard let pixels = bitmap.makeImage() else { fatalError("Fixture drawing failed") }
    if let url {
        guard let png = NSBitmapImageRep(cgImage: pixels).representation(using: .png, properties: [:]) else {
            fatalError("PNG encoding failed")
        }
        try png.write(to: url)
        // DigUp uses the macOS screenshot marker to select OCR for neutral filenames.
        // Keep the bytes and names identical to an ordinary PNG control.
        let marker = try PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0)
        let result = marker.withUnsafeBytes { bytes in
            setxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", bytes.baseAddress, bytes.count, 0, 0)
        }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .fast
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: pixels).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
}
func terms(_ text: String) -> Set<String> {
    Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
}
func vector(_ text: String) -> [Double] {
    guard let values = model.vector(for: text) else { fatalError("Missing sentence embedding") }
    let length = max(1e-10, sqrt(values.reduce(0) { $0 + $1 * $1 }))
    return values.map { $0 / length }
}
struct Document {
    let id: Int
    let text: String
    let words: Set<String>
    let embedding: [Double]
}
let docs = try fixtures.filter { $0.split != "absent" }.map { row in
    try autoreleasepool { () throws -> Document in
        let source = row.text + "  " + row.identifier
        let output = corpus?.appendingPathComponent(row.filename)
        if !row.screenshot, let output { try Data(source.utf8).write(to: output) }
        let text = row.screenshot ? try ocr(source, to: output) : source
        return Document(id: row.id, text: text, words: terms(text), embedding: vector(text))
    }
}
print("Documents", docs.count, "empty OCR", docs.filter { $0.text.isEmpty }.count, "index seconds", -started.timeIntervalSinceNow)
let threshold = 0.55
precondition(docs.count == 60 && !docs.contains { $0.text.isEmpty }, "Missing fixture or OCR text")
var times: [Double] = []
func rank(_ query: String, hybrid: Bool) -> [Int] {
    let start = Date()
    let words = terms(query)
    let q = hybrid ? vector(query) : []
    var scored: [(Int, Double)] = []
    for doc in docs {
        let coverage = Double(words.intersection(doc.words).count) / Double(max(words.count, 1))
        let similarity = zip(q, doc.embedding).reduce(0.0) { $0 + $1.0 * $1.1 }
        let literal = doc.text.localizedCaseInsensitiveContains(query)
        if literal || coverage >= 0.5 || similarity >= threshold {
            scored.append((doc.id, (literal ? 10 : 0) + coverage + max(0, similarity)))
        }
    }
    scored.sort { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
    if hybrid { times.append(-start.timeIntervalSinceNow * 1000) }
    return scored.map { $0.0 }
}
for hybrid in [false, true] {
    for group in ["tune", "test", "absent", "identifiers"] {
        let rows = fixtures.filter { $0.split == (group == "identifiers" ? "test" : group) }
        var top = 0, five = 0, any = 0, screen = 0
        var reciprocal = 0.0
        for row in rows {
            let result = rank(group == "identifiers" ? row.identifier : row.query, hybrid: hybrid)
            if !result.isEmpty { any += 1 }
            if let i = result.firstIndex(of: row.id) {
                reciprocal += 1 / Double(i + 1)
                if i == 0 { top += 1 }
                if i < 5 { five += 1; if row.screenshot { screen += 1 } }
            }
        }
        print(hybrid ? "hybrid" : "keyword", group, "n", rows.count, "top1", top, "top5", five,
              "screenshot5", screen, "any", any, "MRR", reciprocal / Double(rows.count))
    }
}
times.sort()
print("Hybrid query ms p50", times[times.count/2], "p95", times[times.count*95/100])

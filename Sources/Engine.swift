import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

// MARK: - Model

/// One opened file. PDFKit objects in here are only touched on `PDFEngine.queue`.
final class SourceFile: Identifiable {
    let id = UUID()
    let name: String
    let url: URL?
    let colorIndex: Int
    /// Always unencrypted. Used only for viewing; saving starts again from `data`.
    let document: PDFDocument
    let data: Data

    init(name: String, url: URL?, colorIndex: Int, data: Data) throws {
        self.name = name
        self.url = url
        self.colorIndex = colorIndex
        self.data = data
        document = try PDFEngine.open(data)
        if document.isLocked { throw PDFEngineError.stillLocked }
    }

    /// True if the file seems to carry digital signatures, which saving a rewritten copy would lose.
    var looksSigned: Bool { data.range(of: Data("/ByteRange".utf8)) != nil }
}

extension Array where Element == PageItem {
    /// The original bytes if these pages are exactly one whole, unchanged file. Digitally signing
    /// those bytes keeps any signatures already in the file.
    var untouchedData: Data? {
        guard let source = first?.source, count == source.document.pageCount,
              enumerated().allSatisfy({ i, p in
                  p.source.id == source.id && p.sourceIndex == i && p.extraRotation % 360 == 0 && p.markups.isEmpty
              }) else { return nil }
        return source.data
    }

    /// True if saving these pages would drop digital signatures.
    var losesSignatures: Bool { untouchedData == nil && contains { $0.source.looksSigned } }
}

struct RGB: Hashable {
    var r, g, b: CGFloat
    static let black = RGB(r: 0, g: 0, b: 0)
    static let blue = RGB(r: 0.05, g: 0.25, b: 0.75)
    static let red = RGB(r: 0.82, g: 0.1, b: 0.12)
    static let green = RGB(r: 0.05, g: 0.5, b: 0.25)
    static let yellow = RGB(r: 1, g: 0.85, b: 0)
    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
}

/// Something the user put on a page. All geometry is in unrotated PDF page coordinates,
/// so it stays attached to the content if the page is rotated later.
struct Markup: Identifiable, Hashable {
    enum Kind: Hashable { case text, highlight, ink, signature, redact, erase }

    var id = UUID()
    var kind: Kind
    var rect: CGRect
    var points: [CGPoint] = []
    var text = ""
    var size: CGFloat = 14      // font size or pen width
    var color: RGB = .black
    var rotation = 0            // page rotation when text or a signature was added, so it reads upright
    var signature: SignatureImage?

    /// Redact/erase must destroy what is underneath rather than sit on top of it.
    var destroysContent: Bool { kind == .redact || kind == .erase }

    var paintBounds: CGRect {
        kind == .ink ? rect.insetBy(dx: -size, dy: -size) : rect.insetBy(dx: -1, dy: -1)
    }

    static func attributes(size: CGFloat, color: RGB) -> [NSAttributedString.Key: Any] {
        [.font: NSFont(name: "Helvetica", size: size) ?? .systemFont(ofSize: size),
         .foregroundColor: color.nsColor]
    }

    static func textSize(_ text: String, size: CGFloat) -> CGSize {
        let s = NSAttributedString(string: text.isEmpty ? " " : text,
                                   attributes: attributes(size: size, color: .black)).size()
        return CGSize(width: ceil(s.width) + 2, height: ceil(s.height))
    }

    mutating func move(dx: CGFloat, dy: CGFloat) {
        rect = rect.offsetBy(dx: dx, dy: dy)
        points = points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
    }

    /// Draws into a context whose coordinate system is PDF page space.
    func draw(in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        switch kind {
        case .redact, .erase:
            ctx.setFillColor(kind == .redact ? .black : .white)
            ctx.fill(rect)
        case .highlight:
            ctx.setFillColor(color.nsColor.withAlphaComponent(0.38).cgColor)
            ctx.fill(rect)
        case .ink:
            guard let first = points.first else { return }
            ctx.setStrokeColor(color.nsColor.cgColor)
            ctx.setLineWidth(size)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.move(to: first)
            if points.count == 1 { ctx.addLine(to: first) }
            for i in points.indices.dropFirst() {
                let mid = CGPoint(x: (points[i - 1].x + points[i].x) / 2,
                                  y: (points[i - 1].y + points[i].y) / 2)
                ctx.addQuadCurve(to: mid, control: points[i - 1])
            }
            ctx.addLine(to: points[points.count - 1])
            ctx.strokePath()
        case .signature:
            guard let image = signature?.image else { return }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: enterUprightBox(ctx))
        case .text:
            let box = enterUprightBox(ctx)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSAttributedString(string: text, attributes: Self.attributes(size: size, color: color))
                .draw(with: CGRect(x: box.minX, y: box.minY, width: box.width + 50, height: box.height),
                      options: [.usesLineFragmentOrigin])
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// Turns the context so content reads upright, and returns `rect` in those coordinates.
    private func enterUprightBox(_ ctx: CGContext) -> CGRect {
        let size = rotation % 180 == 0 ? rect.size : CGSize(width: rect.height, height: rect.width)
        ctx.translateBy(x: rect.midX, y: rect.midY)
        ctx.rotate(by: CGFloat(rotation) * .pi / 180)
        return CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
    }

    static func drawAll(_ markups: [Markup], in ctx: CGContext) {
        for m in markups where m.destroysContent { m.draw(in: ctx) }
        for m in markups where !m.destroysContent { m.draw(in: ctx) }
    }
}

/// A page in the workspace. A plain value, so undo is just restoring an earlier array.
struct PageItem: Identifiable {
    var id = UUID()
    let source: SourceFile
    let sourceIndex: Int
    let crop: CGRect
    let baseRotation: Int
    var extraRotation = 0
    var markups: [Markup] = []

    var rotation: Int { (((baseRotation + extraRotation) % 360) + 360) % 360 }

    var displaySize: CGSize {
        rotation % 180 == 0 ? crop.size : CGSize(width: crop.height, height: crop.width)
    }

    /// Page space -> upright display space (origin bottom-left, 1 unit = 1 pt).
    var pageToDisplay: CGAffineTransform {
        let c = crop
        switch rotation {
        case 90:  return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: -c.minY, ty: c.maxX)
        case 180: return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: c.maxX, ty: c.maxY)
        case 270: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: c.maxY, ty: -c.minX)
        default:  return CGAffineTransform(translationX: -c.minX, y: -c.minY)
        }
    }
}

// MARK: - Engine

enum PDFEngineError: LocalizedError {
    case unreadable, wrongPassword, stillLocked, writeFailed, nothingToSave, passwordCharacters
    var errorDescription: String? {
        switch self {
        case .unreadable: return "This file couldn’t be read. It may be damaged or not a PDF."
        case .wrongPassword: return "That password doesn’t open this file."
        case .stillLocked: return "This file is still locked."
        case .writeFailed: return "The PDF couldn’t be created."
        case .passwordCharacters: return "Use only plain English letters, numbers and symbols in the password. macOS can’t reliably protect PDFs with other characters."
        case .nothingToSave: return "There are no pages to save."
        }
    }
}

/// Carries a markup into the saved PDF as a real annotation with its own appearance.
private final class MarkupAnnotation: PDFAnnotation {
    private var markup: Markup?
    convenience init(markup: Markup) {
        self.init(bounds: markup.paintBounds, forType: .stamp, withProperties: nil)
        self.markup = markup
        shouldPrint = true
        userName = ""   // PDFKit otherwise writes the Mac user's full name into the file
    }
    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard let markup else { return }
        // While saving, PDFKit clips to the annotation but measures from the page's corner,
        // whereas our geometry is absolute. Line the two up for pages that don't start at (0, 0).
        let clip = context.boundingBoxOfClipPath, want = markup.paintBounds
        context.saveGState()
        if abs(clip.width - want.width) < 1, abs(clip.height - want.height) < 1 {
            context.translateBy(x: clip.minX - want.minX, y: clip.minY - want.minY)
        }
        markup.draw(in: context)
        context.restoreGState()
    }
}

enum PDFEngine {
    /// PDFKit documents aren't safe to use from several threads, so all work goes through here.
    static let queue = DispatchQueue(label: "pdfdesk.engine", qos: .userInitiated)

    static func run<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in
            queue.async { c.resume(with: Result { try work() }) }
        }
    }

    // MARK: Opening

    static func open(_ data: Data) throws -> PDFDocument {
        guard let doc = PDFDocument(data: data) else { throw PDFEngineError.unreadable }
        return doc
    }

    static func isImage(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
    }

    /// Turns a photo or scan into a single page no larger than A4.
    static func documentFromImage(_ data: Data) throws -> PDFDocument {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 3000]
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
        else { throw PDFEngineError.unreadable }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let scale = min(1, 842 / max(w, h), 595 / min(w, h))
        return try imagePage(image, box: CGRect(x: 0, y: 0, width: w * scale, height: h * scale))
    }

    static func pages(of file: SourceFile) -> [PageItem] {
        (0..<file.document.pageCount).compactMap { i in
            guard let p = file.document.page(at: i) else { return nil }
            return PageItem(source: file, sourceIndex: i, crop: p.bounds(for: .cropBox),
                            baseRotation: ((p.rotation % 360) + 360) % 360)
        }
    }

    // MARK: Unlocking

    static func unlock(_ data: Data, password: String) throws -> Data {
        let doc = try open(data)
        if doc.isLocked {
            guard doc.unlock(withPassword: password), !doc.isLocked else {
                throw PDFEngineError.wrongPassword
            }
        }
        return try assemble(pages(of: doc).map { Part(document: doc, index: $0.index, item: nil) }, password: nil)
    }

    private static func pages(of doc: PDFDocument) -> [(index: Int, page: PDFPage)] {
        (0..<doc.pageCount).compactMap { i in doc.page(at: i).map { (i, $0) } }
    }

    // MARK: Building the output

    private struct Key: Hashable { let file: ObjectIdentifier; let index: Int }
    private struct Part {
        let document: PDFDocument
        let index: Int
        let item: PageItem?
        var flattens: Bool { item?.markups.contains(where: \.destroysContent) ?? false }
        var key: Key { Key(file: ObjectIdentifier(document), index: index) }
    }

    static func build(_ items: [PageItem], password: String?) throws -> Data {
        // A copied PDFPage can still share annotations with its original, so every save
        // works on freshly parsed documents and the ones on screen are never modified.
        var fresh: [UUID: PDFDocument] = [:]
        let parts = try items.map { item -> Part in
            let doc = try fresh[item.source.id] ?? open(item.source.data)
            fresh[item.source.id] = doc
            return Part(document: doc, index: item.sourceIndex, item: item)
        }
        return try assemble(parts, password: password)
    }

    private static func assemble(_ parts: [Part], password: String?) throws -> Data {
        if let password, password.unicodeScalars.contains(where: { !(32...126).contains($0.value) }) {
            throw PDFEngineError.passwordCharacters
        }
        guard !parts.isEmpty else { throw PDFEngineError.nothingToSave }
        let out = PDFDocument()
        var firstCopy: [Key: PDFPage] = [:]

        // Read link targets before anything is copied or changed.
        var links: [[(bounds: CGRect, target: Key, point: CGPoint)]] = []
        for part in parts {
            let annotations = part.document.page(at: part.index)?.annotations ?? []
            links.append(annotations.compactMap { a in
                guard a.type == "Link", let d = destination(of: a), let page = d.page else { return nil }
                return (a.bounds, Key(file: ObjectIdentifier(part.document), index: part.document.index(for: page)), d.point)
            })
        }

        // Before macOS 27, a copied page goes blank if the document it came from is gone, so keep
        // the temporary ones until the file is written.
        var temporary: [PDFDocument] = []
        for part in parts {
            guard let page = try outputPage(part, keeping: &temporary) else { throw PDFEngineError.writeFailed }
            out.insert(page, at: out.pageCount)
            if firstCopy[part.key] == nil { firstCopy[part.key] = page }
        }

        // Copied internal links point at the wrong place; replace them with correct ones.
        for (i, part) in parts.enumerated() where !part.flattens {
            guard let page = out.page(at: i) else { continue }
            for a in page.annotations where a.type == "Link" && destination(of: a) != nil {
                page.removeAnnotation(a)
            }
            for link in links[i] {
                guard let target = firstCopy[link.target] else { continue }
                let a = PDFAnnotation(bounds: link.bounds, forType: .link, withProperties: nil)
                a.action = PDFActionGoTo(destination: PDFDestination(page: target, at: link.point))
                a.userName = ""
                page.addAnnotation(a)
            }
        }

        // Rebuild bookmarks, keeping only those whose page is included.
        var files: [PDFDocument] = []
        for part in parts where !files.contains(where: { $0 === part.document }) { files.append(part.document) }
        let root = PDFOutline()
        for file in files {
            guard let old = file.outlineRoot else { continue }
            copyOutline(from: old, to: root, file: file, map: firstCopy)
        }
        if root.numberOfChildren > 0 { out.outlineRoot = root }
        if files.count == 1, let attrs = files[0].documentAttributes { out.documentAttributes = attrs }

        var options: [PDFDocumentWriteOption: Any] = [:]
        if let password, !password.isEmpty {
            options[.userPasswordOption] = password
            options[.ownerPasswordOption] = password
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let written = withExtendedLifetime((parts, temporary)) { out.write(to: tmp, withOptions: options) }
        guard written else { throw PDFEngineError.writeFailed }
        let data = try Data(contentsOf: tmp)

        // Never hand back something we can't reopen with the expected protection and page count.
        guard let check = PDFDocument(data: data) else { throw PDFEngineError.writeFailed }
        if let password, !password.isEmpty {
            guard check.isLocked, check.unlock(withPassword: password) else { throw PDFEngineError.writeFailed }
        } else if check.isEncrypted { throw PDFEngineError.writeFailed }
        guard check.pageCount == parts.count else { throw PDFEngineError.writeFailed }
        return data
    }

    private static func outputPage(_ part: Part, keeping temporary: inout [PDFDocument]) throws -> PDFPage? {
        guard let original = part.document.page(at: part.index) else { return nil }
        guard let item = part.item else { return original.copy() as? PDFPage }
        var source = original
        if part.flattens {
            let doc = try flattened(original, item)
            temporary.append(doc)
            guard let picture = doc.page(at: 0) else { return nil }
            source = picture
        }
        guard let page = source.copy() as? PDFPage else { return nil }
        page.rotation = item.rotation
        for m in item.markups where !m.destroysContent {
            page.addAnnotation(MarkupAnnotation(markup: m))
        }
        return page
    }

    /// Replaces the page with a picture of itself with the covered areas painted out,
    /// so the text underneath no longer exists in the file.
    private static func flattened(_ original: PDFPage, _ item: PageItem) throws -> PDFDocument {
        let scale = min(200.0 / 72.0, 5000 / max(item.crop.width, item.crop.height))
        guard let copy = original.copy() as? PDFPage,
              let ctx = bitmap(CGSize(width: item.crop.width * scale, height: item.crop.height * scale))
        else { throw PDFEngineError.writeFailed }
        copy.rotation = 0
        ctx.scaleBy(x: scale, y: scale)
        ctx.saveGState()
        copy.draw(with: .cropBox, to: ctx)
        ctx.restoreGState()
        ctx.translateBy(x: -item.crop.minX, y: -item.crop.minY)
        for m in item.markups where m.destroysContent { m.draw(in: ctx) }
        guard let image = ctx.makeImage() else { throw PDFEngineError.writeFailed }
        return try imagePage(image, box: item.crop)
    }

    private static func destination(of a: PDFAnnotation) -> PDFDestination? {
        (a.action as? PDFActionGoTo)?.destination ?? (a.action == nil ? a.destination : nil)
    }

    private static func copyOutline(from old: PDFOutline, to new: PDFOutline, file: PDFDocument, map: [Key: PDFPage]) {
        for i in 0..<old.numberOfChildren {
            guard let child = old.child(at: i) else { continue }
            let entry = PDFOutline()
            entry.label = child.label
            let dest = child.destination ?? (child.action as? PDFActionGoTo)?.destination
            var keep = false
            if let dest, let target = dest.page,
               let page = map[Key(file: ObjectIdentifier(file), index: file.index(for: target))] {
                entry.destination = PDFDestination(page: page, at: dest.point)
                keep = true
            }
            copyOutline(from: child, to: entry, file: file, map: map)
            if keep || entry.numberOfChildren > 0 {
                entry.isOpen = child.isOpen
                new.insertChild(entry, at: new.numberOfChildren)
            }
        }
    }

    // MARK: Drawing

    /// Renders the page as displayed. `maxSide` is in pixels.
    static func render(_ item: PageItem, maxSide: CGFloat, includeMarkups: Bool = true) -> CGImage? {
        let size = item.displaySize
        let scale = maxSide / max(size.width, size.height, 1)
        guard let page = item.source.document.page(at: item.sourceIndex)?.copy() as? PDFPage,
              let ctx = bitmap(CGSize(width: size.width * scale, height: size.height * scale)) else { return nil }
        page.rotation = item.rotation
        ctx.scaleBy(x: scale, y: scale)
        ctx.saveGState()
        page.draw(with: .cropBox, to: ctx)
        ctx.restoreGState()
        if includeMarkups {
            ctx.concatenate(item.pageToDisplay)
            Markup.drawAll(item.markups, in: ctx)
        }
        return ctx.makeImage()
    }

    private static func bitmap(_ size: CGSize) -> CGContext? {
        let w = max(1, Int(size.width.rounded(.up))), h = max(1, Int(size.height.rounded(.up)))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx
    }

    private static func imagePage(_ image: CGImage, box: CGRect) throws -> PDFDocument {
        // Going through JPEG keeps scans at a sensible file size.
        let jpeg = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw PDFEngineError.writeFailed }
        CGImageDestinationAddImage(dst, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(dst),
              let src = CGImageSourceCreateWithData(jpeg, nil),
              let small = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw PDFEngineError.writeFailed }
        let data = NSMutableData()
        var media = box
        guard let consumer = CGDataConsumer(data: data),
              let ctx = CGContext(consumer: consumer, mediaBox: &media, nil) else { throw PDFEngineError.writeFailed }
        ctx.beginPDFPage(nil)
        ctx.draw(small, in: box)
        ctx.endPDFPage()
        ctx.closePDF()
        return try open(data as Data)
    }
}

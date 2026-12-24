import AppKit
import ImageIO
import UniformTypeIdentifiers

/// A signature with a transparent background, trimmed to its ink.
final class SignatureImage: Identifiable, Hashable {
    let id: UUID
    let image: CGImage
    var aspect: CGFloat { CGFloat(image.width) / CGFloat(max(image.height, 1)) }

    init(id: UUID = UUID(), image: CGImage) {
        self.id = id
        self.image = image
    }

    static func == (a: SignatureImage, b: SignatureImage) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

enum SignatureMaker {
    static let fonts = ["Snell Roundhand", "Bradley Hand", "Savoye LET", "Brush Script MT"]
        .filter { NSFont(name: $0, size: 12) != nil }

    /// Strokes use a bottom-left origin, in the coordinates of the pad they were drawn on.
    static func drawn(_ strokes: [[CGPoint]], width: CGFloat, color: RGB, pad: CGSize) -> CGImage? {
        guard !strokes.isEmpty else { return nil }
        let scale: CGFloat = 4
        guard let ctx = canvas(Int(pad.width * scale), Int(pad.height * scale)) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        for s in strokes {
            Markup(kind: .ink, rect: .zero, points: s, size: width, color: color).draw(in: ctx)
        }
        return ctx.makeImage().flatMap(trimmed)
    }

    static func typed(_ text: String, font: String, color: RGB) -> CGImage? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let size: CGFloat = 200
        let string = NSAttributedString(string: text, attributes: [
            .font: NSFont(name: font, size: size) ?? .systemFont(ofSize: size), .foregroundColor: color.nsColor])
        let box = string.size()
        // Script letters swing well outside their box, so leave plenty of room and trim afterwards.
        guard let ctx = canvas(Int(min(box.width + size * 2, 8000)), Int(box.height + size)) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        string.draw(at: CGPoint(x: size, y: size / 2))
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage().flatMap(trimmed)
    }

    /// Lifts a signature off a photo or scan of paper. Images that already have
    /// transparency are kept as they are.
    static func imported(_ data: Data) -> CGImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 1600]
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary),
              let ctx = canvas(image.width, image.height) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let p = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let w = ctx.width, h = ctx.height, row = ctx.bytesPerRow
        func each(_ body: (UnsafeMutablePointer<UInt8>) -> Void) {
            for y in 0..<h { for x in 0..<w { body(p + y * row + x * 4) } }
        }

        var clear = 0
        each { if $0[3] < 20 { clear += 1 } }
        if clear * 20 > w * h { return ctx.makeImage().flatMap(trimmed) }

        func light(_ q: UnsafeMutablePointer<UInt8>) -> Int { (Int(q[0]) * 3 + Int(q[1]) * 6 + Int(q[2])) / 10 }
        var histogram = [Int](repeating: 0, count: 256)
        each { histogram[light($0)] += 1 }
        // Most of the picture is paper, so the middle brightness is the paper's.
        var paper = 255, seen = 0
        for (v, n) in histogram.enumerated() { seen += n; if seen * 2 >= w * h { paper = v; break } }
        guard let darkest = histogram.firstIndex(where: { $0 > 0 }), paper - darkest > 40 else { return nil }
        let start = Double(paper) - Double(paper - darkest) * 0.3    // lighter than this is paper or shadow
        let full = Double(paper) - Double(paper - darkest) * 0.7     // darker than this is solid ink

        var sum = (0, 0, 0), count = 0
        each { q in
            if Double(light(q)) <= full {
                sum.0 += Int(q[0]); sum.1 += Int(q[1]); sum.2 += Int(q[2]); count += 1
            }
        }
        guard count > 0 else { return nil }
        let ink = (Double(sum.0 / count), Double(sum.1 / count), Double(sum.2 / count))
        each { q in
            let a = min(max((start - Double(light(q))) / (start - full), 0), 1)
            q[0] = UInt8(ink.0 * a); q[1] = UInt8(ink.1 * a); q[2] = UInt8(ink.2 * a); q[3] = UInt8(255 * a)
        }
        return ctx.makeImage().flatMap(trimmed)
    }

    /// Crops to the visible ink. Returns nil when there isn't any.
    static func trimmed(_ image: CGImage) -> CGImage? {
        guard let ctx = canvas(image.width, image.height) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let p = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var x0 = Int.max, x1 = -1, y0 = Int.max, y1 = -1
        for y in 0..<ctx.height { for x in 0..<ctx.width where p[y * ctx.bytesPerRow + x * 4 + 3] > 25 {
            x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
        } }
        guard x1 >= x0 else { return nil }
        let box = CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1).insetBy(dx: -4, dy: -4)
        return image.cropping(to: box.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)))
    }

    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, image, nil)
        return CGImageDestinationFinalize(dst) ? data as Data : nil
    }

    private static func canvas(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: max(w, 1), height: max(h, 1), bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
}

/// Saved signatures. They live in the app's private container on this Mac, readable only by the user.
@MainActor
final class SignatureStore: ObservableObject {
    static let shared = SignatureStore()

    @Published private(set) var all: [SignatureImage] = []
    @Published var current: SignatureImage?
    private var files: [UUID: URL] = [:]
    private let folder: URL

    init(folder: URL? = nil) {
        self.folder = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Signatures", isDirectory: true)
        let found = (try? FileManager.default.contentsOfDirectory(at: self.folder, includingPropertiesForKeys: nil)) ?? []
        // Names start with the time they were saved, so this is oldest first.
        for url in found.filter({ $0.pathExtension == "png" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
            let s = SignatureImage(image: image)
            files[s.id] = url
            all.append(s)
        }
        current = all.last
    }

    func add(_ image: CGImage) throws {
        guard let data = SignatureMaker.png(image) else { throw CocoaError(.fileWriteUnknown) }
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let s = SignatureImage(image: image)
        let url = folder.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000))-\(s.id.uuidString).png")
        try data.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        files[s.id] = url
        all.append(s)
        current = s
    }

    func remove(_ s: SignatureImage) throws {
        if let url = files[s.id] { try FileManager.default.removeItem(at: url) }
        files[s.id] = nil
        all.removeAll { $0 == s }
        if current == s { current = all.last }
    }
}

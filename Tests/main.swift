import AppKit
import PDFKit

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    print(ok ? "  ok   \(name)" : "  FAIL \(name) \(detail())"); if !ok { failures += 1 }
}
let out = URL(fileURLWithPath: CommandLine.arguments[1])

/// Pages of 400x500 with an off-origin media box, to catch coordinate mistakes.
func sample(_ texts: [String], origin: CGPoint = .zero, rotation: Int = 0) -> PDFDocument {
    let d = NSMutableData(); var r = CGRect(origin: origin, size: CGSize(width: 400, height: 500))
    let c = CGContext(consumer: CGDataConsumer(data: d)!, mediaBox: &r, nil)!
    for t in texts {
        c.beginPDFPage(nil)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        (t as NSString).draw(at: CGPoint(x: r.minX + 50, y: r.minY + 400), withAttributes: [.font: NSFont.systemFont(ofSize: 24)])
        c.endPDFPage()
    }
    c.closePDF()
    let doc = PDFDocument(data: d as Data)!
    for i in 0..<doc.pageCount { doc.page(at: i)!.rotation = rotation }
    return PDFDocument(data: doc.dataRepresentation()!)!
}
func file(_ d: PDFDocument, _ n: String = "f") -> SourceFile { try! SourceFile(name: n, url: nil, colorIndex: 0, data: d.dataRepresentation()!) }
func texts(_ data: Data) -> [String] {
    let d = PDFDocument(data: data)!
    return (0..<d.pageCount).map { (d.page(at: $0)!.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
}
/// Pixel at a point in display space (origin bottom-left) of a rendered page.
func pixel(_ img: CGImage, _ x: CGFloat, _ y: CGFloat, _ size: CGSize) -> (Int, Int, Int) {
    let rep = NSBitmapImageRep(cgImage: img)
    let c = rep.colorAt(x: Int(x / size.width * CGFloat(img.width)), y: Int((1 - y / size.height) * CGFloat(img.height)))!.usingColorSpace(.sRGB)!
    return (Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
}
func dark(_ p: (Int, Int, Int)) -> Bool { p.0 < 60 && p.1 < 60 && p.2 < 60 }
func white(_ p: (Int, Int, Int)) -> Bool { p.0 > 235 && p.1 > 235 && p.2 > 235 }
func difference(_ a: CGImage, _ b: CGImage) -> Double {
    guard a.width == b.width, a.height == b.height else { return 1 }
    let x = NSBitmapImageRep(cgImage: a), y = NSBitmapImageRep(cgImage: b); var n = 0, bad = 0
    for i in stride(from: 0, to: a.width, by: 3) { for j in stride(from: 0, to: a.height, by: 3) {
        n += 1; if abs(x.colorAt(x: i, y: j)!.brightnessComponent - y.colorAt(x: i, y: j)!.brightnessComponent) > 0.35 { bad += 1 } } }
    return Double(bad) / Double(n)
}

func target(_ d: PDFDocument, _ i: Int) -> [Int] { d.page(at: i)!.annotations.compactMap { (($0.action as? PDFActionGoTo)?.destination.page ?? $0.destination?.page).map { d.index(for: $0) } } }

print("Unlocking")
let base = sample(["ALPHA", "BETA", "GAMMA"]), rich = PDFDocument()   // PDFKit only writes new links into a new document
for i in 0..<3 { rich.insert(base.page(at: i)!.copy() as! PDFPage, at: i) }
let field = PDFAnnotation(bounds: CGRect(x: 50, y: 300, width: 200, height: 24), forType: .widget, withProperties: nil)
field.widgetFieldType = .text; field.fieldName = "name"; field.widgetStringValue = "Filled"; rich.page(at: 0)!.addAnnotation(field)
let link = PDFAnnotation(bounds: CGRect(x: 50, y: 200, width: 100, height: 20), forType: .link, withProperties: nil)
link.action = PDFActionGoTo(destination: PDFDestination(page: rich.page(at: 2)!, at: CGPoint(x: 0, y: 500))); rich.page(at: 0)!.addAnnotation(link)
let web = PDFAnnotation(bounds: CGRect(x: 50, y: 150, width: 100, height: 20), forType: .link, withProperties: nil)
web.action = PDFActionURL(url: URL(string: "https://example.com")!); rich.page(at: 0)!.addAnnotation(web)
let root = PDFOutline(), ch = PDFOutline(); ch.label = "Chapter"; ch.destination = PDFDestination(page: rich.page(at: 2)!, at: .zero)
root.insertChild(ch, at: 0); rich.outlineRoot = root
let encURL = out.appendingPathComponent("locked-sample.pdf")
rich.write(to: encURL, withOptions: [.userPasswordOption: "test pw", .ownerPasswordOption: "owner"])
let enc = try Data(contentsOf: encURL)
let plain = PDFDocument(data: enc)!
check("sample is locked", plain.isLocked)
_ = plain.unlock(withPassword: "test pw")
check("sample has its link and bookmark", target(plain, 0) == [2] && plain.outlineRoot?.numberOfChildren == 1)
let un = try PDFEngine.unlock(enc, password: "test pw"), ud = PDFDocument(data: un)!
check("no encryption left", !ud.isEncrypted && un.range(of: Data("/Encrypt".utf8)) == nil)
check("all text kept", texts(un) .enumerated().allSatisfy { $0.element.contains(["ALPHA", "BETA", "GAMMA"][$0.offset]) }, "\(texts(un))")
check("owner password works too", (try? PDFEngine.unlock(enc, password: "owner")) != nil)
check("internal link points at page 3", target(ud, 0) == [2], "\(target(ud, 0))")
check("web link kept", ud.page(at: 0)!.annotations.contains { ($0.action as? PDFActionURL)?.url?.host == "example.com" })
check("form value kept", ud.page(at: 0)!.annotations.contains { $0.widgetStringValue == "Filled" })
check("bookmark kept and correct", ud.outlineRoot?.child(at: 0)?.label == "Chapter" && ud.outlineRoot?.child(at: 0)?.destination?.page.map { ud.index(for: $0) } == 2)
do { _ = try PDFEngine.unlock(enc, password: "nope"); check("wrong password rejected", false) } catch { check("wrong password rejected", (error as? PDFEngineError) == .wrongPassword) }
do { _ = try PDFEngine.unlock(Data("hello".utf8), password: ""); check("non-PDF rejected", false) } catch { check("non-PDF rejected", (error as? PDFEngineError) == .unreadable) }

print("Merging and pages")
let a = try SourceFile(name: "a", url: nil, colorIndex: 0, data: un), b = file(sample(["DELTA", "EPSILON"]), "b")
var pa = PDFEngine.pages(of: a), pb = PDFEngine.pages(of: b)
pb[0].extraRotation = 90
let merged = try PDFEngine.build([pb[0], pa[2], pa[0], pb[1]], password: nil), md = PDFDocument(data: merged)!
check("order respected", zip(texts(merged), ["DELTA", "GAMMA", "ALPHA", "EPSILON"]).allSatisfy { $0.contains($1) }, "\(texts(merged))")
check("rotation saved", md.page(at: 0)!.rotation == 90)
check("link follows moved page", target(md, 2) == [1], "\(target(md, 2))")
let sub = PDFDocument(data: try PDFEngine.build([pa[0]], password: nil))!
check("link and bookmark to removed page dropped", target(sub, 0).isEmpty && (sub.outlineRoot?.numberOfChildren ?? 0) == 0)
let prot = PDFDocument(data: try PDFEngine.build(pa, password: "new"))!
check("password can be added", prot.isLocked && prot.unlock(withPassword: "new"))

do { _ = try PDFEngine.build(pa, password: "tést"); check("accented password refused, not silently ignored", false) } catch { check("accented password refused, not silently ignored", (error as? PDFEngineError) == .passwordCharacters) }

print("Markup in every rotation, off-origin page")
for rot in [0, 90, 180, 270] {
    let f = file(sample(["SECRET"], origin: CGPoint(x: 30, y: 70), rotation: rot))
    var p = PDFEngine.pages(of: f)[0]
    let inv = p.pageToDisplay.inverted()
    // Text at display (40..,100..), ink and highlight elsewhere; all placed via display space like the UI does.
    let ts = Markup.textSize("HHHH\nLL", size: 30)
    p.markups = [
        Markup(kind: .text, rect: CGRect(origin: CGPoint(x: 40, y: 100), size: ts).applying(inv), text: "HHHH\nLL", size: 30, color: .red, rotation: p.rotation),
        Markup(kind: .highlight, rect: CGRect(x: 200, y: 200, width: 80, height: 40).applying(inv), color: .yellow),
        Markup(kind: .ink, rect: CGRect(x: 100, y: 250, width: 60, height: 1).applying(inv), points: [CGPoint(x: 100, y: 250), CGPoint(x: 130, y: 250), CGPoint(x: 160, y: 250)].map { $0.applying(inv) }, size: 8, color: .black)]
    let preview = PDFEngine.render(p, maxSide: 1000)!
    let data = try PDFEngine.build([p], password: nil)
    let saved = PDFEngine.pages(of: file(PDFDocument(data: data)!))[0]
    let after = PDFEngine.render(saved, maxSide: 1000)!
    let s = p.displaySize
    check("\(rot)°: saved file matches preview", difference(preview, after) < 0.0005, "\(difference(preview, after))")
    let hl = pixel(after, 240, 220, s)
    check("\(rot)°: ink and highlight where drawn", dark(pixel(after, 130, 250, s)) && hl.0 > 235 && hl.2 < 200, "\(pixel(after, 130, 250, s)) \(hl)")
    try NSBitmapImageRep(cgImage: after).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("rot\(rot).png"))

    // Redact: cover the word SECRET in page space.
    var r = PDFEngine.pages(of: f)[0]
    r.markups = [Markup(kind: .redact, rect: CGRect(x: 70, y: 460, width: 140, height: 45)), p.markups[0]]
    let red = try PDFEngine.build([r], password: nil)
    let rp = PDFEngine.pages(of: file(PDFDocument(data: red)!))[0], ri = PDFEngine.render(rp, maxSide: 1000)!
    let c = CGPoint(x: 140, y: 482).applying(r.pageToDisplay)
    check("\(rot)°: redaction black, in place, text gone", dark(pixel(ri, c.x, c.y, s)) && !texts(red)[0].contains("SECRET"), "\(pixel(ri, c.x, c.y, s)) \(texts(red))")
    check("\(rot)°: redacted page matches preview", difference(PDFEngine.render(r, maxSide: 1000)!, ri) < 0.01, "\(difference(PDFEngine.render(r, maxSide: 1000)!, ri))")
    if rot == 0 { try red.write(to: out.appendingPathComponent("redacted.pdf")) }
    let again = PDFDocument(data: try PDFEngine.build([p], password: nil))!
    check("\(rot)°: saving twice doesn't duplicate markup", again.page(at: 0)!.annotations.count == 3, "\(again.page(at: 0)!.annotations.count)")
}

print("Signatures")
let strokes = [(0...40).map { CGPoint(x: 100 + Double($0) * 5, y: 80 + 30 * sin(Double($0) / 3)) }, [CGPoint(x: 120, y: 40), CGPoint(x: 280, y: 44)]]
let ink = SignatureMaker.drawn(strokes, width: 3, color: .blue, pad: CGSize(width: 460, height: 170))!
check("drawn signature trimmed to its ink", abs(Double(ink.width) - 206 * 4) < 40 && ink.height < 100 * 4, "\(ink.width)x\(ink.height)")
check("empty drawing and blank name give nothing", SignatureMaker.drawn([], width: 3, color: .black, pad: CGSize(width: 9, height: 9)) == nil && SignatureMaker.typed("  ", font: "Helvetica", color: .black) == nil)
for f in SignatureMaker.fonts { check("typed in \(f)", SignatureMaker.typed("Asha Fernandes", font: f, color: .black).map { $0.width > $0.height } ?? false) }
func alpha(_ i: CGImage, _ x: Int, _ y: Int) -> CGFloat { NSBitmapImageRep(cgImage: i).colorAt(x: x, y: y)!.alphaComponent }
func paper(_ gray: CGFloat, _ draw: (CGContext) -> Void) -> Data {
    let c = CGContext(data: nil, width: 800, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.setFillColor(NSColor(srgbRed: gray, green: gray, blue: gray, alpha: 1).cgColor); c.fill(CGRect(x: 0, y: 0, width: 800, height: 400)); draw(c)
    return SignatureMaker.png(c.makeImage()!)!
}
// Greyish paper with a soft shadow and a blue ring drawn on it.
let photo = paper(0.86) { c in
    c.setFillColor(NSColor(srgbRed: 0.78, green: 0.78, blue: 0.78, alpha: 1).cgColor); c.fill(CGRect(x: 0, y: 0, width: 300, height: 400))
    c.setStrokeColor(RGB.blue.nsColor.cgColor); c.setLineWidth(10); c.strokeEllipse(in: CGRect(x: 250, y: 100, width: 300, height: 200))
}
if let lifted = SignatureMaker.imported(photo) {
    check("photo: paper and shadow removed, ink kept", abs(lifted.width - 318) < 12 && alpha(lifted, lifted.width / 2, lifted.height / 2) == 0 && alpha(lifted, 9, lifted.height / 2) > 0.95, "\(lifted.width)x\(lifted.height)")
    let again = SignatureMaker.imported(SignatureMaker.png(lifted)!)
    check("transparent PNG kept as is", again.map { abs($0.width - lifted.width) < 4 } ?? false)
} else { check("photo: paper and shadow removed, ink kept", false) }
check("blank paper rejected", SignatureMaker.imported(paper(0.9) { _ in }) == nil)
check("non-image rejected", SignatureMaker.imported(Data("hello".utf8)) == nil)

// An L shape shows up any flip or turn: solid left edge and bottom edge, clear top right.
let ell = SignatureImage(image: SignatureMaker.drawn([[CGPoint(x: 10, y: 90), CGPoint(x: 10, y: 10), CGPoint(x: 190, y: 10)]].map { s in (0..<2).flatMap { i in (0...50).map { t in let k = Double(t) / 50; return CGPoint(x: s[i].x + (s[i + 1].x - s[i].x) * k, y: s[i].y + (s[i + 1].y - s[i].y) * k) } } }, width: 14, color: .blue, pad: CGSize(width: 200, height: 100))!)
for rot in [0, 90, 180, 270] {
    var p = PDFEngine.pages(of: file(sample(["UNDER"], origin: CGPoint(x: 30, y: 70), rotation: rot)))[0]
    let s = p.displaySize, box = CGRect(x: 60, y: 120, width: 120, height: 120 / ell.aspect), inv = p.pageToDisplay.inverted()
    p.markups = [Markup(kind: .highlight, rect: box.applying(inv), color: .yellow),
                 Markup(kind: .signature, rect: box.applying(inv), rotation: p.rotation, signature: ell)]
    let data = try PDFEngine.build([p], password: nil), d = PDFDocument(data: data)!
    let img = PDFEngine.render(PDFEngine.pages(of: file(d))[0], maxSide: 1000)!
    let left = pixel(img, box.minX + 5, box.midY, s), bottom = pixel(img, box.midX, box.minY + 5, s), gap = pixel(img, box.maxX - 15, box.maxY - 12, s)
    func blue(_ c: (Int, Int, Int)) -> Bool { c.2 > c.0 + 80 }
    check("\(rot)°: signature upright, in place and see-through", blue(left) && blue(bottom) && gap.0 > 235 && gap.2 < 200, "\(left) \(bottom) \(gap)")
    check("\(rot)°: page text still selectable, matches preview", texts(data)[0].contains("UNDER") && difference(PDFEngine.render(p, maxSide: 1000)!, img) < 0.002, "\(difference(PDFEngine.render(p, maxSide: 1000)!, img))")
    if rot == 90 { try data.write(to: out.appendingPathComponent("signed.pdf")) }
}
try MainActor.assumeIsolated {
    let folder = out.appendingPathComponent("Signatures-\(UUID().uuidString)"), st = SignatureStore(folder: folder)
    try st.add(ink); try st.add(ell.image)
    let again = SignatureStore(folder: folder)
    check("signatures survive a relaunch, newest chosen", again.all.count == 2 && again.current?.image.width == ell.image.width)
    let f = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)[0]
    check("only you can read them", (try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? Int) == 0o600)
    try again.remove(again.all[0])
    check("deleting one removes its file", SignatureStore(folder: folder).all.count == 1)
}

print("Removed content really is gone from the file")
var linked = PDFEngine.pages(of: a)
linked[2].markups = [Markup(kind: .erase, rect: CGRect(x: 40, y: 390, width: 200, height: 40))]
try PDFEngine.build(linked, password: nil).write(to: out.appendingPathComponent("linked-redacted.pdf"))
try PDFEngine.build([linked[0]], password: nil).write(to: out.appendingPathComponent("only-first.pdf"))
for n in ["linked-redacted", "only-first"] {
    // Every page object still present in the file, reachable or not, would show up as a /Type /Page.
    let raw = String(decoding: try Data(contentsOf: out.appendingPathComponent(n + ".pdf")), as: UTF8.self)
    let count = raw.components(separatedBy: "/Type /Page ").count - 1
    check("\(n): no hidden leftover pages", count == (n == "only-first" ? 1 : 3), "found \(count)")
}

for n in ["linked-redacted", "marked", "signed"] {
    if n == "marked" { var m = pb[0]; m.markups = [Markup(kind: .highlight, rect: CGRect(x: 1, y: 1, width: 50, height: 50))]; try PDFEngine.build([m, pa[0]], password: nil).write(to: out.appendingPathComponent("marked.pdf")) }
    let d = PDFDocument(url: out.appendingPathComponent(n + ".pdf"))!
    let raw = try Data(contentsOf: out.appendingPathComponent(n + ".pdf"))
    let names = (0..<d.pageCount).flatMap { d.page(at: $0)!.annotations }.compactMap(\.userName).filter { !$0.isEmpty }
    check("\(n): your name isn't written into the file", names.isEmpty && raw.range(of: Data(NSFullUserName().utf8)) == nil, "\(names)")
}

print("Moving files between tabs")
let whole = file(sample(["ONE", "TWO"])), wp = PDFEngine.pages(of: whole)
check("untouched file keeps its exact bytes", wp.untouchedData == whole.data)
check("moved pages with new identities still count as untouched", wp.map { p in var p = p; p.id = UUID(); return p }.untouchedData == whole.data)
check("missing page means changed", Array(wp.prefix(1)).untouchedData == nil)
check("reordered pages mean changed", Array(wp.reversed()).untouchedData == nil)
check("repeated page means changed", [wp[0], wp[0]].untouchedData == nil)
check("two files mean changed", (wp + PDFEngine.pages(of: file(sample(["X"])))).untouchedData == nil)
check("turned page means changed", wp.map { p in var p = p; p.extraRotation = 90; return p }.untouchedData == nil)
check("full turn means unchanged", wp.map { p in var p = p; p.extraRotation = 360; return p }.untouchedData == whole.data)
let noted = wp.map { p in var p = p; p.markups = [Markup(kind: .text, rect: CGRect(x: 10, y: 10, width: 50, height: 20), text: "hi")]; return p }
check("added text means changed", noted.untouchedData == nil && !noted.losesSignatures)
check("no pages means nothing to keep", [PageItem]().untouchedData == nil)
let sealed = try SourceFile(name: "s", url: nil, colorIndex: 0, data: DigitalSigning.sign(whole.data, with: testSigner("Asha"))), sp = PDFEngine.pages(of: sealed)
check("untouched signed file keeps its signature", !sp.losesSignatures && sp.untouchedData.map { DigitalVerifier.check($0) }?.first?.integrity == .intact)
check("changed signed file warns", Array(sp.prefix(1)).losesSignatures)

print("Images")
let img = NSBitmapImageRep(cgImage: PDFEngine.render(pb[1], maxSide: 2400)!).representation(using: .png, properties: [:])!
let idoc = try PDFEngine.documentFromImage(img)
let ib = idoc.page(at: 0)!.bounds(for: .mediaBox)
check("photo becomes a page within A4", idoc.pageCount == 1 && ib.width <= 595.5 && ib.height <= 842.5, "\(ib)")

try runSignatureTests(out)

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED"); exit(failures == 0 ? 0 : 1)

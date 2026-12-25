import SwiftUI

enum Tool: String, CaseIterable, Identifiable {
    case select, text, sign, draw, highlight, redact, erase
    var id: String { rawValue }
    var title: String {
        switch self {
        case .select: return "Select"; case .text: return "Text"; case .sign: return "Sign"; case .draw: return "Draw"
        case .highlight: return "Highlight"; case .redact: return "Redact"; case .erase: return "Erase"
        }
    }
    var icon: String {
        switch self {
        case .select: return "cursorarrow"; case .text: return "textformat"; case .sign: return "signature"; case .draw: return "scribble"
        case .highlight: return "highlighter"; case .redact: return "rectangle.fill"; case .erase: return "eraser"
        }
    }
    var hint: String {
        switch self {
        case .select: return "Drag something you added to move it. Drag a signature’s corner to resize it. Press Delete to remove it."
        case .text: return "Click where you want to type. Click existing text you added to change it."
        case .sign: return "Click where your signature should go."
        case .draw: return "Draw with the mouse or trackpad."
        case .highlight: return "Drag across what you want to highlight."
        case .redact: return "Drag to black out an area. What’s underneath is removed when you save."
        case .erase: return "Drag to white out an area, then use Text to type a replacement."
        }
    }
}

struct PageEditor: View {
    @EnvironmentObject private var store: Store
    let page: PageItem
    @ViewState private var tool: Tool = .text
    @ViewState private var color: RGB = .black
    @ViewState private var textSize: CGFloat = 14
    @ViewState private var penWidth: CGFloat = 2
    @ViewState private var zoom: CGFloat = 1
    @ViewState private var selected: UUID?
    @ViewState private var image: CGImage?
    @ViewState private var creatingSignature = false
    @ObservedObject private var signatures = SignatureStore.shared

    private struct RenderKey: Hashable { let id: UUID; let rotation: Int; let pixels: Int }
    private var index: Int { store.pages.firstIndex { $0.id == page.id } ?? 0 }

    var body: some View {
        VStack(spacing: 0) {
            tools
            Divider()
            GeometryReader { geo in
                let s = page.displaySize
                let fit = max(0.1, min((geo.size.width - 48) / s.width, (geo.size.height - 48) / s.height))
                let scale = fit * zoom
                let pixels = min(4000, (max(s.width, s.height) * scale * 2 / 200).rounded(.up) * 200)
                ScrollView([.horizontal, .vertical]) {
                    Canvas(page: page, image: image, scale: scale, tool: tool, color: color,
                           textSize: textSize, penWidth: penWidth, signature: signatures.current, selected: $selected,
                           signed: { selected = $0; tool = .select },
                           needsSignature: { creatingSignature = true }) {
                        store.setMarkups($0, for: page.id)
                    }
                    .frame(width: s.width * scale, height: s.height * scale)
                    .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                    .padding(24)
                    .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                }
                .task(id: RenderKey(id: page.id, rotation: page.rotation, pixels: Int(pixels))) {
                    let page = page
                    let new = try? await PDFEngine.run { PDFEngine.render(page, maxSide: pixels, includeMarkups: false) }
                    if !Task.isCancelled, let new { image = new }
                }
            }
            .background(Color(nsColor: .underPageBackgroundColor))
            Divider()
            footer
        }
        .sheet(isPresented: $creatingSignature) { SignatureSheet() }
        .onChange(of: page.id) { image = nil; selected = nil }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { store.editing = nil } label: { Label("All Pages", systemImage: "square.grid.2x2") }
                    .labelStyle(.titleAndIcon).help("Back to all pages")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { store.rotate(-90, only: page.id) } label: { Label("Rotate Left", systemImage: "rotate.left") }
                Button { store.rotate(90, only: page.id) } label: { Label("Rotate Right", systemImage: "rotate.right") }
                Button("Save PDF…") { store.showExport = true }
            }
        }
    }

    private var tools: some View {
        HStack(spacing: 4) {
            ForEach(Tool.allCases) { t in
                Button {
                    tool = t
                    if t != .select { selected = nil }
                    if t == .sign && signatures.all.isEmpty { creatingSignature = true }
                } label: {
                    Label(t.title, systemImage: t.icon)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(tool == t ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(t.hint)
                .accessibilityAddTraits(tool == t ? .isSelected : [])
            }
            Spacer()
            if tool == .sign { SignaturePicker(creating: $creatingSignature) }
            if tool == .text || tool == .draw {
                ForEach([("Black", RGB.black), ("Blue", .blue), ("Red", .red), ("Green", .green)], id: \.0) { name, c in
                    ColorDot(name: name, color: c, selected: color == c) { color = c }
                }
            }
            if tool == .text {
                Stepper("\(Int(textSize)) pt", value: $textSize, in: 6...96).monospacedDigit().padding(.leading, 8)
            } else if tool == .draw {
                Slider(value: $penWidth, in: 0.5...10).frame(width: 90).padding(.leading, 8).accessibilityLabel("Pen width")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text(tool.hint).lineLimit(1)
            Spacer()
            Button { go(-1) } label: { Image(systemName: "chevron.left") }
                .disabled(index == 0).help("Previous page").accessibilityLabel("Previous page")
            Text("\(index + 1) of \(store.pages.count)").monospacedDigit()
            Button { go(1) } label: { Image(systemName: "chevron.right") }
                .disabled(index >= store.pages.count - 1).help("Next page").accessibilityLabel("Next page")
            Button { zoom = max(1, zoom / 1.4) } label: { Image(systemName: "minus.magnifyingglass") }
                .disabled(zoom <= 1).help("Zoom out").accessibilityLabel("Zoom out").padding(.leading, 10)
            Button { zoom = min(6, zoom * 1.4) } label: { Image(systemName: "plus.magnifyingglass") }
                .disabled(zoom >= 6).help("Zoom in").accessibilityLabel("Zoom in")
        }
        .font(.callout).foregroundStyle(.secondary)
        .padding(.horizontal, 14).padding(.vertical, 7)
    }

    private func go(_ d: Int) {
        let i = index + d
        if store.pages.indices.contains(i) { store.editing = store.pages[i].id }
    }
}

private struct Canvas: NSViewRepresentable {
    let page: PageItem
    let image: CGImage?
    let scale: CGFloat
    let tool: Tool
    let color: RGB
    let textSize: CGFloat
    let penWidth: CGFloat
    let signature: SignatureImage?
    @Binding var selected: UUID?
    let signed: (UUID) -> Void
    let needsSignature: () -> Void
    let commit: ([Markup]) -> Void

    func makeNSView(context: Context) -> CanvasView { CanvasView() }

    func updateNSView(_ v: CanvasView, context: Context) {
        // Finish any typing against the old page or tool before switching.
        if v.page?.id != page.id || v.page?.rotation != page.rotation || v.tool != tool || v.scale != scale {
            v.finishTyping(deferred: true)
        }
        v.commit = commit
        v.select = { selected = $0 }
        v.page = page
        v.image = image
        v.scale = scale
        v.tool = tool
        v.color = color
        v.textSize = textSize
        v.penWidth = penWidth
        v.signature = signature
        v.signed = signed
        v.needsSignature = needsSignature
        v.selected = selected
        v.restyleTyping()
        v.window?.invalidateCursorRects(for: v)
        v.needsDisplay = true
    }
}

/// Shows one page and turns mouse input into markups. Uses the same drawing code as saving,
/// so what's on screen is what ends up in the file.
final class CanvasView: NSView, NSTextViewDelegate {
    var page: PageItem?
    var image: CGImage?
    var scale: CGFloat = 1
    var tool: Tool = .select
    var color: RGB = .black
    var textSize: CGFloat = 14
    var penWidth: CGFloat = 2
    var signature: SignatureImage?
    var signed: (UUID) -> Void = { _ in }
    var needsSignature: () -> Void = {}
    var selected: UUID?
    var commit: ([Markup]) -> Void = { _ in }
    var select: (UUID?) -> Void = { _ in }

    private var draft: Markup?
    private var start = CGPoint.zero
    private var resizeAnchor: CGPoint?   // the corner that stays put, in view coordinates
    private var editor: NSTextView?
    private var editingMarkup: Markup?   // geometry and style of the text being typed

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var pageToView: CGAffineTransform {
        (page?.pageToDisplay ?? .identity).concatenating(CGAffineTransform(scaleX: scale, y: scale))
    }
    private func pagePoint(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
            .applying(pageToView.inverted())
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: tool == .select ? .arrow : tool == .text ? .iBeam : .crosshair)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let page, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(.white)
        ctx.fill(bounds)
        if let image {
            ctx.interpolationQuality = .high
            ctx.draw(image, in: bounds)
        }
        ctx.saveGState()
        ctx.concatenate(pageToView)
        var shown = page.markups.filter { $0.id != draft?.id && $0.id != editingMarkup?.id }
        if let draft { shown.append(draft) }
        Markup.drawAll(shown, in: ctx)
        ctx.restoreGState()
        for m in shown where m.id == selected || (m.kind == .erase && tool != .draw) {
            let path = NSBezierPath(rect: m.paintBounds.applying(pageToView).insetBy(dx: -1, dy: -1))
            path.lineWidth = m.id == selected ? 1.5 : 0.5
            (m.id == selected ? NSColor.controlAccentColor : .tertiaryLabelColor).setStroke()
            path.stroke()
            if m.id == selected && m.kind == .signature && tool == .select {
                for c in corners(m) {
                    let dot = NSBezierPath(ovalIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8))
                    NSColor.white.setFill(); dot.fill()
                    NSColor.controlAccentColor.setStroke(); dot.stroke()
                }
            }
        }
    }

    // MARK: Signatures

    /// Corners in view coordinates; opposite corners are two apart.
    private func corners(_ m: Markup) -> [CGPoint] {
        let r = m.rect.applying(pageToView)
        return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    }

    private func placeSignature(at p: CGPoint) {
        guard let page else { return }
        guard let signature else { needsSignature(); return }
        let page0 = page.displaySize
        // About the size of a pen signature, but never larger than a third of a small page.
        var w = min(160, page0.width / 3), h = w / signature.aspect
        if h > 70 { h = 70; w = h * signature.aspect }
        let d = p.applying(page.pageToDisplay)
        let x = min(max(d.x - w / 2, 0), page0.width - w), y = min(max(d.y - h / 2, 0), page0.height - h)
        let m = Markup(kind: .signature, rect: CGRect(x: x, y: y, width: w, height: h).applying(page.pageToDisplay.inverted()),
                       rotation: page.rotation, signature: signature)
        commit(page.markups + [m])
        signed(m.id)
    }

    /// Keeps the signature's proportions while following the pointer.
    private func resized(_ m: Markup, from anchor: CGPoint, to p: CGPoint) -> Markup {
        let r = m.rect.applying(pageToView)
        let aspect = r.width / max(r.height, 0.01)
        let w = max(abs(p.x - anchor.x), abs(p.y - anchor.y) * aspect, 16 * scale), h = w / aspect
        var m = m
        m.rect = CGRect(x: p.x < anchor.x ? anchor.x - w : anchor.x, y: p.y < anchor.y ? anchor.y - h : anchor.y,
                        width: w, height: h).applying(pageToView.inverted())
        return m
    }

    // MARK: Mouse

    private func hit(_ p: CGPoint, where match: (Markup) -> Bool = { _ in true }) -> Markup? {
        let slop = 4 / scale
        return page?.markups.last { match($0) && $0.paintBounds.insetBy(dx: -slop, dy: -slop).contains(p) }
    }

    override func mouseDown(with event: NSEvent) {
        let p = pagePoint(event)
        start = p
        if editor != nil {
            finishTyping()
            if tool == .text { return }   // clicking away just finishes the text
        }
        window?.makeFirstResponder(self)
        switch tool {
        case .select:
            let v = p.applying(pageToView)
            if let m = page?.markups.first(where: { $0.id == selected && $0.kind == .signature }),
               let i = corners(m).firstIndex(where: { hypot($0.x - v.x, $0.y - v.y) < 9 }) {
                resizeAnchor = corners(m)[(i + 2) % 4]
                draft = m
                return
            }
            let m = hit(p)
            if let m, m.kind == .text, event.clickCount == 2 { startTyping(m); return }
            selected = m?.id
            select(m?.id)
            draft = m
        case .text:
            if let m = hit(p, where: { $0.kind == .text }) { startTyping(m) } else { startTyping(at: p) }
        case .sign:
            placeSignature(at: p)
        case .draw:
            draft = Markup(kind: .ink, rect: CGRect(origin: p, size: .zero), points: [p], size: penWidth, color: color)
        case .highlight:
            draft = Markup(kind: .highlight, rect: CGRect(origin: p, size: .zero), color: .yellow)
        case .redact, .erase:
            draft = Markup(kind: tool == .redact ? .redact : .erase, rect: CGRect(origin: p, size: .zero))
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard var m = draft else { return }
        let p = pagePoint(event)
        switch tool {
        case .select:
            if let resizeAnchor { m = resized(m, from: resizeAnchor, to: p.applying(pageToView)); break }
            m.move(dx: p.x - start.x, dy: p.y - start.y)
            start = p
        case .draw:
            m.points.append(p)
            m.rect = m.rect.union(CGRect(origin: p, size: .zero))
        default:
            m.rect = CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
        }
        draft = m
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        resizeAnchor = nil
        guard let m = draft, let page else { return }
        draft = nil
        needsDisplay = true
        if tool == .select {
            commit(page.markups.map { $0.id == m.id ? m : $0 })
        } else if m.kind == .ink || (m.rect.width > 2 && m.rect.height > 2) {
            commit(page.markups + [m])
        }
    }

    override func keyDown(with event: NSEvent) {
        let isDelete = event.keyCode == 51 || event.keyCode == 117
        if isDelete, let selected, let page {
            commit(page.markups.filter { $0.id != selected })
            select(nil)
        } else { super.keyDown(with: event) }
    }

    // MARK: Typing

    private func startTyping(at p: CGPoint) {
        guard let page else { return }
        var m = Markup(kind: .text, rect: .zero, size: textSize, color: color, rotation: page.rotation)
        let d = p.applying(page.pageToDisplay), s = Markup.textSize("", size: textSize)
        // The click marks the middle of the first line.
        m.rect = CGRect(x: d.x, y: d.y - s.height / 2, width: s.width, height: s.height)
            .applying(page.pageToDisplay.inverted())
        startTyping(m)
    }

    private func startTyping(_ m: Markup) {
        // Fold the text back upright if the page was turned since it was written.
        editingMarkup = m
        if let page, m.rotation != page.rotation {
            let d = m.rect.applying(page.pageToDisplay), s = Markup.textSize(m.text, size: m.size)
            editingMarkup?.rotation = page.rotation
            editingMarkup?.rect = CGRect(x: d.minX, y: d.maxY - s.height, width: s.width, height: s.height)
                .applying(page.pageToDisplay.inverted())
        }
        let t = NSTextView(frame: .zero)
        t.delegate = self
        t.isRichText = false
        t.allowsUndo = true
        t.drawsBackground = false
        t.textContainerInset = .zero
        t.textContainer?.lineFragmentPadding = 0
        t.textContainer?.widthTracksTextView = false
        t.textContainer?.size = CGSize(width: 100_000, height: 100_000)
        t.isAutomaticQuoteSubstitutionEnabled = false
        t.isAutomaticDashSubstitutionEnabled = false
        t.isAutomaticTextReplacementEnabled = false
        t.insertionPointColor = .controlAccentColor
        t.appearance = NSAppearance(named: .aqua)   // the page is always white
        t.string = m.text
        editor = t
        addSubview(t)
        layoutTyping()
        window?.makeFirstResponder(t)
        needsDisplay = true
    }

    /// Applies colour and size changes made while typing.
    func restyleTyping() {
        guard editor != nil, let m = editingMarkup, m.text.isEmpty else { return }
        editingMarkup?.color = color
        editingMarkup?.size = textSize
        layoutTyping()
    }

    private func layoutTyping() {
        guard let t = editor, var m = editingMarkup, let page else { return }
        let old = m.rect.applying(page.pageToDisplay), s = Markup.textSize(t.string, size: m.size)
        // Grow right and down from the top-left corner.
        let d = CGRect(x: old.minX, y: old.maxY - s.height, width: s.width, height: s.height)
        m.rect = d.applying(page.pageToDisplay.inverted())
        editingMarkup = m
        let attrs = Markup.attributes(size: m.size * scale, color: m.color)
        t.typingAttributes = attrs
        t.textStorage?.setAttributes(attrs, range: NSRange(location: 0, length: t.textStorage?.length ?? 0))
        t.frame = CGRect(x: d.minX * scale, y: d.minY * scale, width: d.width * scale + 24, height: d.height * scale)
    }

    func textDidChange(_ notification: Notification) { layoutTyping() }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(cancelOperation(_:)) else { return false }
        finishTyping()
        window?.makeFirstResponder(self)
        return true
    }

    func finishTyping(deferred: Bool = false) {
        guard let t = editor, var m = editingMarkup, let page else { return }
        editor = nil
        editingMarkup = nil
        m.text = t.string
        t.removeFromSuperview()
        needsDisplay = true
        var all = page.markups
        let i = all.firstIndex { $0.id == m.id }
        if m.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let i { all.remove(at: i) }
        } else if let i { all[i] = m } else { all.append(m) }
        let commit = commit
        // SwiftUI doesn't allow state changes in the middle of a view update.
        if deferred { DispatchQueue.main.async { commit(all) } } else { commit(all) }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { finishTyping(deferred: true) }
    }
}

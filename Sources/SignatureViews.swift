import SwiftUI

/// Saved signatures shown beside the tools while signing.
struct SignaturePicker: View {
    @ObservedObject private var signatures = SignatureStore.shared
    @EnvironmentObject private var store: Store
    @Binding var creating: Bool
    @ViewState private var deleting: SignatureImage?

    var body: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(signatures.all.enumerated()), id: \.element.id) { i, s in
                        Button { signatures.current = s } label: {
                            Image(decorative: s.image, scale: 1).resizable().scaledToFit()
                                .frame(width: 70, height: 22)
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: 5))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 5)
                                        .strokeBorder(signatures.current == s ? Color.accentColor : .secondary.opacity(0.4),
                                                      lineWidth: signatures.current == s ? 2 : 1)
                                }
                        }
                        .buttonStyle(.plain)
                        .help("Use this signature. Right-click to delete it.")
                        .accessibilityLabel("Signature \(i + 1)")
                        .accessibilityAddTraits(signatures.current == s ? .isSelected : [])
                        .contextMenu { Button("Delete Signature…") { deleting = s } }
                    }
                }
            }
            .frame(maxWidth: CGFloat(min(signatures.all.count, 3)) * 86)
            Button("New Signature…") { creating = true }
        }
        .confirmationDialog("Delete this signature?", isPresented: Binding(get: { deleting != nil },
                                                                           set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) {
                guard let s = deleting else { return }
                do { try signatures.remove(s) } catch { store.message = error.localizedDescription }
            }
        } message: { Text("It’s removed from PDF Desk for good. Pages you’ve already signed keep it.") }
    }
}

struct SignatureSheet: View {
    private enum Mode: Hashable { case draw, type, photo }

    @Environment(\.dismiss) private var dismiss
    @ViewState private var mode: Mode = .draw
    @ViewState private var color: RGB = .black
    @ViewState private var strokes: [[CGPoint]] = []
    @ViewState private var text = ""
    @ViewState private var font = SignatureMaker.fonts.first ?? "Helvetica"
    @ViewState private var photo: CGImage?
    @ViewState private var problem: String?
    private let pad = CGSize(width: 460, height: 170)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Signature").font(.headline)
            Picker("Method", selection: $mode) {
                Text("Draw").tag(Mode.draw)
                Text("Type").tag(Mode.type)
                Text("From Image").tag(Mode.photo)
            }
            .pickerStyle(.segmented).labelsHidden()

            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(.white)
                content
                RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.4)).allowsHitTesting(false)
            }
            .frame(width: pad.width, height: pad.height)

            HStack(spacing: 8) {
                switch mode {
                case .draw:
                    inkColors
                    Button("Clear") { strokes = [] }.disabled(strokes.isEmpty)
                case .type:
                    TextField("Your name", text: $text)
                    Picker("Style", selection: $font) {
                        ForEach(SignatureMaker.fonts, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden().frame(width: 150)
                    inkColors
                case .photo:
                    Button("Choose Image…", action: chooseImage)
                    Text("Use a photo or scan on plain white paper.").font(.callout).foregroundStyle(.secondary)
                }
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
            HStack {
                Text("Saved only on this Mac.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Signature", action: save).keyboardShortcut(.defaultAction).disabled(isEmpty)
            }
        }
        .padding(20)
        .frame(width: pad.width + 40)
        .onChange(of: mode) { problem = nil }
    }

    @ViewBuilder private var content: some View {
        switch mode {
        case .draw:
            SignaturePad(strokes: $strokes, color: color)
            if strokes.isEmpty {
                Text("Sign here with your mouse or trackpad").foregroundStyle(.gray).allowsHitTesting(false)
            }
        case .type:
            if let image = SignatureMaker.typed(text, font: font, color: color) { preview(image) }
        case .photo:
            if let photo { preview(photo) }
        }
    }

    private func preview(_ image: CGImage) -> some View {
        Image(decorative: image, scale: 1).resizable().scaledToFit().padding(24)
    }

    private var inkColors: some View {
        ForEach([("Black", RGB.black), ("Blue", .blue)], id: \.0) { name, c in
            ColorDot(name: name, color: c, selected: color == c) { color = c }
        }
    }

    private var isEmpty: Bool {
        switch mode {
        case .draw: return strokes.isEmpty
        case .type: return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .photo: return photo == nil
        }
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        photo = (try? Data(contentsOf: url)).flatMap(SignatureMaker.imported)
        problem = photo == nil ? "Couldn’t find a signature in that image. Try dark ink on plain white paper." : nil
    }

    private func save() {
        let image: CGImage?
        switch mode {
        case .draw: image = SignatureMaker.drawn(strokes, width: 3, color: color, pad: pad)
        case .type: image = SignatureMaker.typed(text, font: font, color: color)
        case .photo: image = photo
        }
        guard let image else { problem = "There’s nothing to save yet."; return }
        do { try SignatureStore.shared.add(image); dismiss() } catch { problem = error.localizedDescription }
    }
}

struct ColorDot: View {
    let name: String
    let color: RGB
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle().fill(Color(nsColor: color.nsColor)).frame(width: 16, height: 16)
                .overlay { Circle().strokeBorder(Color.secondary.opacity(0.5), lineWidth: 0.5) }
                .padding(3)
                .overlay { if selected { Circle().strokeBorder(Color.accentColor, lineWidth: 2) } }
        }
        .buttonStyle(.plain).help(name).accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SignaturePad: NSViewRepresentable {
    @Binding var strokes: [[CGPoint]]
    let color: RGB

    func makeNSView(context: Context) -> SignaturePadView { SignaturePadView() }
    func updateNSView(_ v: SignaturePadView, context: Context) {
        v.strokes = strokes
        v.color = color
        v.changed = { strokes = $0 }
        v.needsDisplay = true
    }
}

final class SignaturePadView: NSView {
    var strokes: [[CGPoint]] = []
    var color: RGB = .black
    var changed: ([[CGPoint]]) -> Void = { _ in }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        for s in strokes { Markup(kind: .ink, rect: .zero, points: s, size: 3, color: color).draw(in: ctx) }
    }

    override func mouseDown(with event: NSEvent) {
        strokes.append([convert(event.locationInWindow, from: nil)])
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard !strokes.isEmpty else { return }
        strokes[strokes.count - 1].append(convert(event.locationInWindow, from: nil))
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) { changed(strokes) }
}

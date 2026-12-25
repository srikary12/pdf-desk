import SwiftUI
import UniformTypeIdentifiers

let fileColors: [Color] = [.blue, .orange, .green, .pink, .teal, .purple, .brown, .indigo]
func fileColor(_ f: SourceFile) -> Color { fileColors[f.colorIndex % fileColors.count] }

struct PagesView: View {
    @EnvironmentObject private var store: Store
    @ViewState private var targeted = false
    @ViewState private var size: CGFloat = 150
    @FocusState private var gridFocused: Bool

    var body: some View {
        Group {
            if store.pages.isEmpty {
                DropPrompt(title: "Drop PDFs or images here",
                           detail: "Every page appears side by side. Drag to reorder, then save them as one PDF.",
                           targeted: targeted, choose: store.chooseFiles)
                    .onDrop(of: [.fileURL], isTargeted: $targeted) { p in dropAtEnd(p) }
            } else {
                VStack(spacing: 0) {
                    fileBar
                    Divider()
                    grid
                    Divider()
                    bottomBar
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { store.rotate(-90) } label: { Label("Rotate Left", systemImage: "rotate.left") }
                    .help("Rotate selected pages left").disabled(store.selection.isEmpty)
                Button { store.rotate(90) } label: { Label("Rotate Right", systemImage: "rotate.right") }
                    .help("Rotate selected pages right").disabled(store.selection.isEmpty)
                Button { store.deleteSelection() } label: { Label("Remove", systemImage: "trash") }
                    .help("Remove selected pages").disabled(store.selection.isEmpty)
                Button("Move to Sign") { store.movePagesToSign(Set(store.pages.map(\.id))) }
                    .help("Continue in the Sign tab with all of these pages").disabled(store.pages.isEmpty || store.busy)
                Button("Save PDF…") { store.startSaving() }.disabled(store.pages.isEmpty)
            }
        }
    }

    private var fileBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.files) { file in
                    let ids = store.pages.filter { $0.source.id == file.id }.map(\.id)
                    HStack(spacing: 0) {
                        HStack(spacing: 6) {
                            Circle().fill(fileColor(file)).frame(width: 8, height: 8)
                            Text(file.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: 200)
                            Text("\(ids.count)").foregroundStyle(.secondary).monospacedDigit()
                        }
                        .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 5)
                        .contentShape(Rectangle())
                        .onTapGesture { store.selection = Set(ids); gridFocused = true }
                        .onDrag { store.dragging = ids; return NSItemProvider(object: "pages" as NSString) }
                        .help("Click to select this file’s pages, or drag to move them all")
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        RemoveButton(label: "Remove “\(file.name)”") { store.remove(Set(ids)) }
                            .padding(.trailing, 7)
                    }
                    .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                    .contextMenu {
                        Button("Move to Sign") { store.movePagesToSign(Set(ids)) }
                        Divider()
                        Button("Move to Start") { store.move(ids, to: 0) }
                        Button("Move to End") { store.move(ids, to: store.pages.count) }
                        Divider()
                        Button("Remove File") { store.remove(Set(ids)) }
                    }
                }
                Button { store.chooseFiles() } label: { Label("Add Files", systemImage: "plus") }
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: size, maximum: size + 60), spacing: 14)], spacing: 16) {
                ForEach(Array(store.pages.enumerated()), id: \.element.id) { i, page in
                    PageCell(page: page, number: i + 1, index: i, size: size, focus: { gridFocused = true })
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, minHeight: 300, alignment: .top)
            .background {
                Color.clear.contentShape(Rectangle()).onTapGesture { store.selection = []; gridFocused = true }
            }
        }
        .onDrop(of: [.fileURL, .text], isTargeted: nil) { p in dropAtEnd(p) }
        .focusable()
        .focusEffectDisabled()
        .focused($gridFocused)
        .onDeleteCommand { store.deleteSelection() }
        .onCommand(#selector(NSResponder.selectAll(_:))) { store.selection = Set(store.pages.map(\.id)) }
        .onAppear { gridFocused = true }
    }

    private var bottomBar: some View {
        HStack {
            Text(store.selection.isEmpty
                 ? "\(store.pages.count) page\(store.pages.count == 1 ? "" : "s")"
                 : "\(store.selection.count) of \(store.pages.count) selected")
                .monospacedDigit()
            Text("Double-click a page to write, sign, highlight or redact")
            Spacer()
            if store.busy { ProgressView().controlSize(.small) }
            Image(systemName: "photo").imageScale(.small)
            Slider(value: $size, in: 100...300).frame(width: 110).accessibilityLabel("Thumbnail size")
        }
        .font(.callout).foregroundStyle(.secondary)
        .padding(.horizontal, 14).padding(.vertical, 7)
    }

    private func dropAtEnd(_ providers: [NSItemProvider]) -> Bool {
        if providers.contains(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) {
            Task { store.add(await urls(from: providers)) }
        } else if !store.dragging.isEmpty {
            store.move(store.dragging, to: store.pages.count)
        }
        store.dragging = []
        return true
    }
}

struct PageCell: View {
    @EnvironmentObject private var store: Store
    let page: PageItem
    let number: Int
    let index: Int
    let size: CGFloat
    let focus: () -> Void
    @ViewState private var dropSide: HorizontalEdge?
    @ViewState private var hovering = false

    private var selected: Bool { store.selection.contains(page.id) }

    var body: some View {
        VStack(spacing: 6) {
            Thumbnail(page: page, side: size)
                .padding(6)
                .background(selected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .overlay {
                    if selected { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2) }
                }
            HStack(spacing: 5) {
                Circle().fill(fileColor(page.source)).frame(width: 7, height: 7)
                Text("\(number)").monospacedDigit()
            }
            .font(.callout)
        }
        .contentShape(Rectangle())
        .overlay(alignment: dropSide == .trailing ? .trailing : .leading) {
            if dropSide != nil {
                Capsule().fill(Color.accentColor).frame(width: 3)
                    .offset(x: dropSide == .trailing ? 8 : -8)
            }
        }
        .onTapGesture { store.click(page.id, modifiers: NSEvent.modifierFlags); focus() }
        .simultaneousGesture(TapGesture(count: 2).onEnded { store.editing = page.id })
        .onDrag {
            if !selected { store.selection = [page.id] }
            store.dragging = store.pages.map(\.id).filter(store.selection.contains)
            return NSItemProvider(object: "pages" as NSString)
        }
        .onDrop(of: [.fileURL, .text], delegate: CellDrop(store: store, index: index, width: size, side: $dropSide))
        // Outside the gestures above, so clicking it never selects, drags or opens the page.
        .overlay(alignment: .topTrailing) {
            if hovering { RemoveButton(label: "Remove this page") { store.remove([page.id]) }.padding(3) }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Edit Page") { store.editing = page.id }
            Button("Rotate Left") { store.rotate(-90, only: page.id) }
            Button("Rotate Right") { store.rotate(90, only: page.id) }
            Divider()
            Button("Remove Page") { store.remove([page.id]) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Page \(number), from \(page.source.name)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { store.click(page.id, modifiers: []) }
        .accessibilityAction(named: "Edit") { store.editing = page.id }
        .accessibilityAction(named: "Remove") { store.remove([page.id]) }
    }
}

private struct CellDrop: DropDelegate {
    let store: Store
    let index: Int
    let width: CGFloat
    @Binding var side: HorizontalEdge?

    func dropUpdated(info: DropInfo) -> DropProposal? {
        side = info.location.x > width / 2 ? .trailing : .leading
        return DropProposal(operation: info.hasItemsConforming(to: [.fileURL]) ? .copy : .move)
    }
    func dropExited(info: DropInfo) { side = nil }
    func performDrop(info: DropInfo) -> Bool {
        let target = info.location.x > width / 2 ? index + 1 : index
        side = nil
        if info.hasItemsConforming(to: [.fileURL]) {
            let providers = info.itemProviders(for: [.fileURL])
            Task { store.add(await urls(from: providers), at: target) }
        } else {
            store.move(store.dragging, to: target)
        }
        store.dragging = []
        return true
    }
}

struct Thumbnail: View {
    let page: PageItem
    let side: CGFloat
    @ViewState private var image: CGImage?

    private struct RenderKey: Hashable { let id: UUID; let rotation: Int; let markups: [Markup]; let pixels: Int }

    var body: some View {
        let s = page.displaySize, k = side / max(s.width, s.height, 1)
        ZStack {
            Color.white
            if let image { Image(decorative: image, scale: 1).resizable() }
        }
        .frame(width: s.width * k, height: s.height * k)
        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        .frame(width: side, height: side)
        .task(id: RenderKey(id: page.id, rotation: page.rotation, markups: page.markups,
                            pixels: side > 180 ? 640 : 380)) {
            let page = page, pixels: CGFloat = side > 180 ? 640 : 380
            let new = try? await PDFEngine.run { PDFEngine.render(page, maxSide: pixels) }
            if !Task.isCancelled, let new { image = new }
        }
    }
}

struct PasswordSheet: View {
    @EnvironmentObject private var store: Store
    @ViewState private var password = ""
    @ViewState private var wrong = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(store.lockedFiles.count == 1 ? "This PDF needs a password" : "\(store.lockedFiles.count) PDFs need a password")
                .font(.headline)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(store.lockedFiles) { Text($0.name).lineLimit(1).truncationMode(.middle) }
            }
            .foregroundStyle(.secondary)
            SecureField("Password", text: $password).onSubmit(submit)
            if wrong { Text("That password didn’t open any of these files.").font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Skip") { store.lockedFiles = [] }.keyboardShortcut(.cancelAction)
                Button("Unlock", action: submit).keyboardShortcut(.defaultAction).disabled(password.isEmpty)
            }
        }
        .padding(20).frame(width: 380)
    }

    private func submit() {
        guard !password.isEmpty else { return }
        Task {
            wrong = !(await store.unlockWaiting(password))
            password = ""
        }
    }
}

struct ExportSheet: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @ViewState private var onlySelected = false
    @ViewState private var protect = false
    @ViewState private var password = ""
    @ViewState private var again = ""
    @ViewState private var signs = false
    @ViewState private var choice = SigningChoice()

    private var asciiOnly: Bool { password.unicodeScalars.allSatisfy { (32...126).contains($0.value) } }
    private var ready: Bool { (!signs || choice.identity != nil) && passwordReady }
    private var passwordReady: Bool { !protect || (!password.isEmpty && password == again && asciiOnly) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Save as PDF").font(.headline)
            Picker("Pages", selection: $onlySelected) {
                Text("All \(store.pages.count)").tag(false)
                if !store.selection.isEmpty { Text("Only the \(store.selection.count) selected").tag(true) }
            }
            .pickerStyle(.radioGroup)
            Toggle("Protect with a password", isOn: $protect).disabled(signs)
            if protect {
                SecureField("Password", text: $password)
                SecureField("Repeat password", text: $again)
                if !asciiOnly {
                    Text("Use plain English letters, numbers and symbols only.").font(.callout).foregroundStyle(.red)
                } else if !again.isEmpty && password != again {
                    Text("The passwords don’t match.").font(.callout).foregroundStyle(.red)
                }
            }
            Toggle("Add a digital signature", isOn: $signs).disabled(protect)
                .help("Proves who saved the file and shows if it’s changed later. Can’t be combined with a password.")
            if signs { SigningOptions(choice: $choice).padding(.leading, 20) }
            if store.files.contains(where: \.looksSigned) {
                Text("These pages come from a digitally signed PDF. The saved copy won’t keep that signature. To add yours alongside it, open the original in the Sign tab.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if store.pages.contains(where: { $0.markups.contains(where: \.destroysContent) }) {
                Text("Pages with redacted or erased areas are saved as images, so what’s underneath is gone for good. Text on those pages can’t be selected.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save…") {
                    let pw = protect ? password : nil, sel = onlySelected, sign = signs ? choice : nil
                    dismiss()
                    Task { await store.export(onlySelected: sel, password: pw, signing: sign) }
                }
                .keyboardShortcut(.defaultAction).disabled(!ready)
            }
        }
        .padding(20).frame(width: signs ? 460 : 380)
    }
}

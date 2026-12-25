import SwiftUI

@main
struct PDFDeskApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var store = Store.shared

    var body: some Scene {
        Window("PDF Desk", id: "main") {
            RootView()
                .environmentObject(store)
                .frame(minWidth: 760, minHeight: 520)
        }
        .defaultSize(width: 1040, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Files…") { store.chooseFiles() }.keyboardShortcut("o")
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save PDF…") { store.startSaving() }
                    .keyboardShortcut("s")
                    .disabled(!(store.section == .pages && !store.pages.isEmpty || store.section == .sign && store.signing != nil))
            }
            CommandGroup(replacing: .undoRedo) {
                // While typing, undo belongs to the text field rather than the pages.
                Button("Undo") { if let t = typing { t.undoManager?.undo() } else { store.undo() } }
                    .keyboardShortcut("z")
                Button("Redo") { if let t = typing { t.undoManager?.redo() } else { store.redo() } }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
            }
        }
    }

    private var typing: NSTextView? { NSApp.keyWindow?.firstResponder as? NSTextView }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        Store.shared.receive(urls.filter(\.isFileURL))
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Store.shared.finishTyping()
        guard Store.shared.hasUnsavedChanges else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit without saving?"
        alert.informativeText = "Your changes haven’t been saved as a PDF. Your original files are unchanged."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Without Saving")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }
}

struct RootView: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        Group {
            if store.section == .unlock {
                UnlockView()
            } else if store.section == .sign {
                SignView()
            } else if store.section == .verify {
                VerifyView()
            } else if let i = store.pages.firstIndex(where: { $0.id == store.editing }) {
                editor(i)
            } else {
                PagesView()
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Section", selection: $store.section) {
                    ForEach(Store.Section.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        }
        .alert("Something went wrong", isPresented: Binding(get: { store.message != nil },
                                                            set: { if !$0 { store.message = nil } })) {
            Button("OK") {}
        } message: { Text(store.message ?? "") }
        .sheet(isPresented: Binding(get: { store.section == .pages && !store.lockedFiles.isEmpty }, set: { _ in })) {
            PasswordSheet()
        }
        .sheet(isPresented: $store.showExport) { ExportSheet() }
    }

    private func editor(_ i: Int) -> some View {
        let page = store.pages[i]
        return PageEditor(page: page, index: i, count: store.pages.count,
                          go: { if store.pages.indices.contains(i + $0) { store.editing = store.pages[i + $0].id } },
                          commit: { store.setMarkups($0, for: page.id) })
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button { store.editing = nil } label: { Label("All Pages", systemImage: "square.grid.2x2") }
                        .labelStyle(.titleAndIcon).help("Back to all pages")
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { store.rotate(-90, only: page.id) } label: { Label("Rotate Left", systemImage: "rotate.left") }
                    Button { store.rotate(90, only: page.id) } label: { Label("Rotate Right", systemImage: "rotate.right") }
                    Button("Save PDF…") { store.startSaving() }
                }
            }
    }
}

/// Takes a file or page out of PDF Desk. Never touches the file on disk.
struct RemoveButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color(white: 0.45))
                .imageScale(.large).contentShape(Circle())
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}

/// Sends what's open here to another tab.
struct MoveMenu: View {
    var title = "Move To"
    let targets: [Store.Section]
    let action: (Store.Section) -> Void

    var body: some View {
        Menu(title) {
            ForEach(targets, id: \.self) { t in Button(t.title) { action(t) } }
        }
        .fixedSize()
    }
}

struct DropPrompt: View {
    let title: String
    let detail: String
    let targeted: Bool
    let choose: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Text(title).font(.title2.weight(.semibold))
            Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
            Button("Choose Files…", action: choose).controlSize(.large).padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(targeted ? Color.accentColor : Color.secondary.opacity(0.35),
                              style: StrokeStyle(lineWidth: targeted ? 2 : 1, dash: [6, 5]))
        }
        .padding(24)
    }
}

/// `@State` is a macro in recent SDKs and its plugin ships only with full Xcode.
/// Naming the type directly keeps the app buildable with just the Command Line Tools.
typealias ViewState<Value> = SwiftUI.State<Value>

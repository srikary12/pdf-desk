import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct LockedFile: Identifiable {
    let id = UUID()
    let name: String
    let url: URL?
    let data: Data
}

struct UnlockJob: Identifiable {
    enum Status: Equatable {
        case locked, restricted, notProtected, wrongPassword, saved(URL), failed(String)
    }
    let id = UUID()
    let url: URL
    var data: Data
    var status: Status
    var name: String { url.lastPathComponent }
    var needsWork: Bool { [.locked, .restricted, .wrongPassword].contains(status) }
}

/// The file open in the Signatures tab.
struct CheckedFile {
    let name: String
    let url: URL?
    let data: Data
    var reports: [SignatureReport] = []
    var problem: String?
}

@MainActor
final class Store: ObservableObject {
    static let shared = Store()

    enum Section: Hashable { case unlock, pages, signatures }
    @Published var section: Section = .unlock
    @Published var message: String?
    @Published var busy = false

    // MARK: Pages workspace

    @Published private(set) var pages: [PageItem] = []
    @Published var selection: Set<UUID> = []
    @Published var editing: UUID?
    @Published var lockedFiles: [LockedFile] = []
    @Published var showExport = false
    @Published var dragging: [UUID] = []
    @Published private var undoStack: [[PageItem]] = []
    @Published private var redoStack: [[PageItem]] = []
    private(set) var hasUnsavedChanges = false
    private var anchor: UUID?
    private var nextColor = 0

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    var files: [SourceFile] {
        var seen = Set<UUID>()
        return pages.compactMap { seen.insert($0.source.id).inserted ? $0.source : nil }
    }

    func change(_ edit: (inout [PageItem]) -> Void) {
        undoStack.append(pages)
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack = []
        edit(&pages)
        afterChange()
    }

    func undo() {
        guard let last = undoStack.popLast() else { return }
        redoStack.append(pages); pages = last; afterChange()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(pages); pages = next; afterChange()
    }

    private func afterChange() {
        hasUnsavedChanges = !pages.isEmpty
        selection.formIntersection(pages.map(\.id))
        if let e = editing, !pages.contains(where: { $0.id == e }) { editing = nil }
    }

    func click(_ id: UUID, modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.command) {
            if selection.remove(id) == nil { selection.insert(id) }
            anchor = id
        } else if modifiers.contains(.shift), let anchor,
                  let a = pages.firstIndex(where: { $0.id == anchor }),
                  let b = pages.firstIndex(where: { $0.id == id }) {
            selection = Set(pages[min(a, b)...max(a, b)].map(\.id))
        } else {
            selection = [id]
            anchor = id
        }
    }

    func rotate(_ degrees: Int, only id: UUID? = nil) {
        let ids = id.map { [$0] } ?? selection
        guard !ids.isEmpty else { return }
        change { pages in
            for i in pages.indices where ids.contains(pages[i].id) { pages[i].extraRotation += degrees }
        }
    }

    func deleteSelection() {
        guard !selection.isEmpty, editing == nil else { return }
        let ids = selection
        change { $0.removeAll { ids.contains($0.id) } }
    }

    /// Moves pages so they sit before the page at `index` in the current order.
    func move(_ ids: [UUID], to index: Int) {
        let set = Set(ids)
        let moving = pages.filter { set.contains($0.id) }
        let target = index - pages.prefix(index).filter { set.contains($0.id) }.count
        var result = pages.filter { !set.contains($0.id) }
        result.insert(contentsOf: moving, at: min(target, result.count))
        guard result.map(\.id) != pages.map(\.id) else { return }
        change { $0 = result }
    }

    func setMarkups(_ markups: [Markup], for id: UUID) {
        guard let i = pages.firstIndex(where: { $0.id == id }), pages[i].markups != markups else { return }
        change { $0[i].markups = markups }
    }

    // MARK: Adding files

    func add(_ urls: [URL], at index: Int? = nil) {
        guard !urls.isEmpty else { return }
        section = .pages
        busy = true
        Task {
            var insertAt = index
            var problems: [String] = []
            for url in urls {
                let name = url.lastPathComponent
                let color = nextColor
                do {
                    let loaded: (SourceFile, [PageItem])? = try await PDFEngine.run {
                        var data = try Data(contentsOf: url)
                        if PDFEngine.isImage(url) {
                            guard let d = try PDFEngine.documentFromImage(data).dataRepresentation() else {
                                throw PDFEngineError.unreadable
                            }
                            data = d
                        } else {
                            let doc = try PDFEngine.open(data)
                            if doc.isLocked { return nil }
                            if doc.isEncrypted { data = try PDFEngine.unlock(data, password: "") }
                        }
                        let file = try SourceFile(name: name, url: url, colorIndex: color, data: data)
                        return (file, PDFEngine.pages(of: file))
                    }
                    if let (_, items) = loaded {
                        nextColor += 1
                        insert(items, at: &insertAt)
                    } else {
                        lockedFiles.append(LockedFile(name: name, url: url, data: try Data(contentsOf: url)))
                    }
                } catch {
                    problems.append("\(name): \(error.localizedDescription)")
                }
            }
            busy = false
            if !problems.isEmpty { message = problems.joined(separator: "\n") }
        }
    }

    private func insert(_ items: [PageItem], at index: inout Int?) {
        let i = min(index ?? pages.count, pages.count)
        change { $0.insert(contentsOf: items, at: i) }
        if index != nil { index = i + items.count }
    }

    /// Tries the password on every waiting file. Returns false if none opened.
    func unlockWaiting(_ password: String) async -> Bool {
        var opened = false
        for locked in lockedFiles {
            let color = nextColor
            guard let items = try? await PDFEngine.run({
                let data = try PDFEngine.unlock(locked.data, password: password)
                return PDFEngine.pages(of: try SourceFile(name: locked.name, url: locked.url, colorIndex: color, data: data))
            }) else { continue }
            nextColor += 1
            opened = true
            var end: Int?
            insert(items, at: &end)
            lockedFiles.removeAll { $0.id == locked.id }
        }
        return opened
    }

    // MARK: Saving

    var suggestedName: String {
        let f = files
        let base = f.first.map { ($0.name as NSString).deletingPathExtension } ?? "Document"
        return f.count > 1 ? "\(base) (merged).pdf" : "\(base) (edited).pdf"
    }

    func export(onlySelected: Bool, password: String?, signing: SigningChoice? = nil) async {
        let items = onlySelected ? pages.filter { selection.contains($0.id) } : pages
        busy = true
        defer { busy = false }
        do {
            var data = try await PDFEngine.run { try PDFEngine.build(items, password: password) }
            if let signing { data = try await sign(data, signing) }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            panel.nameFieldStringValue = suggestedName
            panel.directoryURL = files.first?.url?.deletingLastPathComponent()
            guard await panel.begin() == .OK, let url = panel.url else { return }
            try data.write(to: url, options: .atomic)
            if !onlySelected { hasUnsavedChanges = false }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            message = error.localizedDescription
        }
    }

    // MARK: Signatures tab

    @Published private(set) var checked: CheckedFile?

    func check(_ url: URL) {
        section = .signatures
        do { checked = CheckedFile(name: url.lastPathComponent, url: url, data: try Data(contentsOf: url)); recheck() }
        catch { message = error.localizedDescription }
    }

    func recheck() {
        guard let file = checked else { return }
        let known = IdentityStore.shared.remembered, mine = IdentityStore.shared.ownFingerprints
        Task {
            let result = try? await PDFEngine.run { () -> CheckedFile in
                var f = file
                do {
                    let pdf = try PDFFile(file.data)
                    if pdf.isEncrypted {
                        f.problem = "This PDF is password-protected, so its signatures can’t be checked here. You can unlock a copy, but unlocking removes any signatures."
                    } else { f.reports = DigitalVerifier.check(pdf, known: known, mine: mine) }
                } catch { f.problem = "This file’s structure couldn’t be read reliably, so any signatures in it can’t be checked." }
                return f
            }
            if let result, checked?.data == file.data { checked = result }
        }
    }

    private func sign(_ data: Data, _ choice: SigningChoice) async throws -> Data {
        let ids = IdentityStore.shared
        guard let identity = ids.identities.first(where: { $0.id == choice.identity }) else { throw SigningError.badCertificate }
        let extra = choice.postQuantum ? try ids.postQuantumSigner(for: identity) : nil
        return try await PDFEngine.run {
            try DigitalSigning.sign(data, with: try identity.makeSigner(), postQuantum: extra, reason: choice.reason)
        }
    }

    func signChecked(_ choice: SigningChoice) async {
        guard let file = checked else { return }
        busy = true
        defer { busy = false }
        do {
            let data = try await sign(file.data, choice)
            guard let url = try await save(data, name: base(file.name).replacingOccurrences(of: " (signed)", with: "") + " (signed).pdf", near: file.url) else { return }
            check(url)
        } catch { message = error.localizedDescription }
    }

    func saveSignedVersion(_ report: SignatureReport) {
        guard let file = checked else { return }
        Task {
            do { _ = try await save(file.data.prefix(report.signedLength), name: base(file.name) + " (as signed).pdf", near: file.url) }
            catch { message = error.localizedDescription }
        }
    }

    private func base(_ name: String) -> String { (name as NSString).deletingPathExtension }

    private func save(_ data: Data, name: String, near: URL?) async throws -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = name
        panel.directoryURL = near?.deletingLastPathComponent()
        guard await panel.begin() == .OK, let url = panel.url else { return nil }
        try data.write(to: url, options: .atomic)
        return url
    }

    // MARK: Unlock tab

    @Published var jobs: [UnlockJob] = []

    func addJobs(_ urls: [URL]) {
        section = .unlock
        Task {
            for url in urls where !jobs.contains(where: { $0.url == url && $0.needsWork }) {
                do {
                    let (data, status) = try await PDFEngine.run { () -> (Data, UnlockJob.Status) in
                        let data = try Data(contentsOf: url)
                        let doc = try PDFEngine.open(data)
                        return (data, doc.isLocked ? .locked : doc.isEncrypted ? .restricted : .notProtected)
                    }
                    jobs.append(UnlockJob(url: url, data: data, status: status))
                } catch {
                    jobs.append(UnlockJob(url: url, data: Data(), status: .failed(error.localizedDescription)))
                }
            }
        }
    }

    /// Returns true when nothing is left to unlock, so the password field can be cleared.
    func unlockJobs(password: String) async -> Bool {
        busy = true
        var ready: [(id: UUID, url: URL, data: Data)] = []
        for job in jobs where job.needsWork {
            do {
                let out = try await PDFEngine.run { try PDFEngine.unlock(job.data, password: password) }
                ready.append((job.id, job.url, out))
            } catch PDFEngineError.wrongPassword {
                setStatus(job.id, .wrongPassword)
            } catch {
                setStatus(job.id, .failed(error.localizedDescription))
            }
        }
        busy = false
        guard !ready.isEmpty else { return false }

        func outputName(_ url: URL) -> String { url.deletingPathExtension().lastPathComponent + " (unlocked)" }
        if ready.count == 1 {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            panel.nameFieldStringValue = outputName(ready[0].url) + ".pdf"
            panel.directoryURL = ready[0].url.deletingLastPathComponent()
            guard await panel.begin() == .OK, let url = panel.url else { return false }
            write(ready[0].data, to: url, job: ready[0].id)
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "Save Here"
            panel.message = "Choose where to save \(ready.count) unlocked copies."
            panel.directoryURL = ready[0].url.deletingLastPathComponent()
            guard await panel.begin() == .OK, let folder = panel.url else { return false }
            for item in ready {
                // Never overwrite something that's already there.
                var url = folder.appendingPathComponent(outputName(item.url) + ".pdf"), n = 2
                while FileManager.default.fileExists(atPath: url.path) {
                    url = folder.appendingPathComponent(outputName(item.url) + " \(n).pdf"); n += 1
                }
                write(item.data, to: url, job: item.id)
            }
        }
        return !jobs.contains(where: \.needsWork)
    }

    private func write(_ data: Data, to url: URL, job: UUID) {
        do {
            try data.write(to: url, options: .atomic)
            setStatus(job, .saved(url))
        } catch {
            setStatus(job, .failed(error.localizedDescription))
        }
    }

    private func setStatus(_ id: UUID, _ status: UnlockJob.Status) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[i].status = status
        if case .saved = status { jobs[i].data = Data() }
    }

    // MARK: Choosing files

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = section != .signatures
        panel.allowedContentTypes = section == .pages ? [.pdf, .image] : [.pdf]
        guard panel.runModal() == .OK else { return }
        receive(panel.urls)
    }

    func receive(_ urls: [URL], at index: Int? = nil) {
        switch section {
        case .unlock: addJobs(urls)
        case .pages: add(urls, at: index)
        case .signatures: if let url = urls.first { check(url) }
        }
    }
}

/// Reads dropped files, keeping the order they were dropped in.
func urls(from providers: [NSItemProvider]) async -> [URL] {
    var result: [URL] = []
    for p in providers where p.canLoadObject(ofClass: URL.self) {
        let url: URL? = await withCheckedContinuation { c in
            _ = p.loadObject(ofClass: URL.self) { url, _ in c.resume(returning: url) }
        }
        if let url { result.append(url) }
    }
    return result
}

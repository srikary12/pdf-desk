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

/// A file on its way into a tab: chosen, dropped, or moved from another tab.
struct Incoming {
    let name: String
    let url: URL?
    var data: Data?

    init(_ url: URL) { name = url.lastPathComponent; self.url = url }
    init(name: String, url: URL?, data: Data) { self.name = name; self.url = url; self.data = data }

    func read() throws -> Data {
        if let data { return data }
        guard let url else { throw PDFEngineError.unreadable }
        return try Data(contentsOf: url)
    }
}

/// The file open in the Sign tab.
struct SigningFile: Identifiable {
    let id = UUID()
    let name: String
    let url: URL?
    var pages: [PageItem]
    var index = 0
    var unsaved = false
    var undo: [[PageItem]] = []
    var redo: [[PageItem]] = []

    mutating func show(_ new: [PageItem]) {
        // Turn to the page that changed, so undo never happens out of sight.
        if let i = new.indices.first(where: { new[$0].markups != pages[$0].markups }) { index = i }
        pages = new
        unsaved = pages.untouchedData == nil
    }
}

/// The file open in the Verify tab.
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

    enum Section: Hashable, CaseIterable {
        case unlock, pages, sign, verify
        var title: String {
            switch self {
            case .unlock: return "Unlock"; case .pages: return "Merge & Edit"
            case .sign: return "Sign"; case .verify: return "Verify"
            }
        }
    }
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
    private var pagesUnsaved = false
    var hasUnsavedChanges: Bool { pagesUnsaved || signing?.unsaved == true }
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

    /// Keeps text that's still being typed. Call before saving, moving or closing a file.
    func finishTyping() {
        for w in NSApp.windows where w.firstResponder is NSTextView { w.makeFirstResponder(nil) }
    }

    /// Opens the save sheet for the current tab.
    func startSaving() {
        finishTyping()
        if section == .sign { showSigning = signing != nil } else { showExport = !pages.isEmpty }
    }

    func undo() {
        if section == .sign {
            guard var f = signing, let last = f.undo.popLast() else { return }
            f.redo.append(f.pages); f.show(last); signing = f
        }
        guard section == .pages else { return }
        guard let last = undoStack.popLast() else { return }
        redoStack.append(pages); pages = last; afterChange()
    }

    func redo() {
        if section == .sign {
            guard var f = signing, let next = f.redo.popLast() else { return }
            f.undo.append(f.pages); f.show(next); signing = f
        }
        guard section == .pages else { return }
        guard let next = redoStack.popLast() else { return }
        undoStack.append(pages); pages = next; afterChange()
    }

    private func afterChange() {
        pagesUnsaved = !pages.isEmpty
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
        remove(selection)
    }

    func remove(_ ids: Set<UUID>) {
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

    func add(_ urls: [URL], at index: Int? = nil) { add(urls.map(Incoming.init), at: index) }

    func add(_ incoming: [Incoming], at index: Int? = nil) {
        guard !incoming.isEmpty else { return }
        section = .pages
        busy = true
        Task {
            var insertAt = index
            var problems: [String] = []
            for file in incoming {
                let name = file.name, url = file.url
                let color = nextColor
                do {
                    let (original, items): (Data, [PageItem]?) = try await PDFEngine.run {
                        let original = try file.read()
                        var data = original
                        if let url, PDFEngine.isImage(url) {
                            guard let d = try PDFEngine.documentFromImage(data).dataRepresentation() else {
                                throw PDFEngineError.unreadable
                            }
                            data = d
                        } else {
                            let doc = try PDFEngine.open(data)
                            if doc.isLocked { return (original, nil) }
                            if doc.isEncrypted { data = try PDFEngine.unlock(data, password: "") }
                        }
                        return (original, PDFEngine.pages(of: try SourceFile(name: name, url: url, colorIndex: color, data: data)))
                    }
                    if let items {
                        nextColor += 1
                        insert(items, at: &insertAt)
                    } else {
                        lockedFiles.append(LockedFile(name: name, url: url, data: original))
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
            if !onlySelected { pagesUnsaved = false }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            message = error.localizedDescription
        }
    }

    // MARK: Sign tab

    @Published private(set) var signing: SigningFile?
    @Published var showSigning = false

    func openForSigning(_ file: Incoming) {
        finishTyping()
        section = .sign
        guard mayReplaceSigning() else { return }
        let color = nextColor
        nextColor += 1
        busy = true
        Task {
            defer { busy = false }
            do {
                let pages: [PageItem]? = try await PDFEngine.run {
                    let data = try file.read()
                    let doc = try PDFEngine.open(data)
                    if doc.isLocked || doc.isEncrypted { return nil }
                    return PDFEngine.pages(of: try SourceFile(name: file.name, url: file.url, colorIndex: color, data: data))
                }
                if let pages {
                    signing = SigningFile(name: file.name, url: file.url, pages: pages)
                } else if let url = file.url,
                          Self.confirm("“\(file.name)” is protected", "Unlock it first. You can then send it straight to Sign from the Unlock tab.", "Go to Unlock") {
                    addJobs([url])
                }
            } catch { message = "\(file.name): \(error.localizedDescription)" }
        }
    }

    func turnSigningPage(_ step: Int) {
        guard let f = signing, f.pages.indices.contains(f.index + step) else { return }
        signing?.index += step
    }

    func setSigningMarkups(_ markups: [Markup], for id: UUID) {
        guard var f = signing, let i = f.pages.firstIndex(where: { $0.id == id }), f.pages[i].markups != markups else { return }
        f.undo.append(f.pages)
        f.redo = []
        f.pages[i].markups = markups
        f.unsaved = true
        signing = f
    }

    func closeSigning() { finishTyping(); if mayReplaceSigning() { signing = nil } }

    private func mayReplaceSigning() -> Bool {
        guard let f = signing, f.unsaved else { return true }
        return Self.confirm("Close “\(f.name)” without saving?", "What you’ve added to it in the Sign tab will be lost. The original file is unchanged.", "Close Without Saving")
    }

    /// Saves the file in the Sign tab, digitally signed if `choice` is given.
    func saveSigning(_ choice: SigningChoice?) async {
        guard let file = signing else { return }
        busy = true
        defer { busy = false }
        do {
            var data: Data
            if let same = file.pages.untouchedData { data = same }
            else { data = try await PDFEngine.run { try PDFEngine.build(file.pages, password: nil) } }
            if let choice { data = try await sign(data, choice) }
            let name = base(file.name).replacingOccurrences(of: " (signed)", with: "") + " (signed).pdf"
            guard let url = try await save(data, name: name, near: file.url) else { return }
            if choice != nil {
                // Close it, so signing again starts from the signed copy and keeps this signature.
                if signing?.id == file.id { signing = nil }
                check(Incoming(url))
            } else {
                if signing?.id == file.id { signing?.unsaved = false }
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        } catch { message = error.localizedDescription }
    }

    // MARK: Moving between tabs

    private func deliver(_ files: [Incoming], to target: Section) {
        switch target {
        case .unlock: addJobs(files.compactMap(\.url))
        case .pages: add(files)
        case .sign: if let f = files.first { openForSigning(f) }
        case .verify: if let f = files.first { check(f) }
        }
    }

    /// Moves pages from Merge & Edit to Sign. Undo in Merge & Edit brings them back there.
    func movePagesToSign(_ ids: Set<UUID>) {
        let moving = pages.filter { ids.contains($0.id) }
        guard let first = moving.first, mayReplaceSigning() else { return }
        let whole = Set(moving.map(\.source.id)).count == 1
        let name = moving.untouchedData != nil ? first.source.name : whole ? (base(first.source.name) + " (edited).pdf") : suggestedName
        var f = SigningFile(name: name, url: first.source.url, pages: renewed(moving))
        f.unsaved = f.pages.untouchedData == nil
        editing = nil
        remove(ids)
        signing = f
        section = .sign
    }

    func moveSigning(to target: Section) {
        finishTyping()
        guard let f = signing else { return }
        switch target {
        case .pages:
            change { $0 += renewed(f.pages) }
            section = .pages
        case .verify:
            guard let data = f.pages.untouchedData else { return }
            check(Incoming(name: f.name, url: f.url, data: data))
        case .unlock, .sign: return
        }
        signing = nil
    }

    func moveChecked(to target: Section) {
        guard let f = checked else { return }
        checked = nil
        deliver([Incoming(name: f.name, url: f.url, data: f.data)], to: target)
    }

    func moveJob(_ job: UnlockJob, to target: Section) {
        jobs.removeAll { $0.id == job.id }
        if case .saved(let url) = job.status { deliver([Incoming(url)], to: target) }
        else { deliver([Incoming(name: job.name, url: job.url, data: job.data)], to: target) }
    }

    /// Unlocks in memory and moves the results on, without saving an unlocked copy.
    func unlockJobs(password: String, to target: Section) async -> Bool {
        let ready = await unlocked(password)
        guard !ready.isEmpty else { return false }
        jobs.removeAll { j in ready.contains { $0.id == j.id } }
        let left = jobs.contains(where: \.needsWork)
        deliver(ready.map { Incoming(name: $0.url.lastPathComponent, url: $0.url, data: $0.data) }, to: target)
        return !left
    }

    /// Fresh identities, so undoing a move can't put the same page in one place twice.
    private func renewed(_ pages: [PageItem]) -> [PageItem] { pages.map { var p = $0; p.id = UUID(); return p } }

    static func confirm(_ title: String, _ detail: String, _ action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: Verify tab

    @Published private(set) var checked: CheckedFile?

    func check(_ file: Incoming) {
        section = .verify
        do { checked = CheckedFile(name: file.name, url: file.url, data: try file.read()); recheck() }
        catch { message = error.localizedDescription }
    }

    func closeChecked() { checked = nil }

    func recheck() {
        guard let file = checked else { return }
        let ids = IdentityStore.shared, known = ids.remembered, mine = ids.ownFingerprints, companions = ids.companions
        Task {
            let result = try? await PDFEngine.run { () -> CheckedFile in
                var f = file
                do {
                    let pdf = try PDFFile(file.data)
                    if pdf.isEncrypted {
                        f.problem = "This PDF is password-protected, so its signatures can’t be checked here. You can unlock a copy, but unlocking removes any signatures."
                    } else { f.reports = DigitalVerifier.check(pdf, known: known, mine: mine, companions: companions) }
                } catch { f.problem = "This file’s structure couldn’t be read reliably, so any signatures in it can’t be checked." }
                return f
            }
            if let result, checked?.data == file.data { checked = result }
        }
    }

    private func sign(_ data: Data, _ choice: SigningChoice) async throws -> Data {
        let ids = IdentityStore.shared
        guard let identity = ids.identities.first(where: { $0.id == choice.identity }) else { throw SigningError.badCertificate }
        let extra = choice.kind == .standard ? nil : try ids.postQuantumSigner(for: identity)
        return try await PDFEngine.run {
            if choice.kind == .postQuantum, let extra { return try DigitalSigning.sign(data, with: extra, reason: choice.reason) }
            return try DigitalSigning.sign(data, with: try identity.makeSigner(), postQuantum: extra, reason: choice.reason)
        }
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

    private func unlocked(_ password: String) async -> [(id: UUID, url: URL, data: Data)] {
        busy = true
        defer { busy = false }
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
        return ready
    }

    /// Returns true when nothing is left to unlock, so the password field can be cleared.
    func unlockJobs(password: String) async -> Bool {
        let ready = await unlocked(password)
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
        panel.allowsMultipleSelection = section == .unlock || section == .pages
        panel.allowedContentTypes = section == .pages ? [.pdf, .image] : [.pdf]
        guard panel.runModal() == .OK else { return }
        receive(panel.urls)
    }

    func receive(_ urls: [URL], at index: Int? = nil) {
        switch section {
        case .unlock: addJobs(urls)
        case .pages: add(urls, at: index)
        case .sign: if let url = urls.first { openForSigning(Incoming(url)) }
        case .verify: if let url = urls.first { check(Incoming(url)) }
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

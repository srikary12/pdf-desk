import SwiftUI

struct UnlockView: View {
    @EnvironmentObject private var store: Store
    @ViewState private var password = ""
    @ViewState private var targeted = false
    @FocusState private var passwordFocused: Bool

    private var waiting: [UnlockJob] { store.jobs.filter(\.needsWork) }
    private var needsPassword: Bool { waiting.contains { $0.status != .restricted } }

    var body: some View {
        VStack(spacing: 0) {
            if store.jobs.isEmpty {
                DropPrompt(title: "Drop locked PDFs here",
                           detail: "Enter the password once and save copies that open without it. Your originals aren’t changed.",
                           targeted: targeted, choose: store.chooseFiles)
            } else {
                List {
                    ForEach(store.jobs) { job in row(job) }
                }
                .overlay { if targeted { Rectangle().strokeBorder(Color.accentColor, lineWidth: 2) } }
                Divider()
                controls
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            Task { store.addJobs(await urls(from: providers)) }
            return true
        }
        .onChange(of: waiting.count) {
            if needsPassword { passwordFocused = true } else { password = "" }
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Button("Add Files…") { store.chooseFiles() }
            Button("Clear List") { store.jobs = []; password = "" }
            Spacer()
            if needsPassword {
                SecureField("Password", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                    .focused($passwordFocused)
                    .onSubmit(unlock)
            }
            if !waiting.isEmpty {
                MoveMenu(title: "Unlock & Move To", targets: waiting.count == 1 ? [.pages, .sign] : [.pages]) { target in
                    Task { if await store.unlockJobs(password: password, to: target) { password = "" } }
                }
                .disabled(store.busy || (needsPassword && password.isEmpty))
                .help("Continue in another tab without saving an unlocked copy")
                Button(waiting.count == 1 ? "Unlock & Save…" : "Unlock \(waiting.count) & Save…", action: unlock)
                    .buttonStyle(.borderedProminent)
                    .disabled(store.busy || (needsPassword && password.isEmpty))
            }
        }
        .padding(12)
    }

    private func unlock() {
        guard !store.busy else { return }
        Task { if await store.unlockJobs(password: password) { password = "" } }
    }

    private func row(_ job: UnlockJob) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon(job.status).0).foregroundStyle(icon(job.status).1).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.name).lineLimit(1).truncationMode(.middle)
                Text(describe(job.status)).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if case .saved(let url) = job.status {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            if let targets = targets(job.status) { MoveMenu(targets: targets) { store.moveJob(job, to: $0) } }
            RemoveButton(label: "Remove “\(job.name)” from the list") { remove(job) }.disabled(store.busy)
        }
        .padding(.vertical, 5)
        .contextMenu { Button("Remove from List") { remove(job) }.disabled(store.busy) }
    }

    private func remove(_ job: UnlockJob) { store.jobs.removeAll { $0.id == job.id } }

    private func targets(_ s: UnlockJob.Status) -> [Store.Section]? {
        switch s {
        case .saved: return [.pages, .sign]
        case .notProtected: return [.pages, .sign, .verify]
        default: return nil
        }
    }

    private func icon(_ s: UnlockJob.Status) -> (String, Color) {
        switch s {
        case .locked, .restricted: return ("lock.fill", .secondary)
        case .notProtected: return ("lock.open", .secondary)
        case .wrongPassword, .failed: return ("exclamationmark.triangle.fill", .orange)
        case .saved: return ("checkmark.circle.fill", .green)
        }
    }

    private func describe(_ s: UnlockJob.Status) -> String {
        switch s {
        case .locked: return "Needs a password"
        case .restricted: return "Opens without a password, but has restrictions that will be removed"
        case .notProtected: return "Not protected, nothing to do"
        case .wrongPassword: return "That password didn’t work"
        case .failed(let m): return m
        case .saved(let url): return "Saved as \(url.lastPathComponent)"
        }
    }
}

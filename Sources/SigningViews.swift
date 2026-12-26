import SwiftUI
import UniformTypeIdentifiers

/// How the user wants a file digitally signed.
struct SigningChoice {
    enum Kind: CaseIterable { case standard, hybrid, postQuantum }
    var identity: String?
    var kind: Kind = IdentityStore.hasPostQuantum ? .hybrid : .standard
    var reason = ""
}

/// Certificate, reason and post-quantum options, shared by both places that sign.
struct SigningOptions: View {
    @Binding var choice: SigningChoice
    @ObservedObject private var store = IdentityStore.shared
    @ViewState private var creating = false
    @ViewState private var opening: Data?
    @ViewState private var deleting: SigningIdentity?
    @ViewState private var problem: String?

    private var current: SigningIdentity? { store.identities.first { $0.id == choice.identity } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if store.identities.isEmpty {
                Text("You need a certificate to sign with. You can create one in a few seconds.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Picker("Sign as", selection: $choice.identity) {
                    ForEach(store.identities) { i in Text(label(i)).tag(Optional(i.id)) }
                }
                if let current { Text(explain(current)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            HStack {
                Button("Create Certificate…") { creating = true }.disabled(!IdentityStore.canCreate)
                Button("Use a .p12 File…", action: chooseFile)
                if let current, current.source == .own { Button("Delete…") { deleting = current } }
            }
            if !store.identities.isEmpty {
                TextField("Reason (optional)", text: $choice.reason, prompt: Text("Reason, such as “I approve this contract” (optional)"))
                    .labelsHidden()
                Picker("Security", selection: $choice.kind) {
                    ForEach(kinds, id: \.self) { Text(title($0)).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .disabled(!IdentityStore.hasPostQuantum)
                Text(IdentityStore.hasPostQuantum ? explain(choice.kind) : "Post-quantum signing needs macOS 26 or later on a Mac with a Secure Enclave.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
        .onAppear {
            store.reload()
            if current == nil { choice.identity = store.identities.first?.id }
        }
        .onChange(of: choice.identity) { if !kinds.contains(choice.kind) { choice.kind = .hybrid } }
        .sheet(isPresented: $creating) { CreateCertificateSheet { choice.identity = $0; problem = nil } }
        .sheet(isPresented: Binding(get: { opening != nil }, set: { if !$0 { opening = nil } })) {
            CertificatePasswordSheet(data: opening ?? Data()) { choice.identity = $0; problem = nil }
        }
        .confirmationDialog("Delete this certificate?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) {
                guard let d = deleting else { return }
                do { try store.delete(d) } catch { problem = error.localizedDescription }
                choice.identity = store.identities.first?.id
            }
        } message: { Text("You won’t be able to sign as “\(deleting?.info.name ?? "")” with it again, and this can’t be undone. Files you’ve already signed stay valid.") }
    }

    private func label(_ i: SigningIdentity) -> String {
        switch i.source {
        case .own: return "\(i.info.name) (made in PDF Desk)"
        case .keychain: return "\(i.info.name) (keychain)"
        case .file: return "\(i.info.name) (file)"
        }
    }

    private func explain(_ i: SigningIdentity) -> String {
        i.info.isSelfIssued
            ? "Readers can tell the file hasn’t changed, but will show you as unconfirmed until they choose to trust your certificate."
            : "Issued by \(i.info.issuerName)."
    }

    /// Post-quantum keys are made in PDF Desk, so signing with only that key would drop an authority's
    /// confirmation of who you are.
    private var kinds: [SigningChoice.Kind] { current?.source == .own ? SigningChoice.Kind.allCases : [.standard, .hybrid] }

    private func title(_ k: SigningChoice.Kind) -> String {
        switch k {
        case .standard: return "Standard"
        case .hybrid: return "Hybrid: standard + post-quantum (recommended)"
        case .postQuantum: return "Post-quantum only"
        }
    }

    private func explain(_ k: SigningChoice.Kind) -> String {
        switch k {
        case .standard: return "Made for today’s PDF apps. A future quantum computer could forge it."
        case .hybrid: return "Made for today’s PDF apps, plus an ML-DSA-65 signature designed to withstand quantum computers. For now, PDF Desk checks that part and other apps ignore it. Experimental."
        case .postQuantum: return "Signs with ML-DSA-65 alone. Most PDF apps can’t check it yet and may call it invalid. Experimental."
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pkcs12]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { opening = try Data(contentsOf: url) } catch { problem = error.localizedDescription }
    }
}

struct CreateCertificateSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState private var name = NSFullUserName()
    @ViewState private var email = ""
    @ViewState private var problem: String?
    let created: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Create a Signing Certificate").font(.headline)
            Text("Your name and email are visible to anyone who gets a file you sign. The private key stays in this Mac’s Secure Enclave and can’t be copied, so each Mac needs its own certificate.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Name", text: $name)
            TextField("Email (optional)", text: $email)
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    do {
                        created(try IdentityStore.shared.create(name: name.trimmingCharacters(in: .whitespaces), email: email.trimmingCharacters(in: .whitespaces)))
                        dismiss()
                    } catch { problem = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20).frame(width: 400)
    }
}

private struct CertificatePasswordSheet: View {
    @Environment(\.dismiss) private var dismiss
    let data: Data
    let opened: (String) -> Void
    @ViewState private var password = ""
    @ViewState private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Open Certificate File").font(.headline)
            Text("It’s available until you quit PDF Desk. Nothing is saved.").foregroundStyle(.secondary)
            SecureField("Password", text: $password)
            if let problem { Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Open") {
                    do { opened(try IdentityStore.shared.open(data, password: password)); dismiss() } catch { problem = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 380)
    }
}

/// Opens one PDF to place a signature on it, sign it digitally, or both.
struct SignView: View {
    @EnvironmentObject private var store: Store
    @ViewState private var targeted = false

    var body: some View {
        Group {
            if let file = store.signing {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Text(file.name).font(.headline).lineLimit(1).truncationMode(.middle)
                        RemoveButton(label: "Close this file") { store.closeSigning() }
                        Spacer()
                        if store.busy { ProgressView().controlSize(.small) }
                        Button("Open Another…") { store.chooseFiles() }
                        MoveMenu(targets: file.pages.untouchedData == nil ? [.pages] : [.pages, .verify]) { store.moveSigning(to: $0) }
                        Button("Sign & Save…") { store.startSaving() }.buttonStyle(.borderedProminent)
                    }
                    .disabled(store.busy)
                    .padding(12)
                    Divider()
                    PageEditor(page: file.pages[file.index], index: file.index, count: file.pages.count,
                               available: [.sign, .text, .select], tool: .sign, go: store.turnSigningPage) {
                        store.setSigningMarkups($0, for: file.pages[file.index].id)
                    }
                    .id(file.id)
                }
                .overlay { if targeted { Rectangle().strokeBorder(Color.accentColor, lineWidth: 2) } }
            } else {
                DropPrompt(title: "Drop a PDF to sign it",
                           detail: "Place your signature on the page, add a digital signature that shows if the file is changed later, or do both.",
                           targeted: targeted, choose: store.chooseFiles)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            Task { if let url = await urls(from: providers).first { store.openForSigning(Incoming(url)) } }
            return true
        }
        .sheet(isPresented: $store.showSigning) { if let file = store.signing { SignFileSheet(pages: file.pages) } }
    }
}

/// Saves the file open in the Sign tab.
struct SignFileSheet: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    let pages: [PageItem]
    @ViewState private var choice = SigningChoice()
    @ViewState private var digital: Bool

    init(pages: [PageItem]) {
        self.pages = pages
        _digital = ViewState(initialValue: pages.untouchedData != nil)
    }

    /// With nothing placed on the pages, a digital signature is the only thing to add.
    private var digitalOnly: Bool { pages.untouchedData != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(digitalOnly ? "Digitally Sign This PDF" : "Save Signed PDF").font(.headline)
            if digitalOnly {
                Text("You haven’t placed anything on the pages, so this signature won’t be visible on them. PDF readers show it separately.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Does it also need a digital signature?")
                    Text("It shows who signed the file and whether it’s changed later.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Picker("Digital signature", selection: $digital) {
                        Text("No, just save it").tag(false)
                        Text("Yes, sign it digitally").tag(true)
                    }
                    .pickerStyle(.radioGroup).labelsHidden()
                }
            }
            if digital { SigningOptions(choice: $choice).padding(.leading, digitalOnly ? 0 : 20) }
            if pages.losesSignatures {
                Text("This PDF was already digitally signed. Because its pages have changed, the saved copy won’t keep that signature. To keep it, digitally sign the original without placing anything on it.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(digital ? "Sign & Save…" : "Save…") {
                    let c = digital ? choice : nil
                    dismiss()
                    Task { await store.saveSigning(c) }
                }
                .keyboardShortcut(.defaultAction).disabled(digital && choice.identity == nil)
            }
        }
        .padding(20).frame(width: 460)
    }
}

/// Checks the digital signatures in a PDF.
struct VerifyView: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var identities = IdentityStore.shared
    @ViewState private var targeted = false

    var body: some View {
        Group {
            if let file = store.checked {
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(file.name).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                                    RemoveButton(label: "Close this file") { store.closeChecked() }
                                }
                                Text(summary(file)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            ForEach(file.reports) { SignatureCard(report: $0, file: file) }
                        }
                        .frame(maxWidth: 680, alignment: .leading)
                        .padding(24)
                        .frame(maxWidth: .infinity)
                    }
                    .overlay { if targeted { Rectangle().strokeBorder(Color.accentColor, lineWidth: 2) } }
                    Divider()
                    HStack {
                        Button("Open Another…") { store.chooseFiles() }
                        Spacer()
                        MoveMenu(targets: [.pages, .sign]) { store.moveChecked(to: $0) }
                    }
                    .padding(12)
                }
            } else {
                DropPrompt(title: "Drop a PDF to check its signatures",
                           detail: "See who digitally signed it and whether it has changed since.",
                           targeted: targeted, choose: store.chooseFiles)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            Task { if let url = await urls(from: providers).first { store.check(Incoming(url)) } }
            return true
        }
        .onChange(of: identities.remembered) { store.recheck() }
    }

    private func summary(_ f: CheckedFile) -> String {
        if let p = f.problem { return p }
        switch f.reports.count {
        case 0: return "This PDF isn’t digitally signed."
        case 1: return "1 digital signature"
        default: return "\(f.reports.count) digital signatures, oldest first"
        }
    }
}

struct SignatureCard: View {
    @EnvironmentObject private var store: Store
    let report: SignatureReport
    let file: CheckedFile
    @ViewState private var remembering = false
    @ViewState private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: icon.0).foregroundStyle(icon.1).font(.title3)
                Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(lines, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
            if let c = report.certificate, report.verdict != .bad {
                Text("Certificate fingerprint: \(grouped(c.fingerprint))")
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if hasActions { HStack {
                if report.later == .changes { Button("Save the Version They Signed…") { store.saveSignedVersion(report) } }
                if canRemember { Button("Remember This Signer…") { name = report.certificate?.name ?? ""; remembering = true } }
                if case .remembered = report.identity, let c = report.certificate {
                    Button("Forget This Signer") { attempt { try IdentityStore.shared.forget(c) } }
                }
            } }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .alert("Remember this signer?", isPresented: $remembering) {
            TextField("Name", text: $name)
            Button("Remember") { if let c = report.certificate { attempt { try IdentityStore.shared.remember(c, as: name, postQuantum: report.postQuantumCertificate) } } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Anyone can put any name on a certificate. First ask the person to read you their fingerprint, by phone or face to face, and check it matches the one shown here.")
        }
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { store.message = error.localizedDescription }
    }

    private var hasActions: Bool {
        if case .remembered = report.identity { return true }
        return canRemember || report.later == .changes
    }

    private var canRemember: Bool {
        guard report.integrity == .intact, report.verdict != .bad else { return false }
        switch report.identity { case .selfMade, .unconfirmed: return true; default: return false }
    }

    private var icon: (String, Color) {
        switch report.verdict {
        case .good: return ("checkmark.seal.fill", .green)
        case .caution: return ("exclamationmark.triangle.fill", .orange)
        case .bad: return ("xmark.octagon.fill", .red)
        }
    }

    private var title: String {
        let who = report.certificate?.name
        switch report.integrity {
        case .altered: return "The signed content was changed. Don’t rely on this signature."
        case .forged: return "This signature is false\(who.map { ". It was not made by the certificate for “\($0)”" } ?? "")."
        case .unsupported: return "This signature couldn’t be checked"
        case .outdated: return "Signed as \(who ?? "unknown"), with outdated security"
        case .intact: break
        }
        if report.postQuantum == .broken { return "The post-quantum signature is false. Don’t rely on this file." }
        if report.later == .changes { return "Changed after \(who ?? "someone") signed" }
        if report.postQuantumKey == .missing { return "Signed as \(who ?? "unknown"), without the post-quantum part you’d expect" }
        if report.postQuantumKey == .different { return "Signed as \(who ?? "unknown"), with a different post-quantum key" }
        switch report.identity {
        case .you: return "Signed by you, \(who ?? "")"
        case .remembered(let n): return "Signed by \(n)"
        case .confirmed: return "Signed by \(who ?? "unknown")"
        case .selfMade, .unconfirmed, .notValidThen: return "Signed as \(who ?? "unknown"), not confirmed"
        }
    }

    private var lines: [String] {
        var out: [String] = []
        switch report.integrity {
        case .unsupported(let why): return [why]
        case .altered, .forged: return []
        case .outdated: out.append("It relies on SHA-1, which can be faked, so it proves very little.")
        case .intact:
            switch report.later {
            case .nothing: out.append("Nothing has changed since it was signed.")
            case .signatures: out.append("Only more signatures have been added since.")
            case .changes: out.append("Something other than a signature was added afterwards. That can be harmless, such as a filled-in form, but this signature doesn’t cover it.")
            }
        }
        switch report.identity {
        case .you: out.append("This is one of your certificates.")
        case .remembered: out.append("You’ve remembered this certificate.")
        case .confirmed(let by): out.append("Identity confirmed by \(by), which this Mac trusts.")
        case .selfMade: out.append("The signer made this certificate, so nobody has confirmed who they are.")
        case .unconfirmed(let by): out.append("The certificate was issued by \(by), which this Mac doesn’t recognise.")
        case .notValidThen: out.append("The certificate wasn’t valid at the signing time.")
        }
        switch report.postQuantum {
        case .valid(let kind): out.append(report.isPostQuantumOnly ? "Signed with post-quantum security (\(kind))." : "Also signed with post-quantum security (\(kind)), and that checks out too.")
        case .needsNewerMac: out.append("It also has a post-quantum signature. Checking that part needs macOS 26 or later.")
        case .absent, .broken: break
        }
        switch report.postQuantumKey {
        case .missing: out.append("This signer’s post-quantum key was recorded when you remembered them, but this file doesn’t use it. They may have chosen a standard signature. If it matters, ask them.")
        case .different: out.append("It isn’t the post-quantum key recorded for this signer. They may have a new Mac or a new key. Ask them before relying on it.")
        case .matches: out.append("The post-quantum key matches the one on record.")
        case .notRecorded:
            if case .remembered = report.identity, report.postQuantum.isValid, !report.isPostQuantumOnly {
                out.append("Its post-quantum key isn’t on record yet. To record it, forget this signer and remember them again.")
            }
        }
        if let d = report.claimedDate { out.append("Signed \(d.formatted(date: .long, time: .shortened)), according to the signer’s computer.") }
        if let r = report.reason { out.append("Reason: \(r)") }
        return out
    }

    private func grouped(_ s: String) -> String {
        stride(from: 0, to: s.count, by: 4).map { i in String(s.dropFirst(i).prefix(4)) }.joined(separator: " ")
    }
}

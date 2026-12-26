import CryptoKit
import Foundation
import Security

/// A certificate the user can sign with.
struct SigningIdentity: Identifiable {
    enum Source { case own, keychain, file }
    let info: CertificateInfo
    let source: Source
    let makeSigner: () throws -> Signer
    var id: String { info.fingerprint }
}

/// The user's certificates and the signers they've chosen to remember. Private keys made here
/// live in the Secure Enclave: the saved data is useless on any other Mac.
@MainActor
final class IdentityStore: ObservableObject {
    static let shared = IdentityStore()

    private struct Saved: Codable { let key: Data, certificate: Data }

    @Published private(set) var identities: [SigningIdentity] = []
    @Published private(set) var remembered: [String: String] = [:]
    /// Fingerprints of the post-quantum certificates recorded for remembered signers and for the user.
    @Published private(set) var companions: [String: String] = [:]
    private var saved: [String: String] = [:]       // names, plus companions under a prefix
    private static let companionPrefix = "pq:"
    private var fromFiles: [SigningIdentity] = []
    private let folder: URL
    private let usesKeychain: Bool

    var ownFingerprints: Set<String> { Set(identities.map(\.id)) }

    nonisolated static var canCreate: Bool { SecureEnclave.isAvailable }
    nonisolated static var hasPostQuantum: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26, *) { return SecureEnclave.isAvailable }
        #endif
        return false
    }

    init(folder: URL? = nil, usesKeychain: Bool = true) {
        self.folder = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Certificates", isDirectory: true)
        self.usesKeychain = usesKeychain
        if let d = try? Data(contentsOf: self.folder.appendingPathComponent("remembered.json")) {
            saved = (try? JSONDecoder().decode([String: String].self, from: d)) ?? [:]
        }
        reload()
    }

    func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var all: [SigningIdentity] = files.filter { $0.pathExtension == "identity" }.compactMap { url in
            guard let saved = Self.load(url), let info = CertificateInfo(saved.certificate) else { return nil }
            return SigningIdentity(info: info, source: .own) {
                let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: saved.key)
                return Signer(certificate: saved.certificate, kind: .ecdsa) { try key.signature(for: $0).derRepresentation }
            }
        }
        all.sort { $0.info.notBefore > $1.info.notBefore }
        all += fromFiles
        if usesKeychain { all += Self.keychain() }
        var seen: Set<String> = []
        identities = all.filter { $0.info.notAfter > Date() && seen.insert($0.id).inserted }
        sortSaved()
    }

    private func sortSaved() {
        let prefix = Self.companionPrefix
        remembered = saved.filter { !$0.key.hasPrefix(prefix) }
        var next: [String: String] = [:]
        for (k, v) in saved where k.hasPrefix(prefix) { next[String(k.dropFirst(prefix.count))] = v }
        for i in identities {
            if let own = Self.load(folder.appendingPathComponent(i.id + ".pq")), let info = CertificateInfo(own.certificate) { next[i.id] = info.fingerprint }
        }
        companions = next
    }

    private static func load(_ url: URL) -> Saved? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
    }

    private func write(_ data: Data, _ name: String) throws {
        let fm = FileManager.default, url = folder.appendingPathComponent(name)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    // MARK: Certificates

    @discardableResult
    func create(name: String, email: String) throws -> String {
        guard Self.canCreate else { throw SigningError.file("This Mac has no Secure Enclave to keep the key in. Use a certificate from Keychain Access or a .p12 file.") }
        let key = try SecureEnclave.P256.Signing.PrivateKey()
        let cert = try CertificateInfo.selfSigned(name: name, email: email, keyInfo: key.publicKey.derRepresentation,
                                                  algorithm: DER.seq(OID.ecdsaSHA256)) { try key.signature(for: $0).derRepresentation }
        guard let info = CertificateInfo(cert) else { throw SigningError.badCertificate }
        try write(try JSONEncoder().encode(Saved(key: key.dataRepresentation, certificate: cert)), info.fingerprint + ".identity")
        reload()
        return info.fingerprint
    }

    /// Destroys the key. Files already signed stay valid.
    func delete(_ identity: SigningIdentity) throws {
        guard identity.source == .own else { return }
        try FileManager.default.removeItem(at: folder.appendingPathComponent(identity.id + ".identity"))
        let pq = folder.appendingPathComponent(identity.id + ".pq")
        if FileManager.default.fileExists(atPath: pq.path) { try FileManager.default.removeItem(at: pq) }
        reload()
    }

    private static func keychain() -> [SigningIdentity] {
        var found: CFTypeRef?
        let query: [CFString: Any] = [kSecClass: kSecClassIdentity, kSecReturnRef: true, kSecMatchLimit: kSecMatchLimitAll]
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let list = found as? [SecIdentity] else { return [] }
        return list.compactMap { wrap($0, .keychain) }
    }

    private static func wrap(_ identity: SecIdentity, _ source: SigningIdentity.Source) -> SigningIdentity? {
        var cert: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &cert) == errSecSuccess, let cert,
              let info = CertificateInfo(SecCertificateCopyData(cert) as Data),
              info.keyAlgorithm == OID.rsa || info.keyAlgorithm == OID.ecKey else { return nil }
        return SigningIdentity(info: info, source: source) { try Signer(identity: identity) }
    }

    /// Opens a .p12 or .pfx for this session only; nothing is copied to the keychain or disk.
    func open(_ data: Data, password: String) throws -> String {
        guard #available(macOS 15, *) else {
            throw SigningError.file("On macOS 14, add the file to Keychain Access instead. It will then appear here.")
        }
        var items: CFArray?
        let options: [CFString: Any] = [kSecImportExportPassphrase: password, kSecImportToMemoryOnly: true]
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess else {
            throw SigningError.file(status == errSecAuthFailed || status == errSecPkcs12VerifyFailure
                ? "That password doesn’t open this file." : "This certificate file couldn’t be opened.")
        }
        guard let first = (items as? [[String: Any]])?.first, let raw = first[kSecImportItemIdentity as String],
              CFGetTypeID(raw as CFTypeRef) == SecIdentityGetTypeID(),
              let wrapped = Self.wrap(raw as! SecIdentity, .file) else { throw SigningError.file("There’s no usable certificate and key in this file.") }
        let chain = (first[kSecImportItemCertChain as String] as? [SecCertificate] ?? []).map { SecCertificateCopyData($0) as Data }
        let whole = SigningIdentity(info: wrapped.info, source: .file) {
            var s = try wrapped.makeSigner()
            // The file often carries issuers this Mac doesn't know.
            if s.chain.isEmpty { s.chain = chain.filter { $0 != s.certificate } }
            return s
        }
        fromFiles.removeAll { $0.id == whole.id }
        fromFiles.append(whole)
        reload()
        guard identities.contains(where: { $0.id == whole.id }) else { throw SigningError.file("This certificate has expired.") }
        return whole.id
    }

    // MARK: Post-quantum companion

    /// Each certificate gets its own ML-DSA key, made the first time it's needed and reused afterwards.
    func postQuantumSigner(for identity: SigningIdentity) throws -> Signer {
        #if compiler(>=6.2)
        if #available(macOS 26, *), SecureEnclave.isAvailable {
            let name = identity.id + ".pq"
            if let saved = Self.load(folder.appendingPathComponent(name)), let info = CertificateInfo(saved.certificate), info.notAfter > Date() {
                let key = try SecureEnclave.MLDSA65.PrivateKey(dataRepresentation: saved.key)
                return Signer(certificate: saved.certificate, kind: .mldsa65) { try key.signature(for: $0) }
            }
            let key = try SecureEnclave.MLDSA65.PrivateKey()
            let cert = try CertificateInfo.selfSigned(name: identity.info.name, email: identity.info.email ?? "",
                                                      keyInfo: CertificateInfo.mldsa65KeyInfo(key.publicKey.rawRepresentation),
                                                      algorithm: DER.seq(OID.mldsa65)) { try key.signature(for: $0) }
            try write(try JSONEncoder().encode(Saved(key: key.dataRepresentation, certificate: cert)), name)
            sortSaved()
            return Signer(certificate: cert, kind: .mldsa65) { try key.signature(for: $0) }
        }
        #endif
        throw SigningError.needsNewerMac
    }

    // MARK: Remembered signers

    /// Records the signer's post-quantum certificate too, so a later file without it stands out.
    func remember(_ cert: CertificateInfo, as name: String, postQuantum: CertificateInfo? = nil) throws {
        try setRemembered(cert.fingerprint, name, postQuantum.flatMap { $0.fingerprint == cert.fingerprint ? nil : $0.fingerprint })
    }

    func forget(_ cert: CertificateInfo) throws {
        // A file signed only with the post-quantum key still belongs to the signer's main entry.
        let main = remembered[cert.fingerprint] != nil ? cert.fingerprint : companions.first { $0.value == cert.fingerprint }?.key
        if let main { try setRemembered(main, nil, nil) }
    }

    private func setRemembered(_ id: String, _ name: String?, _ companion: String?) throws {
        var next = saved
        next[id] = name
        next[Self.companionPrefix + id] = companion
        try write(try JSONEncoder().encode(next), "remembered.json")
        saved = next
        sortSaved()
    }
}

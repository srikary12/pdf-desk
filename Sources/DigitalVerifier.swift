import CryptoKit
import Foundation
import Security

/// What we found out about one signature in a PDF.
struct SignatureReport: Identifiable {
    enum Integrity: Equatable {
        case intact
        case altered                // the signed bytes aren't what was signed
        case forged                 // the signature itself doesn't match the certificate
        case outdated               // relies on SHA-1, which can be faked
        case unsupported(String)
    }
    enum Later: Equatable { case nothing, signatures, changes }
    enum Identity: Equatable {
        case you, remembered(String), confirmed(by: String), selfMade, unconfirmed(issuer: String), notValidThen
    }
    enum PostQuantum: Equatable {
        case absent, valid(String), broken, needsNewerMac
        var isValid: Bool { if case .valid = self { return true }; return false }
    }
    /// Whether the post-quantum key is the one recorded for this signer.
    enum PostQuantumKey: Equatable { case notRecorded, matches, missing, different }
    enum Verdict { case good, caution, bad }

    var id: String { field }
    let field: String
    var integrity: Integrity
    var later: Later = .nothing
    var identity: Identity = .unconfirmed(issuer: "")
    var postQuantum: PostQuantum = .absent
    var postQuantumKey: PostQuantumKey = .notRecorded
    /// The certificate behind a valid post-quantum signature.
    var postQuantumCertificate: CertificateInfo?
    var isPostQuantumOnly = false
    var certificate: CertificateInfo?
    var claimedDate: Date?
    var reason: String?
    /// How much of the file this signature vouches for.
    var signedLength = 0

    var verdict: Verdict {
        switch integrity {
        case .altered, .forged: return .bad
        case .outdated, .unsupported: return .caution
        case .intact: break
        }
        if postQuantum == .broken { return .bad }
        if later == .changes || postQuantumKey == .missing || postQuantumKey == .different { return .caution }
        switch identity {
        case .you, .remembered, .confirmed: return .good
        case .selfMade, .unconfirmed, .notValidThen: return .caution
        }
    }
}

enum DigitalVerifier {
    /// `known` maps certificate fingerprints to names the user has chosen to remember; `mine` are the user's own.
    /// `companions` maps those fingerprints to the fingerprint of the signer's post-quantum certificate.
    static func check(_ pdf: Data, known: [String: String] = [:], mine: Set<String> = [], companions: [String: String] = [:],
                      anchors: [SecCertificate] = []) -> [SignatureReport] {
        guard let file = try? PDFFile(pdf) else { return [] }
        return check(file, known: known, mine: mine, companions: companions, anchors: anchors)
    }

    static func check(_ file: PDFFile, known: [String: String] = [:], mine: Set<String> = [], companions: [String: String] = [:],
                      anchors: [SecCertificate] = []) -> [SignatureReport] {
        // Someone known by both certificates is also known when they sign with only the post-quantum one.
        var known = known, mine = mine
        for (main, extra) in companions {
            if let name = known[main], known[extra] == nil { known[extra] = name }
            if mine.contains(main) { mine.insert(extra) }
        }
        var reports = file.signatureFields().signed.map { report(on: $0, in: file, known: known, mine: mine, companions: companions, anchors: anchors) }
        reports.sort { $0.signedLength < $1.signedLength }
        return reports
    }

    private static func report(on f: PDFFile.SignatureField, in file: PDFFile, known: [String: String], mine: Set<String>,
                               companions: [String: String], anchors: [SecCertificate]) -> SignatureReport {
        var r = SignatureReport(field: f.name, integrity: .altered)
        r.claimedDate = file.resolve(f.value["M"]).text.flatMap(date)
        r.reason = file.resolve(f.value["Reason"]).text.flatMap { $0.isEmpty ? nil : $0 }
        let format = file.resolve(f.value["SubFilter"]).name ?? "unknown"
        guard format == "ETSI.CAdES.detached" || format == "adbe.pkcs7.detached" else {
            r.integrity = .unsupported(format == "ETSI.RFC3161" ? "This is a timestamp, not a person’s signature." : "Uses an older signature format (\(format)).")
            return r
        }

        // The only bytes left out may be the signature value itself. Anything looser would let
        // someone hide changes in the gap.
        let bytes = file.bytes
        guard let range = file.resolve(f.value["ByteRange"]).array?.compactMap({ file.resolve($0).int }), range.count == 4,
              range[0] == 0, range[1] > 0, range[2] > range[1] + 1, range[3] >= 0, range[2] <= bytes.count,
              range[3] <= bytes.count - range[2], bytes[range[1]] == 0x3C, bytes[range[2] - 1] == 0x3E,
              let contents = file.resolve(f.value["Contents"]).string,
              hex(bytes[(range[1] + 1)..<(range[2] - 1)]) == contents else { return r }
        let end = range[2] + range[3]
        r.signedLength = end
        let content = Data(bytes[..<range[1]]) + Data(bytes[range[2]..<end])

        let result = checkCMS(Data(contents), over: content)
        r.integrity = result.integrity
        r.certificate = result.certificate
        guard let cert = result.certificate, result.integrity == .intact || result.integrity == .outdated else { return r }
        r.isPostQuantumOnly = result.isPostQuantum
        (r.postQuantum, r.postQuantumCertificate) = postQuantum(result, content)
        r.identity = identity(cert, chain: result.others, at: r.claimedDate, known: known, mine: mine, anchors: anchors)
        if let expected = companions[cert.fingerprint] {
            switch r.postQuantum {
            case .valid: r.postQuantumKey = r.postQuantumCertificate?.fingerprint == expected ? .matches : .different
            // Someone able to forge the standard signature would simply leave this part out.
            // You know which kind you chose, so your own files aren't flagged.
            case .absent: r.postQuantumKey = r.identity == .you ? .notRecorded : .missing
            case .broken, .needsNewerMac: break
            }
        }
        if bytes[end...].contains(where: { ![9, 10, 13, 32].contains($0) }) {
            r.later = (try? PDFFile(Data(bytes[..<end]))).map { RevisionComparison(old: $0, new: file).onlySignaturesAdded } == true ? .signatures : .changes
        }
        return r
    }

    private static func hex(_ s: ArraySlice<UInt8>) -> [UInt8]? {
        var out: [UInt8] = []
        out.reserveCapacity(s.count / 2)
        var high: UInt8?
        for c in s {
            let v: UInt8
            switch c {
            case 48...57: v = c - 48
            case 65...70: v = c - 55
            case 97...102: v = c - 87
            case 9, 10, 13, 32: continue
            default: return nil
            }
            if let h = high { out.append(h << 4 | v); high = nil } else { high = v }
        }
        return high == nil ? out : nil
    }

    private static func date(_ s: String) -> Date? {
        let digits = s.replacingOccurrences(of: "D:", with: "")
        guard digits.count >= 14 else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMddHHmmss"
        guard let base = f.date(from: String(digits.prefix(14))) else { return nil }
        let zone = digits.dropFirst(14)
        guard let sign = zone.first, sign == "+" || sign == "-" else { return base }
        let n = zone.dropFirst().filter(\.isNumber)
        guard let h = Double(n.prefix(2)) else { return base }
        let offset = (h * 60 + (Double(n.dropFirst(2).prefix(2)) ?? 0)) * 60
        return base.addingTimeInterval(sign == "+" ? -offset : offset)
    }

    // MARK: CMS

    struct CMSResult {
        var integrity: SignatureReport.Integrity
        var certificate: CertificateInfo?
        var others: [Data] = []
        var isPostQuantum = false
        var pqSignature: Data?
    }

    /// Checks a detached CMS signature with a single signer.
    static func checkCMS(_ data: Data, over content: Data) -> CMSResult {
        let unreadable = CMSResult(integrity: .unsupported("The signature data couldn’t be read."))
        guard let top = ASN1(data), top.children.count == 2, top.children[0].raw == OID.signedData,
              let body = top.children[1].children.first?.children, body.count >= 4,
              // The content must not be carried inside, or a reader could check that instead of the PDF.
              body[2].children.count == 1,
              let infos = body.last, infos.tag == 0x31, infos.children.count == 1 else { return unreadable }
        let certs = (body.first { $0.tag == 0xA0 }?.children ?? []).filter { $0.tag == 0x30 }.map(\.raw)
        let s = infos.children[0].children
        guard s.count >= 5 else { return unreadable }

        let cert: CertificateInfo?
        if s[1].tag == 0x30, s[1].children.count == 2 {
            let issuer = s[1].children[0].raw, serial = s[1].children[1].raw
            cert = certs.lazy.compactMap(CertificateInfo.init).first { $0.issuer == issuer && $0.serial == serial }
        } else {
            cert = certs.count == 1 ? CertificateInfo(certs[0]) : nil
        }
        guard let cert else { return CMSResult(integrity: .unsupported("The signer’s certificate is missing.")) }

        var i = 3
        let attributes = s[i].tag == 0xA0 ? s[i] : nil
        if attributes != nil { i += 1 }
        guard s.count >= i + 2, let digestOID = s[2].children.first?.raw, let hash = Hash(digestOID) else {
            return CMSResult(integrity: .unsupported("Uses an unknown hash."), certificate: cert)
        }
        let algorithm = s[i], signature = s[i + 1].octets
        var result = CMSResult(integrity: .intact, certificate: cert, others: certs.filter { $0 != cert.der })
        result.isPostQuantum = [OID.mldsa65, OID.mldsa87].contains(cert.keyAlgorithm)

        var message = content
        if let attributes {
            /// Nil unless the attribute appears exactly once with one value.
            func value(_ oid: Data) -> ASN1? {
                let found = attributes.children.filter { $0.children.first?.raw == oid }
                guard found.count == 1, found[0].children.count == 2, found[0].children[1].children.count == 1 else { return nil }
                return found[0].children[1].children[0]
            }
            guard value(OID.contentType)?.raw == OID.data, let digest = value(OID.messageDigest)?.octets else { return unreadable }
            if digest != hash.of(content) { result.integrity = .altered }
            if attributes.children.contains(where: { $0.children.first?.raw == OID.signingCertificateV2 }) {
                guard let id = value(OID.signingCertificateV2)?.children.first?.children.first?.children else { return unreadable }
                // The hash defaults to SHA-256 when it isn't named.
                let named = id.first?.tag == 0x30 ? id.first?.children.first.flatMap { Hash($0.raw) } : .sha256
                let expected = id.first { $0.tag == 4 }?.octets
                if named?.of(cert.der) != expected { result.integrity = .forged; return result }
            }
            if attributes.children.contains(where: { $0.children.first?.raw == OID.pqSignature }) {
                guard let inner = value(OID.pqSignature)?.raw else { return unreadable }
                result.pqSignature = inner
            }
            // What was signed is the attributes written as a plain SET.
            message = DER.tlv(0x31, attributes.content)
        }
        switch verify(signature, algorithm: algorithm, hash: hash, message: message, cert: cert) {
        case .some(true): break
        case .some(false): result.integrity = .forged; return result
        case .none:
            result.integrity = .unsupported("Uses a signature type this Mac can’t check.")
            return result
        }
        if result.integrity == .intact, hash == .sha1 { result.integrity = .outdated }
        return result
    }

    enum Hash {
        case sha1, sha256, sha384, sha512
        init?(_ oid: Data) {
            switch oid {
            case OID.sha1, OID.rsaSHA1, OID.ecdsaSHA1: self = .sha1
            case OID.sha256, OID.rsaSHA256, OID.ecdsaSHA256: self = .sha256
            case OID.sha384, OID.rsaSHA384, OID.ecdsaSHA384: self = .sha384
            case OID.sha512, OID.rsaSHA512, OID.ecdsaSHA512: self = .sha512
            default: return nil
            }
        }
        func of(_ d: Data) -> Data {
            switch self {
            case .sha1: return Data(Insecure.SHA1.hash(data: d))
            case .sha256: return Data(SHA256.hash(data: d))
            case .sha384: return Data(SHA384.hash(data: d))
            case .sha512: return Data(SHA512.hash(data: d))
            }
        }
    }

    /// Nil when we have no way to check this kind of signature.
    private static func verify(_ signature: Data, algorithm: ASN1, hash: Hash, message: Data, cert: CertificateInfo) -> Bool? {
        guard let oid = algorithm.children.first?.raw else { return nil }
        if oid == OID.mldsa65 || oid == OID.mldsa87 {
            guard cert.keyAlgorithm == oid else { return false }
            #if compiler(>=6.2)
            if #available(macOS 26, *) {
                if oid == OID.mldsa65 {
                    return (try? MLDSA65.PublicKey(rawRepresentation: cert.publicKey))?.isValidSignature(signature, for: message) ?? false
                }
                return (try? MLDSA87.PublicKey(rawRepresentation: cert.publicKey))?.isValidSignature(signature, for: message) ?? false
            }
            #endif
            return nil
        }
        guard let c = SecCertificateCreateWithData(nil, cert.der as CFData), let key = SecCertificateCopyKey(c) else { return nil }
        let used: SecKeyAlgorithm
        if oid == OID.rsaPSS {
            let named = algorithm.children.dropFirst().first?.children.first { $0.tag == 0xA0 }?.children.first?.children.first?.raw
            switch named.flatMap(Hash.init) ?? .sha1 {
            case .sha1: return nil
            case .sha256: used = .rsaSignatureMessagePSSSHA256
            case .sha384: used = .rsaSignatureMessagePSSSHA384
            case .sha512: used = .rsaSignatureMessagePSSSHA512
            }
        } else if cert.keyAlgorithm == OID.rsa {
            guard oid == OID.rsa || [OID.rsaSHA1, OID.rsaSHA256, OID.rsaSHA384, OID.rsaSHA512].contains(oid) else { return nil }
            switch Hash(oid) ?? hash {
            case .sha1: used = .rsaSignatureMessagePKCS1v15SHA1
            case .sha256: used = .rsaSignatureMessagePKCS1v15SHA256
            case .sha384: used = .rsaSignatureMessagePKCS1v15SHA384
            case .sha512: used = .rsaSignatureMessagePKCS1v15SHA512
            }
        } else if cert.keyAlgorithm == OID.ecKey {
            guard oid == OID.ecKey || Hash(oid) != nil else { return nil }
            switch Hash(oid) ?? hash {
            case .sha1: used = .ecdsaSignatureMessageX962SHA1
            case .sha256: used = .ecdsaSignatureMessageX962SHA256
            case .sha384: used = .ecdsaSignatureMessageX962SHA384
            case .sha512: used = .ecdsaSignatureMessageX962SHA512
            }
        } else { return nil }
        guard SecKeyIsAlgorithmSupported(key, .verify, used) else { return nil }
        return SecKeyVerifySignature(key, used, message as CFData, signature as CFData, nil)
    }

    private static func postQuantum(_ r: CMSResult, _ content: Data) -> (SignatureReport.PostQuantum, CertificateInfo?) {
        func valid(_ c: CertificateInfo) -> (SignatureReport.PostQuantum, CertificateInfo?) { (.valid(c.keyAlgorithm == OID.mldsa87 ? "ML-DSA-87" : "ML-DSA-65"), c) }
        if r.isPostQuantum, let cert = r.certificate { return valid(cert) }
        guard let data = r.pqSignature else { return (.absent, nil) }
        let inner = checkCMS(data, over: content)
        if case .unsupported = inner.integrity {
            if #available(macOS 26, *) { return (.broken, nil) }
            return (.needsNewerMac, nil)
        }
        guard inner.integrity == .intact, inner.isPostQuantum, let cert = inner.certificate else { return (.broken, nil) }
        return valid(cert)
    }

    // MARK: Who signed

    private static func identity(_ cert: CertificateInfo, chain: [Data], at date: Date?, known: [String: String], mine: Set<String>,
                                 anchors: [SecCertificate]) -> SignatureReport.Identity {
        let when = date ?? Date()
        guard cert.notBefore <= when, when <= cert.notAfter else { return .notValidThen }
        if mine.contains(cert.fingerprint) { return .you }
        if let name = known[cert.fingerprint] { return .remembered(name) }
        if cert.isSelfIssued { return .selfMade }
        let certs = ([cert.der] + chain).compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        var trust: SecTrust?
        guard !certs.isEmpty, SecTrustCreateWithCertificates(certs as CFArray, SecPolicyCreateBasicX509(), &trust) == errSecSuccess,
              let trust else { return .unconfirmed(issuer: cert.issuerName) }
        SecTrustSetNetworkFetchAllowed(trust, false)
        SecTrustSetVerifyDate(trust, when as CFDate)
        if !anchors.isEmpty { SecTrustSetAnchorCertificates(trust, anchors as CFArray) }
        return SecTrustEvaluateWithError(trust, nil) ? .confirmed(by: cert.issuerName) : .unconfirmed(issuer: cert.issuerName)
    }
}

/// Decides whether a later version of a file only gained signatures. Deliberately strict: anything
/// it doesn't recognise counts as a change.
private struct RevisionComparison {
    let old: PDFFile, new: PDFFile

    var onlySignaturesAdded: Bool {
        guard old.trailer["Root"] == new.trailer["Root"], case .ref(let root, _)? = new.trailer["Root"], new.trailer["Encrypt"] == nil else { return false }
        var form: Int?
        if case .ref(let n, _)? = new.catalog["AcroForm"] { form = n }
        for (num, entry) in new.entries where old.entries[num] != entry {
            let now = new.object(num), before = old.entries[num] == nil || old.entries[num] == .free ? PDFObj.null : old.object(num)
            if before == .null {
                guard now == .null || isSignaturePart(now) else { return false }
            } else if case .stream = now { return false
            } else if now == before { continue
            } else if num == root {
                guard same(before, now, except: ["AcroForm"]), formOK(old.catalog["AcroForm"], new.catalog["AcroForm"]) else { return false }
            } else if num == form {
                guard old.catalog["AcroForm"] == new.catalog["AcroForm"], formOK(before, now) else { return false }
            } else if now.dict?["Type"] == .name("Page") {
                guard same(before, now, except: ["Annots"]), grew(before.dict?["Annots"], now.dict?["Annots"]) else { return false }
            } else if now.dict?["FT"] == .name("Sig") {
                // An empty signature field that has now been filled in.
                guard before.dict?["V"] == nil, same(before, now, except: ["V", "M"]) else { return false }
            } else { return false }
        }
        return true
    }

    private func same(_ a: PDFObj, _ b: PDFObj, except keys: Set<String>) -> Bool {
        guard let a = a.dict, let b = b.dict else { return false }
        return a.filter { !keys.contains($0.key) } == b.filter { !keys.contains($0.key) }
    }
    private func formOK(_ a: PDFObj?, _ b: PDFObj?) -> Bool {
        let a = old.resolve(a), b = new.resolve(b)
        let before = a == .null ? PDFObj.dict([:]) : a
        return same(before, b, except: ["Fields", "SigFlags"]) && grew(before.dict?["Fields"], b.dict?["Fields"])
    }
    /// Everything that was there still is, in order, followed only by new invisible signature fields.
    private func grew(_ a: PDFObj?, _ b: PDFObj?) -> Bool {
        let a = old.resolve(a).array ?? [], b = new.resolve(b).array ?? []
        return b.starts(with: a) && b.dropFirst(a.count).allSatisfy { isSignaturePart(new.resolve($0)) }
    }
    private func isSignaturePart(_ o: PDFObj) -> Bool {
        if case .stream(let d, _) = o { return d["Type"]?.name == "XRef" || d["Type"]?.name == "ObjStm" }
        guard let d = o.dict else { return false }
        if d["Type"]?.name == "Sig", d["ByteRange"] != nil { return true }
        // A signature with a visible box could cover up what's on the page.
        guard d["FT"]?.name == "Sig", d["AP"] == nil, d["A"] == nil, d["AA"] == nil, d["Kids"] == nil,
              let rect = new.resolve(d["Rect"]).array, rect.count == 4 else { return false }
        return rect[0] == rect[2] && rect[1] == rect[3]
    }
}

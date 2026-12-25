import CryptoKit
import Foundation
import Security

enum OID {
    static let data = DER.oid("1.2.840.113549.1.7.1"), signedData = DER.oid("1.2.840.113549.1.7.2")
    static let contentType = DER.oid("1.2.840.113549.1.9.3"), messageDigest = DER.oid("1.2.840.113549.1.9.4")
    static let signingCertificateV2 = DER.oid("1.2.840.113549.1.9.16.2.47")
    static let algorithmProtection = DER.oid("1.2.840.113549.1.9.52")
    static let sha1 = DER.oid("1.3.14.3.2.26"), sha256 = DER.oid("2.16.840.1.101.3.4.2.1")
    static let sha384 = DER.oid("2.16.840.1.101.3.4.2.2"), sha512 = DER.oid("2.16.840.1.101.3.4.2.3")
    static let rsa = DER.oid("1.2.840.113549.1.1.1"), rsaPSS = DER.oid("1.2.840.113549.1.1.10")
    static let rsaSHA1 = DER.oid("1.2.840.113549.1.1.5"), rsaSHA256 = DER.oid("1.2.840.113549.1.1.11")
    static let rsaSHA384 = DER.oid("1.2.840.113549.1.1.12"), rsaSHA512 = DER.oid("1.2.840.113549.1.1.13")
    static let ecKey = DER.oid("1.2.840.10045.2.1"), ecdsaSHA1 = DER.oid("1.2.840.10045.4.1")
    static let ecdsaSHA256 = DER.oid("1.2.840.10045.4.3.2"), ecdsaSHA384 = DER.oid("1.2.840.10045.4.3.3")
    static let ecdsaSHA512 = DER.oid("1.2.840.10045.4.3.4")
    static let mldsa65 = DER.oid("2.16.840.1.101.3.4.3.18"), mldsa87 = DER.oid("2.16.840.1.101.3.4.3.19")
    static let commonName = DER.oid("2.5.4.3"), organization = DER.oid("2.5.4.10"), email = DER.oid("1.2.840.113549.1.9.1")
    static let subjectAltName = DER.oid("2.5.29.17")

    /// PDF Desk's own signed attribute, described in docs/SIGNATURES.md: a complete detached CMS
    /// signature (RFC 9882) over the same bytes. 2.25.x identifiers need no registration.
    static let pqSignature = DER.oid("2.25.186825152113272424008361669828192883999")
}

enum SigningError: LocalizedError {
    case unsupportedKey, failed(String), file(String), needsNewerMac, badCertificate
    var errorDescription: String? {
        switch self {
        case .unsupportedKey: return "This certificate’s key type can’t be used for signing PDFs."
        case .failed(let m): return "Signing didn’t work: \(m)"
        case .file(let m): return m
        case .needsNewerMac: return "Post-quantum signing needs macOS 26 or later."
        case .badCertificate: return "This certificate couldn’t be read."
        }
    }
}

/// A certificate and a way to use its private key. The key itself never leaves the Secure Enclave or keychain.
struct Signer {
    enum Kind { case rsa, ecdsa, mldsa65 }
    let certificate: Data
    var chain: [Data] = []      // issuers, excluding the certificate itself
    let kind: Kind
    let sign: (Data) throws -> Data

    init(certificate: Data, kind: Kind, sign: @escaping (Data) throws -> Data) {
        self.certificate = certificate
        self.kind = kind
        self.sign = sign
    }

    /// Uses a certificate from the keychain or a .p12 file.
    init(identity: SecIdentity) throws {
        var cert: SecCertificate?, key: SecKey?
        guard SecIdentityCopyCertificate(identity, &cert) == errSecSuccess, let cert,
              SecIdentityCopyPrivateKey(identity, &key) == errSecSuccess, let key,
              let type = (SecKeyCopyAttributes(key) as? [CFString: Any])?[kSecAttrKeyType] as? String
        else { throw SigningError.badCertificate }
        let isRSA = type == kSecAttrKeyTypeRSA as String
        let algorithm: SecKeyAlgorithm = isRSA ? .rsaSignatureMessagePKCS1v15SHA256 : .ecdsaSignatureMessageX962SHA256
        guard SecKeyIsAlgorithmSupported(key, .sign, algorithm) else { throw SigningError.unsupportedKey }
        self.init(certificate: SecCertificateCopyData(cert) as Data, kind: isRSA ? .rsa : .ecdsa) { message in
            var error: Unmanaged<CFError>?
            guard let s = SecKeyCreateSignature(key, algorithm, message as CFData, &error) else {
                throw SigningError.failed(error?.takeRetainedValue().localizedDescription ?? "unknown error")
            }
            return s as Data
        }
        // Include the issuers this Mac knows about, so others can check the chain.
        var trust: SecTrust?
        if SecTrustCreateWithCertificates(cert, SecPolicyCreateBasicX509(), &trust) == errSecSuccess, let trust {
            SecTrustSetNetworkFetchAllowed(trust, false)
            _ = SecTrustEvaluateWithError(trust, nil)
            chain = ((SecTrustCopyCertificateChain(trust) as? [SecCertificate]) ?? []).dropFirst().map { SecCertificateCopyData($0) as Data }
        }
    }

    var signatureAlgorithm: Data {
        switch kind {
        case .rsa: return DER.seq(OID.rsaSHA256, DER.null)
        case .ecdsa: return DER.seq(OID.ecdsaSHA256)
        case .mldsa65: return DER.seq(OID.mldsa65)      // parameters must be absent (RFC 9882)
        }
    }
    var digestAlgorithm: Data { DER.seq(kind == .mldsa65 ? OID.sha512 : OID.sha256) }
    func digest(_ d: Data) -> Data { kind == .mldsa65 ? Data(SHA512.hash(data: d)) : Data(SHA256.hash(data: d)) }
}

/// The parts of an X.509 certificate we show or need.
struct CertificateInfo {
    let der: Data, issuer: Data, subject: Data, serial: Data
    let name: String, organization: String?, email: String?, issuerName: String
    let notBefore: Date, notAfter: Date
    let keyAlgorithm: Data, publicKey: Data
    var isSelfIssued: Bool { issuer == subject }
    var fingerprint: String { Data(SHA256.hash(data: der)).map { String(format: "%02X", $0) }.joined() }

    init?(_ data: Data) {
        guard let cert = ASN1(data), var f = cert.children.first?.children, cert.children.count == 3 else { return nil }
        if f.first?.tag == 0xA0 { f.removeFirst() }
        guard f.count >= 6, f[3].children.count == 2, let from = f[3].children[0].date, let to = f[3].children[1].date,
              f[5].children.count == 2, let alg = f[5].children[0].children.first else { return nil }
        der = cert.raw
        serial = f[0].raw
        issuer = f[2].raw
        subject = f[4].raw
        notBefore = from
        notAfter = to
        keyAlgorithm = alg.raw
        publicKey = f[5].children[1].bitString
        func find(_ n: ASN1, _ oid: Data) -> String? {
            for set in n.children { for pair in set.children where pair.children.count == 2 && pair.children[0].raw == oid {
                return pair.children[1].text
            } }
            return nil
        }
        let org = find(f[4], OID.organization)
        var mail = find(f[4], OID.email)
        let extensions = f.dropFirst(6).first { $0.tag == 0xA3 }?.children.first?.children ?? []
        if let san = extensions.first(where: { $0.children.first?.raw == OID.subjectAltName })?.children.last,
           let names = ASN1(san.octets), let m = names.children.first(where: { $0.tag == 0x81 }) {
            mail = String(data: m.content, encoding: .ascii) ?? mail
        }
        organization = org
        email = mail
        name = find(f[4], OID.commonName) ?? org ?? mail ?? "Unnamed certificate"
        issuerName = find(f[2], OID.commonName) ?? find(f[2], OID.organization) ?? "an unnamed issuer"
    }

    /// Creates a certificate vouched for only by its own key.
    static func selfSigned(name: String, email: String, keyInfo: Data, algorithm: Data, now: Date = Date(),
                           sign: (Data) throws -> Data) throws -> Data {
        var serial = (0..<16).map { _ in UInt8.random(in: 0...255) }
        serial[0] = serial[0] & 0x7f | 0x40
        let subject = DER.seq(DER.set([DER.seq(OID.commonName, DER.utf8(name))]))
        let until = Calendar(identifier: .gregorian).date(byAdding: .year, value: 5, to: now)!
        func ext(_ oid: String, critical: Bool = false, _ value: Data) -> Data {
            DER.seq([DER.oid(oid)] + (critical ? [DER.yes] : []) + [DER.octets(value)])
        }
        var extensions = [
            ext("2.5.29.19", critical: true, DER.seq([])),                                   // not an issuer
            ext("2.5.29.15", critical: true, DER.tlv(3, Data([6, 0xC0]))),                   // signatures, non-repudiation
            ext("2.5.29.14", DER.octets(Data(Insecure.SHA1.hash(data: keyInfo)))),           // key identifier, not security
        ]
        if !email.isEmpty, email.utf8.allSatisfy({ $0 < 128 }) {
            extensions.append(ext("2.5.29.17", DER.seq(DER.tlv(0x81, Data(email.utf8)))))
        }
        let body = DER.seq(DER.tlv(0xA0, DER.int(2)), DER.tlv(2, Data(serial)), algorithm, subject,
                           DER.seq(DER.time(now.addingTimeInterval(-300)), DER.time(until)), subject, keyInfo,
                           DER.tlv(0xA3, DER.seq(extensions)))
        return DER.seq(body, algorithm, DER.bits(try sign(body)))
    }

    static func mldsa65KeyInfo(_ raw: Data) -> Data { DER.seq(DER.seq(OID.mldsa65), DER.bits(raw)) }
}

enum DigitalSigning {
    /// A detached CMS signature with one signer.
    static func cms(over content: Data, signer: Signer, signed: [Data] = []) throws -> Data {
        guard let cert = CertificateInfo(signer.certificate) else { throw SigningError.badCertificate }
        func attribute(_ oid: Data, _ value: Data) -> Data { DER.seq(oid, DER.set([value])) }
        let certHash = Data(SHA256.hash(data: signer.certificate))
        var attributes = [
            attribute(OID.contentType, OID.data),
            attribute(OID.messageDigest, DER.octets(signer.digest(content))),
            // Ties the signature to this exact certificate (PAdES requires it).
            attribute(OID.signingCertificateV2, DER.seq(DER.seq(DER.seq(DER.octets(certHash))))),
        ] + signed
        if signer.kind == .mldsa65 {
            // Recommended by RFC 9882: signs the algorithm names as well.
            attributes.append(attribute(OID.algorithmProtection, DER.seq(signer.digestAlgorithm,
                DER.tlv(0xA1, ASN1(signer.signatureAlgorithm)!.content))))
        }
        let signature = try signer.sign(DER.set(attributes))
        let info = [DER.int(1), DER.seq(cert.issuer, cert.serial), signer.digestAlgorithm, DER.set(attributes, tag: 0xA0),
                    signer.signatureAlgorithm, DER.octets(signature)]
        let body = DER.seq(DER.int(1), DER.set([signer.digestAlgorithm]), DER.seq(OID.data),
                           DER.set([signer.certificate] + signer.chain, tag: 0xA0), DER.set([DER.seq(info)]))
        return DER.seq(OID.signedData, DER.tlv(0xA0, body))
    }

    /// Signs a PDF by adding to its end, so existing content and earlier signatures aren't disturbed.
    static func sign(_ pdf: Data, with signer: Signer, postQuantum: Signer? = nil, reason: String = "", date: Date = Date()) throws -> Data {
        let file = try PDFFile(pdf)
        guard !file.isEncrypted else { throw PDFFileError.encrypted }
        guard !file.isLockedByAuthor else { throw PDFFileError.locked }
        guard let page = file.firstPage, case .ref(let rootNum, let rootGen)? = file.trailer["Root"],
              let cert = CertificateInfo(signer.certificate) else { throw PDFFileError.damaged }

        let existing = file.signatureFields().names
        let fieldName = (1...).lazy.map { "Signature\($0)" }.first { !existing.contains($0) }!
        let sigNum = file.nextNumber, fieldNum = sigNum + 1
        let field = PDFObj.dict(["Type": .name("Annot"), "Subtype": .name("Widget"), "FT": .name("Sig"), "T": .text(fieldName),
                                 "V": .ref(sigNum, 0), "P": .ref(page.num, page.gen), "F": .int(132),
                                 "Rect": .array([.int(0), .int(0), .int(0), .int(0)])])

        var objects: [(num: Int, gen: Int, body: Data)] = []
        func add(_ n: Int, _ g: Int, _ o: PDFObj) { objects.append((n, g, Data(o.written.utf8))) }

        var newPage = page.page
        newPage["Annots"] = .array((file.resolve(newPage["Annots"]).array ?? []) + [.ref(fieldNum, 0)])
        add(page.num, page.gen, .dict(newPage))
        add(fieldNum, 0, field)

        var form = file.resolve(file.catalog["AcroForm"]).dict ?? [:]
        form["Fields"] = .array((file.resolve(form["Fields"]).array ?? []) + [.ref(fieldNum, 0)])
        form["SigFlags"] = .int((file.resolve(form["SigFlags"]).int ?? 0) | 3)
        if case .ref(let n, let g)? = file.catalog["AcroForm"], file.resolve(.ref(n, g)).dict != nil {
            add(n, g, .dict(form))
        } else {
            var root = file.catalog
            root["AcroForm"] = .dict(form)
            add(rootNum, rootGen, .dict(root))
        }

        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = TimeZone(identifier: "UTC")
        stamp.dateFormat = "'D:'yyyyMMddHHmmss'Z'"
        var room = 6000 + signer.certificate.count + signer.chain.reduce(0) { $0 + $1.count }
        if let postQuantum { room += postQuantum.certificate.count + 5000 }
        let blankRange = String(repeating: " ", count: 40)
        var body = "<</Type/Sig/Filter/Adobe.PPKLite/SubFilter/ETSI.CAdES.detached/ByteRange "
        let rangeAt = body.utf8.count
        body += "[" + blankRange + "]/Contents "
        let contentsAt = body.utf8.count
        body += "<" + String(repeating: "0", count: room * 2) + ">"
        body += "/M(\(stamp.string(from: date)))/Name\(PDFObj.text(cert.name).written)"
        if !reason.isEmpty { body += "/Reason\(PDFObj.text(reason).written)" }
        objects.append((sigNum, 0, Data((body + ">>").utf8)))

        var (out, offsets) = file.appending(objects)
        let start = offsets[sigNum]! + "\(sigNum) 0 obj\n".utf8.count
        let a = start + contentsAt, b = a + room * 2 + 2
        let range = "0 \(a) \(b) \(out.count - b)"
        out.replaceSubrange((start + rangeAt + 1)..<(start + rangeAt + 41), with: Data(range.padding(toLength: 40, withPad: " ", startingAt: 0).utf8))

        let content = out[..<a] + out[b...]
        // The standard signature covers the post-quantum one, so it can't be removed or swapped unnoticed.
        // It has to be a signed attribute: Apple's CMS code rejects files with unknown unsigned ones.
        let extra = try postQuantum.map { [DER.seq(OID.pqSignature, DER.set([try cms(over: content, signer: $0)]))] } ?? []
        let signature = try cms(over: content, signer: signer, signed: extra)
        guard signature.count <= room else { throw PDFFileError.tooBig }
        out.replaceSubrange((a + 1)..<(a + 1 + signature.count * 2), with: Data(signature.map { String(format: "%02x", $0) }.joined().utf8))

        // Never hand back a file whose new signature doesn't check out.
        guard let mine = DigitalVerifier.check(out).last, mine.field == fieldName, mine.integrity == .intact,
              mine.later == .nothing, postQuantum == nil || mine.postQuantum.isValid else {
            throw SigningError.failed("the finished signature didn’t pass its own check")
        }
        return out
    }
}

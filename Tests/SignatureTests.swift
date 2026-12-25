import CryptoKit
import Foundation
import PDFKit
import Security

/// Throwaway keys held in memory; the app itself keeps keys in the Secure Enclave or keychain.
func testSigner(_ name: String) throws -> Signer {
    let key = P256.Signing.PrivateKey(), sign: (Data) throws -> Data = { try key.signature(for: $0).derRepresentation }
    return Signer(certificate: try CertificateInfo.selfSigned(name: name, email: "test@example.com", keyInfo: key.publicKey.derRepresentation,
                                                              algorithm: DER.seq(OID.ecdsaSHA256), sign: sign), kind: .ecdsa, sign: sign)
}
func testRSASigner(_ name: String) throws -> Signer {
    let key = SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil)!
    let raw = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!, nil)! as Data
    let sign: (Data) throws -> Data = { SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, $0 as CFData, nil)! as Data }
    return Signer(certificate: try CertificateInfo.selfSigned(name: name, email: "", keyInfo: DER.seq(DER.seq(OID.rsa, DER.null), DER.bits(raw)),
                                                              algorithm: DER.seq(OID.rsaSHA256, DER.null), sign: sign), kind: .rsa, sign: sign)
}
func testPQSigner(_ name: String) throws -> Signer? {
    #if compiler(>=6.2)
    if #available(macOS 26, *) {
        let key = try MLDSA65.PrivateKey(), sign: (Data) throws -> Data = { try key.signature(for: $0) }
        return Signer(certificate: try CertificateInfo.selfSigned(name: name, email: "", keyInfo: CertificateInfo.mldsa65KeyInfo(key.publicKey.rawRepresentation),
                                                                  algorithm: DER.seq(OID.mldsa65), sign: sign), kind: .mldsa65, sign: sign)
    }
    #endif
    return nil
}

/// A small file using compressed-style cross-references and an object stream, as modern PDF software writes.
func modernPDF() -> Data {
    let packed = ["<</Type/Catalog/Pages 3 0 R>>", "<</Type/Pages/Kids[4 0 R]/Count 1>>",
                  "<</Type/Page/Parent 3 0 R/MediaBox[0 0 300 300]/Contents 5 0 R/Resources<</Font<</F<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>>>>>>>"]
    var head = "", body = ""
    for (i, o) in packed.enumerated() { head += "\(i + 2) \(body.utf8.count) "; body += o + " " }
    var out = Data("%PDF-1.7\n".utf8)
    let text = "BT /F 24 Tf 40 200 Td (MODERN) Tj ET"
    let five = out.count
    out += Data("5 0 obj\n<</Length \(text.utf8.count)>>\nstream\n\(text)\nendstream\nendobj\n".utf8)
    let one = out.count
    out += Data("1 0 obj\n<</Type/ObjStm/N 3/First \(head.utf8.count)/Length \((head + body).utf8.count)>>\nstream\n\(head)\(body)\nendstream\nendobj\n".utf8)
    let six = out.count
    var table = Data([0, 0, 0, 0])
    for (k, a, b) in [(1, one, 0), (2, 1, 0), (2, 1, 1), (2, 1, 2), (1, five, 0), (1, six, 0)] { table += Data([UInt8(k), UInt8(a >> 8), UInt8(a & 255), UInt8(b)]) }
    out += Data("6 0 obj\n<</Type/XRef/Size 7/W[1 2 1]/Root 2 0 R/Length \(table.count)>>\nstream\n".utf8) + table
    out += Data("\nendstream\nendobj\nstartxref\n\(six)\n%%EOF\n".utf8)
    return out
}

/// Checks a signature with Apple's own CMS code rather than ours.
func appleAccepts(_ pdf: Data) -> Bool {
    guard let f = try? PDFFile(pdf), let v = f.signatureFields().signed.last?.value,
          let r = v["ByteRange"]?.array?.compactMap(\.int), let c = v["Contents"]?.string, let cms = ASN1(Data(c))?.raw else { return false }
    var d: CMSDecoder?
    CMSDecoderCreate(&d)
    guard let d else { return false }
    let content = pdf[r[0]..<r[1]] + pdf[r[2]..<(r[2] + r[3])]
    guard CMSDecoderUpdateMessage(d, [UInt8](cms), cms.count) == errSecSuccess,
          CMSDecoderSetDetachedContent(d, content as CFData) == errSecSuccess, CMSDecoderFinalizeMessage(d) == errSecSuccess else { return false }
    var status = CMSSignerStatus.unsigned
    CMSDecoderCopySignerStatus(d, 0, SecPolicyCreateBasicX509(), false, &status, nil, nil)
    return status == .valid
}

func runSignatureTests(_ out: URL) throws {
    print("Digital signatures")
    let asha = try testSigner("Asha Fernandes"), ben = try testRSASigner("Ben Okafor"), pq = try testPQSigner("Asha Fernandes")
    let doc = sample(["CONTRACT", "TERMS"]).dataRepresentation()!
    let one = try DigitalSigning.sign(doc, with: asha, reason: "I agree")
    let r1 = DigitalVerifier.check(one)
    check("signed file verifies", r1.count == 1 && r1[0].integrity == .intact && r1[0].later == .nothing, "\(r1)")
    check("signer, email, reason and date readable", r1.first?.certificate?.name == "Asha Fernandes" && r1.first?.certificate?.email == "test@example.com" && r1.first?.reason == "I agree" && abs(r1.first?.claimedDate?.timeIntervalSinceNow ?? 99) < 5)
    check("unknown self-made certificate isn't called trusted", r1.first?.identity == .selfMade && r1.first?.verdict == .caution)
    let print1 = CertificateInfo(asha.certificate)!.fingerprint
    check("remembered and own certificates recognised", DigitalVerifier.check(one, known: [print1: "Asha"])[0].identity == .remembered("Asha") && DigitalVerifier.check(one, mine: [print1])[0].verdict == .good)
    check("Apple's CMS code agrees (ECDSA)", appleAccepts(one))
    check("original bytes untouched", one.starts(with: doc))
    check("PDFKit still reads every page", texts(one).elementsEqual(texts(doc)))
    let rsa = try DigitalSigning.sign(doc, with: ben)
    check("RSA certificate works, Apple agrees", DigitalVerifier.check(rsa).first?.integrity == .intact && appleAccepts(rsa))
    let modern = modernPDF(), ms = try DigitalSigning.sign(modern, with: asha)
    check("file with compressed cross-references", DigitalVerifier.check(ms).first?.integrity == .intact && texts(ms) == ["MODERN"] && appleAccepts(ms), "\(texts(ms))")

    print("Several signers")
    for (n, base) in [("classic", one), ("modern", ms)] {
        let two = try DigitalSigning.sign(base, with: ben), r = DigitalVerifier.check(two)
        check("\(n): second signature keeps the first valid", r.count == 2 && r.allSatisfy { $0.integrity == .intact } && r[0].later == .signatures && r[1].later == .nothing, "\(r.map { ($0.integrity, $0.later) })")
        let three = DigitalVerifier.check(try DigitalSigning.sign(two, with: asha))
        check("\(n): third signature too", three.count == 3 && three.dropLast().allSatisfy { $0.later == .signatures })
    }

    print("Tampering")
    func worst(_ d: Data) -> SignatureReport? { DigitalVerifier.check(d, mine: [print1]).first }
    let f = try PDFFile(one), v = f.signatureFields().signed[0].value, br = v["ByteRange"]!.array!.compactMap(\.int)
    var hits = 0, wrong = 0
    for i in stride(from: 9, to: one.count, by: max(1, one.count / 400)) where i < br[1] || i >= br[2] {
        var d = one
        d[i] ^= 1
        hits += 1
        if worst(d)?.integrity == .intact { wrong += 1 }
    }
    check("changing any signed byte is caught (\(hits) places)", hits > 100 && wrong == 0, "\(wrong) missed")
    var cms = one
    cms[br[1] + 400] = cms[br[1] + 400] == 0x61 ? 0x62 : 0x61
    check("changing the signature itself is caught", worst(cms)?.integrity != .intact)

    /// Adds an unsigned edit on the end, the way an attacker would.
    func edit(_ pdf: Data, _ change: (PDFFile) -> [(num: Int, gen: Int, body: Data)]) throws -> Data { let f = try PDFFile(pdf); return f.appending(change(f)).0 }
    let swapped = try edit(one) { f in
        var p = f.firstPage!.page
        p["Contents"] = .ref(f.nextNumber, 0)
        return [(f.firstPage!.num, 0, Data(PDFObj.dict(p).written.utf8)), (f.nextNumber, 0, Data("<</Length 0>>\nstream\n\nendstream".utf8))]
    }
    check("page swapped after signing is caught", worst(swapped)?.integrity == .intact && worst(swapped)?.later == .changes && worst(swapped)?.verdict == .caution)
    let covered = try edit(one) { f in
        var p = f.firstPage!.page
        p["Annots"] = .array(p["Annots"]!.array! + [.ref(f.nextNumber, 0)])
        return [(f.firstPage!.num, 0, Data(PDFObj.dict(p).written.utf8)), (f.nextNumber, 0, Data("<</Type/Annot/Subtype/Widget/FT/Sig/Rect[0 0 400 500]>>".utf8))]
    }
    check("visible box laid over the page is caught", worst(covered)?.later == .changes)
    let orphan = try edit(one) { f in [(f.nextNumber + 5, 0, Data("<</Type/Font>>".utf8))] }
    check("unexplained new object is caught", worst(orphan)?.later == .changes)
    check("edit then re-sign doesn't hide the edit", DigitalVerifier.check(try DigitalSigning.sign(swapped, with: ben)).first?.later == .changes)
    var gap = one
    let old = "0 \(br[1]) \(br[2]) \(br[3])", new = "0 \(br[1]) \(br[2] + 9) \(br[3] - 9)"
    gap.replaceSubrange(gap.range(of: Data(old.utf8))!, with: Data(new.utf8))
    check("widened unsigned gap is caught", worst(gap)?.integrity == .altered)
    check("signed version can be recovered", swapped.prefix(worst(swapped)!.signedLength) == one)

    print("Post-quantum (ML-DSA-65)")
    if let pq {
        let hybrid = try DigitalSigning.sign(doc, with: asha, postQuantum: pq), r = DigitalVerifier.check(hybrid)[0]
        check("both signatures verify", r.integrity == .intact && r.postQuantum == .valid("ML-DSA-65"), "\(r)")
        check("Apple's CMS code still accepts the file", appleAccepts(hybrid))
        // Signing standards allow an attribute's value to be anything, so also try a bad one that was signed over.
        let elsewhere = DER.seq(OID.pqSignature, DER.set([try DigitalSigning.cms(over: Data("hello".utf8), signer: pq)]))
        check("reusing one from another file is caught", try replacingCMS(hybrid) { try DigitalSigning.cms(over: $0, signer: asha, signed: [elsewhere]) }.postQuantum == .broken)
        let classic = DER.seq(OID.pqSignature, DER.set([try DigitalSigning.cms(over: Data(), signer: asha)]))
        check("an ordinary signature posing as post-quantum is caught", try replacingCMS(hybrid) { try DigitalSigning.cms(over: $0, signer: asha, signed: [classic]) }.postQuantum == .broken)
        // Swap the layer for a different, valid one without being able to re-sign.
        let mallory = try testPQSigner("Mallory")!
        check("swapping in someone else's breaks the signature", try replacingCMS(hybrid) { c in
            var whole = try DigitalSigning.cms(over: c, signer: asha, signed: [DER.seq(OID.pqSignature, DER.set([try DigitalSigning.cms(over: c, signer: pq)]))])
            let mine = DigitalVerifier.checkCMS(whole, over: c).pqSignature!, theirs = try DigitalSigning.cms(over: c, signer: mallory)
            guard theirs.count >= mine.count - 40, let at = whole.range(of: mine) else { return Data() }
            whole.replaceSubrange(at, with: theirs.prefix(mine.count) + Data(count: max(0, mine.count - theirs.count)))
            return whole
        }.integrity != .intact)
        let only = try DigitalSigning.sign(doc, with: pq), o = DigitalVerifier.check(only)[0]
        check("file signed only with ML-DSA verifies", o.integrity == .intact && o.isPostQuantumOnly && o.postQuantum.isValid)
        print("Recorded post-quantum keys")
        let pqPrint = CertificateInfo(pq.certificate)!.fingerprint, names = [print1: "Asha"], pair = [print1: pqPrint]
        func seen(_ d: Data, _ c: [String: String] = pair) -> SignatureReport { DigitalVerifier.check(d, known: names, companions: c)[0] }
        check("recorded key matches", seen(hybrid).postQuantumKey == .matches && seen(hybrid).verdict == .good && seen(hybrid).postQuantumCertificate?.fingerprint == pqPrint)
        check("leaving the post-quantum part out is flagged", seen(one).postQuantumKey == .missing && seen(one).verdict == .caution)
        let other = try DigitalSigning.sign(doc, with: asha, postQuantum: mallory)
        check("a different post-quantum key is flagged", seen(other).postQuantum.isValid && seen(other).postQuantumKey == .different && seen(other).verdict == .caution)
        check("nothing recorded, nothing flagged", seen(hybrid, [:]).postQuantumKey == .notRecorded && seen(one, [:]).verdict == .good)
        check("post-quantum only file recognised as the same person", seen(only).identity == .remembered("Asha") && seen(only).verdict == .good && seen(only, [:]).identity == .selfMade)
        check("your own standard signature isn't flagged", DigitalVerifier.check(one, mine: [print1], companions: pair)[0].verdict == .good)
        check("your own post-quantum only signature is yours", DigitalVerifier.check(only, mine: [print1], companions: pair)[0].identity == .you)
        check("a stranger with someone else's key pair isn't recognised", DigitalVerifier.check(other, known: [:], companions: pair)[0].identity == .selfMade)

        try hybrid.write(to: out.appendingPathComponent("hybrid.pdf"))
        try only.write(to: out.appendingPathComponent("mldsa-only.pdf"))
    } else { print("  skipped: needs macOS 26") }

    print("Certificates kept by the app")
    try MainActor.assumeIsolated {
        guard IdentityStore.canCreate else { print("  skipped: no Secure Enclave"); return }
        let folder = out.appendingPathComponent("Certificates-\(UUID().uuidString)"), st = IdentityStore(folder: folder, usesKeychain: false)
        let id = try st.create(name: "Zoë Müller", email: "zoe@example.com")
        let again = IdentityStore(folder: folder, usesKeychain: false), me = again.identities.first!
        check("certificate survives a relaunch", again.identities.count == 1 && me.id == id && me.info.name == "Zoë Müller")
        let extra = IdentityStore.hasPostQuantum ? try again.postQuantumSigner(for: me) : nil
        let signed = try DigitalSigning.sign(doc, with: try me.makeSigner(), postQuantum: extra), r = DigitalVerifier.check(signed, mine: again.ownFingerprints)[0]
        check("Secure Enclave keys sign, both layers", r.identity == .you && r.verdict == .good && (extra == nil || r.postQuantum.isValid) && appleAccepts(signed))
        if extra != nil { check("post-quantum key is reused", try again.postQuantumSigner(for: me).certificate == extra!.certificate) }
        try again.remember(CertificateInfo(asha.certificate)!, as: "Asha")
        check("remembered signer survives a relaunch", IdentityStore(folder: folder, usesKeychain: false).remembered[print1] == "Asha")
        let ashaCert = CertificateInfo(asha.certificate)!
        if let pq {
            let pqCert = CertificateInfo(pq.certificate)!
            check("own post-quantum key is on record", again.companions[me.id] == CertificateInfo(extra!.certificate)!.fingerprint)
            check("signers remembered by an older version still load", again.companions[print1] == nil)
            try again.remember(ashaCert, as: "Asha", postQuantum: pqCert)
            let later = IdentityStore(folder: folder, usesKeychain: false)
            check("recorded key survives a relaunch, names stay clean", later.companions[print1] == pqCert.fingerprint && later.remembered == [print1: "Asha"])
            try later.forget(pqCert)
            check("forgetting clears both", later.companions[print1] == nil && later.remembered.isEmpty)
        }
        try again.delete(me)
        check("deleting removes both keys", try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["remembered.json"])
    }

    print("Refusals and damaged files")
    do { _ = try DigitalSigning.sign(PDFEngine.build(PDFEngine.pages(of: file(sample(["X"]))), password: "pw"), with: asha); check("password-protected file refused", false) }
    catch { check("password-protected file refused", (error as? PDFFileError) == .encrypted) }
    let certified = try edit(doc) { f in
        var c = f.catalog
        c["AcroForm"] = .dict(["Fields": .array([.ref(f.nextNumber, 0)])])
        guard case .ref(let root, _)? = f.trailer["Root"] else { return [] }
        return [(root, 0, Data(PDFObj.dict(c).written.utf8)),
                (f.nextNumber, 0, Data("<</FT/Sig/T(A)/V<</Type/Sig/Reference[<</TransformMethod/DocMDP/TransformParams<</P 1>>>>]>>>>".utf8))]
    }
    do { _ = try DigitalSigning.sign(certified, with: asha); check("file locked by its author refused", false) } catch { check("file locked by its author refused", (error as? PDFFileError) == .locked) }
    check("unsigned file has no signatures", DigitalVerifier.check(doc).isEmpty)
    var rng = SystemRandomNumberGenerator()
    for base in [one, ms, modern] {
        for n in 0..<250 {
            var d = base
            for _ in 0..<(1 + n % 12) { d[Int.random(in: 0..<d.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng) }
            if n % 5 == 0 { d = d.prefix(Int.random(in: 0..<d.count, using: &rng)) }
            _ = DigitalVerifier.check(Data(d))
        }
    }
    for n in 0..<400 {
        var c = [UInt8](try DigitalSigning.cms(over: doc, signer: asha))
        for _ in 0..<(1 + n % 6) { c[Int.random(in: 0..<c.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng) }
        _ = DigitalVerifier.checkCMS(Data(c), over: doc)
    }
    check("1,150 randomly corrupted files and signatures, no crash", true)
    try one.write(to: out.appendingPathComponent("signed-ecdsa.pdf"))
    try rsa.write(to: out.appendingPathComponent("signed-rsa.pdf"))
}

/// Swaps the signature inside a signed PDF for one made by `make`, which is given the signed bytes.
private func replacingCMS(_ signed: Data, _ make: (Data) throws -> Data) throws -> SignatureReport {
    var pdf = signed
    let r = try PDFFile(pdf).signatureFields().signed[0].value["ByteRange"]!.array!.compactMap(\.int)
    let hex = try make(pdf[..<r[1]] + pdf[r[2]...]).map { String(format: "%02x", $0) }.joined()
    pdf.replaceSubrange((r[1] + 1)..<(r[2] - 1), with: Data(hex.padding(toLength: r[2] - r[1] - 2, withPad: "0", startingAt: 0).utf8))
    return DigitalVerifier.check(pdf)[0]
}

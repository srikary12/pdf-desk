import Compression
import Foundation

/// A PDF value as written in the file.
indirect enum PDFObj: Equatable {
    case null, bool(Bool), int(Int), real(String), string([UInt8]), name(String)
    case array([PDFObj]), dict([String: PDFObj]), ref(Int, Int), stream([String: PDFObj], Int)

    var dict: [String: PDFObj]? {
        switch self { case .dict(let d), .stream(let d, _): return d; default: return nil }
    }
    var array: [PDFObj]? { if case .array(let a) = self { return a }; return nil }
    var int: Int? { if case .int(let i) = self { return i }; return nil }
    var name: String? { if case .name(let n) = self { return n }; return nil }
    var string: [UInt8]? { if case .string(let s) = self { return s }; return nil }

    /// Text strings are UTF-16 or UTF-8 when marked, otherwise close enough to Latin-1.
    var text: String? {
        guard let s = string else { return nil }
        if s.starts(with: [0xFE, 0xFF]) { return String(bytes: s.dropFirst(2), encoding: .utf16BigEndian) }
        if s.starts(with: [0xEF, 0xBB, 0xBF]) { return String(bytes: s.dropFirst(3), encoding: .utf8) }
        return String(bytes: s, encoding: .isoLatin1)
    }
    static func text(_ s: String) -> PDFObj {
        .string([0xFE, 0xFF] + s.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 255)] })
    }

    var written: String {
        switch self {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .int(let i): return String(i)
        case .real(let r): return r
        case .string(let s): return "<" + s.map { String(format: "%02x", $0) }.joined() + ">"
        case .name(let n):
            return "/" + n.unicodeScalars.map { c in
                let plain = (33...126).contains(c.value) && !"#%()<>[]{}/".unicodeScalars.contains(c)
                return plain ? String(c) : String(format: "#%02x", c.value)
            }.joined()
        case .array(let a): return "[" + a.map(\.written).joined(separator: " ") + "]"
        case .dict(let d), .stream(let d, _):
            return "<<" + d.sorted { $0.key < $1.key }.map { PDFObj.name($0.key).written + " " + $0.value.written }.joined() + ">>"
        case .ref(let n, let g): return "\(n) \(g) R"
        }
    }
}

enum PDFFileError: LocalizedError {
    case damaged, encrypted, locked, tooBig
    var errorDescription: String? {
        switch self {
        case .damaged: return "This PDF’s structure couldn’t be read reliably. For signing, open it in Merge & Edit and save a fresh copy first."
        case .encrypted: return "This PDF is password-protected. Unlock it first, then sign the unlocked copy."
        case .locked: return "Its author locked this PDF against any change, including new signatures."
        case .tooBig: return "The signature didn’t fit in the space set aside for it."
        }
    }
}

/// Reads PDF syntax. Files are untrusted, so nothing here may trap or run away.
private struct Lexer {
    let b: [UInt8]
    var i: Int

    static func isSpace(_ c: UInt8) -> Bool { c == 32 || (9...10).contains(c) || (12...13).contains(c) || c == 0 }
    static func isDelimiter(_ c: UInt8) -> Bool { "()<>[]{}/%".utf8.contains(c) }

    mutating func skipSpace() {
        while i < b.count {
            if Self.isSpace(b[i]) { i += 1 } else if b[i] == 0x25 {
                while i < b.count, b[i] != 10, b[i] != 13 { i += 1 }
            } else { return }
        }
    }
    mutating func word() -> String {
        skipSpace()
        let s = i
        while i < b.count, !Self.isSpace(b[i]), !Self.isDelimiter(b[i]), i - s < 64 { i += 1 }
        return String(decoding: b[s..<i], as: UTF8.self)
    }
    mutating func take(_ s: String) -> Bool {
        skipSpace()
        guard b[min(i, b.count)...].starts(with: s.utf8) else { return false }
        i += s.utf8.count
        return true
    }
    /// Short enough that later arithmetic can't overflow.
    static func number(_ s: String) -> Int? { s.utf8.count <= 12 ? Int(s) : nil }

    mutating func object(_ depth: Int = 0) throws -> PDFObj {
        skipSpace()
        guard depth < 60, i < b.count else { throw PDFFileError.damaged }
        switch b[i] {
        case 0x2F: return .name(try name())
        case 0x28: return .string(try literal())
        case 0x5B:
            i += 1
            var a: [PDFObj] = []
            while !take("]") { a.append(try object(depth + 1)) }
            return .array(a)
        case 0x3C where i + 1 < b.count && b[i + 1] == 0x3C:
            i += 2
            var d: [String: PDFObj] = [:]
            while !take(">>") {
                guard i < b.count, b[i] == 0x2F else { throw PDFFileError.damaged }
                let key = try name()
                d[key] = try object(depth + 1)
            }
            return .dict(d)
        case 0x3C:
            guard let end = b[i...].firstIndex(of: 0x3E), let s = Self.hex(b[(i + 1)..<end]) else { throw PDFFileError.damaged }
            i = end + 1
            return .string(s)
        default:
            let w = word()
            if let n = Self.number(w) {
                let mark = i
                if n >= 0, let g = Self.number(word()), g >= 0, word() == "R" { return .ref(n, g) }
                i = mark
                return .int(n)
            }
            switch w {
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "null": return .null
            default:
                guard !w.isEmpty, w.utf8.allSatisfy({ "+-.0123456789".utf8.contains($0) }) else { throw PDFFileError.damaged }
                return .real(w)
            }
        }
    }

    static func hex(_ s: ArraySlice<UInt8>) -> [UInt8]? {
        var out: [UInt8] = [], high: UInt8?
        out.reserveCapacity(s.count / 2)
        for c in s where !isSpace(c) {
            let v: UInt8
            switch c {
            case 48...57: v = c - 48
            case 65...70: v = c - 55
            case 97...102: v = c - 87
            default: return nil
            }
            if let h = high { out.append(h << 4 | v); high = nil } else { high = v }
        }
        if let h = high { out.append(h << 4) }
        return out
    }

    private mutating func name() throws -> String {
        i += 1
        var s = String.UnicodeScalarView()
        while i < b.count, !Self.isSpace(b[i]), !Self.isDelimiter(b[i]) {
            if b[i] == 0x23, i + 2 < b.count, let v = Self.hex(b[(i + 1)...(i + 2)]), v.count == 1 {
                s.append(Unicode.Scalar(v[0])); i += 3
            } else { s.append(Unicode.Scalar(b[i])); i += 1 }
        }
        return String(s)
    }

    private mutating func literal() throws -> [UInt8] {
        i += 1
        var out: [UInt8] = [], depth = 1
        while i < b.count {
            let c = b[i]
            i += 1
            switch c {
            case 0x28: depth += 1; out.append(c)
            case 0x29:
                depth -= 1
                if depth == 0 { return out }
                out.append(c)
            case 0x5C:
                guard i < b.count else { throw PDFFileError.damaged }
                let e = b[i]
                i += 1
                switch e {
                case 0x6E: out.append(10)
                case 0x72: out.append(13)
                case 0x74: out.append(9)
                case 0x62: out.append(8)
                case 0x66: out.append(12)
                case 13: if i < b.count, b[i] == 10 { i += 1 }
                case 10: break
                case 48...55:
                    var v = Int(e - 48), n = 1
                    while n < 3, i < b.count, (48...55).contains(b[i]) { v = v * 8 + Int(b[i] - 48); i += 1; n += 1 }
                    out.append(UInt8(v & 255))
                default: out.append(e)
                }
            default: out.append(c)
            }
        }
        throw PDFFileError.damaged
    }
}

/// A PDF's object structure, read without changing a byte. PDFKit can't do this, and signatures
/// depend on the exact bytes.
final class PDFFile {
    enum Entry: Equatable { case free, at(Int, Int), packed(Int, Int) }

    let bytes: [UInt8]
    private(set) var entries: [Int: Entry] = [:]
    private(set) var trailer: [String: PDFObj] = [:]
    private(set) var startxref = 0
    private(set) var usesXrefStream = false
    private var cache: [Int: PDFObj] = [:]
    private var loading: Set<Int> = []
    private var packs: [Int: [Int: PDFObj]] = [:]

    var isEncrypted: Bool { trailer["Encrypt"].map { $0 != .null } ?? false }

    init(_ data: Data) throws {
        bytes = [UInt8](data)
        guard bytes.starts(with: "%PDF-".utf8) else { throw PDFFileError.damaged }
        let mark = Array("startxref".utf8)
        var at = bytes.count - mark.count
        let floor = max(0, bytes.count - 4096)
        while at >= floor, !bytes[at...].starts(with: mark) { at -= 1 }
        guard at >= floor else { throw PDFFileError.damaged }
        var lex = Lexer(b: bytes, i: at + mark.count)
        guard let offset = Lexer.number(lex.word()) else { throw PDFFileError.damaged }
        startxref = offset

        var next: [Int] = [offset], seen: Set<Int> = []
        while !next.isEmpty {
            let offset = next.removeFirst()
            guard offset >= 0, offset < bytes.count, seen.count < 2000 else { throw PDFFileError.damaged }
            guard seen.insert(offset).inserted else { continue }
            let t = try readXref(offset, newest: seen.count == 1)
            if trailer.isEmpty { trailer = t }
            if let s = t["XRefStm"]?.int { next.append(s) }
            if let p = t["Prev"]?.int { next.append(p) }
        }
        guard trailer["Root"] != nil else { throw PDFFileError.damaged }
    }

    private func readXref(_ offset: Int, newest: Bool) throws -> [String: PDFObj] {
        var lex = Lexer(b: bytes, i: offset)
        if lex.take("xref") {
            while !lex.take("trailer") {
                guard let first = Lexer.number(lex.word()), let count = Lexer.number(lex.word()),
                      first >= 0, count >= 0, count <= bytes.count / 8 else { throw PDFFileError.damaged }
                for n in 0..<count {
                    guard let pos = Lexer.number(lex.word()), let gen = Lexer.number(lex.word()) else { throw PDFFileError.damaged }
                    let kind = lex.word()
                    guard kind == "n" || kind == "f" else { throw PDFFileError.damaged }
                    if entries[first + n] == nil { entries[first + n] = kind == "n" ? .at(pos, gen) : .free }
                }
            }
            guard let t = try lex.object().dict else { throw PDFFileError.damaged }
            return t
        }
        if newest { usesXrefStream = true }
        guard case .stream(let d, let start)? = try readObject(at: offset)?.1, d["Type"]?.name == "XRef",
              let w = d["W"]?.array?.compactMap(\.int), w.count == 3, w.allSatisfy({ (0...7).contains($0) }),
              let size = d["Size"]?.int, size >= 0, w.reduce(0, +) > 0 else { throw PDFFileError.damaged }
        let data = try decode(d, start)
        let index = d["Index"]?.array?.compactMap(\.int) ?? [0, size]
        var i = 0
        func field(_ n: Int, _ fallback: Int) -> Int {
            if n == 0 { return fallback }
            var v = 0
            for _ in 0..<n { v = v << 8 | Int(data[i]); i += 1 }
            return v
        }
        for pair in stride(from: 0, to: index.count - 1, by: 2) {
            guard index[pair] >= 0, index[pair + 1] >= 0 else { throw PDFFileError.damaged }
            for n in 0..<index[pair + 1] {
                guard i + w.reduce(0, +) <= data.count else { return d }
                let kind = field(w[0], 1), a = field(w[1], 0), b = field(w[2], 0)
                let (num, over) = index[pair].addingReportingOverflow(n)
                guard !over, entries[num] == nil else { continue }
                entries[num] = kind == 1 ? .at(a, b) : kind == 2 ? .packed(a, b) : .free
            }
        }
        return d
    }

    /// Reads "n g obj ..." at a byte offset.
    private func readObject(at offset: Int) throws -> (Int, PDFObj)? {
        guard offset >= 0, offset < bytes.count else { return nil }
        var lex = Lexer(b: bytes, i: offset)
        guard let num = Lexer.number(lex.word()), Lexer.number(lex.word()) != nil, lex.take("obj") else { return nil }
        let value = try lex.object()
        if case .dict(let d) = value, lex.take("stream") {
            if lex.i < bytes.count, bytes[lex.i] == 13 { lex.i += 1 }
            if lex.i < bytes.count, bytes[lex.i] == 10 { lex.i += 1 }
            return (num, .stream(d, lex.i))
        }
        return (num, value)
    }

    func object(_ num: Int) -> PDFObj {
        if let c = cache[num] { return c }
        guard loading.insert(num).inserted else { return .null }
        defer { loading.remove(num) }
        var value = PDFObj.null
        switch entries[num] {
        case .at(let pos, _)?:
            if let (n, v) = try? readObject(at: pos), n == num { value = v }
        case .packed(let pack, _)?:
            value = unpack(pack)[num] ?? .null
        default: break
        }
        cache[num] = value
        return value
    }

    func resolve(_ o: PDFObj?) -> PDFObj {
        var o = o ?? .null
        for _ in 0..<20 { guard case .ref(let n, _) = o else { return o }; o = object(n) }
        return .null
    }

    private func unpack(_ num: Int) -> [Int: PDFObj] {
        if let p = packs[num] { return p }
        packs[num] = [:]
        guard case .at? = entries[num], case .stream(let d, let start) = object(num),
              let count = resolve(d["N"]).int, let first = resolve(d["First"]).int,
              count >= 0, first >= 0, let data = try? decode(d, start) else { return [:] }
        var out: [Int: PDFObj] = [:], head = Lexer(b: data, i: 0)
        for _ in 0..<min(count, data.count) {
            guard let n = Lexer.number(head.word()), let at = Lexer.number(head.word()), at >= 0, first + at < data.count else { break }
            var body = Lexer(b: data, i: first + at)
            if out[n] == nil, let v = try? body.object() { out[n] = v }
        }
        packs[num] = out
        return out
    }

    /// Stream contents, for the two kinds of stream that hold file structure.
    private func decode(_ d: [String: PDFObj], _ start: Int) throws -> [UInt8] {
        guard let length = resolve(d["Length"]).int, length >= 0, length <= bytes.count - start else { throw PDFFileError.damaged }
        let raw = Array(bytes[start..<(start + length)])
        let filter = resolve(d["Filter"]), names = filter.array?.map { resolve($0).name } ?? (filter == .null ? [] : [filter.name])
        guard !names.isEmpty else { return raw }
        guard names == ["FlateDecode"], raw.count > 2 else { throw PDFFileError.damaged }
        let data = try inflate(Array(raw.dropFirst(2)))
        let parms = resolve(d["DecodeParms"]), p = (parms.array.map { resolve($0.first) } ?? parms).dict ?? [:]
        let predictor = resolve(p["Predictor"]).int ?? 1
        if predictor == 1 { return data }
        let columns = resolve(p["Columns"]).int ?? 1
        guard predictor >= 10, (1...10_000).contains(columns) else { throw PDFFileError.damaged }
        var out: [UInt8] = [], above = [UInt8](repeating: 0, count: columns), i = 0
        while i + 1 + columns <= data.count {
            let kind = data[i]
            var row = Array(data[(i + 1)...(i + columns)])
            for x in 0..<columns {
                let left = x > 0 ? Int(row[x - 1]) : 0, up = Int(above[x]), corner = x > 0 ? Int(above[x - 1]) : 0
                let add: Int
                switch kind {
                case 0: add = 0
                case 1: add = left
                case 2: add = up
                case 3: add = (left + up) / 2
                case 4:
                    let e = left + up - corner, a = abs(e - left), b = abs(e - up), c = abs(e - corner)
                    add = a <= b && a <= c ? left : b <= c ? up : corner
                default: throw PDFFileError.damaged
                }
                row[x] = UInt8((Int(row[x]) + add) & 255)
            }
            out += row
            above = row
            i += columns + 1
        }
        return out
    }

    private func inflate(_ data: [UInt8]) throws -> [UInt8] {
        var size = max(data.count * 6, 4096)
        while size <= 256 << 20 {
            var out = [UInt8](repeating: 0, count: size)
            let n = compression_decode_buffer(&out, size, data, data.count, nil, COMPRESSION_ZLIB)
            if n == 0 { break }
            if n < size { return Array(out[..<n]) }
            size *= 4
        }
        throw PDFFileError.damaged
    }

    // MARK: Document structure

    var catalog: [String: PDFObj] { resolve(trailer["Root"]).dict ?? [:] }

    var firstPage: (num: Int, gen: Int, page: [String: PDFObj])? {
        var node = catalog["Pages"] ?? .null
        for _ in 0..<64 {
            guard case .ref(let n, let g) = node, let d = resolve(node).dict else { return nil }
            guard let kids = resolve(d["Kids"]).array else { return (n, g, d) }
            // Skip empty branches.
            guard let next = kids.first(where: { k in
                resolve(resolve(k).dict?["Kids"]).array.map { !$0.isEmpty } ?? (resolve(k).dict != nil)
            }) else { return nil }
            node = next
        }
        return nil
    }

    struct SignatureField { let name: String; let value: [String: PDFObj] }

    /// Every filled-in signature field, in form order, and all the names already taken.
    func signatureFields() -> (signed: [SignatureField], names: Set<String>) {
        var signed: [SignatureField] = [], names: Set<String> = [], seen: Set<Int> = []
        func walk(_ o: PDFObj, _ prefix: String, _ type: String?, _ depth: Int) {
            if case .ref(let n, _) = o { guard seen.insert(n).inserted else { return } }
            guard depth < 32, let d = resolve(o).dict else { return }
            let own = resolve(d["T"]).text
            let name = [prefix, own ?? ""].filter { !$0.isEmpty }.joined(separator: ".")
            if own != nil { names.insert(name) }
            let type = resolve(d["FT"]).name ?? type
            if type == "Sig", let v = resolve(d["V"]).dict { signed.append(SignatureField(name: name, value: v)) }
            for k in resolve(d["Kids"]).array ?? [] { walk(k, name, type, depth + 1) }
        }
        for f in resolve(resolve(catalog["AcroForm"]).dict?["Fields"]).array ?? [] { walk(f, "", nil, 0) }
        return (signed, names)
    }

    /// True when the author certified the file with "no changes allowed".
    var isLockedByAuthor: Bool {
        signatureFields().signed.contains { f in
            (resolve(f.value["Reference"]).array ?? []).contains { r in
                let d = resolve(r).dict ?? [:]
                return resolve(d["TransformMethod"]).name == "DocMDP" && resolve(resolve(d["TransformParams"]).dict?["P"]).int == 1
            }
        }
    }

    // MARK: Appending

    /// Adds objects to the end of the file, leaving everything already there untouched.
    /// `body` is the text of each object. Returns the new file and where each object starts.
    func appending(_ objects: [(num: Int, gen: Int, body: Data)]) -> (Data, [Int: Int]) {
        var out = Data(bytes)
        if bytes.last != 10 { out.append(10) }
        var at: [Int: Int] = [:]
        for o in objects {
            at[o.num] = out.count
            out += Data("\(o.num) \(o.gen) obj\n".utf8) + o.body + Data("\nendobj\n".utf8)
        }
        var t = trailer.filter { ["Root", "Info", "ID"].contains($0.key) }
        t["Prev"] = .int(startxref)
        let xref = out.count
        var gens = Dictionary(uniqueKeysWithValues: objects.map { ($0.num, $0.gen) })
        if usesXrefStream {
            // A file that uses compressed cross-references has to be extended in the same style.
            let own = max(nextNumber, (gens.keys.max() ?? 0) + 1)
            at[own] = xref
            gens[own] = 0
            let nums = at.keys.sorted()
            var data = Data()
            for n in nums {
                let p = at[n]!, g = gens[n]!
                data.append(contentsOf: [1, UInt8(p >> 32 & 255), UInt8(p >> 24 & 255), UInt8(p >> 16 & 255),
                                         UInt8(p >> 8 & 255), UInt8(p & 255), UInt8(g >> 8 & 255), UInt8(g & 255)])
            }
            t["Type"] = .name("XRef")
            t["Size"] = .int(max(nextNumber, own + 1))
            t["W"] = .array([.int(1), .int(5), .int(2)])
            t["Index"] = .array(nums.flatMap { [.int($0), .int(1)] })
            t["Length"] = .int(data.count)
            out += Data("\(own) 0 obj\n\(PDFObj.dict(t).written)\nstream\n".utf8) + data + Data("\nendstream\nendobj\n".utf8)
        } else {
            t["Size"] = .int(max(nextNumber, (gens.keys.max() ?? 0) + 1))
            var table = "xref\n"
            for n in at.keys.sorted() { table += "\(n) 1\n" + String(format: "%010d %05d n \n", at[n]!, gens[n]!) }
            out += Data((table + "trailer\n\(PDFObj.dict(t).written)\n").utf8)
        }
        out += Data("startxref\n\(xref)\n%%EOF\n".utf8)
        return (out, at)
    }

    var nextNumber: Int { max(trailer["Size"]?.int ?? 0, (entries.keys.max() ?? 0) + 1, 1) }
}

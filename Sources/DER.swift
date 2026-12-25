import Foundation

/// Just enough ASN.1 to write certificates and CMS signatures.
enum DER {
    static func tlv(_ tag: UInt8, _ body: Data) -> Data {
        var out = Data([tag])
        let n = body.count
        if n < 128 {
            out.append(UInt8(n))
        } else {
            var size: [UInt8] = [], v = n
            while v > 0 { size.insert(UInt8(v & 255), at: 0); v >>= 8 }
            out.append(0x80 | UInt8(size.count))
            out.append(contentsOf: size)
        }
        return out + body
    }
    static func seq(_ parts: Data...) -> Data { tlv(0x30, parts.reduce(Data(), +)) }
    static func seq(_ parts: [Data]) -> Data { tlv(0x30, parts.reduce(Data(), +)) }
    /// DER requires the members of a SET OF to be sorted.
    static func set(_ parts: [Data], tag: UInt8 = 0x31) -> Data {
        tlv(tag, parts.sorted { $0.lexicographicallyPrecedes($1) }.reduce(Data(), +))
    }
    static func octets(_ d: Data) -> Data { tlv(4, d) }
    static func bits(_ d: Data) -> Data { tlv(3, Data([0]) + d) }
    static func utf8(_ s: String) -> Data { tlv(12, Data(s.utf8)) }
    static let null = Data([5, 0]), yes = Data([1, 1, 255])
    static func int(_ v: Int) -> Data { tlv(2, Data([UInt8(v)])) }     // 0...127 is all we need

    static func time(_ date: Date) -> Data {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        let year = Calendar(identifier: .gregorian).component(.year, from: date)
        f.dateFormat = year < 2050 ? "yyMMddHHmmss'Z'" : "yyyyMMddHHmmss'Z'"
        return tlv(year < 2050 ? 23 : 24, Data(f.string(from: date).utf8))
    }

    /// Accepts arcs of any size, because UUID-based identifiers (2.25.x) are 128 bits long.
    static func oid(_ dotted: String) -> Data {
        var arcs = dotted.split(separator: ".").map { $0.compactMap(\.wholeNumberValue) }
        let first = arcs.removeFirst()[0] * 40 + arcs.removeFirst().reduce(0) { $0 * 10 + $1 }
        var out = Data()
        for var digits in [String(first).compactMap(\.wholeNumberValue)] + arcs {
            var group: [UInt8] = []
            repeat {
                var rest = 0, next: [Int] = []
                for d in digits {
                    let v = rest * 10 + d
                    if !next.isEmpty || v / 128 > 0 { next.append(v / 128) }
                    rest = v % 128
                }
                group.insert(UInt8(rest) | (group.isEmpty ? 0 : 0x80), at: 0)
                digits = next
            } while !digits.isEmpty
            out.append(contentsOf: group)
        }
        return tlv(6, out)
    }
}

/// A read-only view of one ASN.1 value. Input is untrusted, so every length is checked.
struct ASN1 {
    let bytes: [UInt8]
    let tag: UInt8
    let full: Range<Int>
    let body: Range<Int>

    init?(_ data: Data) { self.init([UInt8](data), at: 0, limit: data.count) }

    init?(_ b: [UInt8], at start: Int, limit: Int, depth: Int = 0) {
        guard depth < 40, limit <= b.count, start >= 0, start + 2 <= limit, b[start] & 0x1f != 0x1f else { return nil }
        bytes = b
        tag = b[start]
        let l = Int(b[start + 1])
        var i = start + 2
        if l < 0x80 {
            guard l <= limit - i else { return nil }
            body = i..<(i + l)
            full = start..<(i + l)
        } else if l == 0x80 {
            // Indefinite length: older signing software still writes it.
            guard tag & 0x20 != 0 else { return nil }
            let first = i
            while true {
                guard i + 2 <= limit else { return nil }
                if b[i] == 0 && b[i + 1] == 0 { break }
                guard let child = ASN1(b, at: i, limit: limit, depth: depth + 1) else { return nil }
                i = child.full.upperBound
            }
            body = first..<i
            full = start..<(i + 2)
        } else {
            let n = l & 0x7f
            guard n <= 4, n <= limit - i else { return nil }
            var len = 0
            for _ in 0..<n { len = len << 8 | Int(b[i]); i += 1 }
            guard len <= limit - i else { return nil }
            body = i..<(i + len)
            full = start..<(i + len)
        }
    }

    var children: [ASN1] {
        guard tag & 0x20 != 0 else { return [] }
        var out: [ASN1] = [], i = body.lowerBound
        while i < body.upperBound {
            guard let c = ASN1(bytes, at: i, limit: body.upperBound) else { return [] }
            out.append(c)
            i = c.full.upperBound
        }
        return out
    }
    var raw: Data { Data(bytes[full]) }
    var content: Data { Data(bytes[body]) }
    /// Octet strings may be split into pieces in BER.
    var octets: Data { tag & 0x20 == 0 ? content : children.reduce(Data()) { $0 + $1.content } }
    var bitString: Data { content.isEmpty ? Data() : Data(content.dropFirst()) }

    var text: String? {
        switch tag {
        case 12, 19, 22, 18, 26: return String(data: content, encoding: .utf8) ?? String(data: content, encoding: .isoLatin1)
        case 20: return String(data: content, encoding: .isoLatin1)
        case 30: return String(data: content, encoding: .utf16BigEndian)
        default: return nil
        }
    }

    var date: Date? {
        guard tag == 23 || tag == 24, var s = String(data: content, encoding: .ascii), s.hasSuffix("Z") else { return nil }
        if tag == 23 { s = ((Int(s.prefix(2)) ?? 0) < 50 ? "20" : "19") + s }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMddHHmmss'Z'"
        return f.date(from: s)
    }
}

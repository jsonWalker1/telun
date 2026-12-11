import Foundation

/// A minimal DER writer: just enough ASN.1 to build one self-signed certificate and one PKCS#12 container.
enum DER {
    static func tlv(_ tag: UInt8, _ body: Data) -> Data {
        let n = body.count
        let length: [UInt8] = n < 0x80 ? [UInt8(n)] : n <= 0xFF ? [0x81, UInt8(n)] : n <= 0xFFFF ? [0x82, UInt8(n >> 8), UInt8(n & 0xFF)] : [0x83, UInt8(n >> 16), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)]
        return Data([tag] + length) + body
    }
    static func sequence(_ parts: Data...) -> Data { tlv(0x30, parts.reduce(Data(), +)) }
    static func set(_ parts: Data...) -> Data { tlv(0x31, parts.reduce(Data(), +)) }
    static func integer(_ value: Int) -> Data { integer(bytes: Data([UInt8(truncatingIfNeeded: value)])) }
    /// `bytes` is a big-endian magnitude; a leading zero byte is added when the top bit is set so the number stays positive.
    static func integer(bytes: Data) -> Data {
        var b = Data(bytes.drop(while: { $0 == 0 })); if b.isEmpty { b = Data([0]) }
        if b[b.startIndex] & 0x80 != 0 { b.insert(0, at: b.startIndex) }
        return tlv(0x02, b)
    }
    static func octetString(_ d: Data) -> Data { tlv(0x04, d) }
    static func oid(_ bytes: [UInt8]) -> Data { tlv(0x06, Data(bytes)) }
    static let null = Data([0x05, 0x00])
    static func utf8String(_ s: String) -> Data { tlv(0x0C, Data(s.utf8)) }
    static func bitString(_ d: Data) -> Data { tlv(0x03, Data([0]) + d) }
    static func contextExplicit(_ n: UInt8, _ body: Data) -> Data { tlv(0xA0 | n, body) }
    /// UTCTime until 2049, GeneralizedTime from 2050 (RFC 5280).
    static func time(_ date: Date) -> Data {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let y = c.year!
        func two(_ v: Int?) -> String { String(format: "%02d", v!) }
        let rest = two(c.month) + two(c.day) + two(c.hour) + two(c.minute) + two(c.second) + "Z"
        return y < 2050 ? tlv(0x17, Data((two(y % 100) + rest).utf8)) : tlv(0x18, Data((String(format: "%04d", y) + rest).utf8))
    }
}

// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// An instant: seconds since the Unix epoch and nanoseconds within that
/// second. It carries no time zone, so two dates that denote the same instant
/// are the same timestamp and pack to the same bytes.
///
/// It encodes as MessagePack's timestamp extension (type -1) in its smallest
/// form: 32-bit when the seconds fit an unsigned 32-bit integer and there are
/// no nanoseconds, 64-bit when the seconds fit 34 unsigned bits, and 96-bit
/// otherwise.
public struct Timestamp: Sendable, Hashable, Comparable {

    /// Seconds since 1970-01-01T00:00:00Z.
    public let seconds: Int64
    /// Nanoseconds within the second: 0 ..< 1,000,000,000.
    public let nanoseconds: Int32

    /// The timestamp `seconds` seconds and `nanoseconds` nanoseconds after the
    /// Unix epoch. The nanoseconds may lie outside 0 ..< 1e9; they are carried
    /// into the seconds, as Go's `UnixTime` does.
    public init(seconds: Int64, nanoseconds: Int64 = 0) {
        var sec = seconds
        var nsec = nanoseconds
        if nsec < 0 || nsec >= Timestamp.nanosPerSecond {
            let n = nsec / Timestamp.nanosPerSecond
            sec &+= n
            nsec -= n * Timestamp.nanosPerSecond
            if nsec < 0 {
                nsec += Timestamp.nanosPerSecond
                sec &-= 1
            }
        }
        self.seconds = sec
        self.nanoseconds = Int32(nsec)
    }

    init(uncheckedSeconds seconds: Int64, nanoseconds: Int32) {
        self.seconds = seconds
        self.nanoseconds = nanoseconds
    }

    /// The instant of a date, to the microsecond. A `Date` is a `Double` of
    /// seconds, which holds an instant of this era to a fraction of a
    /// microsecond and not exactly: 1,793,345,319.075 is
    /// 1,793,345,319.074999809… as a `Double`. To the microsecond, a date
    /// made of whole milliseconds or microseconds is the instant it was made
    /// of.
    public init(_ date: Date) {
        let t = date.timeIntervalSince1970
        let whole = t.rounded(.down)
        let sec = whole.isFinite ? Int64(exactly: whole) ?? (whole > 0 ? .max : .min) : 0
        var nsec = whole.isFinite ? Int64(((t - whole) * 1e6).rounded()) * 1000 : 0
        var s = sec
        if nsec >= Timestamp.nanosPerSecond {
            nsec -= Timestamp.nanosPerSecond
            s &+= 1
        }
        self.init(uncheckedSeconds: s, nanoseconds: Int32(nsec))
    }

    /// The current instant.
    public static func now() -> Timestamp {
        Timestamp(Date())
    }

    /// The instant as a date, to the precision of its `Double`.
    public var date: Date {
        Date(timeIntervalSince1970: Double(seconds) + Double(nanoseconds) / 1e9)
    }

    static let nanosPerSecond: Int64 = 1_000_000_000

    public static func < (a: Timestamp, b: Timestamp) -> Bool {
        (a.seconds, a.nanoseconds) < (b.seconds, b.nanoseconds)
    }

    // MARK: - Payload

    /// The smallest payload of the extension that holds the instant.
    var payload: [UInt8] {
        if nanoseconds == 0 && seconds >= 0 && seconds <= 0xffff_ffff {
            return Packer.bigEndian(UInt32(seconds))
        }
        if seconds >= 0 && seconds <= (1 << 34) - 1 {
            return Packer.bigEndian(UInt64(nanoseconds) << 34 | UInt64(seconds))
        }
        return Packer.bigEndian(UInt32(bitPattern: nanoseconds)) + Packer.bigEndian(UInt64(bitPattern: seconds))
    }

    /// Decodes the payload of a timestamp extension in any of its three
    /// forms. Go's `UnpackTimestamp`.
    public static func unpack<C: Collection>(payload: C) throws -> Timestamp where C.Element == UInt8 {
        let b = Array(payload)
        var sec: Int64
        var nsec: Int64 = 0
        switch b.count {
        case 4:
            sec = Int64(Unpacker.readUInt32(b, 0))
        case 8:
            let v = Unpacker.readUInt64(b, 0)
            nsec = Int64(v >> 34)
            sec = Int64(v & ((1 << 34) - 1))
        case 12:
            nsec = Int64(Unpacker.readUInt32(b, 0))
            sec = Int64(bitPattern: Unpacker.readUInt64(b, 4))
        default:
            throw ValueError.malformed("timestamp payload of \(b.count) bytes, want 4, 8 or 12")
        }
        if nsec >= nanosPerSecond {
            throw ValueError.malformed("timestamp nanoseconds \(nsec) out of range")
        }
        return Timestamp(uncheckedSeconds: sec, nanoseconds: Int32(nsec))
    }

    // MARK: - Text

    /// Parses an RFC 3339 text such as `2026-10-30T07:28:39.075Z`, the form
    /// `description` writes, accepting what Go's
    /// `time.Parse(time.RFC3339Nano, s)` accepts. Go's `ParseTimestamp`.
    public static func parse(_ text: String) throws -> Timestamp {
        try RFC3339.parse(Array(text.utf8))
    }
}

extension Timestamp: CustomStringConvertible {
    /// RFC 3339 in UTC with the fraction the instant needs:
    /// `2026-10-30T07:28:39.075Z`. Go's `Format(time.RFC3339Nano)`.
    public var description: String {
        RFC3339.format(seconds: seconds, nanoseconds: nanoseconds)
    }
}

/// The text of an instant: RFC 3339 in UTC with the fraction the instant
/// needs, written and read exactly as Go's time package does with its
/// RFC3339Nano layout, years beyond 0000 to 9999 included.
enum RFC3339 {

    static let secondsPerDay: Int64 = 86400

    /// Go measures time for display in seconds since March 1 of the year
    /// -292277022400, as an unsigned 64-bit integer. The Unix epoch is this
    /// many seconds after it.
    static let absoluteYear: Int64 = -292_277_022_400
    static let unixToAbsolute: Int64 = (-absoluteYear / 400 * 146_097 + 719_468) * secondsPerDay

    /// Formats an instant. Every second an `Int64` holds has a text: the year
    /// takes as many digits as it needs beyond four, and a negative year a
    /// sign, as in Go; the seconds within about 258 years of `Int64.min` wrap
    /// around to the far future, as they do in Go.
    static func format(seconds: Int64, nanoseconds: Int32) -> String {
        let abs = UInt64(bitPattern: seconds) &+ UInt64(bitPattern: unixToAbsolute)
        let days = abs / UInt64(secondsPerDay)
        let rem = Int(abs - days * UInt64(secondsPerDay))

        // The civil date of a day number counted from March 1 of a year that
        // is a multiple of 400.
        let era = Int64(days / 146_097)
        let doe = Int(Int64(days) - era * 146_097)
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        let year = era * 400 + Int64(yoe) + (month <= 2 ? 1 : 0) + absoluteYear

        var out = [UInt8]()
        out.reserveCapacity(32)
        var y = year
        if y < 0 {
            out.append(UInt8(ascii: "-"))
            y = -y
        }
        let ys = String(y)
        if ys.count < 4 {
            out.append(contentsOf: repeatElement(UInt8(ascii: "0"), count: 4 - ys.count))
        }
        out.append(contentsOf: ys.utf8)
        out.append(UInt8(ascii: "-"))
        two(month, &out)
        out.append(UInt8(ascii: "-"))
        two(day, &out)
        out.append(UInt8(ascii: "T"))
        two(rem / 3600, &out)
        out.append(UInt8(ascii: ":"))
        two(rem / 60 % 60, &out)
        out.append(UInt8(ascii: ":"))
        two(rem % 60, &out)
        if nanoseconds != 0 {
            out.append(UInt8(ascii: "."))
            var scale: Int32 = 100_000_000
            var n = nanoseconds
            while n != 0 {
                out.append(UInt8(ascii: "0") + UInt8(n / scale))
                n %= scale
                scale /= 10
            }
        }
        out.append(UInt8(ascii: "Z"))
        return String(decoding: out, as: UTF8.self)
    }

    private static func two(_ n: Int, _ out: inout [UInt8]) {
        out.append(UInt8(ascii: "0") + UInt8(n / 10))
        out.append(UInt8(ascii: "0") + UInt8(n % 10))
    }

    /// Parses RFC 3339 text, accepting what Go's
    /// `time.Parse(time.RFC3339Nano, s)` accepts: a four-digit year, `T` and
    /// `Z` in upper case, an hour of one or two digits, a fraction of any
    /// length after a period or a comma (digits past the ninth are dropped),
    /// and `Z` or an offset of up to 24:60.
    static func parse(_ s: [UInt8]) throws -> Timestamp {
        var c = Cursor(s: s)
        let bad = ValueError.malformed("parse timestamp \"\(String(decoding: s, as: UTF8.self))\": not RFC 3339")
        guard s.count >= 4, c.isDigit(0) else {
            throw bad
        }
        guard let year = c.fixed(4), c.expect(UInt8(ascii: "-")),
              let month = c.fixed(2), c.expect(UInt8(ascii: "-")),
              let day = c.fixed(2), c.expect(UInt8(ascii: "T")),
              let hour = c.isDigit(1) ? c.fixed(2) : c.fixed(1), c.expect(UInt8(ascii: ":")),
              let minute = c.fixed(2), c.expect(UInt8(ascii: ":")),
              let second = c.fixed(2) else {
            throw bad
        }
        var nanos = 0
        if c.has(2) && (c.peek == UInt8(ascii: ".") || c.peek == UInt8(ascii: ",")) && c.isDigit(1) {
            c.pos += 1
            var digits = 0
            while c.isDigit(0) {
                if digits < 9 {
                    nanos = nanos * 10 + Int(c.peek - UInt8(ascii: "0"))
                    digits += 1
                }
                c.pos += 1
            }
            while digits < 9 {
                nanos *= 10
                digits += 1
            }
        }
        var offset: Int64 = 0
        if c.has(1) && c.peek == UInt8(ascii: "Z") {
            c.pos += 1
        } else {
            guard c.has(6), s[c.pos + 3] == UInt8(ascii: ":") else {
                throw bad
            }
            let sign = c.peek
            guard sign == UInt8(ascii: "+") || sign == UInt8(ascii: "-") else {
                throw bad
            }
            c.pos += 1
            guard let oh = c.fixed(2) else {
                throw bad
            }
            c.pos += 1
            guard let om = c.fixed(2), oh <= 24, om <= 60 else {
                throw bad
            }
            offset = Int64(oh * 60 + om) * 60
            if sign == UInt8(ascii: "-") {
                offset = -offset
            }
        }
        guard c.pos == s.count else {
            throw bad
        }
        guard month >= 1, month <= 12, day >= 1, day <= daysIn(month, year),
              hour < 24, minute < 60, second < 60 else {
            throw bad
        }
        let seconds = daysFromCivil(year, month, day) * secondsPerDay
            + Int64(hour) * 3600 + Int64(minute) * 60 + Int64(second) - offset
        return Timestamp(uncheckedSeconds: seconds, nanoseconds: Int32(nanos))
    }

    private static func daysIn(_ month: Int, _ year: Int) -> Int {
        switch month {
        case 2:
            return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28
        case 4, 6, 9, 11:
            return 30
        default:
            return 31
        }
    }

    /// Days from 1970-01-01 to a civil date of the proleptic Gregorian
    /// calendar.
    private static func daysFromCivil(_ year: Int, _ month: Int, _ day: Int) -> Int64 {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return Int64(era) * 146_097 + Int64(doe) - 719_468
    }

    private struct Cursor {
        let s: [UInt8]
        var pos = 0

        func has(_ n: Int) -> Bool {
            pos + n <= s.count
        }

        var peek: UInt8 {
            s[pos]
        }

        func isDigit(_ ahead: Int) -> Bool {
            let i = pos + ahead
            return i < s.count && s[i] >= UInt8(ascii: "0") && s[i] <= UInt8(ascii: "9")
        }

        mutating func fixed(_ n: Int) -> Int? {
            var v = 0
            for _ in 0..<n {
                guard isDigit(0) else {
                    return nil
                }
                v = v * 10 + Int(s[pos] - UInt8(ascii: "0"))
                pos += 1
            }
            return v
        }

        mutating func expect(_ ch: UInt8) -> Bool {
            guard pos < s.count, s[pos] == ch else {
                return false
            }
            pos += 1
            return true
        }
    }
}

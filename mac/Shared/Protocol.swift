import Foundation

// Nothing / CMF serial protocol (same as the web version).
// Frame: 55 60 01 | cmd (LE16) | len (LE16) | opId | payload | crc16 (LE)

enum BudsUUID {
    static let spp: [UInt8] = [0xAE,0xAC,0x4A,0x03, 0xDF,0xF5, 0x49,0x8F, 0x84,0x3A, 0x34,0x48,0x7C,0xF1,0x33,0xEB]
    static let fastPair: [UInt8] = [0xDF,0x21,0xFE,0x2C, 0x25,0x15, 0x4F,0xDB, 0x88,0x86, 0xF1,0x2C,0x4D,0x67,0x92,0x7C]
}

enum Cmd {
    // reads — the reply comes back with bit 15 cleared (0xC007 -> 0x4007)
    static let battery: UInt16 = 0xC007, inEar: UInt16 = 0xC00E, gestures: UInt16 = 0xC018, anc: UInt16 = 0xC01E
    static let dualOn: UInt16 = 0xC027, dualList: UInt16 = 0xC028, codec: UInt16 = 0xC029, latency: UInt16 = 0xC041
    static let firmware: UInt16 = 0xC042, customEQ: UInt16 = 0xC044, bass: UInt16 = 0xC04E, spatial: UInt16 = 0xC04F
    static let eqMode: UInt16 = 0xC050
    // writes — ack is cmd & 0x7FFF with the same op id
    static let ring: UInt16 = 0xF002, setGesture: UInt16 = 0xF003, setInEar: UInt16 = 0xF004, setTime: UInt16 = 0xF00A
    static let setANC: UInt16 = 0xF00F, fitTest: UInt16 = 0xF014, setDualOn: UInt16 = 0xF01A, setDualConnect: UInt16 = 0xF01B
    static let setEQMode: UInt16 = 0xF01D, setLatency: UInt16 = 0xF040, setCustomEQ: UInt16 = 0xF041
    static let setBass: UInt16 = 0xF051, setSpatial: UInt16 = 0xF052
    // pushes from the buds
    static let pushBattery: UInt16 = 0xE001, pushANC: UInt16 = 0xE003, pushFit: UInt16 = 0xE00D, pushDual: UInt16 = 0xE00E

    static func isSet(_ c: UInt16) -> Bool { c & 0xFF00 == 0xF000 }
}

func crc16(_ data: [UInt8]) -> UInt16 {
    var c: UInt16 = 0xFFFF
    for b in data {
        c ^= UInt16(b)
        for _ in 0..<8 { c = (c & 1) != 0 ? (c >> 1) ^ 0xA001 : c >> 1 }
    }
    return c
}

func buildFrame(cmd: UInt16, payload: [UInt8], op: UInt8) -> [UInt8] {
    var f: [UInt8] = [0x55, 0x60, 0x01, UInt8(cmd & 0xFF), UInt8(cmd >> 8),
                      UInt8(payload.count & 0xFF), UInt8((payload.count >> 8) & 0xFF), op]
    f += payload
    let c = crc16(f)
    return f + [UInt8(c & 0xFF), UInt8(c >> 8)]
}

struct Frame { let cmd: UInt16; let op: UInt8; let payload: [UInt8] }

/// Buffers incoming bytes until whole frames are available (a read can hold several frames or part of one).
final class Reassembler {
    private var buf: [UInt8] = []
    func push(_ chunk: [UInt8]) -> [Frame] {
        buf += chunk
        var out: [Frame] = []
        var o = 0
        while o < buf.count {
            if buf[o] != 0x55 { o += 1; continue }
            if buf.count - o < 8 { break }
            let len = Int(buf[o+5]) | Int(buf[o+6]) << 8
            if len > 4096 { o += 1; continue }
            let crcLen = (buf[o+1] & 0x20) != 0 ? 2 : 0
            let total = 8 + len + crcLen
            if buf.count - o < total { break }
            let f = Array(buf[o..<o+total])
            if crcLen == 2 && crc16(Array(f[0..<total-2])) != (UInt16(f[total-2]) | UInt16(f[total-1]) << 8) { o += 1; continue }
            out.append(Frame(cmd: UInt16(f[3]) | UInt16(f[4]) << 8, op: f[7], payload: Array(f[8..<8+len])))
            o += total
        }
        buf.removeFirst(o)
        return out
    }
}

// EQ floats: little-endian float32, with the firmware's sign quirk for tiny values.
func f32le(_ v: Float) -> [UInt8] { withUnsafeBytes(of: v.bitPattern.littleEndian) { Array($0) } }
func readF32(_ b: [UInt8]) -> Float {
    guard b.count == 4 else { return 0 }
    var a = Array(b.reversed())               // big-endian order
    var neg = false
    if a[0] == 0 && a[1] == 0 && a[2] == 0 && (a[3] & 0x80) != 0 { a[3] &= 0x7F; neg = true }
    let bits = UInt32(a[0]) << 24 | UInt32(a[1]) << 16 | UInt32(a[2]) << 8 | UInt32(a[3])
    let v = Float(bitPattern: bits)
    return neg ? -v : v
}

func hexString(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }

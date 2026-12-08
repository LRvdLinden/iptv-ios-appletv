import Foundation
import CryptoKit

/// Build 225: SHA-256 van een download (CryptoKit, in een achtergrondtaak aangeroepen, niet op de hoofdthread).
enum Build225Hash {
    private static let hex = Array("0123456789abcdef".utf8)

    static func sha256Hex(_ data: Data) -> String {
        var out = [UInt8]()
        out.reserveCapacity(64)
        for b in SHA256.hash(data: data) {
            out.append(hex[Int(b >> 4)])
            out.append(hex[Int(b & 0x0f)])
        }
        return String(decoding: out, as: UTF8.self)
    }
}

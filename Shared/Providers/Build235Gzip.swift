import Foundation

/// Build 235: gzip-kop uitlezen voor het streamend uitpakken van een grote EPG (pure logica, alleen Foundation; de
/// zelftest compileert dit bestand los). Het uitpakken zelf (Compression) staat in `Build235Gunzip.swift`.
enum Gzip235 {
    /// Is dit het begin van een gzip-bestand (magic 1f 8b, methode 8 = deflate)?
    static func isGzip(_ head: [UInt8]) -> Bool {
        head.count >= 10 && head[0] == 0x1f && head[1] == 0x8b && head[2] == 8
    }

    /// Positie waar de deflate-data begint, gelezen uit de eerste bytes van het bestand (de kop is zelden groter
    /// dan een paar honderd bytes). nil = geen gzip, ongeldige kop of de kop is langer dan `head`.
    static func payloadStart(_ head: [UInt8]) -> Int? {
        guard isGzip(head) else { return nil }
        let flags = head[3]
        var i = 10
        if flags & 0x04 != 0 {   // FEXTRA: 2 bytes lengte (little endian) en dan zoveel bytes
            guard i + 2 <= head.count else { return nil }
            i += 2 + Int(head[i]) + (Int(head[i + 1]) << 8)
        }
        if flags & 0x08 != 0 {   // FNAME: tot en met de nul
            while i < head.count && head[i] != 0 { i += 1 }
            i += 1
        }
        if flags & 0x10 != 0 {   // FCOMMENT: tot en met de nul
            while i < head.count && head[i] != 0 { i += 1 }
            i += 1
        }
        if flags & 0x02 != 0 { i += 2 }   // FHCRC
        return i <= head.count ? i : nil
    }
}

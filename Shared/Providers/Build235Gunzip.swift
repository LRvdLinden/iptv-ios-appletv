import Foundation
import Compression

/// Build 235: een grote gzip-EPG (> 100 MB uitgepakt) in brokken van 64 kB uitpakken naar een tijdelijk bestand, in plaats
/// van het hele bestand als `Data` in het geheugen te zetten (voorheen: gecomprimeerd + bytes-array + kopie + uitgepakt,
/// 3 tot 4 keer). `XMLTVParser` leest het bestand daarna met `XMLParser(stream:)`, dus ook het XML staat nooit in zijn geheel
/// in het geheugen. Het tijdelijke bestand wordt na het inlezen verwijderd.
enum Gunzip235 {
    private static let chunk = 64 * 1024

    /// Pakt `data` (gzip) uit naar een tijdelijk bestand. nil bij een ongeldig of afgebroken bestand (de aanroeper valt dan
    /// terug op de oude methode).
    static func inflateToTempFile(_ data: Data) -> URL? {
        let head = [UInt8](data.prefix(64 * 1024))
        guard let start = Gzip235.payloadStart(head), data.count > start + 8 else { return nil }
        let end = data.count - 8   // de laatste 8 bytes zijn CRC32 en lengte

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bingr-epg-\(UUID().uuidString).xml")
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let file = try? FileHandle(forWritingTo: url) else { return nil }
        var finished = false
        defer {
            try? file.close()
            if !finished { try? FileManager.default.removeItem(at: url) }
        }

        let scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { scratch.deallocate() }
        var stream = compression_stream(dst_ptr: scratch, dst_size: 0, src_ptr: UnsafePointer(scratch), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) != COMPRESSION_STATUS_ERROR else { return nil }
        defer { compression_stream_destroy(&stream) }

        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            stream.src_ptr = base + start
            stream.src_size = end - start
            stream.dst_ptr = scratch
            stream.dst_size = chunk
            while true {
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                guard status == COMPRESSION_STATUS_OK || status == COMPRESSION_STATUS_END else { return }
                let produced = chunk - stream.dst_size
                if produced > 0 {
                    do { try file.write(contentsOf: Data(bytes: scratch, count: produced)) } catch { return }
                } else if status == COMPRESSION_STATUS_OK && stream.src_size == 0 {
                    return   // geen voortgang meer: afgebroken bestand
                }
                stream.dst_ptr = scratch
                stream.dst_size = chunk
                if status == COMPRESSION_STATUS_END { finished = true; return }
            }
        }
        return finished ? url : nil
    }
}

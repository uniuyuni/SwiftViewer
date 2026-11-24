import Foundation
import ImageIO

/// Reads bounded JPEG ranges from supported camera containers without decoding the RAW sensor data.
enum RawEmbeddedJPEG {
    private static let maxJPEGBytes = 32_000_000

    static func source(for url: URL, orientation: Int?) -> CGImageSource? {
        let ext = url.pathExtension.lowercased()
        // 向き補正が必要なファイルは Image I/O または形式別の処理に委ねる。
        guard orientation == 1, ["arw", "nef", "cr2", "cr3"].contains(ext),
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }

        do {
            let fileSize = try file.seekToEnd()
            let locations: [(offset: UInt64, count: Int)]
            if ext == "cr3" {
                locations = try canonCR3Locations(in: file, fileSize: fileSize)
            } else {
                locations = try tiffLocations(in: file, fileSize: fileSize)
            }
            for location in locations.sorted(by: { $0.count > $1.count }) {
                guard let bytes = try read(file, at: location.offset, count: location.count, fileSize: fileSize),
                      bytes.starts(with: [0xFF, 0xD8]),
                      let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                      CGImageSourceGetType(source) as String? == "public.jpeg" else { continue }
                return source
            }
        } catch {
            return nil
        }
        return nil
    }

    private static func canonCR3Locations(in file: FileHandle, fileSize: UInt64) throws -> [(UInt64, Int)] {
        let count = Int(min(fileSize, 256 * 1024))
        guard let prefix = try read(file, at: 0, count: count, fileSize: fileSize),
              prefix.count > 12, prefix[4..<8] == Data("ftyp".utf8) else { return [] }

        var locations: [(UInt64, Int)] = []
        var start = 8
        let atomType = Data("PRVW".utf8)
        while start < prefix.count, let match = prefix.range(of: atomType, in: start..<prefix.count) {
            let typeOffset = match.lowerBound
            start = match.upperBound
            guard typeOffset + 20 <= prefix.count else { break }
            let boxSize = integer(prefix, at: typeOffset - 4, width: 4, littleEndian: false)
            let jpegSize = integer(prefix, at: typeOffset + 16, width: 4, littleEndian: false)
            guard (3...maxJPEGBytes).contains(jpegSize), boxSize >= jpegSize + 24,
                  UInt64(typeOffset - 4) + UInt64(boxSize) <= fileSize else { continue }
            locations.append((UInt64(typeOffset + 20), jpegSize))
        }
        return locations
    }

    private static func tiffLocations(in file: FileHandle, fileSize: UInt64) throws -> [(UInt64, Int)] {
        guard let header = try read(file, at: 0, count: 8, fileSize: fileSize) else { return [] }
        let littleEndian = header[0] == 0x49 && header[1] == 0x49
        let bigEndian = header[0] == 0x4D && header[1] == 0x4D
        guard littleEndian || bigEndian,
              integer(header, at: 2, width: 2, littleEndian: littleEndian) == 42 else { return [] }

        func value(_ data: Data, _ offset: Int, _ width: Int = 4) -> Int {
            integer(data, at: offset, width: width, littleEndian: littleEndian)
        }

        var waiting = [value(header, 4)]
        var visited: Set<Int> = []
        var locations: [(UInt64, Int)] = []
        while let offset = waiting.popLast(), visited.count < 24 {
            guard offset >= 8, visited.insert(offset).inserted,
                  let header = try read(file, at: UInt64(offset), count: 2, fileSize: fileSize)
            else { continue }
            let count = value(header, 0, 2)
            guard (1...512).contains(count),
                  let entries = try read(file, at: UInt64(offset + 2), count: count * 12 + 4,
                                         fileSize: fileSize) else { continue }
            waiting.append(value(entries, count * 12))
            var jpegOffset: Int?
            var jpegLength: Int?
            for index in 0..<count {
                let entry = index * 12
                let tag = value(entries, entry, 2)
                let type = value(entries, entry + 2, 2)
                let fields = value(entries, entry + 4)
                if tag == 330, type == 4, (1...16).contains(fields) {
                    if fields == 1 {
                        waiting.append(value(entries, entry + 8))
                    } else if let children = try read(file, at: UInt64(value(entries, entry + 8)),
                                                      count: fields * 4, fileSize: fileSize) {
                        for field in 0..<fields { waiting.append(value(children, field * 4)) }
                    }
                }
                if fields == 1, type == 3 || type == 4 {
                    let field = value(entries, entry + 8, type == 3 ? 2 : 4)
                    if tag == 513 { jpegOffset = field }
                    if tag == 514 { jpegLength = field }
                }
            }
            if let jpegOffset, let jpegLength, jpegOffset >= 8, (3...maxJPEGBytes).contains(jpegLength) {
                locations.append((UInt64(jpegOffset), jpegLength))
            }
        }
        return locations
    }

    private static func integer(_ data: Data, at offset: Int, width: Int, littleEndian: Bool) -> Int {
        var result = 0
        for i in 0..<width {
            let shift = (littleEndian ? i : width - 1 - i) * 8
            result |= Int(data[offset + i]) << shift
        }
        return result
    }

    private static func read(_ file: FileHandle, at offset: UInt64, count: Int, fileSize: UInt64) throws -> Data? {
        guard count > 0, offset <= fileSize, UInt64(count) <= fileSize - offset else { return nil }
        try file.seek(toOffset: offset)
        guard let data = try file.read(upToCount: count), data.count == count else { return nil }
        return data
    }
}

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
                let tagged = taggingAdobeRGB(bytes, rawURL: url)
                return tagged.count == bytes.count ? source : CGImageSourceCreateWithData(tagged as CFData, nil)
            }
        } catch {
            return nil
        }
        return nil
    }

    /// ICC を持たない Adobe RGB の JPEG に Adobe RGB (1998) のプロファイルを付ける（画素は変えない）。
    /// Image I/O は EXIF の指定（ColorSpace=0xFFFF と InteropIndex "R03"）を見ず sRGB とみなすため。
    /// JPEG に色の指定がないときだけ、`rawURL`（TIFF 系の RAW）の EXIF を参照する。判別できなければそのまま返す。
    static func taggingAdobeRGB(_ jpeg: Data, rawURL: URL?) -> Data {
        let jpeg = Data(jpeg)
        guard jpeg.starts(with: [0xFF, 0xD8]) else { return jpeg }
        var exif: (colorSpace: Int?, interop: Bool) = (nil, false)
        var offset = 2
        while offset + 4 <= jpeg.count, jpeg[offset] == 0xFF, jpeg[offset + 1] != 0xDA {
            let marker = jpeg[offset + 1]
            let length = integer(jpeg, at: offset + 2, width: 2, littleEndian: false)
            guard length >= 2, offset + 2 + length <= jpeg.count else { break }
            let body = Data(jpeg[(offset + 4)..<(offset + 2 + length)])
            if marker == 0xE2, body.starts(with: Data("ICC_PROFILE\0".utf8)) { return jpeg }
            if marker == 0xE1, body.starts(with: Data("Exif\0\0".utf8)) {
                exif = exifColor(Data(body.dropFirst(6)))
            }
            offset += 2 + length
        }
        if exif.colorSpace == nil, let rawURL, let file = try? FileHandle(forReadingFrom: rawURL) {
            defer { try? file.close() }
            if let head = try? file.read(upToCount: 256 * 1024) { exif = exifColor(head) }
        }
        guard exif.colorSpace == 0xFFFF, exif.interop,
              let profile = CGColorSpace(name: CGColorSpace.adobeRGB1998)?.copyICCData() as Data?,
              profile.count < 65_000 else { return jpeg }
        let length = profile.count + 16
        var segment = Data([0xFF, 0xE2, UInt8(length >> 8), UInt8(length & 0xFF)])
        segment.append(Data("ICC_PROFILE\0".utf8))
        segment.append(contentsOf: [1, 1])
        segment.append(profile)
        return jpeg.prefix(2) + segment + jpeg.dropFirst(2)
    }

    /// TIFF 構造の EXIF から ColorSpace と「InteropIndex が R03（Adobe RGB）か」を読む。
    private static func exifColor(_ tiff: Data) -> (colorSpace: Int?, interop: Bool) {
        guard tiff.count > 8, tiff[0] == tiff[1], tiff[0] == 0x49 || tiff[0] == 0x4D else { return (nil, false) }
        let littleEndian = tiff[0] == 0x49
        func value(_ offset: Int, _ width: Int) -> Int? {
            offset >= 0 && offset + width <= tiff.count
                ? integer(tiff, at: offset, width: width, littleEndian: littleEndian) : nil
        }
        /// IFD 内のタグの値の欄の位置。
        func field(_ tag: Int, inIFD ifd: Int?) -> Int? {
            guard let ifd, let count = value(ifd, 2), count <= 512 else { return nil }
            return (0..<count).lazy.map { ifd + 2 + $0 * 12 }.first { value($0, 2) == tag }.map { $0 + 8 }
        }
        let exifIFD = field(0x8769, inIFD: value(4, 4)).flatMap { value($0, 4) }
        let colorSpace = field(0xA001, inIFD: exifIFD).flatMap { value($0, 2) }
        let interopIFD = field(0xA005, inIFD: exifIFD).flatMap { value($0, 4) }
        let interop = field(1, inIFD: interopIFD).map {
            $0 + 3 <= tiff.count && tiff[$0..<($0 + 3)] == Data("R03".utf8)
        } ?? false
        return (colorSpace, interop)
    }

    /// `start`（FF D8）から始まる展開可能な JPEG の終端（FF D9 の次）。JPEG でなければ nil。
    /// セグメントを長さで飛ばすので、EXIF 内のサムネイルの FF D9 では終わらない。
    static func jpegEnd(in bytes: UnsafeRawBufferPointer, from start: Int) -> Int? {
        var offset = start + 2
        var hasFrame = false
        while offset + 1 < bytes.count {
            guard bytes[offset] == 0xFF else { return nil }
            let marker = bytes[offset + 1]
            if marker == 0xFF { offset += 1; continue }
            if marker == 0xD9 { return hasFrame ? offset + 2 : nil }
            if marker == 0x01 || (0xD0...0xD7).contains(marker) { offset += 2; continue }
            guard marker != 0xD8, offset + 3 < bytes.count else { return nil }
            let length = Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            guard length >= 2 else { return nil }
            if (0xC0...0xCF).contains(marker), ![0xC4, 0xC8, 0xCC].contains(marker) {
                // RAW のセンサーデータに使われるロスレス JPEG などは対象外。
                guard marker <= 0xC2 else { return nil }
                hasFrame = true
            }
            offset += 2 + length
            guard marker == 0xDA else { continue }
            // 圧縮データの中は、次のマーカーまで進める。
            while offset + 1 < bytes.count {
                guard let base = bytes.baseAddress,
                      let found = memchr(base + offset, 0xFF, bytes.count - 1 - offset) else { return nil }
                offset = base.distance(to: UnsafeRawPointer(found))
                let next = bytes[offset + 1]
                if next != 0x00 && !(0xD0...0xD7).contains(next) { break }
                offset += 1
            }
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

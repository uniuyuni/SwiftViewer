import Foundation
import AppKit
import ImageIO

class EmbeddedPreviewExtractor {
    static let shared = EmbeddedPreviewExtractor()

    // Known JPEG signatures
    private let jpegStart: [UInt8] = [0xFF, 0xD8]
    private let jpegEnd: [UInt8] = [0xFF, 0xD9]

    private let exifToolPath = "/usr/local/bin/exiftool"

    /// Candidate embedded-image tags. The largest one (by byte size) wins.
    /// Preview-class tags plus ThumbnailTIFF (TIFF previews are NOT findable by the
    /// binary FFD8…FFD9 scan, so they can only be retrieved by tag).
    /// Order is used only as a tie-breaker.
    private let previewTags = [
        "PreviewImage", "JpgFromRaw", "JpgFromRaw2", "OtherImage", "PreviewTIFF", "ThumbnailTIFF"
    ]

    func extractPreview(from url: URL) -> NSImage? {
        return extractPreview(from: url, skipRotation: false).0
    }

    func extractPreview(from url: URL, skipRotation: Bool) -> (NSImage?, Int?) {
        // 1. ExifTool: extract the LARGEST embedded image among the candidate tags.
        if let result = extractLargestEmbedded(url: url, skipRotation: skipRotation) {
            return result
        }
        // 2. Fallback: Binary Scan (largest FFD8…FFD9 JPEG block)
        return extractUsingBinaryScan(url: url, skipRotation: skipRotation) ?? (nil, nil)
    }

    func fujifilmPreviewSource(from url: URL) -> CGImageSource? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }

        do {
            guard let header = try file.read(upToCount: 92), header.count == 92,
                  header.prefix(16) == Data("FUJIFILMCCD-RAW ".utf8) else { return nil }

            let offset = header[84..<88].reduce(0) { ($0 << 8) | Int($1) }
            let length = header[88..<92].reduce(0) { ($0 << 8) | Int($1) }
            guard offset >= 92, (3...32_000_000).contains(length) else { return nil }
            try file.seek(toOffset: UInt64(offset))
            guard let jpeg = try file.read(upToCount: length), jpeg.count == length,
                  jpeg.starts(with: jpegStart),
                  let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
                  CGImageSourceGetCount(source) == 1 else { return nil }
            return source
        } catch {
            return nil
        }
    }

    func fujifilmPreviewOrientation(from source: CGImageSource, url: URL, orientation: Int? = nil) -> Int {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        if let embedded = properties?[kCGImagePropertyOrientation] as? Int, (1...8).contains(embedded) {
            return embedded
        }

        // 埋め込み画像に向きの指定がなければ RAW 側を参照する。
        let rawOrientation: Int
        if let orientation, (2...8).contains(orientation) {
            rawOrientation = orientation
        } else if let raw = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(raw, 0, nil) as? [CFString: Any],
                  let value = properties[kCGImagePropertyOrientation] as? Int, (1...8).contains(value) {
            rawOrientation = value
        } else {
            return 1
        }
        if (5...8).contains(rawOrientation),
           let width = properties?[kCGImagePropertyPixelWidth] as? Int,
           let height = properties?[kCGImagePropertyPixelHeight] as? Int, height > width {
            return 1
        }
        return rawOrientation
    }

    /// Pick the candidate tag holding the largest embedded image, then extract just that one.
    private func extractLargestEmbedded(url: URL, skipRotation: Bool) -> (NSImage?, Int?)? {
        guard FileManager.default.fileExists(atPath: exifToolPath) else { return nil }
        guard let bestTag = largestPreviewTag(url: url) else { return nil }
        return extractUsingExifToolTag(url: url, tag: "-" + bestTag, skipRotation: skipRotation)
    }

    /// Query the byte sizes of all candidate tags in one ExifTool call (no `-b`) and
    /// return the name of the tag with the largest embedded image, or nil if none exist.
    /// Internal for testability.
    func largestPreviewTag(url: URL) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: exifToolPath)
        var args = ["-j"]
        args.append(contentsOf: previewTags.map { "-" + $0 })
        args.append(url.path)
        process.arguments = args

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            guard let json = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                  let obj = json.first else { return nil }

            var bestTag: String? = nil
            var bestSize = 0
            for tag in previewTags {
                // Binary tags appear as "(Binary data N bytes, use -b to extract)" when not using -b.
                guard let value = obj[tag] as? String,
                      let size = parseBinaryByteCount(value), size > bestSize else { continue }
                bestSize = size
                bestTag = tag
            }
            return bestTag
        } catch {
            print("DEBUG: ExifTool size query failed for \(url.lastPathComponent): \(error)")
            return nil
        }
    }

    /// Extract the byte count from ExifTool's "(Binary data N bytes, use -b to extract)" placeholder.
    /// Internal for testability.
    func parseBinaryByteCount(_ s: String) -> Int? {
        guard let range = s.range(of: #"(\d+) bytes"#, options: .regularExpression) else { return nil }
        let digits = s[range].prefix(while: { $0.isNumber })
        return Int(digits)
    }

    func offlinePreviewSource(from url: URL, orientation: Int?) -> (CGImageSource, Int)? {
        if url.pathExtension.lowercased() == "raf", let source = fujifilmPreviewSource(from: url) {
            return (source, fujifilmPreviewOrientation(from: source, url: url, orientation: orientation))
        }
        if let source = RawEmbeddedJPEG.source(for: url, orientation: orientation) {
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            return (source, props?[kCGImagePropertyOrientation] as? Int ?? 1)
        }
        guard FileManager.default.isExecutableFile(atPath: exifToolPath),
              let tag = largestPreviewTag(url: url), let data = exifToolData(url: url, tag: "-" + tag),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return (source, getOrientation(from: data, url: url))
    }

    private func extractUsingExifToolTag(url: URL, tag: String, skipRotation: Bool) -> (NSImage?, Int?)? {
        guard let data = exifToolData(url: url, tag: tag) else { return nil }
        return decodeEmbedded(data, url: url, skipRotation: skipRotation)
    }

    private func exifToolData(url: URL, tag: String) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: exifToolPath)
        process.arguments = ["-b", tag, url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return data.isEmpty ? nil : data
        } catch {
            return nil
        }
    }

    private func decodeEmbedded(_ data: Data, url: URL, skipRotation: Bool) -> (NSImage?, Int?)? {
        let image: NSImage
        let orientation: Int
        if url.pathExtension.lowercased() == "raf" {
            // Image I/O の未補正ピクセルに対して向き補正を一度だけ行う。
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let pixels = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            image = NSImage(cgImage: pixels, size: .zero)
            orientation = fujifilmPreviewOrientation(from: source, url: url)
        } else {
            guard let decoded = NSImage(data: data) else { return nil }
            image = decoded
            orientation = getOrientation(from: data, url: url)
        }
        return skipRotation ? (image, orientation) : (fixOrientation(of: image, orientation: orientation), nil)
    }
    
    private func getOrientation(from data: Data, url: URL) -> Int {
        let ext = url.pathExtension.lowercased()
        
        // 1. Try Embedded Data Orientation
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
           let orientation = properties[kCGImagePropertyOrientation as String] as? Int {
            return orientation
        }
        
        // 2. Exceptions (Ignore RAW Orientation)
        if ext == "orf" {
            // Olympus ORF embedded previews are often already rotated or don't match RAW tag
            return 1
        }
        
        // 3. Special Handling for Sony ARW
        if ext == "arw" {
            // Try Sony:CameraOrientation via ExifTool
            if let sonyOrient = getExifToolTag(url: url, tag: "-Sony:CameraOrientation") {
                return sonyOrient
            }
        }
        
        // 4. Fallback: RAW File Orientation
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
           let orientation = properties[kCGImagePropertyOrientation as String] as? Int {
            
            return orientation
        }
        
        return 1
    }
    
    private func getExifToolTag(url: URL, tag: String) -> Int? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: exifToolPath)
        process.arguments = ["-b", "-n", tag, url.path] // -n for numeric
        
        let pipe = Pipe()
        process.standardOutput = pipe
        
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            
            if let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               let val = Int(str) {
                return val
            }
        } catch {
            return nil
        }
        return nil
    }
    
    func fixOrientation(of image: NSImage, orientation: Int) -> NSImage {
        // If orientation is 1 (Normal), no need to rotate
        if orientation == 1 { return image }
        
        // Rotate the image
        return rotate(image: image, orientation: orientation)
    }
    
    private func rotate(image: NSImage, orientation: Int) -> NSImage {
        var degrees: CGFloat = 0
        var isMirrored = false
        
        switch orientation {
        case 1: degrees = 0
        case 3: degrees = 180
        case 6: degrees = 90 // 90 CW (Needs -90 radians in CGContext? No, wait.)
            // CGContext rotate(by: angle) -> positive is CCW.
            // Orient 6 (Right Top) -> Needs 90 CW rotation to be Upright.
            // 90 CW = -90 CCW.
            // context.rotate(by: -radians).
            // If degrees = 90, radians = 90. rotate(by: -90) -> 90 CW. Correct.
        case 8: degrees = -90 // 90 CCW (Needs 90 radians in CGContext)
            // Orient 8 (Left Bottom) -> Needs 90 CCW rotation to be Upright.
            // 90 CCW = 90 CCW.
            // context.rotate(by: -radians).
            // If degrees = -90, radians = -90. rotate(by: -(-90)) = rotate(by: 90) -> 90 CCW. Correct.
        case 2: isMirrored = true
        case 4: degrees = 180; isMirrored = true
        case 5: degrees = 90; isMirrored = true
        case 7: degrees = -90; isMirrored = true
        default: return image
        }
        
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return image
        }
        
        let originalWidth = CGFloat(cgImage.width)
        let originalHeight = CGFloat(cgImage.height)
        
        let radians = degrees * .pi / 180
        let swapsAxes = abs(degrees) == 90
        let newWidth = swapsAxes ? originalHeight : originalWidth
        let newHeight = swapsAxes ? originalWidth : originalHeight
        
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        
        guard let context = CGContext(data: nil,
                                      width: Int(newWidth),
                                      height: Int(newHeight),
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: colorSpace,
                                      bitmapInfo: bitmapInfo) else {
            print("DEBUG: rotate failed to create CGContext")
            return image
        }
        
        context.interpolationQuality = .high
        
        context.translateBy(x: newWidth / 2, y: newHeight / 2)
        if isMirrored {
            context.scaleBy(x: -1, y: 1)
        }
        context.rotate(by: -radians)
        
        context.translateBy(x: -originalWidth / 2, y: -originalHeight / 2)
        
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: originalWidth, height: originalHeight))
        
        guard let newCGImage = context.makeImage() else {
            print("DEBUG: rotate failed to makeImage")
            return image
        }
        
        print("DEBUG: rotate success. New Size: \(newWidth)x\(newHeight)")
        return NSImage(cgImage: newCGImage, size: NSSize(width: newWidth, height: newHeight))
    }
    
    private func extractUsingBinaryScan(url: URL, skipRotation: Bool) -> (NSImage?, Int?)? {
        // Read file data (mapped for performance)
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        
        // This is a simplified scanner. 
        // Real RAWs have offsets in header, but parsing every format is hard.
        // We just look for FF D8 ... FF D9 blocks and take the largest one.
        
        var largestData: Data?
        var largestSize: Int = 0
        
        let count = data.count
        // Limit scan to first 10MB or so? Some previews are at the end (Sony ARW).
        
        var searchRange = 0..<count
        
        while let startRange = data.range(of: Data(jpegStart), options: [], in: searchRange) {
            let start = startRange.lowerBound
            
            // Look for end tag after start
            // Limit search for end tag to avoid scanning too far? 
            // Previews can be large (10MB+).
            let endSearchStart = start + 2
            let endSearchEnd = min(start + 20_000_000, count) // Max 20MB preview
            
            if endSearchStart >= endSearchEnd { break }
            
            if let endRange = data.range(of: Data(jpegEnd), options: [], in: endSearchStart..<endSearchEnd) {
                let end = endRange.upperBound
                let length = end - start
                
                if length > largestSize {
                    largestSize = length
                    largestData = data.subdata(in: start..<end)
                }
                
                // Continue search after this block
                searchRange = start + 1..<count // Overlap check? or end..<count?
            } else {
                // No end found nearby, move on
                searchRange = start + 1..<count
            }
        }
        
        return largestData.flatMap { decodeEmbedded($0, url: url, skipRotation: skipRotation) }
    }
}

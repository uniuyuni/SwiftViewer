import Foundation
import AppKit
import ImageIO
import CoreGraphics

public struct ExifMetadata: @unchecked Sendable {
    public var cameraMake: String?
    public var cameraModel: String?
    public var lensMake: String?
    public var lensModel: String?
    public var focalLength: Double?
    public var aperture: Double?
    public var shutterSpeed: String?
    public var iso: Int?
    public var dateTimeOriginal: Date?
    var iccProfileName: String?
    var colorSpaceName: String?
    public var width: Int?
    public var height: Int?
    public var orientation: Int?
    public var rating: Int?
    public var colorLabel: String?
    public var isFavorite: Bool?
    public var flagStatus: Int?
    // Extended fields
    public var meteringMode: String?
    public var flash: String?
    public var whiteBalance: String?
    public var exposureProgram: String?
    public var exposureCompensation: Double?
    public var software: String?
    public var brightnessValue: Double?
    public var exposureBias: Double?
    public var serialNumber: String?
    public var title: String?
    public var caption: String?
    public var latitude: Double?
    public var longitude: Double?
    public var altitude: Double?
    public var imageDirection: Double?
    public var keywords: [String]?
    public var rawProps: [String: Any]? // Dictionary for internal use, will be serialized
}

class ExifReader {
    static let shared = ExifReader()
    
    private let cache = NSCache<NSString, ExifMetadataWrapper>()
    
    private init() {
        cache.countLimit = 4_000
    }
    
    private func log(_ message: String) {
        guard DocumentLogConfiguration.isEnabled else { return }
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let logFileURL = documents.appendingPathComponent("SwiftViewer_Log.txt")
        
        let timestamp = DateFormatter.localizedString(from: Date(), dateStyle: .short, timeStyle: .medium)
        let logMessage = "[\(timestamp)] \(message)\n"
        
        if let data = logMessage.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: logFileURL.path) {
                if let fileHandle = try? FileHandle(forWritingTo: logFileURL) {
                    fileHandle.seekToEndOfFile()
                    fileHandle.write(data)
                    fileHandle.closeFile()
                }
            } else {
                try? data.write(to: logFileURL)
            }
        }
    }
    
    func invalidateCache(for url: URL) {
        let key = url.path as NSString
        cache.removeObject(forKey: key)
    }
    
    func readExif(from url: URL) async -> ExifMetadata? {
        let key = url.path as NSString
        if let cached = cache.object(forKey: key) {
            return cached.metadata
        }
        
        return await Task.detached(priority: .userInitiated) {
            let metadata = self._readExif(from: url)
            if let metadata = metadata {
                self.cache.setObject(ExifMetadataWrapper(metadata: metadata), forKey: key)
            }
            return metadata
        }.value
    }
    
    func readExifSync(from url: URL) -> ExifMetadata? {
        let key = url.path as NSString
        if let cached = cache.object(forKey: key) {
            return cached.metadata
        }
        let metadata = _readExif(from: url)
        if let metadata = metadata {
            cache.setObject(ExifMetadataWrapper(metadata: metadata), forKey: key)
        }
        return metadata
    }
    
    func readOrientation(from url: URL) async -> Int? {
        // Fast path: Check cache first
        let key = url.path as NSString
        if let cached = cache.object(forKey: key) {
            return cached.metadata.orientation
        }
        
        return await Task.detached(priority: .userInitiated) {
            // Fast path: Use CGImageSource directly (avoid ExifTool)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            
            // Helper to extract orientation from properties
            func extractOrientation(_ props: [String: Any]) -> Int? {
                // 1. Standard Orientation
                if let orientation = props[kCGImagePropertyOrientation as String] as? Int {
                    return orientation
                }
                // 2. TIFF Orientation
                if let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any],
                   let orientation = tiff[kCGImagePropertyTIFFOrientation as String] as? Int {
                    return orientation
                }
                // 3. IPTC Orientation
                if let iptc = props[kCGImagePropertyIPTCDictionary as String] as? [String: Any],
                   let orientation = iptc[kCGImagePropertyIPTCImageOrientation as String] as? Int {
                    return orientation
                }
                return nil
            }
            
            // Try properties at index 0
            if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
               let orientation = extractOrientation(props) {
                return orientation
            }
            
            // Try container properties
            if let props = CGImageSourceCopyProperties(source, nil) as? [String: Any],
               let orientation = extractOrientation(props) {
                return orientation
            }
            
            // Fallback: Try ExifTool for RAW files if CGImageSource failed
            let ext = url.pathExtension.lowercased()
            let isRaw = FileConstants.allowedImageExtensions.contains(ext) && !["jpg", "jpeg", "png", "heic", "tiff", "gif", "webp"].contains(ext)
            
            if isRaw {
                if let metadata = self.readExifUsingExifTool(from: url) {
                    return metadata.orientation
                }
            }
            
            // Fallback: Try MDItem (Spotlight Metadata) - Very fast and system-native
            if let mdItem = MDItemCreate(kCFAllocatorDefault, url.path as CFString),
               let orientation = MDItemCopyAttribute(mdItem, kMDItemOrientation) as? Int {
                return orientation
            }
            
            return nil
        }.value
    }
    
    static func extractMetadata(from source: CGImageSource) -> ExifMetadata? {
        var properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        if properties == nil {
            // Try container properties
            properties = CGImageSourceCopyProperties(source, nil) as? [String: Any]
        }
        
        guard let props = properties else {
            return nil
        }
        
        var metadata = ExifMetadata()
        metadata.rawProps = props
        metadata.iccProfileName = props[kCGImagePropertyProfileName as String] as? String
        if let name = props[kCGImagePropertyNamedColorSpace as String] as? String {
            metadata.colorSpaceName = CGColorSpace(name: name as CFString)
                .flatMap { NSColorSpace(cgColorSpace: $0)?.localizedName } ?? name
        }
        metadata.colorSpaceName = metadata.colorSpaceName ?? metadata.iccProfileName
        
        // Basic dimensions and orientation
        let w = props[kCGImagePropertyPixelWidth as String] as? Int
        let h = props[kCGImagePropertyPixelHeight as String] as? Int
        metadata.orientation = props[kCGImagePropertyOrientation as String] as? Int
        
        // Swap dimensions if rotated 90/270 degrees
        if let orient = metadata.orientation, [5, 6, 7, 8].contains(orient) {
            metadata.width = h
            metadata.height = w
        } else {
            metadata.width = w
            metadata.height = h
        }
        
        // TIFF (Camera info)
        if let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            metadata.cameraMake = tiff[kCGImagePropertyTIFFMake as String] as? String
            metadata.cameraModel = tiff[kCGImagePropertyTIFFModel as String] as? String
            
            metadata.software = tiff[kCGImagePropertyTIFFSoftware as String] as? String
            // EXIF の撮影日時がない画像（スキャン・書き出し・PNG・TIFF など）は TIFF の日時を使う。
            // EXIF の撮影日時・デジタル化日時があれば、下で上書きする。
            if let dateString = tiff[kCGImagePropertyTIFFDateTime as String] as? String {
                metadata.dateTimeOriginal = ExifReader.shared.parseDate(dateString)
            }
        }
        
        // IPTC (Rating, etc.) — ImageIO can return Int, NSNumber, or String; XMP star rating is often not in IPTC
        if let iptc = props[kCGImagePropertyIPTCDictionary as String] as? [String: Any] {
            if let raw = iptc[kCGImagePropertyIPTCStarRating as String] {
                metadata.rating = ExifReader.intFromPropertyValue(raw)
            }
            
            if let urgency = iptc[kCGImagePropertyIPTCUrgency as String] as? Int {
                switch urgency {
                case 1: metadata.colorLabel = "Red"
                case 2: metadata.colorLabel = "Orange"
                case 3: metadata.colorLabel = "Yellow"
                case 4: metadata.colorLabel = "Green"
                case 5: metadata.colorLabel = "Blue"
                case 6: metadata.colorLabel = "Purple"
                case 7: metadata.colorLabel = "Gray"
                default: break
                }
            }
        }
        
        // Exif (Shooting info)
        if let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            metadata.focalLength = exif[kCGImagePropertyExifFocalLength as String] as? Double
            metadata.aperture = exif[kCGImagePropertyExifFNumber as String] as? Double
            // Take the last positive value: some cameras store [0, actualISO].
            metadata.iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Int])?.filter { $0 > 0 }.last
            
            if let shutter = exif[kCGImagePropertyExifExposureTime as String] as? Double {
                metadata.shutterSpeed = ExifReader.shared.formatShutterSpeed(shutter)
            }
            
            if let lensMake = exif[kCGImagePropertyExifLensMake as String] as? String {
                metadata.lensMake = lensMake
            }
            if let lens = exif[kCGImagePropertyExifLensModel as String] as? String {
                metadata.lensModel = lens
            }
            
            let originalDate = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String
            let digitizedDate = exif[kCGImagePropertyExifDateTimeDigitized as String] as? String
            metadata.dateTimeOriginal = originalDate.flatMap { ExifReader.shared.parseDate($0) }
                ?? digitizedDate.flatMap { ExifReader.shared.parseDate($0) }
                ?? metadata.dateTimeOriginal
            if metadata.colorSpaceName == nil, let code = exif[kCGImagePropertyExifColorSpace as String] as? Int {
                switch code {
                case 1: metadata.colorSpaceName = "sRGB"
                case 2: metadata.colorSpaceName = "Adobe RGB"
                default: break
                }
            }
            
            // Extended (CGImageSource)
            metadata.exposureCompensation = exif[kCGImagePropertyExifExposureBiasValue as String] as? Double
        }
        
        return metadata
    }

    private func _readExif(from url: URL) -> ExifMetadata? {
        readExifUsingExifTool(from: url) ?? readImageProperties(from: url)
    }

    private func readImageProperties(from url: URL) -> ExifMetadata? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return Self.extractMetadata(from: source)
    }

    func readColorInformation(from url: URL) async -> (profile: String?, space: String?) {
        await Task.detached(priority: .userInitiated) {
            guard FileManager.default.isReadableFile(atPath: url.path) else { return (nil, nil) }
            let imageProperties = self.readImageProperties(from: url)
            if let profile = imageProperties?.iccProfileName {
                return (profile, imageProperties?.colorSpaceName)
            }
            let exif = self.readExifSync(from: url)
            return (exif?.iccProfileName, imageProperties?.colorSpaceName ?? exif?.colorSpaceName)
        }.value
    }

    // MARK: - ExifTool Integration
    
    // Explicitly list tags to ensure consistent behavior (Numeric vs String)
    private let exifTags = [
        "-Make", "-Model", "-LensMake", "-LensModel", "-Software",
        "-FocalLength#", "-FNumber#", "-ExposureTime#", // Numeric for calculations
        "-ISO", // Print-conv (NOT #): Pentax stores an encoded raw value (6=ISO100, 9=200, …) and old Nikons return "0 200"; print-conversion yields the real ISO.
        "-ShutterSpeed#", "-Aperture#", // Composite tags for robustness
        "-DateTimeOriginal", "-EXIF:CreateDate",
        "-ICC_Profile:ProfileDescription", "-EXIF:ColorSpace",
        "-RawImageWidth#", "-RawImageHeight#", "-ExifImageWidth#", "-ExifImageHeight#", "-ImageWidth#", "-ImageHeight#", // Numeric for dimensions
        "-Orientation#", // Numeric for robust rotation logic
        "-MeteringMode", "-Metering", // Metering
        "-Flash", // Flash
        "-WhiteBalance", "-Balance", // White Balance
        "-ExposureProgram", "-ExposureMode", "-ShootingMode", "-CreativeStyle", // Program/Mode
        "-ExposureCompensation#", // Strings for display (except ExpComp)
        "-BrightnessValue#", "-ExposureBiasValue#", // Brightness/Bias
        "-SerialNumber", "-BodySerialNumber", // Serial
        "-Title", "-XMP:Title", "-ObjectName", // Title
        "-Caption", "-Description", "-XMP:Description", "-ImageDescription", "-Caption-Abstract", // Caption
        "-GPSLatitude#", "-GPSLongitude#", "-GPSAltitude#", "-GPSImgDirection#", // GPS
        "-Rating", "-Label", "-Urgency",
        "-XMP:Rating", "-XMP-xmp:Rating", "-XMP:Label", // XMP (prefer explicit xmp:Rating; see parseExifToolOutput)
        "-Subject", "-Keywords", "-XMP:Subject" // Keywords for Favorite/Flag
    ]
    
    func readExifBatch(from urls: [URL]) async -> [URL: ExifMetadata] {
        guard !urls.isEmpty else { return [:] }
        let toolPath = getExifToolPath()
        var results: [URL: ExifMetadata] = [:]

        var chunks: [[URL]] = []
        var next: [URL] = []
        var pathBytes = 0
        for url in urls {
            let bytes = url.path.utf8.count + 1
            if next.count == 200 || pathBytes + bytes > 96 * 1024 {
                chunks.append(next)
                next = []
                pathBytes = 0
            }
            next.append(url)
            pathBytes += bytes
        }
        if !next.isEmpty { chunks.append(next) }

        for chunk in chunks {
            guard !Task.isCancelled else { break }
            var pending: [URL] = []
            for url in chunk {
                if let cached = cache.object(forKey: url.path as NSString) {
                    results[url] = cached.metadata
                } else {
                    pending.append(url)
                }
            }
            guard !pending.isEmpty else { continue }
            let batch = toolPath.map { readExifWithTool(from: pending, toolPath: $0, structured: true) } ?? [:]
            for url in pending {
                guard !Task.isCancelled else { break }
                if let metadata = batch[url.path] ?? readImageProperties(from: url) {
                    results[url] = metadata
                    cache.setObject(ExifMetadataWrapper(metadata: metadata), forKey: url.path as NSString)
                }
            }
            await Task.yield()
        }
        return results
    }

    /// 並べ替えに使う撮影日時と評価だけを、ExifTool を使わずに Image I/O で素早く読む。
    /// ExifTool の一括読み込みは実写の RAF・JPEG で 200 枚あたり 3〜5 秒かかり、
    /// それを待つとフォルダを開いてから並べ替えが反映されるまで数十秒かかる。
    /// どちらも読めなかったファイルは結果に含めない。中身は `dateTimeOriginal` と `rating` だけ。
    func readSortKeys(from urls: [URL]) async -> [URL: ExifMetadata] {
        var results: [URL: ExifMetadata] = [:]
        for chunk in urls.chunked(into: 64) {
            guard !Task.isCancelled else { break }
            let keys = await Task.detached(priority: .userInitiated) { Self.sortKeys(for: chunk) }.value
            results.merge(keys) { _, new in new }
        }
        return results
    }

    private static func sortKeys(for urls: [URL]) -> [URL: ExifMetadata] {
        let lock = NSLock()
        var results: [URL: ExifMetadata] = [:]
        DispatchQueue.concurrentPerform(iterations: urls.count) { index in
            guard let key = sortKey(for: urls[index]) else { return }
            lock.lock()
            results[urls[index]] = key
            lock.unlock()
        }
        return results
    }

    private static func sortKey(for url: URL) -> ExifMetadata? {
        let source = (url.pathExtension.lowercased() == "raf"
            ? EmbeddedPreviewExtractor.shared.fujifilmMetadataSource(from: url) : nil)
            ?? CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        guard let source else { return nil }
        let properties = extractMetadata(from: source)
        var key = ExifMetadata()
        key.dateTimeOriginal = properties?.dateTimeOriginal
        // ExifTool の読み込み（`parseExifToolOutput`）と同じく、XMP の評価を優先する。
        if let xmp = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
           let tag = CGImageMetadataCopyTagWithPath(xmp, nil, "xmp:Rating" as CFString),
           let value = CGImageMetadataTagCopyValue(tag) {
            key.rating = intFromPropertyValue(value)
        }
        key.rating = key.rating ?? properties?.rating
        return key.dateTimeOriginal == nil && key.rating == nil ? nil : key
    }

    private func getExifToolPath() -> String? {
        let standardPaths = [
            "/usr/local/bin/exiftool", "/opt/homebrew/bin/exiftool", "/usr/bin/exiftool", "/opt/local/bin/exiftool"
        ]
        let searchPaths = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map {
            URL(fileURLWithPath: String($0), isDirectory: true).appendingPathComponent("exiftool").path
        } ?? []
        return (standardPaths + searchPaths).first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    internal func readExifUsingExifTool(from url: URL) -> ExifMetadata? {
        guard let toolPath = getExifToolPath() else { return nil }
        return readExifWithTool(from: [url], toolPath: toolPath, structured: false)[url.path]
    }

    private func readExifWithTool(
        from urls: [URL], toolPath: String, structured: Bool
    ) -> [String: ExifMetadata] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: toolPath)
        process.arguments = (structured ? ["-j", "-struct"] : ["-j"]) + exifTags + urls.map(\.path)

        let pipe = Pipe()
        process.standardOutput = pipe
        // 標準エラーのパイプが一杯になると、標準出力の読み取りが終了しなくなる。
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            let timeout = DispatchWorkItem {
                if process.isRunning { process.terminate() }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: timeout)
            defer { timeout.cancel() }

            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                return [:]
            }

            var metadata: [String: ExifMetadata] = [:]
            for row in rows {
                guard row["Error"] == nil, let path = row["SourceFile"] as? String else { continue }
                metadata[path] = parseExifToolOutput(row)
            }
            return metadata
        } catch {
            log("ExifTool からメタデータを取得できませんでした: \(error)")
            return [:]
        }
    }

    /// Robustly parse an ISO value from ExifTool output.
    /// Handles Int/Double, arrays (e.g. [0, 200]) and multi-value strings (e.g. "0 200"),
    /// returning the last positive integer. Zero/absent values yield nil (treated as Unknown).
    internal func parseISO(_ value: Any?) -> Int? {
        switch value {
        case let v as Int:
            return v > 0 ? v : nil
        case let v as Double:
            // Int(v) は 1e30・NaN・無限大で異常終了するので、範囲外は nil にする。
            guard let i = Int(exactly: v.rounded(.towardZero)) else { return nil }
            return i > 0 ? i : nil
        case let arr as [Any]:
            return arr.compactMap { parseISO($0) }.last
        case let s as String:
            let ints = s.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.filter { $0 > 0 }
            return ints.last
        default:
            return nil
        }
    }

    private func parseExifToolOutput(_ output: [String: Any]) -> ExifMetadata {
        var meta = ExifMetadata()
        meta.rawProps = output
        
        // Helper to safely extract Double
        func getDouble(_ key: String) -> Double? {
            if let val = output[key] as? Double { return val }
            if let val = output[key] as? Int { return Double(val) }
            if let val = output[key] as? String {
                // Handle "1/100" string for shutter speed if it comes as string despite #
                if key == "ExposureTime" && val.contains("/") {
                    let parts = val.split(separator: "/")
                    if parts.count == 2, let num = Double(parts[0]), let den = Double(parts[1]), den != 0 {
                        return num / den
                    }
                }
                return Double(val)
            }
            return nil
        }
        
        // Helper to safely extract Int
        func getInt(_ key: String) -> Int? {
            if let val = output[key] as? Int { return val }
            // Int(val) は範囲外の値（壊れた xmp:Rating の 1e30 など）で異常終了する。
            if let val = output[key] as? Double { return Int(exactly: val.rounded(.towardZero)) }
            if let val = output[key] as? String { return Int(val) }
            return nil
        }
        
        // Basic Fields
        meta.cameraMake = output["Make"] as? String
        meta.cameraModel = output["Model"] as? String
        meta.lensMake = output["LensMake"] as? String
        meta.lensModel = output["LensModel"] as? String
        meta.software = output["Software"] as? String
        meta.iccProfileName = output["ProfileDescription"] as? String
        let exifSpace = output["ColorSpace"] as? String
        meta.colorSpaceName = meta.iccProfileName ?? (exifSpace == "Uncalibrated" ? nil : exifSpace)
        
        // Focal Length
        meta.focalLength = getDouble("FocalLength")
        
        // Aperture
        // Aperture
        meta.aperture = getDouble("FNumber") ?? getDouble("Aperture")
        
        // Shutter Speed
        if let et = getDouble("ExposureTime") ?? getDouble("ShutterSpeed") {
            meta.shutterSpeed = formatShutterSpeed(et)
        }
        
        // ISO
        // Defensive: some cameras (e.g. older Nikon) report ISO as a multi-value
        // string like "0 200" where the meaningful value is the last positive integer.
        meta.iso = parseISO(output["ISO"])
        
        // Dimensions
        let w = getInt("RawImageWidth") ?? getInt("ExifImageWidth") ?? getInt("ImageWidth")
        let h = getInt("RawImageHeight") ?? getInt("ExifImageHeight") ?? getInt("ImageHeight")
        
        // Orientation
        var orient = 1
        if let o = getInt("Orientation") {
            orient = o
        }
        
        // Swap dimensions if rotated
        if [5, 6, 7, 8].contains(orient) {
            meta.width = h
            meta.height = w
        } else {
            meta.width = w
            meta.height = h
        }
        meta.orientation = orient
        
        // Date
        meta.dateTimeOriginal = (output["DateTimeOriginal"] as? String).flatMap(parseDate)
            ?? (output["CreateDate"] as? String).flatMap(parseDate)
        
        // Extended Fields (Strings)
        meta.meteringMode = output["MeteringMode"] as? String ?? output["Metering"] as? String
        meta.flash = output["Flash"] as? String
        meta.whiteBalance = output["WhiteBalance"] as? String ?? output["Balance"] as? String
        meta.exposureProgram = output["ExposureProgram"] as? String ?? output["ExposureMode"] as? String ?? output["ShootingMode"] as? String ?? output["CreativeStyle"] as? String
        meta.exposureCompensation = getDouble("ExposureCompensation")
        
        // New Fields
        meta.brightnessValue = getDouble("BrightnessValue")
        meta.exposureBias = getDouble("ExposureBiasValue")
        meta.serialNumber = output["SerialNumber"] as? String ?? output["BodySerialNumber"] as? String
        meta.title = output["Title"] as? String ?? output["ObjectName"] as? String
        meta.caption = output["Caption"] as? String ?? output["Description"] as? String ?? output["ImageDescription"] as? String ?? output["Caption-Abstract"] as? String
        meta.latitude = getDouble("GPSLatitude")
        meta.longitude = getDouble("GPSLongitude")
        meta.altitude = getDouble("GPSAltitude")
        meta.imageDirection = getDouble("GPSImgDirection")
        
        // Rating: ExifTool は -G を付けずに呼ぶので、キーにグループ名は付かない。
        meta.rating = getInt("Rating")
        
        // Label
        if let label = output["Label"] as? String {
            meta.colorLabel = label
        } else if let urgency = getInt("Urgency") {
             switch urgency {
             case 1: meta.colorLabel = "Red"
             case 2: meta.colorLabel = "Orange"
             case 3: meta.colorLabel = "Yellow"
             case 4: meta.colorLabel = "Green"
             case 5: meta.colorLabel = "Blue"
             case 6: meta.colorLabel = "Purple"
             case 7: meta.colorLabel = "Gray"
             default: break
             }
        }
        
        // Keywords
        var keywords: [String] = []
        if let subject = output["Subject"] as? [String] {
            keywords.append(contentsOf: subject)
        } else if let subject = output["Subject"] as? String {
            keywords.append(subject)
        }
        
        if let k = output["Keywords"] as? [String] {
            keywords.append(contentsOf: k)
        } else if let k = output["Keywords"] as? String {
            keywords.append(k)
        }
        
        if !keywords.isEmpty {
            meta.keywords = Array(Set(keywords)) // Deduplicate
            
            // Derive Favorite/Flag
            if keywords.contains("Favorite") {
                meta.isFavorite = true
            } else {
                meta.isFavorite = false
            }
            
            if keywords.contains("Pick") {
                meta.flagStatus = 1
            } else if keywords.contains("Reject") {
                meta.flagStatus = -1
            } else {
                meta.flagStatus = 0
            }
        }
        
        return meta
    }
    
    /// Coerce values from ImageIO/CFPropertyList (e.g. IPTC) to an integer star rating.
    fileprivate static func intFromPropertyValue(_ value: Any) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(exactly: d.rounded(.towardZero)) }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String, let i = Int(s.trimmingCharacters(in: .whitespaces)) { return i }
        return nil
    }

    /// EXIF の日時は西暦固定。端末の暦（和暦・仏暦）の影響を受けないようにする。タイムゾーンは端末の設定のまま。
    private static let exifDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter
    }()

    func parseDate(_ dateString: String) -> Date? {
        Self.exifDateFormatter.date(from: dateString)
    }
    
    private func formatShutterSpeed(_ time: Double) -> String? {
        guard time.isFinite, time > 0 else { return nil }
        if time >= 1 { return String(format: "%.1f\"", time) }

        guard let denominator = Int(exactly: (1 / time).rounded()) else { return nil }
        return "1/\(denominator)"
    }
}

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        return stride(from: 0, to: count, by: size).map {
            Array(self[$0 ..< Swift.min($0 + size, count)])
        }
    }
}

class ExifMetadataWrapper {
    let metadata: ExifMetadata
    init(metadata: ExifMetadata) {
        self.metadata = metadata
    }
}

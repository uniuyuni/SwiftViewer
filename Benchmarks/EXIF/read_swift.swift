import Foundation
import ImageIO
import EXIFKit

func imageIO(_ url: URL, xmp: Bool, additionalISO: Bool = false) -> [String: String] {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let properties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                            ?? CGImageSourceCopyProperties(source, nil)) as? [String: Any] else { return [:] }
    let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
    let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
    let gps = properties[kCGImagePropertyGPSDictionary as String] as? [String: Any] ?? [:]
    var data: [String: Any] = [:]
    data["Make"] = tiff["Make"]
    data["Model"] = tiff["Model"]
    data["Orientation"] = properties["Orientation"] ?? tiff["Orientation"]
    data["DateTimeOriginal"] = exif["DateTimeOriginal"]
    data["LensModel"] = exif["LensModel"]
    data["ISO"] = (exif["ISOSpeedRatings"] as? [Int])?.last(where: { $0 > 0 })
    if data["ISO"] == nil, additionalISO {
        data["ISO"] = ["ISOSpeed", "PhotographicSensitivity", "RecommendedExposureIndex", "StandardOutputSensitivity"]
            .compactMap { exif[$0] as? Int }.first(where: { $0 > 0 })
    }
    for key in ["FNumber", "ExposureTime", "FocalLength", "MeteringMode", "WhiteBalance", "ExposureProgram"] {
        data[key] = exif[key]
    }
    data["SerialNumber"] = exif["BodySerialNumber"]
    data["GPSLatitude"] = gps["Latitude"]
    data["GPSLongitude"] = gps["Longitude"]
    data["Width"] = properties["PixelWidth"]
    data["Height"] = properties["PixelHeight"]
    if xmp, let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil) {
        for key in ["Rating", "Label"] {
            data[key] = CGImageMetadataCopyStringValueWithPath(metadata, nil, "xmp:\(key)" as CFString)
        }
        for key in ["subject", "title", "description"] {
            if let tag = CGImageMetadataCopyTagWithPath(metadata, nil, "dc:\(key)" as CFString) {
                let name = ["subject": "Subject", "title": "Title", "description": "Description"][key]!
                data[name] = CGImageMetadataTagCopyValue(tag)
            }
        }
    }
    return data.mapValues { String(describing: $0) }
}

func exifKit(_ url: URL, mapped: Bool) -> [String: String] {
    let metadata: TIFFStructure
    do {
        if mapped {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            if let format = ImageFormat.detect(fromExtension: url.pathExtension) {
                metadata = try EXIFKit.read(from: data, format: format)
            } else {
                metadata = try EXIFKit.read(from: data)
            }
        } else {
            metadata = try EXIFKit.read(from: url)
        }
    } catch { return [:] }

    var values: [String: Any] = [:]
    values["Make"] = metadata.make
    values["Model"] = metadata.model
    values["LensModel"] = metadata.lensModel
    values["DateTimeOriginal"] = metadata.dateTimeOriginal
    values["Orientation"] = metadata.orientation
    values["ISO"] = metadata.iso
    values["FNumber"] = metadata.fNumber
    values["ExposureTime"] = metadata.exposureTime
    values["FocalLength"] = metadata.focalLength
    values["GPSLatitude"] = metadata.latitude
    values["GPSLongitude"] = metadata.longitude
    values["Width"] = metadata.pixelWidth
    values["Height"] = metadata.pixelHeight
    for (key, tag): (String, UInt16) in [("MeteringMode", 0x9207), ("WhiteBalance", 0xa403), ("ExposureProgram", 0x8822)] {
        values[key] = metadata.exifIFD?.value(for: tag)?.uint32Value
    }
    values["SerialNumber"] = metadata.exifIFD?.value(for: 0xa431)?.stringValue
    return values.mapValues { String(describing: $0) }
}

let mode = CommandLine.arguments[1]
while let path = readLine() {
    let url = URL(fileURLWithPath: path)
    let result = autoreleasepool {
        switch mode {
        case "ImageIO": imageIO(url, xmp: false)
        case "ImageIO+XMP": imageIO(url, xmp: true)
        case "ImageIO+XMP+ISO": imageIO(url, xmp: true, additionalISO: true)
        case "EXIFKit": exifKit(url, mapped: false)
        case "EXIFKit mmap": exifKit(url, mapped: true)
        default: fatalError("Unknown reader: \(mode)")
        }
    }
    print(String(decoding: try JSONEncoder().encode(result), as: UTF8.self))
}

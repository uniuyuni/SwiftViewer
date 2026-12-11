import Foundation

/// インスペクターの読み取り専用の行。単一選択と複数選択で同じ並び・同じ書式を使う。
struct InspectorField {
    let label: String
    /// 値がファイルに無ければ nil。
    let value: (ExifMetadata) -> String?
    /// 単一選択で値が無いときに出す文字（nil なら行ごと出さない）。
    let fallback: String?
    var lineLimit: Int? = nil

    func singleValue(_ exif: ExifMetadata) -> String? { value(exif) ?? fallback }
}

struct InspectorFieldSection {
    let title: String
    let fields: [InspectorField]
}

enum InspectorFields {
    private static func number(_ format: String, _ v: Double?) -> String? {
        v.map { String(format: format, $0) }
    }

    static let dimensions = InspectorField(
        label: "Dimensions",
        value: { e in
            (e.width == nil && e.height == nil) ? nil : "\(e.width ?? 0) x \(e.height ?? 0)"
        },
        fallback: "0 x 0")
    static let date = InspectorField(
        label: "Date", value: { $0.dateTimeOriginal?.formatted() }, fallback: nil)

    static let cameraMake = InspectorField(label: "Make", value: { $0.cameraMake }, fallback: "-")
    static let cameraModel = InspectorField(label: "Model", value: { $0.cameraModel }, fallback: "-")
    /// レンズの行（`LensEditing`）の後に並ぶカメラの行。
    static let cameraAfterLens: [InspectorField] = [
        InspectorField(label: "Software", value: { $0.software }, fallback: "-"),
        InspectorField(label: "Serial", value: { $0.serialNumber }, fallback: "-"),
    ]

    static let shooting: [InspectorField] = [
        InspectorField(label: "Focal Length", value: { number("%.0f mm", $0.focalLength) }, fallback: "0 mm"),
        InspectorField(label: "Aperture", value: { number("f/%.1f", $0.aperture) }, fallback: "f/0.0"),
        InspectorField(label: "Shutter", value: { $0.shutterSpeed }, fallback: "-"),
        InspectorField(label: "ISO", value: { $0.iso.map { "\($0)" } }, fallback: "0"),
        InspectorField(
            label: "Exposure Comp.", value: { number("%.1f EV", $0.exposureCompensation) }, fallback: "0.0 EV"),
        InspectorField(label: "Metering", value: { $0.meteringMode }, fallback: "-"),
        InspectorField(label: "Flash", value: { $0.flash }, fallback: "-"),
        InspectorField(label: "White Balance", value: { $0.whiteBalance }, fallback: "-"),
        InspectorField(label: "Program", value: { $0.exposureProgram }, fallback: "-"),
        InspectorField(label: "Brightness", value: { number("%.2f", $0.brightnessValue) }, fallback: "0.00"),
        InspectorField(label: "Exp. Bias", value: { number("%.2f EV", $0.exposureBias) }, fallback: "0.00 EV"),
    ]

    static let description: [InspectorField] = [
        InspectorField(label: "Title", value: { $0.title }, fallback: "-", lineLimit: 1),
        InspectorField(label: "Caption", value: { $0.caption }, fallback: "-", lineLimit: 3),
    ]

    static let location: [InspectorField] = [
        InspectorField(label: "Latitude", value: { number("%.6f", $0.latitude) }, fallback: "0.000000"),
        InspectorField(label: "Longitude", value: { number("%.6f", $0.longitude) }, fallback: "0.000000"),
        InspectorField(label: "Altitude", value: { number("%.1f m", $0.altitude) }, fallback: "0.0 m"),
        InspectorField(label: "Direction", value: { number("%.1f°", $0.imageDirection) }, fallback: "0.0°"),
    ]

    /// 複数選択で、すべてのファイルに値があり、表示が同じになる行だけを返す。
    /// メタデータがまだ無いファイルが 1 つでもあれば何も返さない（共通かどうか分からない）。
    static func commonRows(_ fields: [InspectorField], in metadata: [ExifMetadata?]) -> [(label: String, value: String, lineLimit: Int?)] {
        guard !metadata.isEmpty, metadata.allSatisfy({ $0 != nil }) else { return [] }
        let all = metadata.compactMap { $0 }
        return fields.compactMap { field in
            guard let first = field.value(all[0]),
                all.dropFirst().allSatisfy({ field.value($0) == first })
            else { return nil }
            return (field.label, first, field.lineLimit)
        }
    }
}

/// インスペクターのレンズの行。普段は他の行と同じ表示で、値が無いファイルだけ
/// 行のダブルクリックで入力できる（既にある値は変えない。複数選択では値が無いものだけに入れる）。
enum LensEditing {
    enum Field: CaseIterable {
        case make, model

        var label: String { self == .make ? "Lens Make" : "Lens Name" }

        /// 空白だけの値は「無い」とみなす。
        func value(_ exif: ExifMetadata) -> String? {
            let raw = self == .make ? exif.lensMake : exif.lensModel
            let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }

        func update(_ text: String) -> MainViewModel.LensMetadataField {
            self == .make ? .lensMake(text) : .lensModel(text)
        }
    }

    static let mixed = "Multiple"

    /// 表示する値。1 件なら値か "-"。複数なら全部同じ値ならそれ、全部無ければ "-"、混在は "Multiple"。
    /// 読み込み前のファイルが混じる間は分からないので "…"。
    static func displayValue(_ field: Field, _ metadata: [ExifMetadata?]) -> String {
        guard metadata.allSatisfy({ $0 != nil }) else { return "…" }
        let values = Set(metadata.compactMap { $0.map(field.value) })
        if values.count > 1 { return mixed }
        return values.first.flatMap { $0 } ?? "-"
    }

    /// 入力を入れるファイル：メタデータが読めていて、その項目が無く、編集できるもの。
    static func targets(
        _ items: [FileItem], field: Field, metadata: (FileItem) -> ExifMetadata?, isEditable: (FileItem) -> Bool
    ) -> [FileItem] {
        items.filter { item in
            guard isEditable(item), let exif = metadata(item) else { return false }
            return field.value(exif) == nil
        }
    }
}

/// 一覧で選んでいるのにメタデータが無いときに出す文。
enum InspectorPlaceholder {
    static let loading = "Loading metadata…"
    static let empty = "No selection or no metadata"

    /// 選択があり、メタデータを読み込み中なら「読み込み中」。それ以外は元の文。
    static func message(hasSelection: Bool, isLoadingMetadata: Bool) -> String {
        hasSelection && isLoadingMetadata ? loading : empty
    }
}

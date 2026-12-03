import SwiftUI

enum MediaListColumn: String, CaseIterable, Identifiable {
    case thumbnail, name, size, date, rating, favorite, flag, colorLabel

    var id: Self { self }

    /// 既定の幅。
    var defaultWidth: CGFloat {
        switch self {
        case .thumbnail: return 28
        case .name: return 240
        case .size: return 64
        case .date: return 120
        case .rating: return 34
        case .favorite, .flag, .colorLabel: return 24
        }
    }

    /// ドラッグで変えられる幅の範囲（サムネイルは固定）。
    var widthRange: ClosedRange<CGFloat> {
        switch self {
        case .thumbnail: return 28...28
        case .name: return 80...1200
        case .size: return 40...200
        case .date: return 60...300
        case .rating: return 24...120
        case .favorite, .flag, .colorLabel: return 18...120
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .thumbnail: return "サムネイル"
        case .name: return "ファイル名"
        case .size: return "サイズ"
        case .date: return "EXIF作成日"
        case .rating: return "評価"
        case .favorite: return "お気に入り"
        case .flag: return "フラグ"
        case .colorLabel: return "カラーラベル"
        }
    }

    var symbol: String? {
        switch self {
        case .thumbnail: return "photo"
        case .rating: return "star"
        case .favorite: return "heart"
        case .flag: return "flag"
        case .colorLabel: return "tag"
        default: return nil
        }
    }

    var sortOption: MainViewModel.SortOption? {
        switch self {
        case .thumbnail: return nil
        case .name: return .name
        case .size: return .size
        case .date: return .exifDate
        case .rating: return .rating
        case .favorite: return .favorite
        case .flag: return .flag
        case .colorLabel: return .colorLabel
        }
    }

    var alignment: Alignment {
        switch self {
        case .name, .date: return .leading
        case .size: return .trailing
        default: return .center
        }
    }
}

/// リストの列幅。見出しの境目をドラッグして変え、UserDefaults に保存する。
///
/// 見出しと行は同じ幅を使うので、列の位置は必ずそろう。列の合計がペインより広ければ、
/// 一覧は横にスクロールする（`MediaListLayout`）。
@MainActor
final class MediaListColumnLayout: ObservableObject {
    static let shared = MediaListColumnLayout()
    static let defaultsKey = "mediaListColumnWidths"
    static let spacing: CGFloat = 4
    static let horizontalPadding: CGFloat = 8

    @Published private(set) var widths: [MediaListColumn: CGFloat]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.dictionary(forKey: Self.defaultsKey) as? [String: Double] ?? [:]
        var widths: [MediaListColumn: CGFloat] = [:]
        for column in MediaListColumn.allCases {
            let value = saved[column.rawValue].map { CGFloat($0) } ?? column.defaultWidth
            widths[column] = Self.clamp(value, column)
        }
        self.widths = widths
    }

    private static func clamp(_ width: CGFloat, _ column: MediaListColumn) -> CGFloat {
        min(column.widthRange.upperBound, max(column.widthRange.lowerBound, width.rounded()))
    }

    func width(of column: MediaListColumn) -> CGFloat { widths[column] ?? column.defaultWidth }

    /// 行の中身が必要とする幅（列＋間隔＋左右の余白）。
    var contentWidth: CGFloat {
        MediaListColumn.allCases.reduce(0) { $0 + width(of: $1) }
            + Self.spacing * CGFloat(MediaListColumn.allCases.count - 1) + Self.horizontalPadding * 2
    }

    func setWidth(_ width: CGFloat, for column: MediaListColumn) {
        let clamped = Self.clamp(width, column)
        guard clamped != self.width(of: column) else { return }
        widths[column] = clamped
        defaults.set(Dictionary(uniqueKeysWithValues: widths.map { ($0.key.rawValue, Double($0.value)) }),
                     forKey: Self.defaultsKey)
    }
}

private struct MediaListLine<Cell: View>: View {
    @ObservedObject var columns = MediaListColumnLayout.shared
    @ViewBuilder let cell: (MediaListColumn) -> Cell

    var body: some View {
        HStack(spacing: MediaListColumnLayout.spacing) {
            ForEach(MediaListColumn.allCases) { column in
                // 中身が空の列（評価なしなど）も幅を取るよう、常にある透明な枠に重ねる。
                // 空の列が詰まると、その右の列が見出しとずれる。
                Color.clear
                    .frame(width: columns.width(of: column))
                    .frame(maxHeight: .infinity)
                    .overlay(alignment: column.alignment) { cell(column) }
                    .clipped()
            }
        }
        .lineLimit(1)
        .padding(.horizontal, MediaListColumnLayout.horizontalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MediaListHeader: View {
    @ObservedObject var viewModel: MainViewModel

    var body: some View {
        MediaListLine { column in
            if let option = column.sortOption {
                let isSorted = viewModel.sortOption == option
                Button {
                    if isSorted {
                        viewModel.isSortAscending.toggle()
                    } else {
                        viewModel.sortOption = option
                        viewModel.isSortAscending = true
                    }
                } label: {
                    HStack(spacing: 2) {
                        headerLabel(column)
                        if isSorted {
                            Image(systemName: viewModel.isSortAscending ? "chevron.up" : "chevron.down")
                                .font(.system(size: 7, weight: .semibold))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: column.alignment)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(isSorted ? Color.primary : Color.secondary)
                .help(Text(column.title))
                .accessibilityLabel(Text(column.title))
                .accessibilityValue(isSorted ? (viewModel.isSortAscending ? "昇順" : "降順") : "")
            } else {
                headerLabel(column).accessibilityHidden(true)
            }
        }
        .font(.caption.weight(.semibold))
        .frame(height: MediaListMetrics.headerHeight)
        .overlay(alignment: .topLeading) { MediaListColumnResizeHandles() }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(alignment: .bottom) { Divider() }
    }

    @ViewBuilder
    private func headerLabel(_ column: MediaListColumn) -> some View {
        if let symbol = column.symbol {
            Image(systemName: symbol)
        } else {
            Text(column.title)
        }
    }
}

/// 見出しの列の境目。左右にドラッグすると、その左の列の幅が変わる。
private struct MediaListColumnResizeHandles: View {
    @ObservedObject var columns = MediaListColumnLayout.shared
    @State private var dragStart: (column: MediaListColumn, width: CGFloat)?

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(MediaListColumn.allCases.enumerated()), id: \.element) { index, column in
                if column.widthRange.lowerBound < column.widthRange.upperBound {
                    handle(for: column).offset(x: edge(after: index) - 4)
                }
            }
        }
        .frame(height: MediaListMetrics.headerHeight, alignment: .topLeading)
    }

    /// 列の右端と次の列の間の中央。
    private func edge(after index: Int) -> CGFloat {
        let all = MediaListColumn.allCases
        let widths = all.prefix(index + 1).reduce(0) { $0 + columns.width(of: $1) }
        return MediaListColumnLayout.horizontalPadding + widths
            + MediaListColumnLayout.spacing * CGFloat(index) + MediaListColumnLayout.spacing / 2
    }

    private func handle(for column: MediaListColumn) -> some View {
        Rectangle()
            .fill(Color.clear)
            .overlay(Rectangle().fill(Color.secondary.opacity(0.35)).frame(width: 1, height: 12))
            .frame(width: 8, height: MediaListMetrics.headerHeight)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        if dragStart?.column != column { dragStart = (column, columns.width(of: column)) }
                        guard let start = dragStart else { return }
                        columns.setWidth(start.width + value.translation.width, for: column)
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .help(Text("ドラッグで列の幅を変更"))
            .accessibilityHidden(true)
    }
}

/// リストの1行の高さ（サムネイル 28pt と上下 3pt の余白）と見出しの高さ。
enum MediaListMetrics {
    static let rowHeight: CGFloat = 34
    static let headerHeight: CGFloat = 26
}

struct MediaListRow: View {
    let item: FileItem
    let metadata: ExifMetadata?

    var body: some View {
        MediaListLine { column in
            switch column {
            case .thumbnail:
                AsyncThumbnailView(url: item.url, size: CGSize(width: 28, height: 28),
                                   id: item.uuid, orientation: item.orientation,
                                   revision: item.modificationDate)
                    .accessibilityHidden(true)
            case .name:
                Text(item.name).truncationMode(.middle).help(item.name)
            case .size:
                Text(item.fileSize.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            case .date:
                if let date = metadata?.dateTimeOriginal {
                    Text(date.formatted(date: .numeric, time: .shortened))
                        .help(date.formatted())
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else {
                    Text("—").foregroundStyle(.secondary)
                }
            case .rating:
                if let rating = metadata?.rating ?? item.rating, rating > 0 {
                    HStack(spacing: 2) {
                        Image(systemName: "star.fill")
                        Text("\(rating)")
                    }
                    .foregroundStyle(.orange)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("評価 \(rating)")
                }
            case .favorite:
                if metadata?.isFavorite ?? item.isFavorite ?? false {
                    Image(systemName: "heart.fill").foregroundStyle(.pink)
                        .accessibilityLabel("お気に入り")
                }
            case .flag:
                let flag = metadata?.flagStatus ?? Int(item.flagStatus ?? 0)
                if flag != 0 {
                    Image(systemName: flag == 1 ? "flag.fill" : "flag.slash.fill")
                        .foregroundStyle(flag == 1 ? .green : .red)
                        .accessibilityLabel(flag == 1 ? "採用" : "除外")
                }
            case .colorLabel:
                if let label = metadata?.colorLabel ?? item.colorLabel, let color = mediaLabelColor(label) {
                    Image(systemName: "circle.fill").foregroundStyle(color).accessibilityLabel(label)
                }
            }
        }
        .font(.caption)
        .padding(.vertical, 3)
    }
}

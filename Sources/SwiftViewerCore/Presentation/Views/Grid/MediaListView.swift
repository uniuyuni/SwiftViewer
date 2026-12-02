import SwiftUI

private enum MediaListColumn: CaseIterable, Identifiable {
    case thumbnail, name, size, date, rating, favorite, flag, colorLabel

    var id: Self { self }

    var width: CGFloat? {
        switch self {
        case .thumbnail: return 28
        case .name: return nil
        case .size: return 56
        case .date: return 116
        case .rating: return 30
        case .favorite, .flag, .colorLabel: return 22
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

private struct MediaListLine<Cell: View>: View {
    @ViewBuilder let cell: (MediaListColumn) -> Cell

    var body: some View {
        HStack(spacing: 4) {
            ForEach(MediaListColumn.allCases) { column in
                if let width = column.width {
                    cell(column).frame(width: width, alignment: column.alignment)
                } else {
                    cell(column).frame(maxWidth: .infinity, alignment: column.alignment)
                }
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 8)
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
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor))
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

/// リストの1行の高さ（サムネイル 28pt と上下 3pt の余白）。
enum MediaListMetrics {
    static let rowHeight: CGFloat = 34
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

import CoreData
import SwiftUI

struct InspectorView: View {
    @ObservedObject var viewModel: MainViewModel

    init(viewModel: MainViewModel) {
        self.viewModel = viewModel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Inspector")
                .font(.headline)
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            ScrollView(.vertical) {
                let selection = Array(viewModel.selectedFiles)
                if selection.count > 1 {
                    multiSelectionView(selection: selection)
                } else if let item = viewModel.currentFile ?? selection.first,
                    let exif = viewModel.metadataCache[item.url.standardizedFileURL]
                {
                    singleSelectionView(item: item, exif: exif)
                        .id(item.id)
                } else {
                    Text(
                        InspectorPlaceholder.message(
                            hasSelection: viewModel.currentFile != nil || !selection.isEmpty,
                            isLoadingMetadata: viewModel.isLoadingMetadata)
                    )
                        .foregroundStyle(.secondary)
                        .padding()
                }
            }
        }
        .frame(minWidth: 200, idealWidth: 250, maxWidth: 400)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(
            Rectangle()
                .frame(width: 1)
                .foregroundColor(Color(nsColor: .separatorColor)),
            alignment: .leading
        )
    }

    private var editableSelection: [FileItem] {
        let selection = Array(viewModel.selectedFiles)
        // Always filter out RAW files for metadata display/editing logic
        return selection.filter { !isRAW($0) }
    }



    private var commonRating: Int {
        let selection = editableSelection
        guard !selection.isEmpty else { return 0 }

        let firstRating = viewModel.metadataCache[selection.first!.url.standardizedFileURL]?.rating ?? selection.first?.rating ?? 0
        let allSame = selection.allSatisfy {
            (viewModel.metadataCache[$0.url.standardizedFileURL]?.rating ?? $0.rating ?? 0) == firstRating
        }
        return allSame ? Int(firstRating) : 0
    }

    private var commonLabel: String? {
        let selection = editableSelection
        guard !selection.isEmpty else { return nil }

        // Use metadata cache if available
        let firstLabel =
            viewModel.metadataCache[selection.first!.url.standardizedFileURL]?.colorLabel ?? selection.first?.colorLabel
        let allSame = selection.allSatisfy { item in
            let label = viewModel.metadataCache[item.url.standardizedFileURL]?.colorLabel ?? item.colorLabel
            return label == firstLabel
        }
        return allSame ? firstLabel : nil
    }

    private var commonFavorite: Bool? {
        let selection = editableSelection
        guard !selection.isEmpty else { return nil }

        // Use metadata cache if available
        let firstFav =
            viewModel.metadataCache[selection.first!.url.standardizedFileURL]?.isFavorite ?? selection.first?.isFavorite
        let allSame = selection.allSatisfy { item in
            let fav = viewModel.metadataCache[item.url.standardizedFileURL]?.isFavorite ?? item.isFavorite
            return fav == firstFav
        }
        return allSame ? firstFav : nil
    }

    private var commonFlag: Int? {
        let selection = editableSelection
        guard !selection.isEmpty else { return nil }

        // Use metadata cache if available
        let firstFlag =
            viewModel.metadataCache[selection.first!.url.standardizedFileURL]?.flagStatus
            ?? Int(selection.first?.flagStatus ?? 0)
        let allSame = selection.allSatisfy { item in
            let flag = viewModel.metadataCache[item.url.standardizedFileURL]?.flagStatus ?? Int(item.flagStatus ?? 0)
            return flag == firstFlag
        }
        return allSame ? firstFlag : nil
    }

    private func multiSelectionView(selection: [FileItem]) -> some View {
        // Check if at least one item is editable
        let anyEditable = !viewModel.isPhotosMode && selection.contains { !isRAW($0) }
        let metadata = selection.map { viewModel.metadataCache[$0.url.standardizedFileURL] }

        return VStack(alignment: .leading, spacing: 16) {
            Text("Multiple items selected")
                .font(.headline)
            Text("\(selection.count) items")
                .foregroundStyle(.secondary)

            if metadata.contains(where: { $0 == nil }), viewModel.isLoadingMetadata {
                Text(InspectorPlaceholder.loading)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // 全ファイルで同じ値の項目（単一選択と同じ並び）
            commonSection("General", [InspectorFields.dimensions, InspectorFields.date], metadata)

            Divider()

            Group {
                Text("Camera").font(.subheadline).bold()
                fieldRows(InspectorFields.commonRows(
                    [InspectorFields.cameraMake, InspectorFields.cameraModel], in: metadata))
                lensRows(selection)
                fieldRows(InspectorFields.commonRows(InspectorFields.cameraAfterLens, in: metadata))
            }

            commonSection("Shooting", InspectorFields.shooting, metadata)
            commonSection("Description", InspectorFields.description, metadata)
            commonSection("Location", InspectorFields.location, metadata)

            Divider()

            // Editable Metadata (Batch)
            Text("Metadata (Batch)").font(.subheadline).bold()

            // Rating
            HStack {
                Text("Rating")
                Spacer()
                RatingView(rating: commonRating) { newRating in
                    viewModel.updateRating(for: selection, rating: newRating)
                }
                .opacity(anyEditable ? 1.0 : 0.5)
                .disabled(!anyEditable)
            }

            // Favorite (Available in both modes, read-only for RAW in Folders)
            // if viewModel.appMode == .catalog { // Removed to allow RGB editing in Folders
            Group {
                HStack {
                    Text("Favorite")
                    Spacer()
                    Button(action: {
                        viewModel.toggleFavorite(for: selection)
                    }) {
                        Image(systemName: commonFavorite == true ? "heart.fill" : "heart")
                            .foregroundStyle(commonFavorite == true ? .pink : .gray)
                    }
                    .buttonStyle(.plain)
                }

                // Flag
                HStack {
                    Text("Flag")
                    Spacer()
                    HStack(spacing: 8) {
                        Button(action: {
                            viewModel.setFlagStatus(for: selection, status: 1)
                        }) {
                            Image(systemName: "flag.fill")
                                .foregroundStyle(commonFlag == 1 ? Color.green : Color.gray)
                        }
                        .buttonStyle(.plain)

                        Button(action: {
                            viewModel.setFlagStatus(for: selection, status: -1)
                        }) {
                            Image(systemName: "flag.slash.fill")
                                .foregroundStyle(commonFlag == -1 ? Color.red : Color.gray)
                        }
                        .buttonStyle(.plain)

                        Button(action: {
                            viewModel.setFlagStatus(for: selection, status: 0)
                        }) {
                            Image(systemName: "xmark.circle")
                                .foregroundStyle(
                                    commonFlag == 0 ? Color(nsColor: .labelColor) : Color.gray)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .disabled(viewModel.isPhotosMode)

            // Color Label
            HStack {
                Text("Label")
                Spacer()
                ColorLabelPicker(selection: commonLabel) { newLabel in
                    viewModel.updateColorLabel(for: selection, label: newLabel)
                }
                .opacity(anyEditable ? 1.0 : 0.5)
                .disabled(!anyEditable)
            }

            if !anyEditable {
                Text(viewModel.isPhotosMode ? "Editing disabled for Photos libraries." : "Editing disabled for RAW files.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
    }

    /// 共通の値が 1 つも無い区分は見出しごと出さない。
    @ViewBuilder
    private func commonSection(_ title: String, _ fields: [InspectorField], _ metadata: [ExifMetadata?]) -> some View {
        let rows = InspectorFields.commonRows(fields, in: metadata)
        if !rows.isEmpty {
            Divider()
            Group {
                Text(title).font(.subheadline).bold()
                fieldRows(rows)
            }
        }
    }

    /// レンズの行。値が無いファイルがあるときだけ、ダブルクリックで入力のダイアログを出す。
    private func lensRows(_ items: [FileItem]) -> some View {
        let metadata = items.map { viewModel.metadataCache[$0.url.standardizedFileURL] }
        return ForEach(LensEditing.Field.allCases, id: \.self) { field in
            let targets = LensEditing.targets(
                items, field: field, metadata: { viewModel.metadataCache[$0.url.standardizedFileURL] },
                isEditable: { isEditable($0) })
            HStack {
                Text(field.label)
                Spacer()
                Text(LensEditing.displayValue(field, metadata))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                guard !targets.isEmpty else { return }
                editLens(field, targets: targets, selectedCount: items.count)
            }
            .help(targets.isEmpty ? "" : "Double-click to enter the \(field.label.lowercased())")
        }
    }

    private func editLens(_ field: LensEditing.Field, targets: [FileItem], selectedCount: Int) {
        var notes: [String] = []
        if selectedCount > 1 {
            notes.append("Applies to the \(targets.count) of \(selectedCount) selected items that have no \(field.label.lowercased()).")
        }
        if targets.contains(where: isRAW) {
            notes.append("RAW files are updated in the catalog only.")
        }
        if targets.contains(where: { !isRAW($0) }), !viewModel.isExifToolAvailable {
            notes.append("ExifTool was not found, so the value will not be written into the files.")
        }
        TextInputAlert.presentLater {
            guard let text = TextInputAlert.run(
                title: field.label, message: notes.isEmpty ? nil : notes.joined(separator: "\n"),
                placeholder: field.label, confirmTitle: "Set")
            else { return }
            viewModel.applyLensMetadata(for: targets, field: field.update(text))
        }
    }

    private func singleRows(_ fields: [InspectorField], _ exif: ExifMetadata) -> some View {
        fieldRows(fields.compactMap { f in f.singleValue(exif).map { (f.label, $0, f.lineLimit) } })
    }

    private func fieldRows(_ rows: [(label: String, value: String, lineLimit: Int?)]) -> some View {
        ForEach(rows, id: \.label) { row in
            if let limit = row.lineLimit, limit > 1 {
                HStack(alignment: .top) {
                    Text(row.label)
                    Spacer()
                    Text(row.value)
                        .foregroundStyle(.secondary)
                        .lineLimit(limit)
                        .multilineTextAlignment(.trailing)
                }
            } else {
                HStack {
                    Text(row.label)
                    Spacer()
                    Text(row.value)
                        .foregroundStyle(.secondary)
                        .lineLimit(row.lineLimit)
                }
            }
        }
    }

    private func isEditable(_ item: FileItem) -> Bool {
        // 写真ライブラリのオリジナルは書き換えない。
        if viewModel.isPhotosMode { return false }
        if isRAW(item) {
            // RAW files are editable ONLY in Catalog mode
            return viewModel.appMode == .catalog
        }
        return true
    }

    private func singleSelectionView(item: FileItem, exif: ExifMetadata) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            // Basic Info
            Group {
                Text("General").font(.subheadline).bold()
                HStack {
                    Text("Filename")
                    Spacer()
                    Text(item.name)
                        .contextMenu { FilePathMenuItems(url: item.url) }
                        .foregroundStyle(.secondary)
                }
                singleRows([InspectorFields.dimensions], exif)
                InspectorColorInformation(item: item)
                singleRows([InspectorFields.date], exif)
            }

            Divider()

            // Camera Info
            Group {
                Text("Camera").font(.subheadline).bold()
                singleRows([InspectorFields.cameraMake, InspectorFields.cameraModel], exif)
                lensRows([item])
                singleRows(InspectorFields.cameraAfterLens, exif)
            }

            Divider()

            // Shooting Info
            Group {
                Text("Shooting").font(.subheadline).bold()
                singleRows(InspectorFields.shooting, exif)
            }

            Divider()

            // Description Info
            Group {
                Text("Description").font(.subheadline).bold()
                singleRows(InspectorFields.description, exif)
            }

            Divider()

            // Location Info
            Group {
                Text("Location").font(.subheadline).bold()
                singleRows(InspectorFields.location, exif)
            }

            Divider()

            // Editable Metadata
            Group {
                Text("Metadata").font(.subheadline).bold()

                // Rating
                HStack {
                    Text("Rating")
                    Spacer()
                    RatingView(rating: Int(exif.rating ?? 0)) { newRating in
                        viewModel.updateRating(for: item, rating: newRating)
                    }
                    .opacity(isEditable(item) ? 1.0 : 0.5)
                    .disabled(!isEditable(item))
                }

                // Favorite
                HStack {
                    Text("Favorite")
                    Spacer()
                    Button(action: {
                        viewModel.toggleFavorite(for: [item])
                    }) {
                        let isFav = viewModel.metadataCache[item.url.standardizedFileURL]?.isFavorite ?? item.isFavorite
                        Image(systemName: isFav == true ? "heart.fill" : "heart")
                            .foregroundStyle(isFav == true ? .pink : .gray)
                    }
                    .buttonStyle(.plain)
                }
                .opacity(isEditable(item) ? 1.0 : 0.5)
                .disabled(!isEditable(item))

                // Flag
                HStack {
                    Text("Flag")
                    Spacer()
                    HStack(spacing: 8) {
                        let flagStatus =
                            viewModel.metadataCache[item.url.standardizedFileURL]?.flagStatus
                            ?? Int(item.flagStatus ?? 0)

                        Button(action: {
                            viewModel.setFlagStatus(for: [item], status: 1)
                        }) {
                            Image(systemName: "flag.fill")
                            .foregroundStyle(flagStatus == 1 ? Color.green : Color.gray)
                        }
                        .buttonStyle(.plain)

                        Button(action: {
                            viewModel.setFlagStatus(for: [item], status: -1)
                        }) {
                            Image(systemName: "flag.slash.fill")
                            .foregroundStyle(flagStatus == -1 ? Color.red : Color.gray)
                        }
                        .buttonStyle(.plain)

                        Button(action: {
                            viewModel.setFlagStatus(for: [item], status: 0)
                        }) {
                            Image(systemName: "xmark.circle")
                                .foregroundStyle(
                                    flagStatus == 0 ? Color(nsColor: .labelColor) : Color.gray)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .opacity(isEditable(item) ? 1.0 : 0.5)
                .disabled(!isEditable(item))

                // Color Label
                HStack {
                    Text("Label")
                    Spacer()
                    ColorLabelPicker(selection: viewModel.metadataCache[item.url.standardizedFileURL]?.colorLabel ?? item.colorLabel) { newLabel in
                        viewModel.updateColorLabel(for: [item], label: newLabel)
                    }
                    .opacity(isEditable(item) ? 1.0 : 0.5)
                    .disabled(!isEditable(item))
                }
                
                if !isEditable(item) {
                    Text(viewModel.isPhotosMode ? "Editing disabled for Photos libraries." : "Editing disabled for RAW files.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                // Debug Info
                Divider()
                Group {
                    Text("Debug Info").font(.caption).bold()
                    Text("Ext: \(item.url.pathExtension)")
                    Text(
                        "Is RAW: \(FileConstants.rawExtensions.contains(item.url.pathExtension.lowercased()) ? "Yes" : "No")"
                    )
                    Text(
                        "Is Catalog: \(viewModel.appMode == .catalog || viewModel.currentCatalog != nil ? "Yes" : "No")"
                    )
                    Text("Disabled: \(isRAW(item) && viewModel.appMode != .catalog ? "Yes" : "No")")
                    Text("ExifTool: \(viewModel.isExifToolAvailable ? "Available" : "Not Found")")
                    PreviewCursorLabels(readout: viewModel.previewCursor)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding()
    }

    private func isRAW(_ item: FileItem) -> Bool {
        let urlExt = item.url.standardizedFileURL.pathExtension.lowercased()
        if !urlExt.isEmpty {
            return FileConstants.rawExtensions.contains(urlExt)
        }
        // Fallback to name if URL has no extension (e.g. Photos asset)
        let nameExt = (item.name as NSString).pathExtension.lowercased()
        return FileConstants.rawExtensions.contains(nameExt)
    }
}

private struct InspectorColorInformation: View {
    let item: FileItem
    @State private var profile: String?
    @State private var space: String?

    var body: some View {
        Group {
            LabeledContent("ICCプロファイル", value: profile ?? "—")
            LabeledContent("色空間", value: space ?? "—")
        }
        .task(id: item.modificationDate) {
            profile = nil
            space = nil
            let information = await ExifReader.shared.readColorInformation(from: item.url)
            guard !Task.isCancelled else { return }
            profile = information.profile
            space = information.space
        }
    }
}

private struct PreviewCursorLabels: View {
    @ObservedObject var readout: PreviewCursorReadout

    var body: some View {
        if let p = readout.sample?.point {
            Text("Cursor: (\(Int(p.x)), \(Int(p.y)))")
        } else {
            Text("Cursor: -")
        }
        if let c = readout.sample?.rgb {
            Text("RGB: (\(c.r), \(c.g), \(c.b))")
        } else {
            Text("RGB: -")
        }
    }
}

struct RatingView: View {
    let rating: Int
    let onTap: (Int) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(1...5, id: \.self) { index in
                Image(systemName: index <= rating ? "star.fill" : "star")
                    .foregroundStyle(index <= rating ? .yellow : .gray)
                    .onTapGesture {
                        onTap(index == rating ? 0 : index)  // Toggle off if same
                    }
            }
        }
    }
}

struct ColorLabelPicker: View {
    let selection: String?
    let onTap: (String?) -> Void

    let colors = ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray"]

    var body: some View {
        HStack(spacing: 4) {
            // None
            Image(systemName: "circle.slash")
                .font(.system(size: 16))
                .foregroundColor(selection == nil ? .primary : .secondary)
                .onTapGesture {
                    Logger.shared.log("InspectorView: ColorLabelPicker cleared.")
                    onTap(nil)
                }

            ForEach(colors, id: \.self) { colorName in
                Circle()
                    .fill(colorFromString(colorName))
                    .frame(width: 16, height: 16)
                    .overlay(
                        Circle()
                            .stroke(Color.primary, lineWidth: selection == colorName ? 2 : 0)
                    )
                    .onTapGesture {
                        let newLabel = selection == colorName ? nil : colorName
                        Logger.shared.log(
                            "InspectorView: ColorLabelPicker tapped \(colorName). New label: \(newLabel ?? "nil")"
                        )
                        onTap(newLabel)
                    }
            }
        }
    }

    private func colorFromString(_ name: String) -> Color {
        switch name {
        case "Red": return .red
        case "Orange": return .orange
        case "Yellow": return .yellow
        case "Green": return .green
        case "Blue": return .blue
        case "Purple": return .purple
        case "Gray": return .gray
        default: return .clear
        }
    }
}

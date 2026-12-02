# SwiftViewer

SwiftViewer is a high-performance media viewer for macOS, designed for photographers and creative professionals. It offers fast browsing, advanced filtering, and efficient management of large image collections.

![Screenshot](screenshot.png)

## Features

### High-Performance Browsing
- **Folders Mode**: Browse your file system directly with real-time folder monitoring.
- **Catalog Mode**: Import folders into a database-backed catalog for persistent management.
- **Photos Library Mode**: Browse Apple Photos Libraries directly, including RAW files and sidecar assets.
- **Grid View**: Resizable thumbnails (50px-300px) with lazy loading for smooth scrolling.
- **Sidebar**: Tree-based navigation with drag & drop support for folders, catalogs, and libraries.

### Advanced Filtering
- **Text Search**: Filter by filename.
- **Star Rating**: Filter by rating (0-5 stars).
- **Color Labels**: Filter by 7 color labels (Red, Orange, Yellow, Green, Blue, Purple, Gray).
- **Favorites**: Show only favorited items.
- **Flag Status**: Filter by Pick/Reject/Unflagged status.
- **Metadata Filters** (Multi-selection support):
  - **Maker**: Camera manufacturer
  - **Camera Model**: Specific camera body
  - **Lens Model**: Lens used
  - **ISO**: ISO sensitivity values
  - **Date**: Capture date
  - **File Type**: Image/video formats
  - **Shutter Speed**: Exposure time
  - **Aperture**: F-number values
  - **Focal Length**: Lens focal length

### Image Viewing
- **Wide Format Support**: RAW (CR2, NEF, RAF, ARW, DNG, etc.), JPG, PNG, HEIC, TIFF, GIF, WEBP.
- **RAW Processing**: 
  - ExifTool integration for professional RAW metadata extraction.
  - Embedded preview extraction for fast thumbnails.
  - Correct orientation handling for all file types.
  - XMP rating takes priority over Exif composite tags.
- **Preview**: Large preview with zoom (scroll wheel/pinch gesture/double-click) and pan capabilities.
- **Zoom Persistence**: Zoom scale and center position are preserved when navigating between images.
- **Full Screen Preview**: Toggle immersive full screen mode with `F` key (supports arrow keys navigation).
- **Sub View**: `Option+F` to open a synchronized full screen preview on a secondary display.
- **Video Playback**: AVPlayer-based video playback with seek controls.
- **Cursor RGB**: Real-time RGB color value display at the cursor position.

### File Management
- **Drag & Drop**: Move or copy files within the app or to external applications (Finder, Mail, etc.).
- **Context Menu**: Quick access to:
  - Rating (0-5 stars)
  - Color Labels (7 colors)
  - Favorite toggle
  - Flag status (Pick/Reject)
  - "Move to Trash"
  - "Show in Finder"
  - "Add to Collection" / "Remove from Collection"
- **Collections**: Group images virtually within a catalog without moving files.
- **Smart Filtering**: Combine multiple filter criteria for precise file selection.

### Metadata Editing
- **Rating**: 0-5 stars editable in Inspector and context menu.
- **Color Labels**: 7 colors editable in Inspector and context menu.
- **Favorites**: Toggle in Inspector and context menu.
- **Flag Status**: Pick/Reject/None editable in Inspector and context menu.
- **Lens Metadata**: Lens make and lens model editable directly in the Inspector (catalog mode).

### Performance Optimizations
- **Dual-Layer Caching**:
  - **Memory Cache**: NSCache for instant access to recently viewed thumbnails.
  - **Disk Cache**: Persistent thumbnail storage for fast app launches.
- **Asynchronous Processing**: Swift Concurrency (async/await, Actor) for smooth UI.
- **Lazy Loading**: Thumbnails generated only for visible grid items.
- **File System Monitoring**: Real-time detection of file changes and unmounted volumes.

## Architecture

SwiftViewer follows a clean 3-layer architecture:

### Presentation Layer
- **ViewModels**: `MainViewModel`, `CatalogViewModel`, `AdvancedCopyViewModel`
- **Views**: 14 SwiftUI components (Grid, Detail, Inspector, Sidebar, Filter, SubPreview, etc.)
- **MVVM Pattern**: Reactive UI updates via `@Published` properties

### Domain Layer
- **Models**: `FileItem`, `FilterCriteria`, `ExifMetadata`
- **Services**: `FileSortService`, `ThumbnailGenerationService`
- **Business Logic**: Filtering, sorting, and validation rules

### Infrastructure & Data Layer
- **CoreData**: Persistent storage for catalogs, media items, EXIF data, collections
- **Image Processing**: `ExifReader`, `ThumbnailGenerator`, `RawImageLoader`, `EmbeddedPreviewExtractor`
- **Caching**: `ThumbnailCacheService`, `ImageCacheService`
- **File System**: `FileSystemService`, `FileSystemMonitor`, `FileOperationService`
- **Logging**: Centralized `Logger` service

## Requirements

- **macOS**: 13.0 (Ventura) or later.
- **Architecture**: Apple Silicon (M1/M2/M3) recommended.
- **ExifTool**: Required for RAW file metadata (install via Homebrew: `brew install exiftool`).

## Building the Project

This project uses Swift Package Manager.

### Build SwiftViewer (Main App)
```bash
./create_app.sh
```
This will create `SwiftViewer.app` in the project root.
To create a distributable zip file:
```bash
zip -r SwiftViewer.app.zip SwiftViewer.app
```

### Testing
To run the automated test suite:
```bash
./run_tests.sh
```

Test coverage includes:
- EXIF reading (RAW files, batch processing, orientation)
- Thumbnail generation and caching
- Repository operations
- Specification compliance
- Filter criteria and persistence
- Flag and favorite feature behavior
- Metadata filtering and editing
- Regression tests

## Development

- **Language**: Swift 5.9+
- **Frameworks**: SwiftUI, AppKit, Core Data, AVFoundation, MapKit, QuickLook, ImageIO
- **Architecture**: MVVM (Model-View-ViewModel)
- **Concurrency**: Swift Concurrency (async/await, Task, Actor, MainActor)
- **Package Structure**:
  - `SwiftViewerCore`: Core library (53 Swift files)
  - `SwiftViewer`: Executable target
  - `SwiftViewerTests`: Test suite (35 test files)

## License

MIT License. Copyright (c) 2025 uniuyuni.

## Keyboard Shortcuts

| Key | Action |
|-----|--------|
| `F` | Toggle Full Screen |
| `Option + F` | Toggle Sub View (Multi-Display) |
| `I` | Toggle Inspector |
| `Space` | Quick Look |
| `Command + R` | Refresh Current View |
| `Command + Shift + R` | Reveal in Finder |
| `Command + Shift + K` | Advanced Copy |
| `←` / `→` | Previous / Next file |
| `0`–`5` | Set Rating |
| `L` | Toggle Favorite |
| `A` | Set Pick Flag |
| `X` | Set Reject Flag |
| `U` | Unflag |
| `Esc` | Exit Full Screen |

## カタログのオフラインプレビュー

通常取り込みと Lightroom Classic 取り込みは、対象カタログの `Thumbnails/OfflinePreviews.sqlite` に macOS 標準 HEIC を1枚ずつ保存します。一覧用は同じ保存画像から縮小します。通常取り込みの長辺は設定画面の「Offline Preview Size」で選べます。

## Lightroom Classic カタログの取り込み

1. アプリのパッケージ内容にある `Contents/Resources/SwiftViewer.lrplugin` を取り出し、Lightroom Classic の「ファイル」→「プラグインマネージャー」で追加します。ソースから使う場合は `Lightroom/SwiftViewer.lrplugin` にあります。
2. 移行元のカタログを開き、「ライブラリ」→「プラグインエクストラ」→「SwiftViewer 用カタログを書き出す…」で JSON を保存します。
3. SwiftViewer で移行先カタログを選び、左ペインの「Lightroom Classic から取り込む…」から JSON を開きます。

対応する画像・動画は元ファイルのパスで登録します。評価、カラーラベル、フラグ、通常コレクションの所属を引き継ぎます。コレクションセットは名前に含めます。元画像がオフラインの場合も登録でき、絶対パスが一致する場所で利用できます。同一パスを再取り込みした場合は、SwiftViewer 側で編集した値を維持し、コレクションの所属を追加します。

オフライン画像も移行する場合は、最新版プラグインで JSON を書き出し、元の `.lrcat` と同じ場所に `<カタログ名> Previews.lrdata` がある状態で取り込んでください。オフライン画像は移行先カタログに長辺最大1024ピクセルの HEIC で保存されます。動画はパスとメタデータを引き継ぎます。

- 元画像を読み込める間は元画像を優先して表示します。利用できない場合は保存済みのオフライン画像を表示します。
- RAW のオフライン画像には、元 RAW の埋め込み画像と Lightroom プレビューのうち、長辺が大きい方を使います。同じ場合は元 RAW の埋め込み画像を使います。
- 中止した場合や未作成の画像がある場合は、同じ JSON を同じ移行先に指定すると、未保存の分から作成を再開できます。元画像が外部ドライブにある場合は接続しておくと、利用できるプレビューが増えます。

この移行方式は macOS 上のファイルパスに対応します。仮想コピー、スマートコレクション、現像履歴は移行対象外です。

### カタログ耐久・速度テスト

```bash
swift test --filter CatalogMixedDurabilityTests
SWIFTVIEWER_CATALOG_BENCHMARK_COUNT=100000 swift test --filter CatalogScaleTests.testCatalogImportBenchmark
```

速度テストは一時領域に小さな JPEG を生成し、取り込み、一覧更新、同一ファイルの再取り込みを計測します。

### RAW カタログとプレビューの負荷テスト

専用の一時フォルダにカメラの RAW サンプルを置いて、以下を順に実行します。試験はハードリンクで指定件数のパスを作り、登録、全件のプレビュー生成、フォルダ切り替えを計測します。同じ内容のサンプルを再利用するため、全画像が異なるストレージ負荷とは条件が異なります。

```bash
export SWIFTVIEWER_RAW_SCALE_SAMPLES=/path/to/temporary-raw-samples
export SWIFTVIEWER_RAW_SCALE_COUNT=100000
swift test --filter RawCatalogScaleTests.testImportOneHundredThousandRawPaths
swift test --filter RawCatalogScaleTests.testBuildAllRawPreviewsAndPrioritizeVisibleRequests
swift test --filter RawCatalogScaleTests.testRawFolderSwitchPublishesRowsWhileMetadataIsPending
```

試験用の SQLite とプレビューはサンプルフォルダ内の `scale-100000` に保存します。初回の計測には新しい一時フォルダを使用してください。

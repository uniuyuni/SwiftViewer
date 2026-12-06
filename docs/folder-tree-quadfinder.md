# フォルダツリーを QuadFinder 並みにする設計

- 状態：設計案（未実装・未レビュー）。2026-12-07、基準は SwiftViewer 2.107（`cc518b2`）と QuadFinder 1.11.0。
- 依頼：「フォルダツリーの表示を QuadFinder 並みに使いやすく、見た目も揃えたい。設計だけして」
- 解釈：QuadFinder には「フォルダだけのツリー」はない。使いやすさと見た目の手本は、(1) サイドバー（`PersistentFinderSidebarView`・`SidebarStore`・`SidebarMetrics`）と、(2) ペインのツリー表示（`NativeTreeOutlineView`・`TreeBrowserModel`）の二つ。SwiftViewer の「Locations」以下のフォルダツリーを、この二つを合わせた形に作り替える案として書く。

## 1. いまのフォルダツリー（事実）

対象：`Sidebar/SidebarView.swift`（`LocationsSection`・`CatalogFolderNodeView`・`CustomSidebarDisclosureStyle`）、`Sidebar/FolderNodeView.swift`。

| 項目 | いまの作り | 起きていること |
|---|---|---|
| 構造 | SwiftUI `List(.sidebar)` の中に `DisclosureGroup` を入れ子。ノードごとに `@State subNodes` | 深い階層ほどビューが重くなる。一覧の行が「最上位フォルダ 1 行」扱いのため、SwiftUI の `.contextMenu` が根のフォルダを拾う（`FolderMenuNSView` で回避中） |
| 子フォルダ読み込み | 開いたときに `getSubfolders(calculateCounts: true)` | 子フォルダごとに中身を列挙して枚数を数えるので、子が多いフォルダは開くまで遅い |
| 開閉の印 | 閉じ `chevron.right.square`、開き `chevron.down` | 開閉で形が変わり不揃い |
| 選択の色 | 行ごとに `accentColor` の背景を自前で塗る | カタログ表示中でも、開いているフォルダの文字だけ白になる（背景は塗らない）。`FolderNodeView.swift` の `foregroundStyle` が `appMode` を見ていない |
| キーボード | なし（↑↓←→ で移動・開閉できない） | |
| ドロップ | `FolderDropDelegate`。行の強調表示なし | 別スレッドで「枠」を追加中（後述） |
| 更新 | `fileSystemRefreshID` が変わると、開いている全ノードが読み直す | 外部でのフォルダ追加・削除は自動では反映されない |
| 根の並び | `getRootFolders()`＝マウント中の全ボリューム＋ピクチャ・デスクトップ・書類・ダウンロード | 並びの変更・追加・取り出しができない。履歴もない |
| 開いた状態の保存 | `expandedFolders`（パス文字列）を `UserDefaults` | これは引き継ぐ |
| 今のフォルダの表示 | 祖先を開くだけ（`checkExpansion`） | 見える位置までスクロールしない |

## 2. QuadFinder から持ってくるもの

| QuadFinder | 取り入れ方 |
|---|---|
| `SidebarMetrics`（行 24pt、文字 13pt、アイコン 16pt、間隔 6pt、左右 6pt） | サイドバー全体の寸法をこれに揃える |
| セクション「よく使う項目」「デバイス」「履歴」 | Locations をこの 3 つ＋「フォルダ」ツリーに分ける |
| `SidebarStore`（項目・幅・表示を JSON 1 個で保存、マウント通知でデバイス更新、取り出し） | `FolderSidebarStore` として同じ形で作る。幅は SwiftViewer の `SidebarSplitView` が持っているので持たない |
| `TreeBrowserModel`（展開集合・子の辞書・世代番号で古い読み込みを捨てる・60ms まとめて再読込） | `FolderTreeModel` の手本。ファイルは扱わずフォルダだけ |
| `NativeTreeOutlineView`（NSOutlineView、開閉印の 2 度押し無視、名前に当たったときだけ開く） | 開閉印とダブルクリックの当たり判定を移植 |
| `SidebarDropResolver`／`SidebarFavoriteDropPlacement`（行の中央＝フォルダへ転送、上下 1/4＝よく使う項目への挿入） | よく使う項目へのドロップ規則をそのまま使う |
| デバイス行の取り出しボタン、右クリック | 取り出しは追加。ディスク使用量は SwiftViewer にないので入れない |

QuadFinder はペインが 4 つあり「アクティブペインで開く」。SwiftViewer は表示先が一つなので、クリック＝`MainViewModel.openFolder` のまま。

## 3. 目標と範囲

目標

1. 見た目：行の高さ・文字・アイコン・開閉印・選択色を QuadFinder のサイドバーと揃える（Finder 標準のソースリストの見た目）。
2. 操作：キーボードで移動・開閉、右クリックは押した行、ドラッグ中の行の枠、ドラッグ中に置いたままのフォルダが自動で開く。
3. 速さ：大きいフォルダを開いても待たされない。外部での追加・削除が自動で反映される。
4. 場所：よく使う項目の追加・並べ替え・削除、デバイスの取り出し、最近開いたフォルダ。

範囲外

- カタログ・コレクション・Photos ライブラリの中身や動作（並べ方は変えるが機能は変えない）。
- AdvancedCopy の `SimpleFolderTreeView`（別スレッドで作業中。後で同じ部品に置き換えられるよう、部品は単独で使える形にする）。
- フォルダ以外（ファイル）をツリーに出すこと。

## 4. 画面

```
┌ サイドバー ───────────────────────┐
│ [見出し帯 28pt]        [下位を含む] │ ← 別スレッドの「下位フォルダを含める」をここに置ける
├────────────────────────────────┤
│ コレクション                        │ ← カタログ表示時のみ（今と同じ条件）
│ カタログ ▸ 名前 / フォルダのツリー     │
│ Photos ライブラリ                    │
│ よく使う項目                        │
│   🏠 ホーム                        │
│   🖼 ピクチャ                       │
│ デバイス                            │
│   💽 Macintosh HD                  │
│   💾 SD_CARD                   ⏏   │
│ 履歴（空なら出さない）                │
│ フォルダ                            │
│   ▾ 📁 Pictures              1,204 │
│      ▸ 📁 2026                  88 │
│      ▾ 📁 Trip                   0 │
│         📁 Day1                312 │
└────────────────────────────────┘
│ サムネイル作成の状況（今の thumbnailStatusView）│
```

- 「フォルダ」の根：既定はホーム。右クリック「ここをツリーの根にする」で変更、「根を元に戻す」で戻す。今の「全ボリューム＋4 フォルダを根にする」並びは、よく使う項目とデバイスに移るので、ツリーは一本にできる。
- デバイスやよく使う項目をクリックすると、そのフォルダを開き、ツリーでも祖先を開いて行を選び、見える位置までスクロールする（今のフォルダとツリーの選択を常に一致させる）。
- ツリーの根に入っていないフォルダ（例：外付けディスク）を開いたときは、そのボリュームを一時的に根として出す（よく使う項目と同じ扱いで、閉じれば消える）。案 B として決めたい点（§9）。
- 枚数：右寄せ・二次色・小さめの数字。表示中の行だけ裏で数え、結果を行に流し込む（行を開く処理は待たない）。設定で非表示にできる。

## 5. 作り

### 5.1 一つの NSOutlineView にする（推奨）

サイドバー全体を一つの `NSOutlineView`（`style = .sourceList`、グループ行＝各セクション見出し）にする。

- 理由：開閉・↑↓←→・入力した文字での移動・ドロップ先の枠・置いたままで開く（spring-loading）・右クリック行の特定が AppKit の標準で手に入る。今の `FolderMenuNSView` の回避策が要らなくなる。
- QuadFinder はよく使う項目だけ NSTableView を SwiftUI の `List` に高さ固定で埋め込んでいる。SwiftViewer のツリーは高さが開閉で変わるので、同じ埋め込みは高さの再計算とスクロールの二重化が起きやすい。だから全部を一つにする。
- `SidebarSplitView`（AppKit）の左側に入るのは今と同じく `NSHostingController` なので、`NSViewRepresentable` 一つで置き換えられる。周りの SwiftUI（シート・アラート・サムネイル状況）は残す。

### 5.2 部品

| 部品（新規） | 置き場所 | 役割 |
|---|---|---|
| `SidebarItem` | Core/Presentation | 行の種類：`section`、`collection`、`catalog`、`catalogFolder`、`photosLibrary`、`photosGroup`、`favorite`、`device`、`recent`、`folder`、`placeholder`（読み込み中） |
| `FolderTreeModel` | Core/Presentation/ViewModels | フォルダツリーのデータ。`expanded: Set<URL>`、`children: [URL: [FolderNode]]`、URL ごとの世代番号、`reveal(_ url:)`、`reload(changed:)` |
| `FolderNode`（class） | 同上 | NSOutlineView の item は同じオブジェクトである必要があるので参照型。URL をキーに `FolderTreeModel` が持ち回す |
| `FolderSidebarStore` | Core | よく使う項目・履歴・デバイス・ツリーの根。`UserDefaults` キー `SwiftViewer.FolderSidebar.v1` に JSON 1 個 |
| `SidebarOutlineView`（NSViewRepresentable）＋ Coordinator | Views/Sidebar | data source／delegate、メニュー、ドラッグ元・ドロップ先 |
| `FolderTreeWatcher` | Infrastructure/FileSystem | FSEvents（`FSEventStreamCreate`）で、開いているフォルダとその親だけを見て変更を `FolderTreeModel.reload(changed:)` に送る |

`MainViewModel` に足すのは、`FolderTreeModel` と `FolderSidebarStore` を持つことと、`openFolder` の最後で `folderTree.reveal(folder.url)` と `sidebarStore.recordRecent` を呼ぶことだけ。`expandedFolders` は `FolderTreeModel` に移し、最初の起動で古いキー `expandedFolders` を読み込む。

### 5.3 子フォルダの読み込み

- 開いたら `FileSystemService.getSubfolders(at:calculateCounts: false)` を裏で実行（今の `true` をやめる）。結果が来るまでは「読み込み中」の子行を 1 つ出す。
- 世代番号：開く→閉じる→開くの間に古い結果が来たら捨てる（`TreeBrowserModel.load` と同じ）。閉じたら、その URL の読み込みを取り消す。
- 子があるかどうか（開閉印を出すか）：子を読むまでは「ありそう」として印を出し、読んで空なら印を消す。Finder と同じ。先読みで全子フォルダを数える処理はしない。
- 再読込：FSEvents の変更を 60ms まとめ、開いているフォルダのうち変わったものだけ読み直す。差分で `insertItems`／`removeItems` を呼び、選択とスクロール位置を保つ。`fileSystemRefreshID` は今の呼び出し元（作成・名前変更・ゴミ箱など）のために残し、受け取ったら開いている全フォルダを読み直す（今と同じ挙動の安全網）。
- 枚数：見えている行（`rows(in: visibleRect)`）だけ、優先度 `.utility` で `getFileCount` を呼ぶ。結果はキャッシュし、FSEvents でそのフォルダが変わったら捨てる。

### 5.4 見た目（QuadFinder と揃える値）

| 値 | 採用 | 出どころ |
|---|---|---|
| 行の高さ | 24pt | `SidebarMetrics.rowHeight` |
| 文字 | システム 13pt。見出しは標準のグループ行 | `SidebarMetrics.fontSize` |
| アイコン | 16pt。よく使う項目・デバイス・履歴は SF Symbols（色はアクセント）、フォルダは `folder` の SF Symbol（アクセント） | `PersistentFinderSidebarView.sidebarLabel` |
| 字下げ | NSOutlineView 標準（`indentationPerLevel = 14`） | `NativeTreeOutlineView` の `depth * 14` |
| 開閉印 | NSOutlineView 標準の三角（`chevron.right`／`chevron.down` と同じ形）。2 度押しは無視 | `NativeTreeOutlineView.toggleRow` |
| 選択 | ソースリスト標準の選択色（ウインドウが前面でないときは灰色） | AppKit 標準 |
| ドロップ先 | 標準のドロップ枠（角丸の枠）。行のどこでもそのフォルダが対象 | `setDropItem(_:dropChildIndex: NSOutlineViewDropOnItemIndex)` |
| 取り出し | 右端に `eject.fill`、取り出し中は小さいくるくる | `deviceRow` |

既存の `CustomSidebarDisclosureStyle` と、行ごとの `accentColor` 背景は消す（§1 の文字色の不具合もこれで消える）。

### 5.5 操作

| 操作 | 動き |
|---|---|
| クリック | そのフォルダを開く（今と同じ）。開閉印のクリックは開閉だけ |
| ダブルクリック | 開閉。開閉印の上では何もしない（2 度押し防止） |
| ↑↓ | 選択を移動。止まって 150ms たったら開く（通過するフォルダは読み込まない。`openFolder` は前の読み込みを取り消すので、止めておけば無駄が出ない） |
| →／← | 開く／閉じる（閉じた行で ← は親へ）。⌥ 付きで下位もまとめて |
| 文字入力 | その名前の行へ移動（標準） |
| ⌘↑ | 今のフォルダの親を開く |
| 右クリック | 押した行のメニュー：新規フォルダ…、名前を変更…、ゴミ箱に入れる、Finder で表示、よく使う項目に追加／から削除、ここをツリーの根にする。デバイスなら取り出す |
| ドラッグ（行から） | フォルダを移動・コピー（今の `DragState` 経由のまま） |
| ドロップ（画像・フォルダ） | 枠の出ている行のフォルダへ。同じボリュームは移動、⌥ でコピー、別ボリュームはコピー、⌘ で移動（今の `FolderDropDelegate` の規則を `validateDrop` に移す）。枠が出ない位置で離したら何もしない |
| ドラッグ中に止める | 閉じたフォルダが開く（spring-loading） |
| よく使う項目の行の上下 1/4 にフォルダを落とす | その位置に追加。項目同士はドラッグで並べ替え（`SidebarFavoriteDropPlacement` と同じ） |

## 6. 別スレッドの変更との関係

- ドロップの枠（「フォルダ上にあるときは枠を表示、枠がないときは何もしない」）：今の SwiftUI ツリーに先に入る想定。この設計では NSOutlineView 標準のドロップ枠に置き換わる。守る約束は同じ：(a) 枠はフォルダ行の上だけ、(b) 枠が出ていない位置でのドロップは `false` を返して何もしない、(c) 自分自身・自分の子・今の親への移動は枠を出さない。別スレッドのテストがあれば、それを新しい `validateDrop` に通す。
- 「下位フォルダの内容を含める」：別スレッドがサイドバーの上（Sidebar ボタンの左）か下の帯に置く。この設計ではサイドバー上端に 28pt の見出し帯を設け、そこに置ける。設定値（名前は別スレッドの決定に従う）とトグルの動きは変えない。下に置いた場合も、サムネイル状況の帯の上に並べるだけで済む。
- AdvancedCopy の `SimpleFolderTreeView`：`FolderTreeModel` は `MainViewModel` に依存しない形で作るので、後で AdvancedCopy のツリーも同じ部品にできる（この設計の範囲外）。

## 7. 段階

1 回で入れると戻りが大きいので 3 段に分ける。各段でバージョンのマイナーを 1 上げる（AGENTS.md）。

1. **フォルダツリーだけ置き換え**：「Locations」セクションを、NSOutlineView のフォルダツリー（今と同じ根）に置き換える。上のセクションは SwiftUI のまま。高さは QuadFinder のよく使う項目と同じく行数×24pt で `List` に埋め込む。`FolderTreeModel`、読み込み、キーボード、右クリック、ドロップ、選択の同期、見た目の値。ここで体感の大半が変わる。
2. **場所のセクション**：`FolderSidebarStore`、よく使う項目・デバイス（取り出し）・履歴、ツリーの根の変更、FSEvents での自動反映、枚数の遅延表示。
3. **サイドバーを一つの NSOutlineView に**：コレクション・カタログ（カタログのフォルダツリーも `FolderTreeModel` 相当で表示）・Photos を移し、SwiftUI の `List` を消す。1 段目の埋め込みはここで消える。

1 段目で埋め込みが不安定なら（開閉の高さ変化でちらつく等）、1 段目と 3 段目をまとめて行う。

## 8. 確認方法

単体テスト（`Tests/SwiftViewerTests`）

- `FolderTreeModel`：開く→閉じる→開くで古い結果を捨てる、`reveal` が祖先をすべて開く、差分更新で選択が残る、`expandedFolders` の旧キーを読み込む。
- ドロップの判定：自分自身・子・親への拒否、同じ／別ボリュームと ⌥／⌘ の組み合わせ（今の `FolderDropDelegate` の規則と同じ結果になること）。
- よく使う項目の挿入位置（上下 1/4、中央は転送）。
- `FolderSidebarStore` の保存と読み込み、マウント・アンマウントでのデバイス更新。

計測（2.105 の ThumbPrioBench と同じやり方）

- 子フォルダ 2,000 個のフォルダを開いてから子の行が出るまで（今：枚数を数え終わるまで出ない → 目標 100ms 以内）。
- ↑↓ を押し続けたときに `openFolder` が呼ばれる回数（止まったときの 1 回だけ）。

手動

- 見た目を QuadFinder と並べたスクリーンショットで比べる（行の高さ・字・アイコン・選択色・ドロップ枠）。
- 外付けディスクの取り出し、Finder でフォルダを作る・消す → 自動反映。

## 9. 決めてほしいこと

1. **サイドバーを最終的に一つの NSOutlineView にするか（推奨：する、§7 の 3 段目）**。しない場合は 1・2 段目で止め、上のセクションは SwiftUI のまま残す。
2. **ツリーの根（推奨：ホーム 1 本＋右クリックで変更）**。今のように「全ボリューム＋4 フォルダ」を根に並べ続ける案もある。その場合、デバイスとよく使う項目がツリーの根と重複する。
3. **枚数の表示（推奨：右寄せで遅延表示、設定で消せる）**。QuadFinder には枚数表示はない。
4. **↑↓ で選んだフォルダを自動で開くか（推奨：150ms 止まったら開く）**。Finder のサイドバーは開かない。開かない場合は Return で開く。

## 10. 未確認・前提

- QuadFinder の画面は実機で見ておらず、コード上の値から書いている。
- NSOutlineView のソースリストで 24pt 行にしたときの見え方（macOS のバージョン差）は未確認。1 段目で確認する。
- FSEvents はサンドボックスなしの現状で動く前提（SwiftViewer はサンドボックスなし）。
- このドキュメントは EGM レビュー（`/egm:egm-review`）をまだ通していない。

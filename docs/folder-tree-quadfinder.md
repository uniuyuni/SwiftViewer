# フォルダツリーを QuadFinder 並みにする設計（第 2 版）

- 状態：設計案（未実装）。第 1 版を EGM レビューにかけ、指摘を反映した版（§11 に採否）。
- 基準：SwiftViewer 2.108（`main` の `ce35e15`）、QuadFinder 1.11.0。
- 依頼：「フォルダツリーの表示を QuadFinder 並みに使いやすく、見た目も揃えたい。設計だけして」
- 解釈：QuadFinder に「フォルダだけのツリー」はない。見た目の手本はサイドバー（`SidebarMetrics`・`PersistentFinderSidebarView`）、操作の手本はサイドバーとペインのツリー表示（`NativeTreeOutlineView`）。この設計の範囲は、サイドバーの「Locations」にあるフォルダツリーだけ。よく使う項目・デバイス・履歴の追加は別の依頼にする（§10）。

## 1. いまのフォルダツリー（2.108 の事実）

対象：`Sidebar/FolderNodeView.swift`、`Sidebar/SidebarView.swift`（`LocationsSection`、`CustomSidebarDisclosureStyle`）。

| 項目 | いまの作り | 困っていること |
|---|---|---|
| 構造 | SwiftUI `List(.sidebar)` の中に `DisclosureGroup` を入れ子。ノードごとに `@State subNodes` | 深い階層ほど重い。SwiftUI の `.contextMenu` が根の行を拾うので、`FolderMenuNSView` で回避している |
| 子フォルダの読み込み | 開いたときに `getSubfolders(calculateCounts: true)` | 子フォルダ一つひとつの中身を数え終わるまで子の行が出ない。子が多いと遅い |
| 開閉の印 | 閉じ `chevron.right.square`、開き `chevron.down` | 開閉で形が変わる |
| 寸法 | 行の上下に 4pt、文字は標準 | QuadFinder（行 24pt・文字 13pt・アイコン 16pt）と揃っていない |
| 今のフォルダの表示 | 祖先を開くだけ（`checkExpansion`） | 見える位置までスクロールしない |
| ドロップ | `FolderDropDelegate`。2.108 でフォルダ上の枠（`DropTargetFrame`）と、自分自身・子・親への拒否が入った | 枠の判定（`proposedOperation`）と実行（`performDrop`）でコピー／移動の決め方が違う。Finder から同じボリュームへ落とすと、カーソルはコピーなのに移動になる。テストはない |
| 変更の反映 | `FileSystemMonitor` が今のフォルダだけを見て、一覧を読み直す（メタデータ書き込み中と移動中は止める）。ツリーは `fileSystemRefreshID` が変わると、開いている全ノードが読み直す | 今のフォルダの子フォルダが増減しても、ツリーは `fileSystemRefreshID` が変わるまで反映されない |
| 根の並び | `getRootFolders()`＝マウント中の全ボリューム＋ピクチャ・デスクトップ・書類・ダウンロード。同じフォルダが 2 か所に出る（`/` の下と `~/Pictures`）。区別は `nodePath`（`root:…`） | 並びはこのまま残す |
| 開いた状態の保存 | `expandedFolders`（パス文字列）を `UserDefaults` | 引き継ぐ |

## 2. 守る今の機能（後退させない一覧）

- クリックでそのフォルダを開く（`MainViewModel.openFolder`）。
- 右クリック：Rename、New Folder...、Move to Trash（いまの `NSAlert` の確認つき）。
- 行からのドラッグ：`DragState.shared.startDrag(url:)` と `NSURL` の書き出し（カタログへの取り込みのドロップがこれに依存）。
- 行へのドロップ：枠の表示、自分自身・子・親の拒否、枠が出ていない位置では何もしない、複数選択していればまとめて、移動・コピーの確認（`requestMoveFiles`／`requestCopyFiles`）。
- Locations 見出しの更新ボタン（`loadRootFolders`）、`fileSystemRefreshID` での読み直し。
- 開いた状態の保存と復元（`expandedFolders`）、今のフォルダの祖先を開く。
- ウインドウ全体の矢印キー（`MainWindow.handleArrowKey`）は、どこにフォーカスがあってもグリッドを動かす。ツリーはこれを奪わない（§5.4）。
- `CustomSidebarDisclosureStyle` はカタログ・Photos・`SimpleFolderTreeView` も使うので消さない。フォルダツリーで使うのをやめるだけ。

## 3. 目標

1. 見た目：行の高さ・文字・アイコン・開閉印を QuadFinder のサイドバーと揃える。
2. 速さ：子フォルダの多いフォルダでも、開いたらすぐ子の行が出る。
3. 今のフォルダが、ツリー上で常に選ばれて見える位置にある。
4. 今のフォルダの子フォルダの増減が、ツリーにすぐ出る。

## 4. 段階

0 段目で体感の多くが変わるので、0 段目を先に出して、1 段目に進むかはその後で決める。各段でマイナーバージョンを 1 上げる。

### 0 段目：今の SwiftUI のまま直す（小さい変更）

- 子フォルダは `getSubfolders(calculateCounts: false)` で読み、すぐ行を出す。枚数は後から（§5.3）。
- 開閉印を `chevron.right`／`chevron.down` にそろえる（フォルダツリーだけ。共用の `CustomSidebarDisclosureStyle` は変えず、フォルダツリー用の書き方を別に持つ）。
- 行を 24pt、文字 13pt、アイコン 16pt（`SidebarMetrics` の値）にする。
- 今のフォルダの行を `ScrollViewReader` で見える位置へスクロールする。
- ドロップのコピー／移動の決め方を一つの純関数（`FolderDropOperation.resolve`）にまとめ、枠の判定と実行の両方から使う（§5.5）。この関数にテストをつける。

- 「下位フォルダの内容を含める」をメインウインドウに新しく足す（§5.8）。

完了の条件：子フォルダ 2,000 個のフォルダを開いて子の行が出るまで 100ms 以内（今は枚数を数え終わるまで出ない）。§2 の一覧がすべて動く。「下位フォルダの内容を含める」が切っているときの一覧は今と同じ。

### 1 段目：フォルダツリーを NSOutlineView にする

- サイドバーを縦に二つに分ける。上は今の SwiftUI `List`（コレクション・カタログ・Photos）、下はフォルダツリー専用の `NSScrollView`＋`NSOutlineView`。Locations はもともと一番下のセクションなので、並びは変わらない。境目は `NSSplitView`（縦並び）で、高さを保存する。
  - `List` に高さ固定で埋め込む方法は採らない。開閉で高さが変わるたびに作り直しになり、スクロールも二重になる（QuadFinder が埋め込んでいるのは高さが変わらない「よく使う項目」だけ）。
  - 上の `List(selection:)` の選択と下のツリーの選択は別に持つ。上で選択が外れたときに `closeFolder()` が呼ばれる今の結びつき（`SidebarView` の `selectionBinding`）を、フォルダツリー側の操作で起こさないようにする。
- 根の並びは今と同じ（ボリューム＋4 フォルダ）。
- 得られるもの：右クリックが押した行に届く（`FolderMenuNSView` が不要）、標準のドロップ枠、ドラッグ中に止めると開く（spring-loading）、行の再利用で深い階層も軽い。

完了の条件：§2 の一覧がすべて動く。0 段目の計測値を保つ。上のセクションの操作が変わらない。

## 5. 作り（1 段目）

### 5.1 データ

| 部品（新規） | 役割 |
|---|---|
| `FolderTreeModel`（`@MainActor`、`ObservableObject` ではなく、変更を Coordinator に直接知らせる） | 根の一覧、開いているノード、子の一覧、読み込み中の印、世代番号 |
| `FolderNode`（class） | `NSOutlineView` の item。同じノードは同じオブジェクトである必要があるので参照型。識別は「根の番号＋パス」（同じフォルダが 2 か所に出るため） |
| `FolderTreeOutlineView`（`NSViewRepresentable`）＋ Coordinator | data source／delegate、メニュー、ドラッグ元、ドロップ先 |

- 表示は NSOutlineView の標準の階層（`isItemExpandable` が子の有無を返す）を使う。QuadFinder のペインのツリーは平らな行と自前の開閉ボタン（18pt）で、手本にするのは「開閉ボタンの 2 度押しを無視する」「世代番号で古い読み込みを捨てる」の二点だけ。
- `updateNSView` では `reloadData` しない。`FolderTreeModel` の変更通知を Coordinator が受け、変わったノードだけ `reloadItem(_:reloadChildren:)` する。選択とスクロール位置はそのまま残る。

### 5.2 `MainViewModel` の変更

- `folderTree: FolderTreeModel` を持つ。根は `loadRootFolders()` の結果をそのまま渡す。
- `openFolder` の最後で `folderTree.reveal(folder.url)` を呼ぶ。`reveal` は、そのパスを含む根のうち一番深い（パスが長い）根の下で祖先を開き、行を選んでスクロールする（`~/Pictures/x` は `/` ではなく `~/Pictures` の下に出す）。どの根にも入らないパスでは何もしない。
- 起動時に最後のフォルダを開いたときも同じ経路なので、`reveal` が呼ばれる。
- カタログ・Photos・コレクションを選んだときはツリーの選択を外す（今の `appMode == .folders` のときだけ強調する動きと同じ）。
- `expandedFolders`：今と同じキー・同じ形式（パス文字列）で `FolderTreeModel` が読み書きする。移行は要らない。

### 5.3 読み込みと枚数

- 開いたら裏で `getSubfolders(calculateCounts: false)`。結果が来るまでは「読み込み中」の子行を 1 つ出す。開く→閉じる→開くの間に古い結果が来たら世代番号で捨てる。閉じたらその読み込みを取り消す。
- 子があるかどうかは、読むまでは「ある」として開閉印を出し、読んで空なら消す（Finder と同じ）。
- 枚数：表示中の行だけ、優先度 `.utility` で `getFileCount` を呼んで右寄せ・二次色で出す。結果はパスごとにキャッシュし、そのフォルダが読み直されたら捨てる。0 段目から入れる（枚数が一時的に消える段を作らない）。

### 5.4 キーボード

- ツリーはクリックでフォーカスを取らない（`refusesFirstResponder = true`）。矢印キーは今までどおりウインドウ全体でグリッドを動かす。
- ツリーをキーボードで動かす操作は、この設計では入れない。入れる場合は、明示的にフォーカスを移す操作（キー割り当て）とセットで別に決める。

### 5.5 ドロップ

- 判定と実行は `FolderDropOperation.resolve(sourceVolume:targetVolume:modifiers:) -> .copy / .move` 一つで決める（0 段目で作ったもの）。
- 規則（Finder と同じ）：同じボリュームは移動、別ボリュームはコピー。⌥ でコピー、⌘ で移動。ボリュームが分からない外部からのドラッグはコピー。今の `performDrop` の結果を正とし、カーソルの表示をこれに合わせる。
- 1 段目では `validateDrop` で `setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)` を指定し、標準の枠を出す。自分自身・子・親は `[]` を返して枠を出さない。枠が出ていない位置で離したら何もしない。2.108 の `DropTargetFrame` の約束と同じ。

### 5.6 変更の反映

- 新しい FSEvents の監視は作らない。今の `FileSystemMonitor` の通知（メタデータ書き込み中と移動中は止まる）で一覧を読み直すときに、ツリーの今のフォルダのノードだけ `FolderTreeModel.reload(url)` する。
- `fileSystemRefreshID` の全部読み直しは、今の呼び出し元（作成・名前変更・ゴミ箱など）のために残す。

### 5.7 見た目

| 値 | 採用 |
|---|---|
| 行の高さ | 24pt（`SidebarMetrics.rowHeight`） |
| 文字 | システム 13pt（`SidebarMetrics.fontSize`） |
| アイコン | SF Symbol `folder`、16pt、アクセント色（`PersistentFinderSidebarView.sidebarLabel` と同じ） |
| 字下げ | 1 段 14pt |
| 開閉印 | 標準の三角 |
| 選択 | 標準の選択色 |
| ドロップ | 標準のドロップ枠 |

### 5.8 下位フォルダの内容を含める（0 段目）

ユーザーが確認した要件：メインウインドウで、開いたフォルダの下位フォルダにある画像もまとめて一覧に出すオプション。置き場所はフォルダツリーのペインの最上部右寄り（Sidebar アイコンのすぐ左）。無理なら、ペインの一番下に最低限の高さのオプション領域を作る。AdvancedCopy の同名トグルの移動は別の作業で扱う。

- 設定：`@AppStorage("includeSubfolders")`（既定は切）。`MainViewModel.includeSubfolders` で読み、変わったら今のフォルダを読み直す（`openFolder(currentFolder)` と同じ経路）。
- 一覧：`loadFiles(in:)` で `getFiles(in:recursive: includeSubfolders, fetchMetadata: false)` を呼ぶ。今の再帰の分岐は作成日・変更日・サイズのキーを先読みしていないので、非再帰と同じキー（`creationDateKey`・`contentModificationDateKey`・`fileSizeKey`）を加える。これをしないと日付順の並べ替えが遅く、値も欠ける。
- 取り消し：フォルダを替えたら前の走査を止める（今の `loadingTask` の取り消しと `Task.isCancelled` の確認で足りる）。全部を走査し終えてから一覧に出す（今と同じ）。件数が多くて最初の表示が遅いと分かったら、分けて流し込む案を別に決める。
- 変更の反映：`FileSystemMonitor` は今のフォルダ 1 つしか見ていないので、切っているときと同じく下位フォルダの変更は自動では出ない。手動の更新で反映する。下位まで見る監視は入れない（必要なら FSEvents で別に決める）。
- 置き場所：第 1 案は、ツールバーの `.navigation` の Sidebar ボタンのすぐ左に、切り替えボタン（アイコン `square.stack.3d.down.right`、ヘルプ「下位フォルダの内容を含める」）を置く。サイドバーを隠しているときは無効にする。実機でペインの上端右に来ない（ウインドウ幅やツールバーの並びで位置が崩れる）なら、第 2 案として、サイドバーの一番下、サムネイル作成状況の帯の上に高さ 22pt のチェックボックス 1 つの帯を置く。どちらにしたかは実装時のスクリーンショットで確かめて決める。
- 1 段目の縦分割をしても、第 2 案の帯はフォルダツリーの下端にそのまま残る。
- 範囲外：カタログ・コレクション・Photos 表示には効かせない（フォルダ表示のときだけ）。

## 6. 端のケース

- 読めないフォルダ（権限なし）：子は空として印を消す。エラーは今と同じくログだけ。
- 開いているフォルダが消えた・名前が変わった：親を読み直し、選択は外す。今のフォルダだった場合の一覧側の動きは変えない。
- ボリュームの取り外し：更新ボタンと今の `loadRootFolders` の経路のまま（自動の取り外し検知は入れない）。
- シンボリックリンク：今の `getSubfolders` と同じ扱い（追わない）。

## 7. 別の作業との関係

- ドロップの枠（2.108 で入った）：0 段目で判定を純関数にまとめ、1 段目で標準の枠に置き換える。約束は §5.5 のとおり変えない。
- 「下位フォルダの内容を含める」：メインウインドウの新しいオプションはこの設計の 0 段目に入れた（§5.8）。AdvancedCopy のトグルの移動は別の作業。
- AdvancedCopy の `SimpleFolderTreeView`：範囲外。`FolderTreeModel` は `MainViewModel` に依存しない形にして、後で使えるようにしておく。

## 8. 確認方法

テストの進め方（2026-12-07 改定の CLAUDE.md「Testing」に従う）

- 前提：SwiftViewer にはまだ pixi のタスク `test-fast`・`test-full` がない（今は `run_tests.sh` で全件）。0 段目の実装より先に、この二つを定義する（別の作業で入るならそれを使う）。`test-fast` は変えたコードにかかるテストだけ（`swift test --filter`）、`test-full` は今の全件。
- 作業中は、変えたコードを覆うテストだけ回す。同じコードのまま同じテストを回し直さない。
- `test-full` は、各段の区切り（コミット前、バージョンを上げる前）に 1 回だけ。
- 遅くて結果が決まっているテスト（計測など）は、入力と対象コードのハッシュで結果をキャッシュして使い回す。対象コードが変わったら使い回さない。5 分を超えるテストは理由を書き、`test-fast` から外す。
- 報告には、回した段（fast／full）、かかった時間、キャッシュを使った件数を書く。

新しく足すテスト（既存の網羅を確かめた結果。一つの動きに一つ、重ねない）

- 既存：矢印キーの扱いは `RangeSelectionTests`（`testArrowKeysWithModifiersAndCurrentBorder` ほか）が覆っている。ドロップ、`expandedFolders`、子フォルダの読み込みのテストはない。
- `FolderDropOperation.resolve`：同じ／別ボリューム × 修飾キーなし／⌥／⌘ × 外部ドラッグ、自分自身・子・親の拒否。ファイルを作らない純関数のテストにする（小さい入力）。
- `FolderTreeModel`：開く→閉じる→開くで古い結果を捨てる、`reveal` が一番深い根の下で祖先を開く、どの根にも入らないパスで何もしない、`expandedFolders` の読み書き。一時フォルダに数個のフォルダを作るだけにする。
- 下位フォルダを含める：一時フォルダに 2 階層・数枚の画像を置き、切ると直下だけ、入れると下位も含めて出ること、再帰でも日付とサイズが入ること。
- 矢印キー（1 段目のみ）：ツリーをクリックした後も `handleArrowKey` がグリッドを動かす。既存の `RangeSelectionTests` に 1 件足す形にし、別のテストを作らない。

計測

- 子フォルダ 2,000 個のフォルダを開いてから子の行が出るまで（0 段目の前と後）。2,000 個のフォルダを作る計測は通常のテストに入れず、`test-fast`・`test-full` の外で区切りごとに 1 回だけ回す（結果は上のキャッシュの規則に従う）。

手動

- QuadFinder と並べたスクリーンショット（行の高さ・字・アイコン・選択・ドロップ枠）。
- §2 の一覧を一つずつ。

## 9. 決めてほしいこと

1. **0 段目の後に 1 段目（NSOutlineView 化）へ進むか**（推奨：0 段目を試してから決める）。
2. **枚数を出すか**（推奨：出す。表示中の行だけ後から数える）。QuadFinder には枚数はない。
3. **ドロップの正の動き**（推奨：Finder と同じ。同じボリュームは移動、別はコピー、⌥ コピー、⌘ 移動。カーソルを実行に合わせる）。

## 10. 範囲外にしたもの（別の依頼にする）

- よく使う項目（追加・並べ替え・削除）、デバイスの取り出し、履歴。QuadFinder の `SidebarStore` と `SidebarDropResolver` が手本になる。
- サイドバー全体を一つの NSOutlineView にすること。
- ツリーの根をホーム 1 本にすること（今の並びが消えるので後退になる）。
- ツリーのキーボード操作、FSEvents でのツリー全体の監視。

## 11. EGM レビューの採否

レビュー：Blocker 5、Major 14、Nit 8（報告書 `folder-tree-egm-review.md`）。

採用

- 矢印キーがツリーに届かない → ツリーはフォーカスを取らない（§5.4）。キーボード操作は範囲外へ。
- `List` への高さ固定の埋め込み → 縦分割にした（§4 の 1 段目）。
- 同じフォルダが 2 か所に出る → 「根の番号＋パス」で識別し、`reveal` は一番深い根を選ぶ（§5.1、§5.2）。
- 基準が古い → 2.108 に合わせて §1・§7 を書き直した。ドロップのテストは新しく書く。
- 「外部の変更が反映されない」は不正確 → §1 を直し、新しい監視はやめて今の経路を使う（§5.6）。
- 範囲が依頼より大きい → よく使う項目・デバイス・履歴・全体の統合・根の変更を §10 へ。
- 最小で効く段がない → 0 段目を追加。
- 1 段目で枚数が消える → 枚数は 0 段目から（§5.3）。
- ドロップ規則が 2 通り → 純関数にまとめ、正の動きを §9-3 で決める。
- QuadFinder の読み違い → 標準の階層を使い、手本は 2 点だけと明記（§5.1）。
- `updateNSView` での再読込 → 変わったノードだけ読み直す（§5.1）。
- 守る機能の一覧がない → §2 を追加。
- `CustomSidebarDisclosureStyle` の削除 → 消さない（§2）。
- `MainViewModel` の変更と移行 → §5.2。
- 選択の同期とモード → §5.2。
- 端のケース・完了の条件 → §4・§6。
- 選択色の不具合（Nit）→ カタログに入る経路で `currentFolder` が空になるので起きないと判断し、§1 から消した。
- 28pt の見出し帯（Nit）→ 別の作業の領分なので決めない（§7）。

採らなかったもの

- 1 回の走査で子と枚数をまとめて取る案：子の行を出すのが遅くなるので、表示中の行だけ後から数える方式にした。
- 枚数を出さない案：写真の整理では枚数が役に立つので §9-2 で推奨は「出す」。
- よく使う項目の各行をツリーの根にする案：範囲外（§10）にしたので、そちらの依頼で検討する。
- 矢印キーの `isARepeat` を使う案：キーボード操作を範囲外にしたので不要。

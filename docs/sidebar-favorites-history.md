# サイドバーによく使う項目・履歴を足し、大項目を開閉・サイズ変更できるようにする設計（第 1 版）

- 状態：承認済み（2026-12-08、§11 はすべて推奨どおりとユーザーが決定）。2.121 で実装（§13 に設計との差）。
- 基準：SwiftViewer 2.120（ブランチ `claude/project-thread-x2lk5i`）、QuadFinder の `SidebarStore`（`Sources/QuadFinder/FinderInteractionModels.swift`）。
- 依頼（ユーザー、2026-12-08）：「よく使う項目はコレクションなどの下、今のフォルダツリーの上。履歴は一番下。全ての大項目を閉じたり開いたりできる UI に。サイズの変更ももちろんできるように」。
- 前提：[folder-tree-quadfinder.md](folder-tree-quadfinder.md) §10 で「別の依頼」にした 2 段目のうち、よく使う項目と履歴。デバイス（取り出し）は今回も範囲外。

## 1. いまのサイドバー（2.120 の事実）

| 位置 | 中身 | 部品 |
|---|---|---|
| 上 | Collections（カタログ表示のときだけ）・Catalogs・Photos | SwiftUI の `List(.sidebar)`、`Section` |
| 下 | Locations（見出し＋更新ボタン）とフォルダツリー | `FolderTreePane`（`NSOutlineView`） |
| 境目 | 上下 2 つの分割。下の高さを `UserDefaults` の `SidebarFolderTreeHeight` に保存 | `SidebarVerticalSplit`（`NSSplitView`） |
| 最下段 | サムネイル作成状況の帯（作成中・未作成があるときだけ） | `thumbnailStatusView` |

- 開閉：上の `Section` は開閉できない。Locations も開閉できない。
- 履歴・よく使う項目は無い。

## 2. 目標の並び

上から：

1. **Collections・Catalogs・Photos**（今の `List`。それぞれの見出しで開閉）
2. **Favorites**（よく使う項目、新規）
3. **Locations**（今のフォルダツリー）
4. **History**（履歴、新規）
5. サムネイル作成状況の帯（今のまま、最下段）

- 2〜4 はそれぞれ独立した枠（ペイン）で、見出し（高さ 24pt、Locations と同じ）を持つ。
- 1 の中の 3 つの見出しも開閉する。1 は一つの枠のまま（3 つを別の枠に分けると、カタログ表示とフォルダ表示で Collections が出たり消えたりして、高さの保存が複雑になるため）。

## 3. 開閉

- 見出しの左に開閉の三角（▸／▾）。見出しのどこを押しても開閉する（Finder・QuadFinder と同じ）。
- 1 の中（Collections・Catalogs・Photos）：SwiftUI の `Section(isExpanded:)`（macOS 14 以降）で開閉。開閉の状態は `UserDefaults` に保存。
- 2〜4（枠）：閉じると見出しだけの高さになり、空いた高さは開いている枠に配る。全部閉じたら空きは一番上の枠（1）が受ける。
- 開閉の状態は枠ごとに `UserDefaults` に保存し、次の起動で戻す。

## 4. サイズ変更

- 枠の境目をドラッグして高さを変える。今の 2 分割の `SidebarVerticalSplit` を、N 個の枠と開閉を扱える形に広げる（`NSSplitView` の境目を 3 本に）。
- 閉じている枠の上下の境目は動かせない（閉じた枠は見出しの高さに固定）。
- 開いている枠の最小の高さは、見出し＋2 行（24 + 48 = 72pt）。1 は今と同じ 120pt。
- 高さは枠ごとに保存する（キー `SidebarPaneHeight.<名前>`）。今の `SidebarFolderTreeHeight` は Locations の高さとして読み、移行する。
- 初めて開くときの高さ：Favorites 120pt、Locations は今の保存値（無ければ残りの半分）、History 120pt。ウインドウが低くて足りないときは、下の枠から最小の高さまで縮める。
- サイドバーの幅は今のまま（`SidebarSplitView` が保存・復元）。

## 5. よく使う項目（Favorites）

### 5.1 中身と見た目

- フォルダの一覧。ユーザーが並べた順に出す。最初は空（Finder の既定のように勝手に入れない）。空のときは「フォルダをここへドラッグして追加」と薄く出す。
- 見た目と操作はフォルダツリーと同じ部品（`FolderTreeOutlineView`、各項目をツリーの根にする）。そのため：
  - 項目は開いて下位フォルダをたどれる（Finder のサイドバーはたどれないが、ツリーと同じ部品なので得られる）。開いた状態は Favorites 用のキーに保存。
  - 件数（と、下位フォルダを含めるときの括弧の件数）が出る。
  - 画像をドロップすると、ツリーと同じ規則で移動・コピー。
  - 右クリックの Rename・New Folder...・Move to Trash もツリーと同じ。
- 名前は今のところフォルダ名。同じ名前が並んで区別がつかないときは、マウスを乗せると元のパスを出す（tooltip）。
- 消えたフォルダ（外付けディスクを外した、削除した）：行は残して灰色にし、押しても開かない。右クリックで外せる。ディスクを戻せばまた使える。

### 5.2 追加・並べ替え・削除

| 操作 | やり方 |
|---|---|
| 追加 | (a) Locations・History・Finder からフォルダを Favorites の行と行の間（または空の場所）へドラッグ。(b) フォルダツリーの右クリック「Add to Favorites」。(c) メニュー「File → Add Current Folder to Favorites」（⌘D。2.120 では未使用） |
| 並べ替え | Favorites の中で行を行と行の間へドラッグ |
| 削除 | 右クリック「Remove from Favorites」。フォルダそのものは消さない |
| 重複 | 既にあるフォルダは足さない（その行へ動かすだけ） |

- ドロップの区別（Finder と同じ）：行の**上**に落とせば「そのフォルダへファイルを移動・コピー」、行と行の**間**に落とせば「よく使う項目に追加・並べ替え」。間に落とせるのはフォルダだけ。ファイルを間に落としても何もしない（枠を出さない）。今の「枠が出ないところでは何もしない」約束を守る。

### 5.3 保存

- `UserDefaults` のキー `sidebarFavorites`（パスの配列）。アプリはサンドボックスではないので、ブックマーク（security-scoped bookmark）は使わない。
- 名前変更・移動をツリーの右クリックや一覧の移動で行ったとき、よく使う項目のパスも書き換える（`MainViewModel.renameFolder` と移動の後）。Finder で名前を変えたものは追わない（消えたフォルダとして灰色になる）。追うならブックマークが要るので、別の判断にする。

## 6. 履歴（History）

- 開いたフォルダ（フォルダ表示で開いたもの）を新しい順に 20 件。カタログ・コレクション・Photos は入れない。
- 同じフォルダを開き直したら先頭へ動かす（重複させない）。
- 起動時に最後のフォルダを開き直す動きは履歴に入れない（毎回先頭が同じになるだけなので）。
- 見た目・操作は Favorites と同じ部品。ただし並べ替え・ドロップでの追加はしない。行の上へのファイルのドロップ（移動・コピー）は Favorites・ツリーと同じにできる。
- 右クリック：「Remove from History」「Clear History」と、ツリーと同じ Rename など。「Add to Favorites」もここから。
- 保存：`UserDefaults` のキー `sidebarHistory`（パスの配列）。消えたフォルダは Favorites と同じく灰色（開いたとき、または更新ボタンで確かめる）。

## 7. 今のフォルダの表示

- 今のフォルダを開いたら、Locations は今どおり祖先を開いて選ぶ（`reveal`）。
- Favorites・History は、今のフォルダと**同じパスの根の行だけ**を選ぶ（祖先は開かない。開いてたどった先は選ばない）。同じフォルダが Favorites と Locations と History に出ていれば、3 か所とも選択色になる（Finder と同じ）。
- `FolderTreeModel` に「根だけ選ぶ」表示の切り替え（例 `revealsRootsOnly`）を足す。

## 8. 作り

| 部品 | 変更 |
|---|---|
| `SidebarVerticalSplit` | N 個の枠（`[SidebarPane]`：名前・最小の高さ・開閉）を扱う。開閉は見出しの高さに固定。高さを枠ごとに保存・移行 |
| `SidebarPaneHeader`（新規） | 見出し（開閉の三角・名前・右端のボタン）。Locations の今の見出しもこれにする |
| `FolderTreeModel` | 根の並べ替え・追加・削除の通知（`setRoots` で足りるか実装時に確認）、`revealsRootsOnly`、消えた根を灰色にする判定（`isAvailable`） |
| `FolderTreeOutlineView` | 根の行の間へのドロップ（追加・並べ替え）を、操作 `FolderTreeActions.reorderRoots`／`insertRoot` があるときだけ受ける。右クリックに枠ごとの項目を足せるようにする（`extraMenuItems`） |
| `SidebarStore`（新規、`MainViewModel` が持つ） | Favorites と History の配列、保存、追加・削除・並べ替え・履歴の記録、名前変更・移動の追従 |
| `MainViewModel.openFolder` | 履歴に記録（起動時の復元は除く）。3 つのツリーに今のフォルダを知らせる |
| `SidebarListView` | `Section(isExpanded:)` で開閉、状態の保存 |

- 詳細コピーには入れない（範囲外）。

## 9. 守る今の機能

- Locations のツリーの動き（開閉・枚数・ドロップ・右クリック・spring-loading・矢印キーを奪わない）。
- 上の `List` の選択（コレクション・カタログ・Photos）と、フォルダの選択を結びつけない今の作り。
- `SidebarFolderTreeHeight` の値（Locations の高さとして引き継ぐ）。
- サイドバーの幅、サイドバーを隠したときの「Include Subfolders」スイッチの扱い。
- サムネイル作成状況の帯。

## 10. 確認方法

- テスト（小さい入力、一つの動きに一つ）：
  - `SidebarStore`：追加・重複・並べ替え・削除・保存と復元、履歴の先頭への移動と 20 件の上限、起動時の復元を入れない、名前変更・移動の追従。
  - 枠の高さ：開閉で見出しの高さに固定、空いた高さの配り方、最小の高さ、保存と移行（`SidebarFolderTreeHeight`）。
  - ドロップの区別：行の上はファイル移動、行の間はフォルダだけ追加。`FolderDropOperation` と同じく純関数で。
  - `revealsRootsOnly`：同じパスの根だけ選び、祖先を開かない。
- 全体テストは `SKIP_SLOW=1 ./run_tests.sh`（範囲外の重いテストを外す）。
- 見た目：テストのウインドウを撮って確認（画面収録の許可が無いため、実機は使ってもらって確認）。

## 11. 決めてほしいこと

1. **Favorites と History の項目を、ツリーのように開いて下位フォルダをたどれるようにするか。** 推奨：たどれるようにする（同じ部品なので追加の手間が小さく、よく使う項目から深いフォルダへ早く行ける）。Finder と同じく「開かない平らな一覧」にもできる。
2. **履歴の件数。** 推奨：20 件（設定は作らない）。
3. **追加のキー操作。** 推奨：⌘D「Add Current Folder to Favorites」（2.120 では未使用のキー）。

## 12. 範囲外

- デバイスの一覧と取り出し、詳細コピーのサイドバー、Finder での名前変更の追従（ブックマーク）、iCloud 同期。

## 13. 実装との差（2.121、2.122 で更新）

- 2.122 から Collections・Catalogs・Photos もそれぞれ独立した枠（中身は List、`SidebarListPane`）。6 つの枠すべてが同じ見出し（三角を常に出し、どこを押しても開閉、少し暗い帯）で開閉し、開いている枠どうしの境目で高さを変えられる。Collections の枠はカタログモードで Photos モードでないときだけ出す（枠が増減したら NSSplitView の中身を作り直す）。開閉の状態はまとめて `UserDefaults` の `sidebarCollapsedPanes`、高さは枠ごとに `SidebarPaneHeight.<id>`。
- 残りの高さを受け取るのは Locations。閉じていれば枠を上に詰め、空きは一番下に残す（2.129。それまでは一番上の枠が受け取り、閉じた枠が下に寄っていた）。2.121 の `SidebarPaneHeight.library` と 2.120 までの `SidebarFolderTreeHeight` からの移行は 2.122 でやめた（一番上の枠が変わったため。初回は既定の高さ）。
- NSSplitView の子の frame を自分で動かしたあとは `needsLayout` を立てる。`needsDisplay` だけでは古い位置に境目の線が残る（プレビューの左右分割 `PersistentSplitView` も同じ）。
- 閉じた枠の中のツリーは画面から外す（開き直すと作り直す。開いた状態・選択はモデルが持つので戻る）。
- 行の間へのドロップは、ドラッグ元が許す操作（.link → .generic → .copy の順）で受ける。ツリーの行からのドラッグは .link を許さないため。
- Favorites の見出しに「+」（今のフォルダを足す）、Locations は今の更新ボタン。History の見出しにはボタンを置かない（消すのは右クリックの「Clear History」。一押しで全部消えるボタンは置かない）。
- 消えたフォルダは「まだ無い予定のフォルダ」と同じ表示（薄い文字、開けない・選べない）で、右クリックは Remove だけ。


# EGM 設計レビュー報告：フォルダツリーを QuadFinder 並みにする設計

**対象：** `/private/tmp/claude-501/s/517605508142/scratchpad/folder-tree-quadfinder.md`（全体、§1〜§10）
**照合したコード：** SwiftViewer HEAD `95de4a1`（2.108）、QuadFinder `Sources/QuadFinder`
**日付：** 2026-12-07

## レビュー担当の状況

| 担当 | 状況 |
| --- | --- |
| `egm-design`（設計） | 完了 |
| `egm-codebase-details`（コードとの照合） | 完了 |
| `egm-implementation-readiness`（実装できる状態か） | 完了 |
| `egm-zoom-out`（範囲・簡潔さ） | 完了 |
| `egm-comprehension`（読みやすさ・構成・文章） | 完了（構成と文章の観点もこの担当に含めた） |
| `egm-inventive-catalyst`（矛盾の解消案） | 完了 |
| `egm-structural`、`egm-style` | 起動せず（観点は comprehension 担当に含めた） |

件数（重複をまとめた後）：🔴 Blocker 5、🟡 Major 14、🟢 Nit 8

総評：段階を分ける方針、`calculateCounts: false` で子フォルダを読むこと、世代番号で古い結果を捨てること、`openFolder` を唯一の開く経路として残すこと、ドロップ規則を `validateDrop` に移すことは妥当。ただし、(1) 矢印キーはアウトラインに届かない、(2) 1 段目の `List` への埋め込みは文書自身が §5.1 で否定している方式、(3) 同じ URL が 2 か所に出る、(4) 基準が 2.107 で古い、(5) 「外部の変更が反映されない」という前提が不正確、の 5 点を直すまで承認できない。範囲も依頼に対して大きすぎる。

---

## 指摘（Blocker → Major → Nit）

### 🔴 B1. 矢印キーがアウトラインに届かない。届くようにすると今の操作が変わる - 重大度：Blocker
* **担当：** `design`（統合役がコードで確認済み）
* **該当箇所：** §5.5「↑↓」「→／←」、§3 目標 2、§5.1「AppKit の標準で手に入る」
* **問題：** `MainWindow.swift:67-92` がウインドウ全体の `NSEvent.addLocalMonitorForEvents(.keyDown)` を置いている。`handleArrowKey`（`MainWindow.swift:18-34`）は、フォーカスがどこにあっても修飾なし・⇧・⌘ 付きの ↑↓←→ を取り、`nil` を返して捨てる。例外は文字が入っているテキスト欄での ←→ だけ。スペースも Quick Look が取る（:94 以降）。「標準で手に入る」は誤り。逆に、クリックでアウトラインがフォーカスを取ると、今の「フォルダをクリック → 矢印でグリッドのカーソルを動かす」操作が「ツリーの開閉」に変わり、§9-4 の自動オープンと組み合わさると ↓ で隣のフォルダが開いてしまう。
* **対処案：** フォーカスの規則を文書に書く。推奨：マウスのクリックではアウトラインを first responder にしない（または `openFolder` の後にグリッドへフォーカスを戻す）。Tab やメニューで明示的にフォーカスしたときだけキーを受ける。`handleArrowKey` は、サイドバーのアウトラインが first responder のときだけ `false` を返す。「サイドバーをクリックした後も矢印でグリッドが動く」テストを足す。

### 🔴 B2. 1 段目の「行数×24pt で `List` に埋め込む」は §5.1 で否定した方式で、1 段目の目標も満たせない - 重大度：Blocker
* **担当：** `design`、`comprehension`、`inventive-catalyst`、`zoom-out`、`implementation-readiness`
* **該当箇所：** §5.1、§7 1 段目と最後の段落、§9-1、§4 の画面図
* **問題：**
  - §5.1 は「高さの再計算とスクロールの二重化が起きやすい。だから全部を一つにする」と書いているのに、§7 の 1 段目はまさにその埋め込みを行う。§9-1 が「しない」なら、この不安定な形がずっと残る。
  - QuadFinder が高さを固定して埋め込んでいるのは、行数が増減しない平らなよく使う項目の表だけ（`FinderInteractionModels.swift:1729`、`count * rowHeight`）。開閉で高さが変わるツリーには使っていない。
  - 埋め込むとアウトラインに自分のスクロールビューがないので、`scrollRowToVisible`（§4・§1 の「見える位置までスクロール」）が効かない。ドラッグ中の自動スクロールは外側の `List` が持つ。開閉のたびに数万 pt になりうる 1 行のレイアウトをやり直す。
  - `List(selection:)` は `nil` になると `closeFolder()` を呼ぶ（`SidebarView.swift:10-19, 667`）。埋め込んだ行の中をクリックすると、開いているフォルダが閉じるおそれがある。
  - 「不安定なら 1 段目と 3 段目をまとめる」は、いちばん危ない段に逃げ道がない状態にする。2 段目がどこに入るかも書かれていない。
* **対処案：** 1 段目で埋め込みをやめる。`LocationsSection` は `SidebarListView` の最後のセクション（`SidebarView.swift:667-686`）なので、取り出しやすい。サイドバーを縦に分け、上は今の SwiftUI `List`（コレクション・カタログ・Photos）、下はフォルダの `NSOutlineView` を自分の `NSScrollView` に入れる。分割位置は `SidebarSplitView` が幅を保存するのと同じやり方で保存する。こうすれば高さの同期は要らず、§7 の「まとめる」も要らない。3 段目は上のセクションを同じアウトラインに移すだけになる（行うかどうかは別に決める）。§4 の画面図は 3 段目の姿だと明記する。

### 🔴 B3. 同じフォルダがツリーの 2 か所に出る。URL ごとに 1 つの `FolderNode` では成り立たない - 重大度：Blocker
* **担当：** `implementation-readiness`、`design`、`inventive-catalyst`
* **該当箇所：** §5.2 `FolderTreeModel`／`FolderNode`、§7 1 段目「今と同じ根」、§4 の一時的な根、§9-2
* **問題：** `getRootFolders()`（`FileSystemService.swift:55-76`）は `/` を含むマウント中の全ボリュームと、ピクチャ・デスクトップ・書類・ダウンロードを返す。そのため `~/Pictures` は根としても、`/ → Users → <ユーザ> → Pictures` の下にも出る。NSOutlineView の item は 1 行に 1 つのオブジェクトでなければならないので、URL をキーに使い回すと `row(forItem:)`、開閉状態、`reveal`、`insertItems`／`removeItems` が壊れる。今のコードは根からのパス（`nodePath: "root:…"`、`SidebarView.swift:420`、`FolderNodeView.swift:142`）で区別している。また `checkExpansion` は、今のフォルダの祖先になっている根をすべて開く（`FolderNodeView.swift:123-135`）。
* **対処案：** ノードの識別を「根の ID＋パス」にする（出現ごとに別オブジェクト）。`reveal` がどの出現を選ぶか（いちばん深い根か、今と同じく全部か）と、開閉状態をパス単位で共有するか（今は共有）を書く。別案として、§9-2 の「ホーム 1 本」を 1 段目で採れば根が重ならない（ただし B4 以外に範囲の論点がある、M3 参照）。

### 🔴 B4. 基準が古い：2.108 でドロップの枠はもう入っている - 重大度：Blocker
* **担当：** `codebase-details`、`implementation-readiness`、`comprehension`
* **該当箇所：** 冒頭の「基準は 2.107（`cc518b2`）」、§1「ドロップ」行、§6 最初の項目、§8
* **問題：** HEAD は `95de4a1`（2.108、「Frame the folder under a drag, refuse drops without it…」）。`DropTargetFrame`（`FolderNodeView.swift:177-186`、:51、カタログツリーは `SidebarView.swift:507-513`）、`dropUpdated` が `.forbidden` を返す処理（:266-277）、自分自身・子・今の親への拒否（:279-302）、禁止なら `performDrop` が `false` を返す処理（:332-335）がすでにある。§1 の「行の強調表示なし」と §6 の「別スレッドで追加中」は事実と違う。さらに、§6 の「別スレッドのテストを通す」は成り立たない。Tests を `FolderDropDelegate`・`proposedOperation`・`DropTargetFrame` で検索しても何も出ない。
* **対処案：** 2.108 を基準に書き直す。(a)(b)(c) を今の挙動として書き、移植するのは `proposedOperation()` だと明記する。テストは流用ではなく新しく書く。次の版を 2.109 とする。

### 🔴 B5. 「外部での追加・削除は自動では反映されない」は不正確。既存の `FileSystemMonitor` との関係が書かれていない - 重大度：Blocker
* **担当：** `codebase-details`、`zoom-out`、`comprehension`、`design`、`inventive-catalyst`
* **該当箇所：** §1「更新」行、§3 目標 3、§5.2 `FolderTreeWatcher`、§5.3 再読込
* **問題：** `FileSystemMonitor`（DispatchSource による vnode 監視、`Infrastructure/FileSystem/FileSystemMonitor.swift:3-77`）が今のフォルダを見ている。`MainViewModel.swift:2094-2110` が 500ms まとめてから `fileSystemRefreshID` を上げ、開いているツリーのノードはすべて読み直す（`FolderNodeView.swift:106-110`）。反映されないのは「今のフォルダ以外で開いているフォルダ」の変更だけ。また、アプリ自身が書き込む間は `FileSystemMonitor.suspend()`（`MainViewModel.swift:3910-3921`）と `isUpdatingMetadata` で止めている。新しい FSEvents の監視がこれを無視すると、XMP やメタデータ、Finder タグを書くたびにツリーが読み直され、枚数のキャッシュも捨てられる。
* **対処案：** §1 を正しく書き直す。`FolderTreeWatcher` が `FileSystemMonitor` を置き換えるのか、並べて動かすのかを決め、suspend に従うことを書く。最小にするなら `FolderTreeWatcher` は作らず、今の `fileSystemRefreshID` の経路で、開いている該当ノードだけ `reloadItem(_:reloadChildren:)` する（`zoom-out`）。FSEvents を入れるなら M2 の条件を満たす。

### 🟡 M1. 1 段目で枚数の表示が消える（今の挙動の後退） - 重大度：Major
* **担当：** `implementation-readiness`、`comprehension`
* **該当箇所：** §5.3、§7 1 段目と 2 段目
* **問題：** 1 段目で `calculateCounts: false` に変えるが、遅れて枚数を出す処理は 2 段目に入る。今は子の各行に「(n)」が出ており（`FolderNodeView.swift:32-36`）、根も `getRootFolders()` が数えている。1 段目と 2 段目の間は枚数が消える。
* **対処案：** 枚数の遅延表示を 1 段目に入れる（今と同じ「(n)」の形か §4 の右寄せかも決める）。あるいは子の行を先に出し、そのあと展開ごとに 1 つの裏タスクで今と同じ数え方をする（`zoom-out` の最小案）。

### 🟡 M2. FSEvents の範囲と負荷が書かれていない／`fileSystemRefreshID` の安全網が今の重さを残す - 重大度：Major
* **担当：** `design`、`inventive-catalyst`、`codebase-details`
* **該当箇所：** §5.2 `FolderTreeWatcher`、§5.3 再読込
* **問題：** FSEvents のストリームは配下全体を見る。根がホームなら `~/Library` の変更が絶えず届き、根に `/` があればディスク全体を見ることになる。「開いているフォルダとその親だけ見る」なら、開閉のたびにストリームを作り直すことになる。一方、`fileSystemRefreshID` は今のフォルダの変更（500ms ごと）のほか、`MainViewModel.swift` の 520、861、2432、2522、2549、3659、3680、3984 行でも上がる。これを受けて開いている全フォルダを読み直すと、取り込みやコピーの間は差分更新の意味がなくなる。
* **対処案：** 根（ボリューム）ごとに 1 本のストリームを作り、根が変わったときだけ作り直す。`expanded ∪ キャッシュ済み` に入らないイベントは捨て、ディレクトリのイベントだけを見る。手本は QuadFinder の `DirectoryMonitoringCenter`（`FinderBasics.swift:~450-518`、`kFSEventStreamCreateFlagFileEvents|WatchRoot`、0.08 秒）で、§2 に入れる。今 `fileSystemRefreshID` を上げている箇所は、作成・名前変更・ゴミ箱・移動なら `reload(changed: [親, 元の親])` のように対象を絞った呼び出しに置き換える。全部の読み直しは手動の更新ボタンと `.refreshFileSystem` だけに残す。

### 🟡 M3. 範囲が依頼より大きい（よく使う項目・履歴・根の変更・3 段目） - 重大度：Major
* **担当：** `zoom-out`、`design`
* **該当箇所：** §3 目標 4、§4 最初の項目、§5.2 `FolderSidebarStore`、§7 2・3 段目、§9-1、§9-2
* **問題：** 依頼は「フォルダツリーを QuadFinder 並みに使いやすく、見た目も揃える」。よく使う項目・履歴・デバイスのストア、取り出し、根の変更、一時的な根、サイドバー全体の NSOutlineView 化は依頼にない。ツリーの根を「ホーム 1 本」にすると、今の並び（全ボリューム＋4 フォルダ）が消えるので、それ自体が挙動の後退になる。一時的な根（§4 の案 B）は根を変えたから必要になる仕組み。3 段目は §3 で範囲外としたカタログ・コレクション・Photos の作りを全部変える。`MainViewModel` はすでにマウント・アンマウントを監視して根を読み直しており（`MainViewModel.swift:343-364`）、`FolderSidebarStore` は 2 つ目の監視を作ることになる。
* **対処案：** この設計の範囲は 1 段目（フォルダツリーだけ、今と同じ根）にする。取り出しが欲しければ、ボリュームの行の右クリックに `NSWorkspace.unmountAndEjectDevice` を 1 項目足すだけにする。よく使う項目・履歴・根の変更・サイドバーの統合は、別の依頼として後で決める。
* **担当の意見が分かれた点：** `inventive-catalyst` は逆に、よく使う項目とデバイスの各行を開けるフォルダの根にして、「フォルダ」セクション・根の変更・一時的な根をなくす案を出した（コードは減るが Finder の平らな見た目から離れる。B3 の識別が前提）。範囲を残すなら検討する価値がある。

### 🟡 M4. 最小で大半の効果が出る「0 段目」がない - 重大度：Major
* **担当：** `zoom-out`
* **該当箇所：** §7
* **問題：** 次の変更は NSOutlineView なしで、今の SwiftUI に数行ずつ足すだけでできる。`calculateCounts: false`（速さ）、開閉印を一つの形にそろえる（`CustomSidebarDisclosureStyle`、`SidebarView.swift:701`）、24pt の行と 13pt の文字、`ScrollViewReader` で今のフォルダまでスクロールする。これで目標 1・3 の大半が、後退の危険をほとんど負わずに手に入る。
* **対処案：** これを 0 段目（マイナー版 1 つ）として先に入れる。NSOutlineView の段は、キーボード・右クリックの行・spring-loading・標準のドロップ枠のためだけに行うものとして位置づける。

### 🟡 M5. ドロップの規則は今のコードで 2 通りに分かれており、「今と同じ結果」が決まらない - 重大度：Major
* **担当：** `codebase-details`、`design`、`implementation-readiness`
* **該当箇所：** §5.5「ドロップ」、§6、§8 ドロップの判定
* **問題：**
  - カーソルと枠を決める `proposedOperation`（`FolderNodeView.swift:281-328`）は、アプリ内のドラッグなら「別ボリューム：⌘ で移動、それ以外はコピー」「同じボリューム：⌥ でコピー、それ以外は移動」。外部からのドラッグ（`DragState` なし）は、ボリュームに関係なく ⌘ がなければコピー。
  - 実際の処理を決める `performDrop`（:397-409）は「⌥ ならコピー、同じボリュームなら移動、それ以外は ⌘ で移動、なければコピー」。
  - そのため、Finder から同じボリュームへドラッグするとコピーのカーソルが出るのに移動になる。別ボリュームに ⌥⌘ で落とすと移動と表示されるのにコピーになる。
  - 規則は `DropInfo`・`DragState.shared`・`NSEvent.modifierFlags` に直接依存しているので、§8 のテストが書けない。`FolderDropDelegate` はカタログツリー（1 段目では SwiftUI のまま）でも使っているので、「移す」ことはできない。
* **対処案：** 1 段目の前に、たとえば `FolderDropRule.operation(sources:target:modifiers:isInternal:sameVolume:) -> 移動／コピー／禁止` のような純関数として取り出し、SwiftUI の delegate と NSOutlineView の `validateDrop`／`acceptDrop` の両方から使う。どちらの挙動を正とするかを決める。NSOutlineView では `NSEvent.modifierFlags` ではなく `info.draggingSourceOperationMask` を使う。「読み込み中」の行はドロップを拒否する。`requestMoveFiles`／`requestCopyFiles` の確認ダイアログ（`SidebarView.swift:87-114`）と、選択中のファイルをまとめて対象にする処理（`FolderNodeView.swift:363-370`）を残すと書く。

### 🟡 M6. QuadFinder の参照を読み違えている（平らな行・自前の開閉印） - 重大度：Major
* **担当：** `codebase-details`、`design`、`implementation-readiness`、`comprehension`
* **該当箇所：** §2 `NativeTreeOutlineView`・`TreeBrowserModel`、§5.2 `FolderNode`、§5.3 差分更新、§5.4 字下げ・開閉印、§5.5 ダブルクリック
* **問題：** `NativeTreeOutlineView` は NSOutlineView の階層を使っていない。行は平らな配列で、`isItemExpandable` は `false`、子は常に 0（`NativeTreeOutlineView.swift:71-77`）。字下げは手で `depth*14+20` を足し（:87, :93）、`indentationPerLevel` は設定していない。開閉印は自前の `NSButton`（tag 91、:95-116）で、「2 度押しを無視」（`toggleRow`、:136-146）はこのボタン用の処理。行は 18pt・11.5pt で、サイドバーの値ではない。`TreeBrowserModel` は更新のたびに `rows()` を作り直して `reloadData()` しており（`BrowserViews.swift:241-251`）、行は `struct TreeRow`。§5.3 の差分 `insertItems`／`removeItems` と、§5.2 の参照型ノードは移植ではなく新しい作業になる。§2 の「名前に当たったときだけ開く」と §5.5 の「開閉印の上以外ならダブルクリックで開閉」も食い違っている。今のダブルクリックの挙動（2.105／2.106 で変更）も §1 に書かれていない。
* **対処案：** どちらの作りにするか一つに決める。(a) 標準の階層を使う NSOutlineView（標準の開閉印、`indentationPerLevel = 14` を自分で設定、spring-loading と文字入力での移動が標準で使える）。この場合、QuadFinder から借りるのは世代番号と 60ms のまとめ（`BrowserViews.swift:232, 262-271, 293`）だけで、2 度押しの処理は自分で決める。(b) QuadFinder と同じ平らな行＋`reloadData`。この場合、spring-loading や文字入力での移動は「標準」ではなくなる。あわせて、ダブルクリックの規則を一つにし、今の挙動を §1 に記録する。移植するなら、`TreeBrowserModel` の細部（60ms の後に進行中の読み込みを待って繰り返す、`FileURLIdentity` による URL の正規化、閉じたときの取り消し、世代の確認に `expanded.contains` を含める、:255-313）を §2 に挙げる。

### 🟡 M7. 選択の同期とモードの規則がない - 重大度：Major
* **担当：** `implementation-readiness`、`design`
* **該当箇所：** §4「今のフォルダとツリーの選択を常に一致させる」、§5.2、§7 1 段目
* **問題：** 今は `appMode == .folders` のときだけ強調している（`FolderNodeView.swift:48`）。`selectCatalogFolder`・`openCollection`・`selectPhotosGroup` はモードを変える（`MainViewModel.swift:682-692, 893-898, 1699-1702`）。起動時は、アウトラインができる前に `loadRootFolders(restoreSelection: true)` から `openFolder` が走ることがある（`MainViewModel.swift:2172-2192`）。
* **対処案：** アウトラインが選択を出す条件と消す条件を書く。プログラムから選択を変えても `openFolder`／`closeFolder` は呼ばない。すでに開いているフォルダをもう一度クリックしたときの挙動を書く（今は開き直す）。起動時の `reveal` は、ビューが出るまでモデルが持っておく。

### 🟡 M8. SwiftUI からの更新でアウトラインが毎回読み直されるおそれ - 重大度：Major
* **担当：** `design`
* **該当箇所：** §5.1、§5.2
* **問題：** `SidebarView` は `MainViewModel` 全体を見ており、`MainViewModel` は `fileItems`・`isLoading`・メタデータ・サムネイルで頻繁に変わる。QuadFinder は `updateNSView` で reload している（`NativeTreeOutlineView.swift:55-59`）ので、そのまま真似ると変更のたびに選択とスクロール位置が戻る。`FolderTreeModel` を `MainViewModel` の中の `ObservableObject` にすると、変更が伝わらない。
* **対処案：** Coordinator が `FolderTreeModel` を直接購読し（コールバックか Combine）、行単位で挿入・削除・再読込する。`updateNSView` は `currentFolder` への選択の同期だけ。`FolderTreeModel` は `MainViewModel` の `@Published` にしない、と書く。

### 🟡 M9. 右クリックメニュー・ドラッグ元・更新ボタンなど、守るべき今の機能の一覧がない - 重大度：Major
* **担当：** `implementation-readiness`、`codebase-details`、`design`
* **該当箇所：** §5.5 右クリック・ドラッグ、§7 1 段目
* **問題：**
  - 今のメニューは「名前を変更」「新規フォルダ…」、区切り線、「ゴミ箱に入れる」だけ（`FolderNodeView.swift:209-227`）。ゴミ箱は `NSAlert` で確認し（:77-90）、名前変更と新規フォルダは `TextInputAlert.run` を使い、新規フォルダの後は親を開いて読み直す（:72-73）。§5.5 で足す項目のうち、どれが 1 段目に入るのかが書かれていない。
  - 「Locations」見出しの更新ボタン（`arrow.clockwise` → `loadRootFolders`、`SidebarView.swift:404-417`）が書かれていない。
  - ドラッグ元は `DragState.shared.startDrag` を呼び、`NSItemProvider(NSURL)` を渡している（`FolderNodeView.swift:39-42`）。これにカタログへの取り込み（`CatalogDropDelegate.swift:8-21`、`SidebarView.swift:284`）、コレクションへのドロップ（`SidebarView.swift:609`）、Finder へのドラッグが依存している。
* **対処案：** 1 段目のメニュー（項目名・順・区切り）と、それぞれの後処理を書く。更新ボタンは残すか、消すと明記する。`pasteboardWriterForItem` で `NSURL` を返すこと、`DragState` を設定・解除する時点を書き、「ツリーからのドラッグでカタログに取り込める」テストを足す。

### 🟡 M10. `CustomSidebarDisclosureStyle` を消すと Photos・カタログツリー・AdvancedCopy が壊れる - 重大度：Major
* **担当：** `implementation-readiness`、`codebase-details`
* **該当箇所：** §5.4 最後の段落、§3 範囲外
* **問題：** このスタイルは Photos（`SidebarView.swift:359`）、カタログツリー（`SidebarView.swift:466`）、AdvancedCopy の `SimpleFolderTreeView`（`SimpleFolderTreeView.swift:84`）でも使われている。また `FolderNodeView.swift` には `TextInputAlert`・`DropTargetFrame`・`FolderDropDelegate` も入っており、ほかから使われている。ファイルごと消すとビルドが通らない。
* **対処案：** スタイルは 3 段目まで（あるいはずっと）残すと書く。1 段目で作るファイル・変えるファイル・消すファイルを、リポジトリからの相対パスで並べる（版番号のファイルも含める）。

### 🟡 M11. `MainViewModel` の変更と保存・移行が書かれていない - 重大度：Major
* **担当：** `codebase-details`、`implementation-readiness`、`design`
* **該当箇所：** §5.2 最後の段落
* **問題：** 「足すのは…だけ」と書いているが、`rootFolders`、`loadRootFolders()`、`.refreshFileSystem` の処理（`SidebarView.swift:115-123`）、マウント・アンマウントの監視（`MainViewModel.swift:343-364`）、`renameFolder` がメインスレッドで同期的に呼んでいる `getRootFolders()`（:876）、`toggleExpansion(for:)`（:1964）をどうするかが書かれていない。`expandedFolders` は正規化していない `url.path` の `Set<String>` で、`didSet` のたびにキー `"expandedFolders"` に書いている（:1950-1962）。1 段目で使う新しいキーが書かれていない。`checkExpansion` は祖先を開いた状態を保存してしまう（`FolderNodeView.swift:98`）が、`reveal` がこれを引き継ぐのか書かれていない。遅延読み込みで保存した開閉状態を戻すには、階層ごとに非同期で開いていく必要がある。
* **対処案：** 1 段目は `"expandedFolders"` にそのまま書き続ける（移行なし、元の版に戻しても壊れない）のが最小。そのほかの各メンバーを「残す／消す／移す」で一覧にする。起動時に開閉状態を戻す手順と順序を書く。

### 🟡 M12. 未決の §9 が本文で決定済みとして書かれている。「案 B」の参照先がない。「別スレッド」が定義されていない - 重大度：Major
* **担当：** `comprehension`、`implementation-readiness`
* **該当箇所：** §4、§5.5、§6、§7、§8、§9
* **問題：** §4 は根をホームに決め、§5.5 と §8 は 150ms の自動オープンを前提にしているが、§9-2 と §9-4 はまだ決まっていない。§7 の 1 段目は「今と同じ根」で、§4 と食い違う。どの段で根が切り替わるのかも書かれていない。§4 の「案 B として決めたい点（§9）」は §9 に対応する項目がない。「閉じれば消える」の「閉じる」が何を指すのかもはっきりしない。「別スレッド」が何（ブランチ、セッション、人）を指すのか書かれていない。§4 の 28pt の見出し帯は、いつ誰が作るのか書かれていない。「Sidebar ボタン」も定義されていない。§9-1 と §9-4 は 1 段目の作業に関わるのに、まだ決まっていない。
* **対処案：** 推奨案の箇所には「（§9-n の推奨案。決定待ち）」と付ける。一時的な根を §9-5 として選択肢つきで追加する。「別スレッド」を一度定義する。見出し帯はこの設計から外して、別スレッドの決定に任せる（N2）。§9-1 と §9-4 は 1 段目の前に決めてもらう。

### 🟡 M13. ↑↓ の 150ms 自動オープンは固定値の妥協 - 重大度：Major
* **担当：** `inventive-catalyst`、`zoom-out`
* **該当箇所：** §5.5 ↑↓、§9-4、§8 計測
* **問題：** 1 回押すだけでも毎回 150ms 待つ。キーリピートが遅い設定だと、押し続けている途中でも開いてしまう。⌥ 付きでまとめて開閉する操作と ⌘↑ は、今はない新しい機能。
* **対処案：** `NSEvent.isARepeat` を使う。リピートでない 1 回押しはすぐ開き、リピート中は選択だけ動かし、`keyUp` かリピートが止まった時点で開く。決まった待ち時間は要らない。あるいは Finder と同じく Return で開く。⌥ と ⌘↑ は後回しにする。いずれにしても B1 のフォーカスの規則が先。

### 🟡 M14. 端のケースと受け入れ基準がない - 重大度：Major
* **担当：** `implementation-readiness`、`inventive-catalyst`、`design`
* **該当箇所：** §5.3、§8
* **問題：** 今は隠しファイルを飛ばし、パッケージを除き、フォルダのシンボリックリンクはたどらない。読めないフォルダは空の一覧になる（`FileSystemService.swift:41-51`）。§5.3 の「読んで空なら印を消す」だと、読めないフォルダと空のフォルダの区別がつかない。日付フォルダのように子のないフォルダが多いと、開閉印が出てはクリックで消える。開いているフォルダのアンマウントや削除も扱っていない。§8 には段ごとの完了条件がなく、今の挙動を守るテスト（右クリックで押した行が対象になる、名前変更・新規・ゴミ箱、カタログへの取り込み、カタログや Photos のモードで選択が出ない、起動時に前のフォルダが開いて見える）もない。「ThumbPrioBench と同じやり方」と「100ms」は、テスト名も計測の仕組みも書かれていない。表示中の行の枚数を数えながらスクロールするときの負荷と、SwiftUI とアウトラインの間のフォーカスの移動も計測していない。
* **対処案：** 各ケースの規則を書く。1 段目の完了条件を、テストファイル名とケースで書く。サイドバーを隠す・出すテスト（`SidebarSplitViewTests`、`SidebarToggleResizeTests`）を確認項目に足す。

### 🟢 N1. §1「選択の色」の不具合はたぶん起きない - 重大度：Nit
* **担当：** `codebase-details`、`design`
* **該当箇所：** §1、§5.4 最後の段落
* **問題：** カタログ表示に切り替える経路はすべて `currentFolder = nil` にしている（`MainViewModel.swift:663-667, 684-685, 895-897, 1723`）。だから `FolderNodeView.swift:49` で白い文字になることはない。条件の食い違い（:48 と :49）自体はある。
* **対処案：** 「潜在的な不整合」に書き直すか、再現手順を書く。

### 🟢 N2. 28pt の見出し帯は別スレッドの領分 - 重大度：Nit
* **担当：** `zoom-out`、`comprehension`
* **該当箇所：** §4 の画面図、§6 2 つ目の項目
* **対処案：** 消すか、「別スレッドの置き場所の決定に従う」という一文にする。

### 🟢 N3. 枚数の数え方：子の有無の判定と I/O を一つにできる／枚数を出さない案 - 重大度：Nit（提案）
* **担当：** `inventive-catalyst`、`zoom-out`（意見が分かれた）
* **該当箇所：** §5.3、§9-3
* **内容：** `getFileCount`（`FileSystemService.swift:164-189`）と `getSubfolders`（:37-53）は同じ列挙をしている。`inventive-catalyst` の案：表示中の行に 1 回の `scan(url) -> (子フォルダ, 枚数)` を行い、URL ごとにキャッシュする。これで枚数、正確な開閉印、すぐ開ける子がそろう。キャッシュが古いかどうかはフォルダの `contentModificationDate` で調べる。ローカル以外のボリュームは自動では読まない。`zoom-out` の案：QuadFinder には枚数がないので枚数を出さない。出すなら今の数え方を後から行うだけにして、設定項目は増やさない。§9-3 を決めるときの材料にする。

### 🟢 N4. QuadFinder の値の出どころの細かな誤り - 重大度：Nit
* **担当：** `codebase-details`
* **該当箇所：** §2、§4、§5.4
* **内容：** QuadFinder の既定のよく使う項目はホーム・デスクトップ・書類・ダウンロード・ゴミ箱で、ピクチャではない（`FinderInteractionModels.swift:856-861`）。自分で足した項目は `NSWorkspace.icon(forFile:)` を使う。シンボルは 16pt の枠に 14pt で描く（:1676-1707, 1806-1818）。デバイスや履歴の行のドロップ表示は枠ではなく、`accentColor.opacity(0.18)` の塗り（:1820-1824）。`SidebarStore` には履歴の上限（20 件）、ファイルも入ること、ブックマーク、既定の項目は消せないこと、通知で履歴を受け取ること（:777-917）がある。範囲を残す場合は書き足す。

### 🟢 N5. 標準のドロップ枠への見た目の変化と、最小幅 - 重大度：Nit
* **担当：** `implementation-readiness`、`design`
* **該当箇所：** §5.4
* **内容：** 標準の枠は、今の 2pt のアクセント色の枠（`FolderNodeView.swift:177-186`）と見た目が違う。これを受け入れると明記する。サイドバーの最小幅 150pt（`SidebarSplitView.swift:45`）で、13pt の文字、枚数、取り出しボタンが行の右端に収まるか確認する。画面から外れた行の `getFileCount` は取り消す。

### 🟢 N6. 用語・パス・表の不備 - 重大度：Nit
* **担当：** `comprehension`、`codebase-details`
* **該当箇所：** 全体
* **内容：** 「2 度押し」「ThumbPrioBench」「`DragState`」「`appMode`」「グループ行」を一言で説明する。§5.2 の「Core/Presentation」「Views/Sidebar」を実際のパスに直す。`FileItem` から `FolderNode` への変換を書く。`FolderMenuNSView` と `FolderDropDelegate` があるのは `FolderNodeView.swift`（:193, :248）。§1 の「キーボード」行の空欄を埋める。§1 の「選択の色」の文は読みにくいので書き直す。QuadFinder のリポジトリのパスを §2 に書く。`List(selection:)` の行に tag が付いていないので、標準の選択は効いていない（自前で塗っている理由）。`colorLabel` は計算しているが表示していない。今後もそのままか書く。

### 🟢 N7. AdvancedCopy への再利用は「手間がかからない範囲で」 - 重大度：Nit
* **担当：** `zoom-out`、`inventive-catalyst`（意見が分かれた）
* **該当箇所：** §6 最後の項目
* **内容：** `zoom-out`：今は将来のためのプロトコルや引数を足さない。`inventive-catalyst`：3 段目を行うなら、`ChildProvider` プロトコル（ファイルシステム用とカタログ用）でカタログツリーも同じ部品にできる。カタログツリーは Core Data に基づいており（`catalogRootNodes`、`expandedCatalogFolders`）、「`FolderTreeModel` 相当」という書き方は合わない（`design`）。3 段目を残す場合だけ検討する。

### 🟢 N8. 実装レベルの細部が多い - 重大度：Nit
* **担当：** `zoom-out`
* **該当箇所：** §5.2、§5.3
* **内容：** `rows(in: visibleRect)`、`.utility`、60ms、URL ごとの世代番号、class か struct かの注記はコードの水準の話。M2・N3 の決定で多くは不要になる。「古い読み込みを捨てる」という考えだけ残せば足りる。

---

## 推奨する進め方（各担当の意見をまとめたもの）

1. **0 段目（SwiftUI のまま）**：`calculateCounts: false` に変え、子の行を先に出してから枚数を後で入れる。開閉印を一つの形にそろえる。24pt の行と 13pt の文字。今のフォルダまでスクロールする。
2. **1 段目**：Locations だけを、自分のスクロールビューを持つ `NSOutlineView` にして、サイドバーの下側に縦に分けて置く（埋め込まない）。根・メニュー・更新ボタンは今と同じ。ノードは「根＋パス」で識別する。ドロップ規則は純関数に取り出し、両方のツリーから使う。フォーカスの規則（B1）を決める。`"expandedFolders"` はそのまま使う。更新は今の `fileSystemRefreshID` の経路を対象を絞って使う。
3. **後回し（別の依頼）**：よく使う項目・履歴・取り出し・根の変更・FSEvents・サイドバー全体の統合。

承認の前に決めてもらうこと：§9-1（統合するか）、§9-4（矢印で開くか）、§9-3（枚数を出すか）、ドロップ規則の正（M5）。

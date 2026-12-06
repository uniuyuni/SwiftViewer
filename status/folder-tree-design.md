# フォルダツリーを QuadFinder 並みにする（設計のみ）

- 2026-12-07、ブランチ `claude/project-thread-x9lo6s`。コードの変更なし（バージョンは 2.107 のまま）。
- 設計書：[docs/folder-tree-quadfinder.md](../docs/folder-tree-quadfinder.md)
- 結論：サイドバーを NSOutlineView（ソースリスト）に移し、QuadFinder の `SidebarMetrics`（24pt 行・13pt 字・16pt アイコン）、`SidebarStore`（よく使う項目・デバイス・履歴）、`TreeBrowserModel`（世代番号つきの非同期読み込み）を手本にする。3 段で入れる。
- 別スレッドの「ドロップ枠」「下位フォルダを含める」は設計書 §6 で扱い済み。
- 未決（ユーザー判断待ち）：設計書 §9 の 4 点。
- 未実施：EGM レビュー、実装、ビルド・テスト（文書のみのため）。
- 次の手順：§9 の回答を受けて EGM レビュー → 1 段目の実装。

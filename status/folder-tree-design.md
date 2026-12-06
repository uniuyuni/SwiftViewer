# フォルダツリーを QuadFinder 並みにする（設計のみ）

- 2026-12-07、ブランチ `claude/project-thread-x9lo6s`。コードの変更なし（バージョンは変えていない）。
- 設計書（第 2 版、2.108 基準）：[docs/folder-tree-quadfinder.md](../docs/folder-tree-quadfinder.md)
- EGM レビュー報告：[docs/folder-tree-egm-review.md](../docs/folder-tree-egm-review.md)（Blocker 5・Major 14・Nit 8。採否は設計書 §11）
- 結論：0 段目（SwiftUI のまま、枚数を数えずにすぐ開く・寸法を QuadFinder にそろえる・スクロール・ドロップ規則の一本化）を先に出し、1 段目（縦分割した下側を NSOutlineView にする）はその後で判断。よく使う項目・デバイス・履歴は別の依頼。
- 未決（ユーザー判断待ち）：設計書 §9 の 3 点。
- 未実施：実装、ビルド・テスト（文書のみのため）、第 2 版の再レビュー。
- テストの進め方は 2026-12-07 改定の CLAUDE.md（test-fast／test-full、キャッシュ）に合わせた（設計書 §8）。SwiftViewer に pixi の test-fast／test-full はまだなく、0 段目の前に定義が要る。
- 「下位フォルダの内容を含める」（メインウインドウの新オプション、再帰の一覧）を 0 段目に追加（設計書 §5.8）。
- 次の手順：§9 の回答を受けて、pixi のテストタスクを用意してから 0 段目を実装。

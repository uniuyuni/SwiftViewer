# フォルダツリーを QuadFinder 並みにする（設計のみ）

- 2026-12-07、ブランチ `claude/project-thread-x9lo6s`。コードの変更なし（バージョンは変えていない）。
- 設計書（第 2 版、2.108 基準）：[docs/folder-tree-quadfinder.md](../docs/folder-tree-quadfinder.md)
- EGM レビュー報告：[docs/folder-tree-egm-review.md](../docs/folder-tree-egm-review.md)（Blocker 5・Major 14・Nit 8。採否は設計書 §11）
- 結論：0 段目（SwiftUI のまま、枚数を数えずにすぐ開く・寸法を QuadFinder にそろえる・スクロール・ドロップ規則の一本化）を先に出し、1 段目（縦分割した下側を NSOutlineView にする）はその後で判断。よく使う項目・デバイス・履歴は別の依頼。
- 決定（2026-12-07、ユーザー）：0 段目を飛ばして 1 段目から（0 段目の中身は 1 段目に含める）、枚数は後から表示、ドロップは Finder と同じ規則。設計は承認済み。
- 未実施：第 2 版の再レビュー、EGM drift レポートのスキル（手で照合し設計書 §12 に記録）。
- テストの進め方は 2026-12-07 改定の CLAUDE.md（test-fast／test-full、キャッシュ）に合わせた（設計書 §8）。SwiftViewer に pixi の test-fast／test-full はまだなく、0 段目の前に定義が要る。
- 「下位フォルダの内容を含める」（メインウインドウの新オプション、再帰の一覧）を 0 段目に追加（設計書 §5.8）。
- 2.113 で 1 段目を実装し main にマージ（詳細は STATUS.md）。worktree は作らず、空いたプロジェクトフォルダでブランチを使った。pixi の test-fast／test-full は未整備のまま（`SKIP_SLOW=1 ./run_tests.sh` を使用）。
- 2.114：試用での指摘 3 点（ドロップ表示を枠に、キャンセル後に枠が出ない、スイッチをサイドバーの上へ）に対応（詳細は STATUS.md）。
- 2.115〜2.118：枠だけの表示、スイッチの文字、ステージマネージャで前面に戻る不具合（draggingEnded の super）を修正。ユーザー確認済みでスレッド終了。
- 2.119：詳細コピーにも同じツリーを適用（共通部品の拡張、設計書 §13）、下位フォルダを含めた件数。
- 2.121：よく使う項目・履歴・大項目の開閉とサイズ変更を実装（設計書 docs/sidebar-favorites-history.md）。デバイスの取り出しは範囲外のまま。
- 次の手順：ユーザーの実機確認。

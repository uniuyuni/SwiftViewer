# SwiftViewer ステータス

- バージョン **2.85**。macOS 向けの Swift／SwiftUI／AppKit アプリ。カタログには Core Data、画像の読み込みには Image I/O を使用する。
- Lightroom Classic 取り込みはメタデータ、元ファイルのパス、通常プレビューのオフライン移行に対応。通常取り込みと Lightroom 移行のオフライン画像は macOS 標準 HEIC で保存する。

## カラーマネジメントの現状確認（2026-11-29）

- 非RAWの詳細表示は、Image I/O の色空間付き `CGImage` を SwiftUI に渡す。合成 JPEG で sRGB、Adobe RGB (1998)、Display P3、ProPhoto RGB の埋め込み ICC が読み込み後もバイト単位で一致した。同じ4枚は本番エンコーダーで HEIC に保存して再読込した後も一致した。
- Adobe RGB の合成サンプルを Core Graphics で描画すると、Adobe RGB 宛ての RGB 値は `[46, 165, 69]`、sRGB 宛ては `[0, 166, 57]` だった。宛先プロファイルによる色変換と、sRGB の色域に収まらない色のクリップを画面外の描画で確認した。
- メイン・サブウィンドウで AppKit の `displaysWhenScreenProfileChanges` を明示設定していない。RAF の向き補正や一部の RAW プレビューの回転・縮小は機器依存 RGB の8ビット描画を経由する。SDR HEIC の保存時判定は広色域かどうかと輝度 SSIM を確認する。任意の ICC の保持や画面移動後の色再現は未検証。
- デバッグビルド成功。通常の実行環境で全358件を実行し、失敗0件、20件スキップ。制限環境では HEIC の書き出しが失敗したため、合成画像と全体テストを通常環境で再確認した。
- アプリ本体の変更はなし。次の確認は入力 ICC と階調を保つよう RAW の描画経路を見直し、メイン・サブウィンドウを異なる表示プロファイル間で動かして、広色域の色が移動先に応じて再表示されるかを実機で確認する。 [Apple AppKit の再描画設定](https://developer.apple.com/documentation/appkit/nswindow/displayswhenscreenprofilechanges)

## リスト表示・アイコン・カタログ名・ICC表示（2026-11-29）

- リストは1ファイル1行で、サムネイル、ファイル名、ファイルサイズ、EXIF作成日、星評価、お気に入り、フラグ、カラーラベルを表示する。属性ヘッダーで昇順と降順を切り替えられる。EXIF日付がない項目は末尾に並ぶ。
- 添付のPNGから macOS 用の全アイコンサイズを再生成した。
- 既定のカタログは `~/Pictures/SwiftViewer Catalog` に保存する。起動時に旧 `SwiftViewer Catalog.svdata` を、DB、WAL、オフラインプレビューを含むフォルダごと改名する。移行先が既にある場合は既存フォルダを保持する。
- インスペクターの単一選択にICCプロファイル名・色空間名を追加した。情報は選択中の元ファイルから取得し、取得できない値は「—」で表示する。
- 400ptと650ptでリストを描画し、見出しと列位置を確認した。テスト用フォルダで改名の再実行と衝突時のデータ保持を確認した。実カタログでの起動確認は未実施。次回の確認は2.85で実カタログを開き、既定フォルダの改名と再表示を確かめる。
- デバッグとリリースのビルドが成功。全358件のうち失敗0件、20件スキップ。追加した並べ替え・カタログ移行・Display P3の6件はすべて成功。初回の制限環境ではHEICのエンコードが失敗したため、通常の実行環境で全体テストを再実行した。
- 2.85の配布ZIPを再生成し、展開後の署名、バージョン、アイコン10サイズとLightroomプラグインの同梱を確認した。 [SwiftViewer.app.zip](/Users/uniuyuni/SwiftProjects/SwiftViewer/SwiftViewer.app.zip)

## カタログの旧 JPEG 互換を廃止（2026-11-29）

- 旧カタログを引き継がない方針に合わせ、JPEG キャッシュの読み書き、再開時の判定、削除処理を外した。通常取り込みと Lightroom 移行のプレビューはともに `Thumbnails/OfflinePreviews.sqlite` を参照する。
- カタログ最適化は未参照の HEIC 行を整理する。同じデータベース内の他カタログから参照されている画像を保持する。メモリキャッシュのクリア後も保存済み HEIC は再読込できる。
- 全体テスト352件で失敗0件、20件スキップ。通常取り込み・再開・オフライン表示、メモリクリア後の再読込、カタログ削除と最適化を検証した。混合耐久テストは120周完走し、別カタログのプレビューを保持した。
- SwiftViewer 2.84 をリリースビルドし、署名と ZIP の整合性を確認した。 [SwiftViewer.app.zip](/Users/uniuyuni/SwiftProjects/SwiftViewer/SwiftViewer.app.zip)

## 通常取り込みの HEIC 統一（2026-11-29）

- 通常取り込み、未作成分の再開、手動再生成を `Thumbnails/OfflinePreviews.sqlite` に統一。1画像につき HEIC を1枚保存し、一覧用は同じ画像から縮小する。カタログ本体の `Catalog.sqlite` は従来どおり。
- 通常取り込みのプレビューサイズ設定は1024／1600／2048／3840pxに対応し、Lightroom 移行分は最大1024px。元画像を読める間は元画像側で表示し、オフライン時は保存済み画像へ切り替える。
- 通常取り込みと Lightroom 移行が HDR 対応の画像読み込みと HEIC 保存を共有する。保存可能な色空間・階調で処理し、保存できなかった場合は未作成件数に反映する。
- 全体テスト355件、失敗0件、既存の20件はスキップ。通常取り込みの1024／1600pxの保存、JPEGを残した未作成分の再開、元画像なしでの一覧・詳細表示を確認。通常取り込み経路の RAF の縦向きも追加検証で成功。実 RAW 大量取り込みベンチマークは未実施。
- SwiftViewer 2.83 のリリースビルド、署名確認、ZIP 整合性確認済み。

## Lightroom オフラインプレビューの本番組み込み（2026-11-29）

- Lightroom プラグイン 1.1 はカタログのパスと写真 ID を JSON に追加する。SwiftViewer は隣接する通常プレビューから、旧 `.lrprev` と新しいサイズ別ファイルを読み取り専用で取得する。写真の向きと既知の ICC 情報を反映する。元画像・移行元データベースへの書き込みは行わない。
- 接続中は一覧と詳細で元画像側を優先し、読み込めない場合に移行済み HEIC を使う。移行時の接続中 RGB は元画像優先。RAW は Lightroom プレビューと元 RAW の埋め込み画像を縮小前の長辺で比較し、同値なら元 RAW を採用する。選んだ候補が読めない場合は別の候補へ切り替える。
- カタログの `Thumbnails/OfflinePreviews.sqlite` に長辺最大1024pxの HEIC を1枚保存し、一覧用はそこから縮小する。SDR は輝度SSIM 0.90を満たす設定を探索する。PQ/HLG は macOS 15以降で10ビットと転送特性・色空間を確認して保存する。保てない階調・色空間は失敗として数える。Smart Preview は移行対象外。
- 取り込みを中止しても既に保存したプレビューは保持される。同じ JSON を再度取り込むと未保存分から再開できる。元画像・Lightroom キャッシュ双方から読めない分と保存失敗は終了時に件数を表示する。
- 読み取り専用で実 Lightroom キャッシュを旧形式・新形式各10件確認し、いずれもデコード成功。本番エンコーダーで前回の実画像80枚を再測定し、全件を保存できた。SQLite の実割当は2,121,728バイトで37万枚換算 **9.81GB**。Apple M1／macOS 15.8.3、最適化ビルドでの品質探索と SQLite 保存を含む直列処理は中央値 **361ms**、95%点 **489ms**。37万件の全件移行時間・容量、実写 HDR の再現性は未計測。検証を行った SDK 文書を参照。 [Adobe Lightroom SDK 写真 API](https://lrc.mcor.dev/modules/LrPhoto.html) · [カタログ API](https://lrc.mcor.dev/modules/LrCatalog.html)
- 全体テストは355件で失敗0件、既存の20件はスキップ。最終差分の Lightroom／HEIC 対象9件の再テストもすべて成功。RAW候補の両側と同値、RGBの優先、縦向き、元画像の接続有無による一覧・詳細の切り替え、再取り込み、Display P3、10ビットPQを確認した。
- リリースビルドで SwiftViewer 2.82 のアプリと ZIP を再生成。アプリ署名と ZIP の整合性、アプリ内の Lightroom プラグイン 1.1 同梱を確認した。

## Lightroom プレビューの圧縮・速度検証（2026-11-28、完了）

**10GB以下、画質の下限、一覧の読み込み速度を同時に重視するなら、今回測った設定では HEIC が有力。** 画質をそろえた HEIC は実割当約8.8GB、JPEG XL は約11.4GB。読み込みでは HEIC が1024pxで約4倍、256pxで約3倍速かった。一方、書き出しは今回の JPEG XL の高速設定が有利だった。

### エンコード・容量・画質

Apple M1、macOS 15.8.3。Lightroom Classic の通常プレビュー索引173,398件から元データをランダムに選び、同じ実画像80枚を長辺1024pxにそろえた。8ビットのプレビューを使い、輝度SSIMを参照JPEGのデコード結果と比較。JPEG XL は libjxl（1スレッド）、HEIC は libheif／x265（fast、4:2:0）。エンコードは1枚ずつ実行した。

| 形式と設定 | SQLite 実割当・37万枚換算 | SSIM 平均／下位10%／最低 | エンコード中央値／95%点 |
|---|---:|---:|---:|
| HEIC 固定 Q25 | 8.83GB | .919／.868／.838 | 71／101 ms |
| **HEIC 写真別、SSIM .90以上** | **8.80GB** | **.909／.902／.900** | **632／877 ms** |
| JPEG XL effort 3、固定 Q20 | 9.56GB | .890／.829／.724 | 29／34 ms |
| JPEG XL effort 3、固定 Q25 | 11.48GB | .909／.856／.783 | 16／18 ms |
| JPEG XL effort 3、写真別、SSIM .90以上 | 11.37GB | .910／.900／.900 | 526／694 ms |
| JPEG XL effort 5、固定 Q30 | 10.86GB | .899／.823／.733 | 112／130 ms |
| JPEG XL effort 5、写真別、SSIM .90以上 | 12.24GB | .910／.900／.900 | 925／1,153 ms |

- 固定設定の時間は圧縮1回。写真別は約6回の圧縮、デコード、SSIM評価を含む。平均時間を37万枚に単純換算すると、HEIC 固定は約7.8時間、JPEG XL Q20 は約3.0時間、写真別では HEIC 約66時間、JPEG XL effort 3 約49時間。並列時の所要時間は未計測。
- 容量は80枚の実データを32回書き込んだ2,560行の SQLite（4KiBページ）の実割当ベース。JPEG XL effort 5 写真別の論理DBサイズは11.54GBで、実割当との差が比較的大きい。換算に既存のカタログ本体、WAL、一時ファイル、別保存サムネイルは含まない。

### デコード・一覧生成

SQLite のページキャッシュが温まった状態で、読み出しから Apple Image I/O でデコードし、sRGB バッファに描画するまでを計測。それぞれ80枚×3回。下表は、他の計測を止めた状態での再測定結果。

| 形式と設定 | 1024px 中央値／95%点 | 256px サムネイル 中央値／95%点 |
|---|---:|---:|
| HEIC 固定 Q25 | 7.0／12.5 ms | 5.1／8.4 ms |
| **HEIC 写真別** | **7.0／10.4 ms** | **5.2／8.7 ms** |
| JPEG XL effort 3、固定 Q20 | 38.5／43.0 ms | 20.9／24.6 ms |
| JPEG XL effort 3、写真別 | 27.9／41.8 ms | 15.7／22.8 ms |

### 判断と残る検証

- 10GBに収めた JPEG XL Q20 は書き出しが速い一方、下位の画質と一覧デコードが不利だった。JPEG XL 全体の性能を示す結果ではなく、今回の libjxl の設定と macOS 標準デコーダーでの比較。
- HEIC を候補に残す場合も、x265 同梱や HEVC の特許条件は配布前に別途確認が必要。別の JPEG XL デコーダーの速度、コールドキャッシュ、実アプリの並列スクロール、HDR／PQ／HLG／高ビット深度／ICC の再現性、37万枚全体での容量は未検証。8ビット画像での SSIM は、色や階調の品質を保証しない。
- 試作、実画像のサンプルコピー、ログはリポジトリ外の [Prototype 計測フォルダ](/Users/uniuyuni/Prototype/swiftviewer-preview-codecs-20261128) に保存した。計測用 Swift をビルドし、Image I/O で全件を実デコードした。

計測ログ [エンコード](/Users/uniuyuni/Prototype/swiftviewer-preview-codecs-20261128/encode.log) · [容量境界](/Users/uniuyuni/Prototype/swiftviewer-preview-codecs-20261128/target.log) · [単独再計測の書き出し](/Users/uniuyuni/Prototype/swiftviewer-preview-codecs-20261128/encode_serial.log) · [単独再計測の読み込み](/Users/uniuyuni/Prototype/swiftviewer-preview-codecs-20261128/decode_serial.log)

## macOS 標準 HEIC の検証（2026-11-28、完了）

**外部エンコーダーを同梱せず、macOS 標準 Image I/O だけで書き出しできた。** 写真別に圧縮を調整すると、長辺1024pxの Lightroom プレビュー80枚がすべて輝度SSIM 0.90以上になり、37万枚換算で **9.82GB**。データ仕様は同梱なしの macOS 標準 HEIC で進めることをユーザーと決定。10GBまでの余裕は約180MB。全件の容量上限と HDR の実画像での確認は残る。

| 方式 | SQLite 実割当の37万枚換算 | SSIM 平均／下位10%／最低 | 圧縮1回 中央値／95%点 | 1024px読み込み 中央値／95%点 | 256px一覧生成 中央値／95%点 |
|---|---:|---:|---:|---:|---:|
| 標準 HEIC 固定 Q18 | 9.12GB | .9094／.8616／.8183 | 27.2／33.0ms | 17.2／24.8ms | 7.3／12.6ms |
| **標準 HEIC 写真別に調整** | **9.82GB** | **.9090／.9011／.9000** | **26.8／33.9ms** | **15.4／21.7ms** | **6.7／13.1ms** |
| 前回の x265 HEIC 写真別（比較用） | 8.80GB | .9090／.9017／.9000 | 69.6／101.8ms | 7.0／10.4ms | 5.2／8.7ms |

- Apple M1、macOS 15.8.3。前回の実画像80枚を使用。Swift の標準 Image I/O を `pixi run` でビルド・実行。画質は Python スクリプトで計測。圧縮時間は選ばれた設定での1回分。品質探索込みの移行時間は未計測。読み込みは温まった SQLite から Image I/O のデコード・描画まで、各80枚×3回。容量は実データを32回格納した2,560行の4KiBページ SQLite の実割当を外挿した値。WAL、既存カタログ、別保存のサムネイルは含まない。
- 16ビット入力の PQ・HLG グレースケールのランプを、Image I/O の ISO HDR 指定で書き出し、各5設定でファイル・デコードとも10ビットと転送特性の保持を確認。品質25では1024段階中904段階で、黒・白の端点にもずれが出た。品質80では1023段階で両端を保持、品質100では1024段階を確認。SDR と同じ圧縮設定を HDR に流用する判断は保留。実写 HDR、広色域の彩度・ICC、macOS 14 の HDR 書き込み互換性、配布ライセンスは未確認。
- スクリプトと測定ログは [Prototype の標準HEIC計測](/Users/uniuyuni/Prototype/swiftviewer-preview-codecs-20261128/native-heic) に保存。詳細は [画質・容量](/Users/uniuyuni/Prototype/swiftviewer-preview-codecs-20261128/native-heic/score-fine.log)、[読み込み](/Users/uniuyuni/Prototype/swiftviewer-preview-codecs-20261128/native-heic/read-fine.log)、[10ビット出力](/Users/uniuyuni/Prototype/swiftviewer-preview-codecs-20261128/native-heic/write.log)。SwiftViewer 本体は変更なし。

## Lightroom 移行時のプレビュー採用順（2026-11-28、事前検証完了）

- 元ファイルにアクセスできる間は、移行時に保存したオフライン画像より元ファイル側の表示経路を優先する。利用できない場合は保存済みオフラインプレビューを使う。
- RAW のプレビュー生成では、元ファイルの埋め込みプレビューと Lightroom の保存プレビューを写真ごとに比較し、Lightroom 側に表示に有効な品質の優位がある場合はそちらを使う。元RAWのパスやデータは保持する。優位の判定では、意図した現像・トリミング、向き、色・階調、目的の表示サイズで残る細部を考慮する。画素数は候補の絞り込みに使う。等しいか判断できない場合は元ファイル由来を既定とする案。
- 元画像が接続されている実カタログから RAF・PEF・DNG を各12枚抽出し、両プレビューをデコードして比較した。結果は以下のとおり。

| RAW | Lightroom 側の長辺が大きい | 埋め込み側の長辺が大きい | 長辺が同じ |
|---|---:|---:|---:|
| RAF | 2 | 7 | 3 |
| PEF | 0 | 11 | 1 |
| DNG | 6 | 6 | 0 |
| 合計 | 8 | 24 | 4 |

- 1024pxで3組の切り出しを目視。埋め込み720pxのDNGではLightroomの1024px版に葉や枝の細部が残った。Lightroomが1024pxのRAFでは、4416pxの埋め込み側に石の細部がやや残った。Lightroomが7728px、埋め込みが4416pxのRAFでは1024px表示で明確な差が出なかった。全36枚の画質を目視判定したものではない。RAWセンサーのフル現像、HDR・ICCの忠実性、他機種は未検証。
- 接続しているサンプルのLightroomキャッシュは、従来の単一 `.lrprev` と異なり、同じキーに `_320` や `_1024` などのサイズ別ファイルがあった。将来の取り込みでは両方の形式に対応し、`ImageCacheEntry` の向き情報を反映する。JPEG自体の向きだけでは縦横が一致しない写真を確認済み。
- [計測ログ](/Users/uniuyuni/Prototype/swiftviewer-preview-codecs-20261128/raw-preview/compare.log) · [1024px基準の比較画像](/Users/uniuyuni/Prototype/swiftviewer-preview-codecs-20261128/raw-preview/same-display-scale.jpg)。作業は読み取り専用の事前計測。SwiftViewerとLightroomのカタログは変更していない。

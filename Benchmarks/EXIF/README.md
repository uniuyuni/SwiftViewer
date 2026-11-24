# RAW メタデータ読み込み比較

SwiftViewer のメタデータ取得方式を比較する独立プログラムです。読み込み対象には raw.pixls.us の公開試料を使い、SHA-256 を検証します。Mamiya ZD の MEF は rawsamples.ch から転載された CC BY-NC-SA 4.0 の試料です。ほかは CC0 です。SwiftViewer が ExifTool に要求するタグは、本体ソースの `exifTags` から読み取ります。

## macOS で実行

ExifTool、BMFF が有効な Exiv2 の開発ライブラリ、Xcode コマンドラインツール、Python 3.11 以降が必要です。試験時は ExifTool 13.42、Exiv2 0.28.9、EXIFKit のコミット `080a123a411c19b5e3e66b7a983eeaf99482e24a` を使用しました。

リポジトリのルートで以下を実行します。必要に応じて `exiv_prefix` に Exiv2 のヘッダーとライブラリを含むディレクトリを指定します。

```sh
set -e
bench="$PWD/.build/exif-benchmark"
exiv_prefix="$(brew --prefix exiv2)"
mkdir -p "$bench/swiftlib"
git clone https://github.com/injekim/EXIFKit.git "$bench/EXIFKit"
git -C "$bench/EXIFKit" checkout 080a123a411c19b5e3e66b7a983eeaf99482e24a
swiftc -O -swift-version 6 -module-cache-path "$bench/clang-cache" \
    -emit-library -emit-module -module-name EXIFKit "$bench"/EXIFKit/Sources/EXIFKit/*.swift \
    -o "$bench/swiftlib/libEXIFKit.dylib" \
    -Xlinker -install_name -Xlinker "$bench/swiftlib/libEXIFKit.dylib"
swiftc -O -module-cache-path "$bench/clang-cache" -I "$bench/swiftlib" -L "$bench/swiftlib" \
    -lEXIFKit Benchmarks/EXIF/read_swift.swift -o "$bench/read_swift"
clang++ -std=c++17 -O2 -I "$exiv_prefix/include" -L "$exiv_prefix/lib" \
    Benchmarks/EXIF/read_exiv2.cpp -lexiv2 -o "$bench/read_exiv2"
"$exiv_prefix/bin/exiv2" --version --verbose --grep bmff
python3 Benchmarks/EXIF/fetch_samples.py "$bench/samples"
mkdir -p "$bench/fixtures"
for f in 2671.dng 4696.cr3 3918.raf; do
    cp "$bench/samples/$f" "$bench/fixtures/$f"
    exiftool -overwrite_original -XMP:Rating=4 -XMP:Label=Red -XMP:Subject=SwiftViewerTest \
        -XMP:Title=TestTitle -XMP:Description=TestCaption "$bench/fixtures/$f"
done
python3 Benchmarks/EXIF/compare.py --samples "$bench/samples" --swift "$bench/read_swift" \
    --exiv2 "$bench/read_exiv2" --fixtures "$bench/fixtures" --output "$bench/result.json" \
    | tee "$bench/result.log"
```

各方式を4ワーカーで1,200回読み込み、3回分の中央値を出します。時計はプロセス起動と結果の受け渡しを含みます。ImageIOとEXIFKitはSwiftワーカー、Exiv2はC++ワーカーからライブラリを呼びます。ExifToolは現在の200件バッチ、常駐、`-fast`、`-fast2` の4通りです。比較項目の数値は分数表記を正規化して比較します。XMP試料は読み取れた値を記録し、速度測定の入力には含めません。入力を繰り返すため、測定値にはOSのファイルキャッシュが効きます。

## ExifToolのPerl APIとCからの組み込み

同じ公開RAWを使い、CLIの200件バッチ、常駐CLI、`/usr/bin/perl`による`Image::ExifTool`の直接呼び出し、`libperl`をリンクしたCホストを比較します。Cホスト内でPerlを実行します。ベンチマークは各方式のプロセス起動とJSONの受け渡しを含めます。XMP補助試料のタグも照合します。

```sh
set -e
bench="$PWD/.build/exif-benchmark"
perl_bench="$bench/perl-api"
mkdir -p "$perl_bench"
for version in 13.64 13.42; do
    git clone --depth 1 --branch "$version" https://github.com/exiftool/exiftool.git \
        "$perl_bench/exiftool-$version"
done
sdk="$(xcrun --show-sdk-path)"
perl_core="$(/usr/bin/perl -MConfig -e 'print "$Config{archlibexp}/CORE"')"
clang -O2 -isystem "$sdk$perl_core" -L"$sdk$perl_core" -lperl \
    Benchmarks/EXIF/embed_perl.c -o "$perl_bench/embed_perl"
/usr/bin/perl -I"$perl_bench/exiftool-13.64/lib" -c Benchmarks/EXIF/read_perl_api.pl
python3 -B Benchmarks/EXIF/compare_perl.py --samples "$bench/samples" --fixtures "$bench/fixtures" \
    --checkout "$perl_bench/exiftool-13.64" --previous "$perl_bench/exiftool-13.42" \
    --embed "$perl_bench/embed_perl" --output "$perl_bench/result.json"
```

`--ids 3918 895 2414 4696 --count 2000 --runs 1`を追加すると、前回の取り込み計測で使った4機種を同じ件数で再試験できます。Perl APIはSwiftViewerが要求するタグに限定してCLIと同じ出力を再現します。このC試作はローカルSDKとシステムの`libperl`を使用します。配布用ランタイムや書き込み機能の検証には別の試験が必要です。

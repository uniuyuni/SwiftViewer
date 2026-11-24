"""Measure ExifTool CLI, direct Perl API, and a C host embedding libperl."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import re
import statistics
import subprocess
import time

from compare import ROOT, TAGS, exiftool

PERL_WORKER = ROOT / "Benchmarks/EXIF/read_perl_api.pl"

def api(paths, interpreter, checkout):
    command = [str(interpreter), "-I" + str(checkout / "lib"), str(PERL_WORKER), *TAGS]
    payload = "".join(json.dumps(path) + "\n" for path in paths)
    result = subprocess.run(command, input=payload, text=True, capture_output=True,
                            timeout=180, check=True)
    return [json.loads(line) for line in result.stdout.splitlines()]

def compare_rows(paths, expected, received):
    if len(paths) != len(expected) or len(expected) != len(received):
        raise ValueError("要求数と回答数が一致しません")
    return [
        {"file": str(Path(path).parent.name + "/" + Path(path).name),
         "tags": sorted(key for key in a.keys() | b.keys() if a.get(key) != b.get(key))}
        for path, a, b in zip(paths, expected, received) if a != b
    ]

def measure(paths, read, workers):
    batches = [paths[index::workers] for index in range(workers)]
    start = time.perf_counter()
    with ThreadPoolExecutor(max_workers=workers) as pool:
        output = list(pool.map(read, batches))
    elapsed = time.perf_counter() - start
    rows = [{} for _ in paths]
    for index, batch in enumerate(output):
        assert [row.get("SourceFile") for row in batch] == batches[index]
        rows[index::workers] = batch
    return elapsed, rows

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checkout", required=True, type=Path)
    parser.add_argument("--previous", type=Path)
    parser.add_argument("--embed", required=True, type=Path)
    parser.add_argument("--samples", required=True, type=Path)
    parser.add_argument("--fixtures", type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--count", type=int, default=1200)
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--ids", nargs="+", type=int)
    args = parser.parse_args()
    if args.count < 4 or args.runs < 1:
        parser.error("読み込み件数は4以上、繰り返し回数は1以上が必要です")
    checkout = args.checkout.resolve()
    candidates = sorted(path for path in args.samples.resolve().iterdir() if re.fullmatch(r"\d+\.[a-z0-9]+", path.name))
    if args.ids:
        candidates = [path for path in candidates if int(path.stem) in args.ids]
        assert len(candidates) == len(set(args.ids)), "指定した試料が見つかりません"
    assert candidates, "試料が見つかりません"
    fixtures = sorted(args.fixtures.resolve().glob("*.*")) if args.fixtures else []
    inputs = [str(path) for path in candidates + fixtures]

    def cli(paths, source=checkout, mode="ExifTool"):
        return exiftool(paths, mode, str(source / "exiftool"))

    readers = {
        "CLI 200件バッチ": cli,
        "CLI 常駐": lambda paths: cli(paths, mode="ExifTool 常駐"),
        "Perl API": lambda paths: api(paths, "/usr/bin/perl", checkout),
        "C + libperl": lambda paths: api(paths, args.embed.resolve(), checkout),
    }
    if args.previous:
        readers["旧版CLI"] = lambda paths: cli(paths, source=args.previous.resolve())

    expected = cli(inputs)
    differences = {}
    for name, reader in readers.items():
        differences[name] = compare_rows(inputs, expected, reader(inputs))
        print(name, "現行タグセットの差分", differences[name], flush=True)
    assert all(not differences[name] for name in readers if name != "旧版CLI")
    by_file = dict(zip(inputs, expected))
    work = [str(candidates[index % len(candidates)]) for index in range(args.count)]
    times = {name: [] for name in readers}
    modes = list(readers)

    for iteration in range(args.runs):
        offset = iteration % len(modes)
        for name in modes[offset:] + modes[:offset]:
            elapsed, rows = measure(work, readers[name], workers=4)
            if name != "旧版CLI":
                assert not compare_rows(work, [by_file[path] for path in work], rows), name
            times[name].append(elapsed)
            print(f"{iteration + 1} 周目 {name}: {elapsed:.3f} 秒", flush=True)
    for name, values in times.items():
        print(f"{name}: 中央値 {statistics.median(values):.3f} 秒", flush=True)
    args.output.write_text(json.dumps({
        "inputs": inputs, "tags": TAGS, "count": args.count, "workers": 4,
        "times": times, "differences": differences
    }, ensure_ascii=False, indent=2) + "\n")

if __name__ == "__main__":
    main()

"""Compare camera RAW metadata readers without changing SwiftViewer."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from fractions import Fraction
import json
import math
from pathlib import Path
import re
import statistics
import subprocess
import time

ROOT = Path(__file__).resolve().parents[2]
READER = ROOT / "Sources/SwiftViewerCore/Infrastructure/ImageProcessing/ExifReader.swift"
TAGS = re.findall(r'"(-[^"]+)"', READER.read_text().split("private let exifTags = [", 1)[1].split("\n    ]", 1)[0])
NATIVE = ["ImageIO", "ImageIO+XMP", "EXIFKit", "EXIFKit mmap", "Exiv2"]
TOOL = ["ExifTool", "ExifTool 常駐", "ExifTool -fast", "ExifTool -fast2"]
FIELDS = ["Make", "Model", "DateTimeOriginal", "Orientation", "ISO", "FNumber", "ExposureTime", "FocalLength", "LensModel", "SerialNumber"]
XMP = ["Rating", "Label", "Subject", "Title", "Description"]

def exiftool(paths, mode, executable):
    flags = ["-j", "-struct", *TAGS]
    if mode.endswith("-fast"):
        flags.insert(0, "-fast")
    elif mode.endswith("-fast2"):
        flags.insert(0, "-fast2")
    command = [executable]
    if mode != "ExifTool 常駐":
        rows = []
        for start in range(0, len(paths), 200):
            result = subprocess.run(command + flags + paths[start:start + 200],
                                    stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=90)
            rows.extend(json.loads(result.stdout))
        return rows

    with subprocess.Popen(command + ["-stay_open", "True", "-@", "-"], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as proc:
        rows = []
        try:
            for start in range(0, len(paths), 200):
                token = str(start + 1)
                args = flags + paths[start:start + 200] + ["-execute" + token]
                proc.stdin.write(("\n".join(args) + "\n").encode())
                proc.stdin.flush()
                result = []
                while line := proc.stdout.readline():
                    if line.strip() == f"{{ready{token}}}".encode():
                        break
                    result.append(line)
                else:
                    raise RuntimeError("ExifTool の常駐プロセスが終了しました")
                rows.extend(json.loads(b"".join(result)))
        finally:
            proc.stdin.write(b"-stay_open\nFalse\n")
            proc.stdin.flush()
        return rows

def native(paths, mode, config):
    is_exiv = mode == "Exiv2"
    command = [config.exiv2] if is_exiv else [config.swift, mode]
    payload = "\n".join(paths) + "\n"
    process = subprocess.run(command, input=payload, text=True, stdout=subprocess.PIPE,
                             stderr=subprocess.DEVNULL, check=True, timeout=120)
    if not is_exiv:
        return [json.loads(line) for line in process.stdout.splitlines()]
    rows = []
    for line in process.stdout.splitlines():
        values = line.rstrip("\t").split("\t")
        rows.append(dict(zip(values[::2], values[1::2])))
    return rows

def read(paths, mode, config, workers):
    def run(batch):
        if mode in TOOL:
            return exiftool(batch, mode, config.exiftool)
        return native(batch, mode, config)
    with ThreadPoolExecutor(max_workers=workers) as pool:
        batches = [paths[index::workers] for index in range(workers)]
        values = list(pool.map(run, batches))
    result = [{} for _ in paths]
    for offset, rows in enumerate(values):
        assert len(rows) == len(batches[offset]), (mode, len(rows), len(batches[offset]))
        if mode in TOOL:
            for row, path in zip(rows, batches[offset]):
                assert row["SourceFile"] == path, (row["SourceFile"], path)
        result[offset::workers] = rows
    return result

def nonempty(row, field):
    value = row.get(field)
    if value is None:
        return False
    if field == "ISO":
        return any(int(part) > 0 for part in re.findall(r"\d+", str(value)))
    return bool(str(value).strip())

def equivalent(field, expected, actual):
    if field == "ISO":
        pos = lambda value: [int(n) for n in re.findall(r"\d+", str(value)) if int(n) > 0]
        a, b = pos(expected), pos(actual)
        return bool(a and b and a[-1] == b[-1])
    if field in {"FNumber", "ExposureTime", "FocalLength", "Orientation"}:
        try:
            return math.isclose(float(Fraction(str(expected))), float(Fraction(str(actual))), rel_tol=.001)
        except ValueError:
            return False
    return " ".join(str(expected).split()).casefold() == " ".join(str(actual).split()).casefold()

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--samples", required=True, type=Path)
    parser.add_argument("--swift", required=True)
    parser.add_argument("--exiv2", required=True, help="compiled read_exiv2 path")
    parser.add_argument("--exiftool", default="exiftool")
    parser.add_argument("--count", type=int, default=1200)
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--workers", type=int, default=4)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--fixtures", type=Path)
    parser.add_argument("--modes", nargs="+", choices=TOOL + NATIVE + ["ImageIO+XMP+ISO"],
                        help="測定する方式。ExifTool の現行条件は比較基準として含まれる")
    parser.add_argument("--ids", nargs="+", type=int, help="指定した raw.pixls.us の試料IDのみ使う")
    config = parser.parse_args()
    if min(config.count, config.runs, config.workers) <= 0 or config.workers > config.count:
        parser.error("件数、繰り返し、並列数は正で、並列数は件数以下にしてください")
    samples = sorted(path for path in config.samples.resolve().iterdir() if re.fullmatch(r"\d+\.[a-z0-9]+", path.name))
    if config.ids:
        samples = [path for path in samples if int(path.stem) in config.ids]
        assert len(samples) == len(set(config.ids)), "指定した試料が見つかりません"
    paths = list(map(str, samples))
    if not paths:
        parser.error("RAW 試料が見つかりません")
    fixtures = sorted(config.fixtures.resolve().glob("*.*")) if config.fixtures else []
    fixture_paths = [str(path) for path in fixtures]
    modes = ["ExifTool", *(mode for mode in config.modes if mode != "ExifTool")] if config.modes else TOOL + NATIVE
    coverage = {mode: read(paths + fixture_paths, mode, config, workers=1) for mode in modes}
    baseline = coverage["ExifTool"]
    report = {"samples": [path.name for path in samples + fixtures], "coverage": coverage, "times": {},
              "settings": {"count": config.count, "runs": config.runs, "workers": config.workers}, "comparison": {}}
    for mode, rows in coverage.items():
        summary = {}
        for field in FIELDS:
            total = matching = different = missing = 0
            for expected, actual in zip(baseline[:len(paths)], rows):
                if nonempty(expected, field):
                    total += 1
                    if not nonempty(actual, field):
                        missing += 1
                    elif equivalent(field, expected[field], actual[field]):
                        matching += 1
                    else:
                        different += 1
            summary[field] = [matching, different, missing, total]
        have_model = sum(nonempty(row, "Model") for row in rows[:len(paths)])
        report["comparison"][mode] = {"model": have_model, "fields": summary}
        print(mode, "機種", have_model, "/", len(paths), "各項目の一致・差異・欠損・比較数", summary, flush=True)
    for mode in (mode for mode in TOOL[1:] if mode in coverage):
        differences = []
        for file, expected, actual in zip(report["samples"], baseline, coverage[mode]):
            fields = sorted(key for key in expected.keys() | actual.keys() if expected.get(key) != actual.get(key))
            if fields:
                differences.append({"file": file, "fields": fields})
        report["comparison"][mode]["fullTagDifferences"] = differences
        print(mode, "ExifTool の全出力との差", differences, flush=True)
    for offset, path in enumerate(fixtures, start=len(paths)):
        print("XMP 試料", path.name, {mode: {key: rows[offset][key] for key in XMP if key in rows[offset]}
                                   for mode, rows in coverage.items()}, flush=True)
    work = [paths[index % len(paths)] for index in range(config.count)]
    report["times"] = {mode: [] for mode in modes}
    for iteration in range(config.runs):
        for mode in modes[iteration:] + modes[:iteration]:
            start = time.perf_counter()
            rows = read(work, mode, config, config.workers)
            elapsed = time.perf_counter() - start
            assert len(rows) == config.count
            report["times"][mode].append(elapsed)
            print(f"{iteration + 1} 周目 {mode}: {elapsed:.3f} 秒", flush=True)
    for mode, durations in report["times"].items():
        print(f"{mode}: 中央値 {statistics.median(durations):.3f} 秒", flush=True)
    config.output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")

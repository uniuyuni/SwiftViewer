"""Download and verify the public camera RAW benchmark corpus."""
import concurrent.futures
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
from urllib.parse import quote

formats = "3fr arw cr2 cr3 crw dcr dng erf fff gpr iiq kdc mef mos mrw nef nrw orf pef raf raw rw2 rwl sr2 srf srw x3f".split()
extra = {3918, 895, 2414, 4696}
directory = Path(sys.argv[1]).resolve()
directory.mkdir(parents=True, exist_ok=True)
index = directory / "repository.json"
if not index.exists():
    subprocess.run(["curl", "-fLsS", "https://raw.pixls.us/json/getrepository.php", "-o", str(index)], check=True)
groups = {extension: [] for extension in formats}
extras = []
for row in json.loads(index.read_text())["data"]:
    link = re.search(r"href='([^']+/getfile.php/(\d+)/nice/[^']+)'[^>]*>[^<]+\.([\w]+)</a>", row[7], re.I)
    size = re.search(r"\((\d+(?:\.\d+)?)(MB|KB)\)", row[7], re.I)
    sha = re.search(r"\b[0-9a-f]{64}\b", row[7])
    if not (link and size and sha):
        continue
    license_url = row[5]
    if not ("creativecommons.org/publicdomain/zero/" in license_url
            or (int(link[2]) == 562 and "creativecommons.org/licenses/by-nc-sa/4.0/" in license_url)):
        continue
    extension = link[3].lower()
    if extension not in groups or (extension == "raw" and row[0] == "RaspberryPi"):
        continue
    entry = (float(size[1]) * (1 if size[2].upper() == "MB" else .001),
             int(link[2]), extension, quote(link[1], safe=":/%"), sha[0], row[0], row[1])
    groups[extension].append(entry)
    if entry[1] in extra:
        extras.append(entry)

selected = {entry[1]: entry for entry in [min(files) for files in groups.values() if files] + extras}

def download(entry):
    _, ident, ext, url, sha, maker, model = entry
    destination = directory / f"{ident}.{ext}"
    def checksum():
        with destination.open("rb") as source:
            return hashlib.file_digest(source, "sha256").hexdigest()
    if not destination.exists() or checksum() != sha:
        subprocess.run(["curl", "-fLsS", "--retry", "2", "--max-time", "180", url, "-o", str(destination)], check=True)
    if checksum() != sha:
        raise ValueError(f"SHA-256 不一致: {destination}")
    license_name = "CC BY-NC-SA 4.0" if ident == 562 else "CC0"
    print(f"{destination.name} {maker} {model} ({license_name})", flush=True)

with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
    list(pool.map(download, sorted(selected.values(), key=lambda entry: entry[1])))
print("公開サンプルなし:", ", ".join(key for key, values in groups.items() if not values))

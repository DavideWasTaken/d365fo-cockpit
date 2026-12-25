"""Extracts the standard X++ source from the LCS application package.

    python -I extract_standard.py <package.zip> <root>\\versions\\<version>\\PackagesLocalDirectory

Skips test modules and keeps only the en-US and it labels, to save space.
"""
import io
import os
import re
import sys
import zipfile
from concurrent.futures import ProcessPoolExecutor

LANGUAGES = {"en-us", "it"}
MODULE = re.compile(r"AOSService/Packages/files/dynamicsax-(.+)-develop\.[\d.]+\.zip$", re.I)
LABELS = re.compile(r"/LabelResources/([^/]+)/", re.I)


def norm(name):
    return name.replace("\\", "/")


def extract(args):
    package, entry, dest = args
    with zipfile.ZipFile(package) as z:
        module = zipfile.ZipFile(io.BytesIO(z.read(entry)))
    descriptor = next((n for n in module.namelist() if re.search(r"(^|/)Descriptor/[^/]+\.xml$", norm(n), re.I)), None)
    if not descriptor:
        return entry, 0, 0
    name = re.search(rb"<ModelModule>([^<]+)</ModelModule>", module.read(descriptor))
    if not name or not re.fullmatch(rb"[\w .-]+", name[1]):
        raise ValueError(f"Invalid ModelModule in {entry}")
    target = os.path.realpath(os.path.join(dest, name[1].decode()))
    files = size = 0
    folders = set()
    for i in module.infolist():
        n = norm(i.filename)
        language = LABELS.search("/" + n)
        if i.is_dir() or (language and language[1].lower() not in LANGUAGES):
            continue
        p = os.path.realpath(os.path.join(target, n))
        if not p.startswith(target + os.sep):
            raise ValueError(f"Invalid path in {entry}: {n}")
        d = os.path.dirname(p)
        if d not in folders:
            os.makedirs("\\\\?\\" + d, exist_ok=True)
            folders.add(d)
        with open("\\\\?\\" + p, "wb") as f:
            f.write(module.read(i))
        files += 1
        size += i.file_size
    return name[1].decode(), files, size


if __name__ == "__main__":
    package, dest = sys.argv[1:3]
    with zipfile.ZipFile(package) as z:
        entries = sorted(
            (i for i in z.infolist() if (m := MODULE.search(norm(i.filename))) and not re.search("tests?$|testessentials", m[1], re.I)),
            key=lambda i: -i.file_size,
        )
    if not entries:
        sys.exit("No standard source in this package.")
    with ProcessPoolExecutor(6) as pool:
        results = list(pool.map(extract, [(package, i.filename, dest) for i in entries]))
    print(f"{len(results)} modules, {sum(e[1] for e in results)} files, {sum(e[2] for e in results) / 2**30:.2f} GB")
    empty = [e[0] for e in results if not e[1]]
    if empty:
        print("No descriptor:", ", ".join(os.path.basename(norm(v)) for v in empty))

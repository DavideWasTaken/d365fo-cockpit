"""Extracts the binaries that run Dynamics from the LCS application package.

    python -I extract_runtime.py <package.zip> <root>\\versions\\<version>\\runtime

Needed only to synchronize a database and run tests. Skips Microsoft's own test modules and what depends on them. About 13 GB.
"""
import io
import os
import re
import sys
import zipfile
from concurrent.futures import ProcessPoolExecutor

ENTRY = re.compile(r"AOSService/Packages/files/dynamicsax-(.+?)\.[\d.]+\.zip$", re.I)
SKIP = re.compile(r"-(develop|compile|formadaptor)$|tests?$|formadaptor$|^atl|testcommon$|^demodata|^fleetmanagement"
                  r"|^scmteststaging$|^apptroubleshooting(testsextension|internalinitialization)$|^performancetool$", re.I)
SETTINGS = "AOSService/Code/web.config"   # the official list of AOS settings
SHARED = {"framework-bin": "bin", "framework-plugins": "Plugins", "framework-staticmetadata": "StaticMetadata"}


def is_dotnet(data):
    """True when the PE file has a CLR header."""
    pe = int.from_bytes(data[60:64], "little")
    plus = data[pe + 24:pe + 26] == b"\x0b\x02"
    return any(data[pe + 24 + (112 if plus else 96) + 14 * 8:][:8])


def norm(name):
    return name.replace("\\", "/")


def module_name(package, entry):
    with zipfile.ZipFile(package) as z:
        source = zipfile.ZipFile(io.BytesIO(z.read(entry)))
    descriptor = next(n for n in source.namelist() if re.search(r"(^|/)Descriptor/[^/]+\.xml$", norm(n), re.I))
    name = re.search(rb"<ModelModule>([\w .-]+)</ModelModule>", source.read(descriptor))
    return name[1].decode()


def extract(args):
    package, entry, source_entry, folder, dest = args
    folder = folder or module_name(package, source_entry)
    target = os.path.realpath(os.path.join(dest, folder))
    with zipfile.ZipFile(package) as z:
        module = zipfile.ZipFile(io.BytesIO(z.read(entry)))
    files = size = 0
    folders = set()
    for i in module.infolist():
        if i.is_dir():
            continue
        p = os.path.realpath(os.path.join(target, norm(i.filename)))
        if not p.startswith(target + os.sep):
            raise ValueError(f"Invalid path in {entry}: {i.filename}")
        d = os.path.dirname(p)
        if d not in folders:
            os.makedirs("\\\\?\\" + d, exist_ok=True)
            folders.add(d)
        with open("\\\\?\\" + p, "wb") as f:
            f.write(module.read(i))
        files += 1
        size += i.file_size
    return folder, files, size


if __name__ == "__main__":
    package, dest = sys.argv[1:3]
    with zipfile.ZipFile(package) as z:
        entries = {m[1].lower(): i for i in z.infolist() if (m := ENTRY.search(norm(i.filename)))}
    jobs = []
    for name, entry in entries.items():
        source = entries.get(name + "-develop")
        if name in SHARED or (source and not SKIP.search(name)):
            jobs.append((entry.file_size, (package, entry.filename, source and source.filename, SHARED.get(name), dest)))
    if not jobs:
        sys.exit("No runtime in this package.")
    os.makedirs(dest, exist_ok=True)
    with zipfile.ZipFile(package) as z, open(os.path.join(dest, "aos-settings.config"), "wb") as f:
        f.write(z.read(next(i for i in z.infolist() if norm(i.filename) == SETTINGS)))
    with ProcessPoolExecutor(4) as pool:
        results = list(pool.map(extract, [j for _, j in sorted(jobs, key=lambda j: -j[0])]))
    # The web server's own folder holds libraries the test runner needs too. Only what "bin" lacks,
    # and only .NET ones: its old Visual C++ files would hide the Windows ones and break the SQL Server driver.
    with zipfile.ZipFile(package) as z:
        for i in z.infolist():
            name = re.fullmatch(r"AOSService/Code/bin/([^/]+\.dll)", norm(i.filename), re.I)
            path = name and os.path.join(dest, "bin", os.path.basename(name[1]))
            if path and not os.path.exists(path):
                data = z.read(i)
                if is_dotnet(data):
                    with open(path, "wb") as f:
                        f.write(data)
    print(f"{len(results)} modules, {sum(r[1] for r in results)} files, {sum(r[2] for r in results) / 2**30:.2f} GB")

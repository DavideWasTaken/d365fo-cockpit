"""Extracts the Dynamics web site from the LCS application package. About 0.8 GB.

    python -I extract_website.py <package.zip> <root>\\versions\\<version>\\webroot
"""
import os
import shutil
import sys
import zipfile

PREFIX = "AOSService/Code/"

if __name__ == "__main__":
    package, dest = sys.argv[1:3]
    root = os.path.realpath(dest)
    count = 0
    with zipfile.ZipFile(package) as z:
        for i in z.infolist():
            name = i.filename.replace("\\", "/")
            if i.is_dir() or not name.startswith(PREFIX):
                continue
            p = os.path.realpath(os.path.join(root, name[len(PREFIX):]))
            if not p.startswith(root + os.sep):
                raise ValueError(f"Invalid path: {name}")
            os.makedirs("\\\\?\\" + os.path.dirname(p), exist_ok=True)
            with z.open(i) as source, open("\\\\?\\" + p, "wb") as target:
                shutil.copyfileobj(source, target)
            count += 1
    if not count:
        sys.exit("No web site in this package.")
    print(f"{count} files")

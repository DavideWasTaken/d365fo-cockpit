"""Estrae il sorgente X++ standard dal pacchetto applicativo LCS.

    python -I estrai_standard.py <pacchetto.zip> <cartella destinazione>

Esclude i moduli di test e tiene solo le etichette in en-US e it, per ridurre lo spazio.
"""
import io
import os
import re
import sys
import zipfile
from concurrent.futures import ProcessPoolExecutor

LINGUE = {"en-us", "it"}
MODULO = re.compile(r"AOSService/Packages/files/dynamicsax-(.+)-develop\.[\d.]+\.zip$", re.I)
ETICHETTE = re.compile(r"/LabelResources/([^/]+)/", re.I)


def norm(nome):
    return nome.replace("\\", "/")


def estrai(args):
    pacchetto, voce, dest = args
    with zipfile.ZipFile(pacchetto) as z:
        modulo = zipfile.ZipFile(io.BytesIO(z.read(voce)))
    descriptor = next((n for n in modulo.namelist() if re.search(r"(^|/)Descriptor/[^/]+\.xml$", norm(n), re.I)), None)
    if not descriptor:
        return voce, 0, 0
    nome = re.search(rb"<ModelModule>([^<]+)</ModelModule>", modulo.read(descriptor))
    if not nome or not re.fullmatch(rb"[\w .-]+", nome[1]):
        raise ValueError(f"ModelModule non valido in {voce}")
    radice = os.path.realpath(os.path.join(dest, nome[1].decode()))
    file = byte = 0
    cartelle = set()
    for i in modulo.infolist():
        n = norm(i.filename)
        lingua = ETICHETTE.search("/" + n)
        if i.is_dir() or (lingua and lingua[1].lower() not in LINGUE):
            continue
        p = os.path.realpath(os.path.join(radice, n))
        if not p.startswith(radice + os.sep):
            raise ValueError(f"Percorso non valido in {voce}: {n}")
        d = os.path.dirname(p)
        if d not in cartelle:
            os.makedirs("\\\\?\\" + d, exist_ok=True)
            cartelle.add(d)
        with open("\\\\?\\" + p, "wb") as f:
            f.write(modulo.read(i))
        file += 1
        byte += i.file_size
    return nome[1].decode(), file, byte


if __name__ == "__main__":
    pacchetto, dest = sys.argv[1:3]
    with zipfile.ZipFile(pacchetto) as z:
        voci = sorted(
            (i for i in z.infolist() if (m := MODULO.search(norm(i.filename))) and not re.search("tests?$|testessentials", m[1], re.I)),
            key=lambda i: -i.file_size,
        )
    if not voci:
        sys.exit("Nessun sorgente standard nel pacchetto.")
    with ProcessPoolExecutor(6) as pool:
        esiti = list(pool.map(estrai, [(pacchetto, i.filename, dest) for i in voci]))
    print(f"{len(esiti)} moduli, {sum(e[1] for e in esiti)} file, {sum(e[2] for e in esiti) / 2**30:.2f} GB")
    vuoti = [e[0] for e in esiti if not e[1]]
    if vuoti:
        print("Senza descriptor:", ", ".join(os.path.basename(norm(v)) for v in vuoti))

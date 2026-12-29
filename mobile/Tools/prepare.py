"""Run on the build Mac with NumPy and SciPy. Xcode builds are offline."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import zipfile

import numpy as np

MOBILE = Path(__file__).resolve().parents[1]
ROOT = MOBILE.parent
BUILD = ROOT / "build/ios"


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def fetch(item):
    path = BUILD / "downloads" / item["file"]
    path.parent.mkdir(parents=True, exist_ok=True)
    if not path.exists():
        tmp = path.with_suffix(".pending")
        subprocess.run(["curl", "--fail", "--location", "--proto", "=https",
                        "--retry", "2", "--max-time", "180", item["url"], "-o", tmp], check=True)
        if sha(tmp) != item["sha256"]:
            raise RuntimeError(f"Checksum mismatch: {tmp}")
        tmp.replace(path)
    if sha(path) != item["sha256"]:
        raise RuntimeError(f"Corrupt dependency, remove and retry: {path}")
    print("Verified", path.name)
    return path


def dependencies():
    items = json.loads((MOBILE / "Locks/ios.json").read_text())
    files = [(item.get("sdk"), fetch(item)) for item in items]
    with tempfile.TemporaryDirectory(dir=BUILD) as name:
        stage = Path(name)
        subprocess.run(["/usr/bin/tar", "-xzf", files[0][1], "-C", stage], check=True)
        # Do not ship CPython's test suite, host tools, example extensions or pip.
        xc = stage / "Python.xcframework"
        for name in ("test", "idlelib", "tkinter", "ensurepip"):
            shutil.rmtree(xc / "lib/python3.14" / name, ignore_errors=True)
        for ext in xc.rglob("*.so"):
            if ext.name.startswith(("_test", "xx", "_xx", "_ctypes_test", "_remote_debugging")):
                ext.unlink()
        for sdk in ("iphoneos", "iphonesimulator"):
            for target, path in files[1:]:
                if target and target != sdk:
                    continue
                with zipfile.ZipFile(path) as wheel:
                    for member in wheel.namelist():
                        if "tests" not in Path(member).parts and not member.endswith("_tests.cpython-314-"+sdk+".so"):
                            wheel.extract(member, stage / sdk)
        for folder in ("Python.xcframework", "iphoneos", "iphonesimulator"):
            out = BUILD / folder
            if out.exists():
                shutil.rmtree(out)
            (stage / folder).rename(out)


def bake():
    sys.path.insert(0, str(ROOT / "engine"))
    import rig_data as rig

    out = BUILD / "rig"
    out.mkdir(exist_ok=True, parents=True)
    fields = {k: getattr(rig, k) for k in ("v", "joint", "ids", "wt", "F")}
    for key, matrix in (("M", rig.M), ("avg", rig.avg)):
        for part in ("data", "indices", "indptr"):
            fields[key + "_" + part] = getattr(matrix, part)
    np.savez(out / "hand.npz", **fields)
    if rig.indices.shape != (79872, 3) or rig.indices.max() >= 40018:
        raise ValueError("Unexpected mesh ABI")
    rig.indices.tofile(out / "hand.idx")
    manifest = {p.name: sha(p) for p in (
        ROOT / "engine/rig/right.glb", ROOT / "engine/rig_data.py",
        out / "hand.npz", out / "hand.idx")}
    (out / "hand.json").write_text(json.dumps(manifest, indent=2))


if __name__ == "__main__":
    if "--rig-only" not in sys.argv:
        from model import prepare
        dependencies()
        prepare()
    bake()
    print("Ready:", MOBILE / "PianoFlowMobile.xcodeproj")

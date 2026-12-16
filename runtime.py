"""Assemble a relocatable macOS arm64 runtime, independent of Homebrew & pyenv."""

import sys, os, re, subprocess, shutil
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor

P = Path(sys.prefix)
L = P / "lib/python3.10"
S = L / "site-packages"
T = Path("../pack/tools").resolve()
R = Path("../pack/runtime").resolve()
B = R / "bin"
D = R / "lib/python3.10"
dest = D / "site-packages"
assert sys.version_info[:2] == (3, 10) and not R.exists()
B.mkdir(parents=True)
ignore = shutil.ignore_patterns(
    "__pycache__",
    "test",
    "tests",
    "*.pyc",
    "*.pyo",
    "*.a",
    "site-packages",
    "idlelib",
    "tkinter",
    "turtledemo",
    "ensurepip",
    "config-3.10*",
    "_tkinter.*",
    "readline.*",
    "*.whl",
    ".DS_Store",
)
shutil.copytree(L, D, ignore=ignore)
dest.mkdir()
shutil.copy2(P / "bin/python3.10", B / "python3")
for base, patterns in [
    (
        S,
        [
            "numpy",
            "scipy",
            "PIL",
            "numpy-*.dist-info",
            "pillow-*.dist-info",
            "scipy-*.dist-info",
        ],
    ),
    (Path("../deps"), ["mido*", "packaging*", "verovio*", "resvg_py*"]),
    (T, ["onnxruntime", "onnxruntime-*.dist-info", "imageio_ffmpeg-*.dist-info"]),
]:
    for pat in patterns:
        paths = list(base.glob(pat))
        assert paths, pat
        for src in paths:
            shutil.copytree(src, dest / src.name, ignore=ignore)
(dest / "numpy/_core/tests").mkdir(exist_ok=True)
for f in ("_natype.py",):
    shutil.copy2(S / "numpy/_core/tests" / f, dest / "numpy/_core/tests" / f)
shutil.copy2(next((T / "imageio_ffmpeg/binaries").glob("ffmpeg-*")), B / "ffmpeg")
(B / "ffmpeg").chmod(0o755)
for n in ("transformers", "quantization", "tools", "datasets"):
    shutil.rmtree(dest / "onnxruntime" / n, ignore_errors=True)
for x in (dest / "onnxruntime/capi").glob("libonnxruntime.*.dylib"):
    if not any(
        x.name in subprocess.check_output(["otool", "-L", str(f)], text=True)
        for f in x.parent.glob("*.so")
    ):
        x.unlink()


def run(*x):
    subprocess.run(x, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)


def libs(f):
    return [
        line.strip().split(" (compatibility")[0]
        for line in subprocess.check_output(
            ["otool", "-arch", "arm64", "-L", f], text=True
        ).splitlines()[1:]
        if "compatibility" in line
    ]


def machs():
    return [
        x
        for x in R.rglob("*")
        if x.is_file() and (x.suffix in (".so", ".dylib") or x.parent == B)
    ]


files = machs()
pool = ThreadPoolExecutor(6)
allDeps = dict(zip(files, pool.map(libs, files)))
pending = list(files)
done = set()
while pending:
    x = pending.pop()
    args = []
    deps = allDeps[x]
    if x.suffix == ".dylib" and deps and Path(deps[0]).name == x.name:
        if deps[0].startswith(("/Users/", "/opt/", "/usr/local/")):
            args += ["-id", "@rpath/" + x.name]
        deps = deps[1:]
    for path in deps:
        if not path.startswith(("/Users/", "/opt/", "/usr/local/")):
            continue
        y = R / "lib" / Path(path).name
        if not y.exists():
            shutil.copy2(path, y)
            allDeps[y] = libs(y)
            pending.append(y)
        args += ["-change", path, "@loader_path/" + os.path.relpath(y, x.parent)]
    if args:
        print(x.name, args, flush=True)
        x.chmod(0o755)
        run("install_name_tool", *args, x)


def sign(f):
    f.chmod(0o755)
    if f.read_bytes()[:4] == b"\xca\xfe\xba\xbe":
        run("lipo", f, "-thin", "arm64", "-output", f)
    run("codesign", "-f", "-s", "-", f)


list(pool.map(sign, machs()))
for f, deps in zip(machs(), pool.map(libs, machs())):
    if f.suffix == ".dylib" and deps and Path(deps[0]).name == f.name:
        deps = deps[1:]
    for p in deps:
        assert p.startswith(("/System/", "/usr/lib/", "@")), (f, p)
        if p.startswith("@loader_path/"):
            assert (f.parent / p[13:]).exists(), (f, p)
print("verified", len(machs()), "binaries")

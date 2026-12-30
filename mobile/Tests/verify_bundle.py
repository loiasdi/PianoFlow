"""Check the two SDK products. No install, network or developer credentials."""
from pathlib import Path
import hashlib
import json
import plistlib
import re
import subprocess

root = Path(__file__).resolve().parents[2]


def version_tuple(value):
    return tuple(int(n) for n in value.split(".")) + (0,) * (2 - value.count("."))


def check(sdk, products=root / "build/ios/products"):
    app = products / f"Release-{sdk}/PianoFlowMobile.app"
    version = "python3.14"
    lib = app / "python/lib" / version
    assert (lib / "encodings/__init__.py").is_file()
    assert (app / "default.metallib").stat().st_size > 0
    assert not list(app.rglob("*.so"))
    assert hashlib.sha256((app / "piano.onnx").read_bytes()).hexdigest() == "798ec0ce37ee51075b61ad640a9bb2db282e860eda1ef818da60103612dbbcd5"
    for notice in ("ONNXRuntime.txt", "ONNXThirdParty.txt", "Decoder.txt"):
        assert (app / "Notices" / notice).stat().st_size > 0
    for name in ("Bravura.otf", "Notices/Bravura-LICENSE.txt"):
        assert (app / name).read_bytes() == (root / "mobile/Fonts" / Path(name).name).read_bytes()
    for name in ("score", "song", "voices", "fingering", "motion", "scene", "anatomy", "transcribe"):
        assert (app / f"app/{name}.py").read_bytes() == (root / f"engine/{name}.py").read_bytes()
    for source in (root / "mobile/Python").rglob("*.py"):
        installed = app / "app" / source.relative_to(root / "mobile/Python")
        assert installed.read_bytes() == source.read_bytes(), installed
    for name in ("mido", "numpy", "packaging"):
        assert (lib / "site-packages" / name / "__init__.py").is_file(), name
    manifest = json.loads((app / "app/hand.json").read_text())
    for name in ("hand.npz", "hand.idx"):
        assert manifest[name] == hashlib.sha256((app / "app" / name).read_bytes()).hexdigest()
    mapped = set()
    for ref in lib.rglob("*.fwork"):
        assert ref.name.endswith(f"-{sdk}.fwork"), ref
        binary = app / ref.read_text().strip()
        origin = binary.with_name(binary.name + ".origin")
        assert app / origin.read_text().strip() == ref
        assert binary.is_file()
        mapped.add(binary)
    assert any("numpy._core._multiarray_umath" == b.name for b in mapped)
    frameworks = set()
    for directory in (app / "Frameworks").glob("*.framework"):
        plist = plistlib.loads((directory / "Info.plist").read_bytes())
        frameworks.add(directory / plist["CFBundleExecutable"])
    assert frameworks == mapped | {app / "Frameworks/Python.framework/Python"}
    platform = "IOS" if sdk == "iphoneos" else "IOSSIMULATOR"
    info_plist = plistlib.loads((app / "Info.plist").read_bytes())
    assert info_plist["UIDeviceFamily"] == [1], "Expected iPhone-only build"
    assert info_plist["CFBundleDevelopmentRegion"] == "zh-Hans"
    localized = plistlib.loads((app / "zh-Hans.lproj/InfoPlist.strings").read_bytes())
    for key in ("CFBundleDisplayName", "NSPhotoLibraryAddUsageDescription"):
        assert localized[key] == info_plist[key], key
    assert info_plist["NSPhotoLibraryAddUsageDescription"].strip()
    minimum = info_plist["MinimumOSVersion"]
    for exe in frameworks | {app / "PianoFlowMobile"}:
        info = subprocess.check_output(["xcrun", "vtool", "-arch", "arm64", "-show-build", exe], text=True)
        assert f"platform {platform}\n" in info, (exe, info)
        required = re.search(r"\bminos ([\d.]+)", info)
        assert required and version_tuple(required[1]) <= version_tuple(minimum), (exe, info)
    print(sdk, len(mapped), "extensions; platform, min OS, reverse mappings and engine files OK")


if __name__ == "__main__":
    for sdk in ("iphoneos", "iphonesimulator"):
        check(sdk)

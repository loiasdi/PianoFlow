"""Pin native ORT for iOS and the Mac harness. Never fetch user/model data."""
import hashlib
import io
import os
from pathlib import Path
import shutil
import subprocess
import zipfile

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / 'build/ios'
ORT = BUILD / 'ort'
VERSION = '1.21.0'
PACKAGE = f'microsoft.ml.onnxruntime.{VERSION}.nupkg'
ORT_SHA = '359b4782cfa2e288e6c4bbb9da1c231b085fb8e0d149faf8c3c843f54576559b'
MODEL_SHA = '798ec0ce37ee51075b61ad640a9bb2db282e860eda1ef818da60103612dbbcd5'


def digest(path):
    sha = hashlib.sha256()
    with path.open('rb') as f:
        for block in iter(lambda: f.read(1 << 20), b''):
            sha.update(block)
    return sha.hexdigest()


def prepare():
    ORT.mkdir(parents=True, exist_ok=True)
    model = ORT / 'piano.onnx'
    candidates = [Path(os.environ.get('PIANOFLOW_MODEL', '')), ROOT/'engine/piano.onnx',
                  Path('/Applications/PianoFlow 4.app/Contents/Resources/engine/piano.onnx'), model]
    source = next((p for p in candidates if p.is_file() and digest(p) == MODEL_SHA), None)
    if not source:
        raise RuntimeError('Provide the PianoFlow v4.2.0 model via PIANOFLOW_MODEL (SHA256 '+MODEL_SHA+')')
    if source.resolve() != model.resolve():
        shutil.copyfile(source, model)
    archive = BUILD/'downloads'/PACKAGE
    archive.parent.mkdir(exist_ok=True)
    if not archive.exists():
        tmp = archive.with_suffix('.pending')
        url = f'https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/{VERSION}/{PACKAGE}'
        subprocess.run(['curl', '-fL', '--proto', '=https', '--retry', '2', '--max-time', '300',
                        url, '-o', tmp], check=True)
        if digest(tmp) != ORT_SHA:
            raise RuntimeError('Invalid ORT package')
        tmp.replace(archive)
    if digest(archive) != ORT_SHA:
        raise RuntimeError('Invalid ORT archive: '+str(archive))
    with zipfile.ZipFile(archive) as package:
        with zipfile.ZipFile(io.BytesIO(package.read('runtimes/ios/native/onnxruntime.xcframework.zip'))) as xc:
            for member in xc.namelist():
                if 'maccatalyst' not in member:
                    xc.extract(member, ORT)
        (ORT/f'libonnxruntime.{VERSION}.dylib').write_bytes(package.read('runtimes/osx-arm64/native/libonnxruntime.dylib'))
        for name in ['LICENSE', 'ThirdPartyNotices.txt']:
            (ORT/name).write_bytes(package.read(name))
    print('Verified local piano model and ONNX Runtime', VERSION)


if __name__ == '__main__':
    prepare()

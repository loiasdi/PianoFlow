#!/bin/bash
# Run on Apple silicon with the Mac engine dependencies installed.
set -eo pipefail
export LC_ALL=C
cd "$(dirname "$0")"/../..
version=$(python3 -c 'import sys;print("%d.%d" % sys.version_info[:2])')
out="$PWD/build/ios/Host-$version"
bash mobile/Tools/stage.sh "$out"
ln -sfn "$(python3 -c 'import sys;print(sys.base_prefix)')" "$out/python"
# The iOS wheels must never be imported on macOS. Only stage the pure Python deps.
for p in mido packaging; do cp -R build/ios/iphoneos/"$p" "$out/app/"; done
xcrun -sdk macosx metal -DPF_TEXTURE_OUTPUT=1 -c engine/piano.metal -o "$out/piano.air"
xcrun -sdk macosx metallib "$out/piano.air" -o "$out/default.metallib"
clang -DDEBUG=1 -fobjc-arc -I"$out/python/include/python$version" -c mobile/Apple/PythonHost/PFHost.m -o "$out/host.o"
ort="$PWD/build/ios/ort"
ln -sfn "$ort/piano.onnx" "$out/piano.onnx"
clang++ -std=c++17 -O2 -fobjc-arc -I"$out/python/include/python$version" \
  -F"$ort/onnxruntime.xcframework/ios-arm64" -c mobile/Apple/PythonHost/PFModel.mm -o "$out/model.o"
swiftc -O -parse-as-library -import-objc-header mobile/Apple/PythonHost/PFHost.h \
  mobile/Apple/{Media,Metal,PythonHost,PianoFlowMobile}/*.swift mobile/Tests/host.swift "$out/host.o" "$out/model.o" -lc++ "$ort/libonnxruntime.1.21.0.dylib" -Xlinker -rpath -Xlinker "$ort" \
  -L"$out/python/lib" -lpython"$version" -Xlinker -rpath -Xlinker "$out/python/lib" -o "$out/check"
"$out/check" "$out" "$out/smoke-$(date +%s).mp4"

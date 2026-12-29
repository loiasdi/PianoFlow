#!/bin/bash
# Stage only the inputs of the mobile target. Also used by the macOS test harness.
set -eo pipefail
export LC_ALL=C
root="$(cd "$(dirname "$0")"/../.. && pwd)"
dest="${1:?Destination directory required}"
cd "$root"
mkdir -p "$dest/app" "$dest/Demos" "$dest/Samples" "$dest/Notices"
cp mobile/Fonts/Bravura.otf "$dest/"
cp mobile/Fonts/Bravura-LICENSE.txt "$dest/Notices/"
cp engine/{score,song,voices,fingering,motion,anatomy,scene,transcribe}.py "$dest/app/"
mkdir -p "$dest/app/decoder"
cp engine/decoder/*.py "$dest/app/decoder/"
cp engine/decoder/NOTICE.txt "$dest/Notices/Decoder.txt"
for file in engine/rig/right.glb engine/rig_data.py; do
    digest=$(/usr/bin/shasum -a 256 "$file" | cut -d ' ' -f 1)
    grep -q "$digest" build/ios/rig/hand.json || {
        echo "error: Hand data changed; run python3 mobile/Tools/prepare.py --rig-only"
        exit 1
    }
done
cp mobile/Python/rig_data.py build/ios/rig/hand.{npz,idx,json} "$dest/app/"
rsync -a --delete --exclude '__pycache__' mobile/Python/pf_mobile/ "$dest/app/pf_mobile/"
# Only approved MIDI examples go into the app. Re-sync the entire list so
# the next standard build cannot retain a personal build's MIDI files.
(
    demos=$(mktemp -d)
    trap 'rm "$demos"/*.mid; rmdir "$demos"' EXIT
    cp 示例/{余晖,星汐,琉璃花园}.mid "$demos/"
    if [[ "$PF_LOCAL_DEMOS" == YES ]]; then
        for file in mobile/LocalDemos/*.mid; do
            [[ -f "$file" && -s "$file" && ! -L "$file" && ! -e "$demos/${file##*/}" ]] || {
                echo "error: Missing, invalid or duplicate local MIDI: $file"
                exit 1
            }
            cp "$file" "$demos/"
        done
    fi
    rsync -a --delete --include='*.mid' --exclude='*' "$demos/" "$dest/Demos/"
)
cp engine/samples/{C,Ds,Fs,A}{2,3,4,5}.mp3 "$dest/Samples/"
cp LICENSE THIRD_PARTY.md "$dest/Notices/"
cp engine/rig/LICENSE "$dest/Notices/Hand-MIT.txt"
cp engine/samples/README "$dest/Notices/Piano-Samples.txt"
(cd "$dest/app" && /usr/bin/shasum -a 256 *.py pf_mobile/*.py > sources.sha256)

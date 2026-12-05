#!/bin/bash
# ----------------------------------------------------------------------------------
#  Title      : Homebrew programs: build, recompile, run, compare the frames (PLAN M3)
#  File       : homebrew.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-07
# ----------------------------------------------------------------------------------
#  Description: homebrew.sh elfs OUT IMAGE SAMPLE...
#                   build the samples in the Docker image IMAGE and write OUT/elf/<sample>.elf.
#                   A ps2sdk sample has its directory below samples/ (draw/cube gives draw-cube.elf).
#                   A gsKit example is gskit/<name> (gives gskit-<name>.elf). It needs GSKIT_SRC,
#                   a gsKit checkout. The example is built against the gsKit of the image.
#               homebrew.sh run OUT TAG FRAMES SRC
#                   for each OUT/elf/*.elf: ISO image, scripts/port.sh of the fork SRC
#                   (name hb-TAG-<sample>), then a run of FRAMES frames without a window.
#                   Writes a picture at frame 15 and each 60 frames to OUT/TAG/<sample>/frames
#                   (some samples stop the output after some frames), and the SHA-256 of
#                   each picture to OUT/TAG/hashes.txt. The environment selects the target
#                   (FLOW=recomp: CXX, CMAKE_TOOLCHAIN_FILE, QEMU_LD_PREFIX).
#                   With HOMEBREW_GS_DUMP=1, the run also writes the GS dump OUT/TAG/<sample>/gs.dump
#                   (PS2_GS_DUMP of the fork, docs/gs-dump.md).
#               homebrew.sh replay OUT TAG DUMPTAG REPLAY
#                   for each OUT/DUMPTAG/<sample>/gs.dump: REPLAY (ps2gsreplay of the fork) makes the
#                   pictures with the same options as run. Writes OUT/TAG/hashes.txt. The stop line
#                   comes from the run that wrote the dump. An aarch64 REPLAY runs with qemu-aarch64.
#               homebrew.sh compare OUT TAG1 TAG2
#                   compare OUT/TAG1/hashes.txt and OUT/TAG2/hashes.txt. One PASS or FAIL line
#                   for each sample. Exit code 1 if a sample is different or missing.
#               The programs come from the ps2sdk and gsKit (AFL-2.0). They stay in firmware/build (not in Git).
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -euo pipefail
usage() { sed -n 's/^#  Description: /  /p; s/^#               /  /p' "$0" | sed '/^  -/q' >&2; exit 2; }
[ $# -ge 2 ] || usage
cmd=$1
out=$2
shift 2

case $cmd in
elfs)
    [ $# -ge 2 ] || usage
    image=$1
    shift
    mkdir -p "$out/elf"
    rm -f "$out"/elf/*.elf
    gskit=()
    if printf '%s\n' "$@" | grep -q '^gskit/'; then
        [ -f "${GSKIT_SRC:-}/examples/basic/basic.c" ] || { echo "homebrew.sh: GSKIT_SRC=${GSKIT_SRC:-} is not a gsKit checkout" >&2; exit 2; }
        gskit=(-v "$(cd "$GSKIT_SRC/examples" && pwd)":/gskit:ro)
    fi
    # Alpine image without make: apk installs it in the container. The files get the owner of the caller.
    # A gsKit example gets a Makefile of the ps2sdk form with the libraries of gsKit.
    docker run --rm -v "$(cd "$out/elf" && pwd)":/out "${gskit[@]}" -e OWNER="$(id -u):$(id -g)" "$image" sh -c '
        set -e
        apk add --no-cache make > /dev/null
        cp -r "$PS2SDK/samples" /tmp/s
        rc=0
        for d in "$@"; do
            name=$(echo "$d" | tr / -)
            case $d in
            gskit/*)
                e=${d#gskit/}
                rm -rf "/tmp/s/$d"
                mkdir -p "/tmp/s/gskit"
                cp -r "/gskit/$e" "/tmp/s/$d"
                objs=$(cd "/tmp/s/$d" && ls ./*.c | sed "s|^\./||; s/\.c$/.o/" | tr "\n" " ")
                printf "%s\n" "EE_BIN = $e.elf" "EE_OBJS = $objs" "EE_INCS += -I\$(GSKIT)/include" \
                    "EE_LDFLAGS += -L\$(GSKIT)/lib" "EE_LIBS += -lgskit -ldmakit -lgskit_toolkit -lpad -lpatches" \
                    "all: \$(EE_BIN)" "include \$(PS2SDK)/samples/Makefile.pref" \
                    "include \$(PS2SDK)/samples/Makefile.eeglobal" > "/tmp/s/$d/Makefile"
                ;;
            esac
            if make -C "/tmp/s/$d" > /tmp/log 2>&1; then
                elf=$(find "/tmp/s/$d" -maxdepth 1 -name "*.elf" | head -1)
                cp "$elf" "/out/$name.elf"
                echo "PASS build $name"
            else
                echo "FAIL build $name"
                tail -5 /tmp/log
                rc=1
            fi
        done
        chown -R "$OWNER" /out
        exit $rc' sh "$@"
    ;;
run)
    [ $# -eq 3 ] || usage
    tag=$1
    frames=$2
    src=$(cd "$3" && pwd)
    out=$(mkdir -p "$out/$tag" && cd "$out" && pwd)
    : > "$out/$tag/hashes.txt"
    rc=0
    for elf in "$out"/elf/*.elf; do
        sample=$(basename "$elf" .elf)
        name=hb-$tag-$sample
        dir=$out/$tag/$sample
        rm -rf "$dir" "$src/games/$name" "$src/build/native-$name" "$src/generated/$name"
        mkdir -p "$dir/iso"
        # an ISO 9660 level 1 name (8.3) for the program on the disc
        cp "$elf" "$dir/iso/MAIN.ELF"
        python3 "$src/scripts/mkiso.py" "$dir/disc.iso" "$dir/iso/MAIN.ELF" > /dev/null
        if ! (cd "$src" && bash scripts/port.sh "$name" "$dir/disc.iso" --native-only --frames "$frames") > "$dir/port.log" 2>&1; then
            echo "FAIL port $tag $sample (log $dir/port.log)"
            rc=1
            continue
        fi
        mkdir -p "$dir/frames"
        dump=()
        [ "${HOMEBREW_GS_DUMP:-0}" = 1 ] && dump=(env PS2_GS_DUMP="$dir/gs.dump")
        (cd "$dir/frames" && PS2_GS=cpu "${dump[@]}" "$src/build/native-$name/ps2run" --disc "$src/games/$name/disc.iso" \
            --game-dir "$src/games/$name" --frames "$frames" --frames-dir "$dir/frames" --frame-at 15 --frame-every 60) > "$dir/run.log" 2>&1 || true
        stop=$(grep -m1 '^\[ee\] stopped' "$dir/run.log" || echo "[ee] no stop line")
        n=$(find "$dir/frames" -name 'frame_*.ppm' | wc -l)
        echo "$tag $sample: $n pictures, $stop"
        (cd "$dir/frames" && sha256sum frame_*.ppm 2>/dev/null | sed "s|^|$sample |") >> "$out/$tag/hashes.txt" || true
        echo "$sample stop ${stop#\[ee\] }" >> "$out/$tag/hashes.txt"
    done
    exit $rc
    ;;
replay)
    [ $# -eq 3 ] || usage
    tag=$1
    dumptag=$2
    replay=$(cd "$(dirname "$3")" && pwd)/$(basename "$3")
    mkdir -p "$out/$tag"
    : > "$out/$tag/hashes.txt"
    rc=0
    for dumpfile in "$out/$dumptag"/*/gs.dump; do
        [ -f "$dumpfile" ] || { echo "FAIL no GS dump in $out/$dumptag (HOMEBREW_GS_DUMP=1 homebrew.sh run)"; exit 1; }
        sample=$(basename "$(dirname "$dumpfile")")
        dir=$out/$tag/$sample
        rm -rf "$dir"
        mkdir -p "$dir/frames"
        t0=$(date +%s.%N)
        if ! "$replay" "$dumpfile" --frames-dir "$dir/frames" --frame-at 15 --frame-every 60 > "$dir/replay.log" 2>&1; then
            echo "FAIL replay $tag $sample (log $dir/replay.log)"
            rc=1
        fi
        secs=$(awk -v a="$t0" -v b="$(date +%s.%N)" 'BEGIN { printf "%.2f", b - a }')
        n=$(find "$dir/frames" -name 'frame_*.ppm' | wc -l)
        echo "$tag $sample: $n pictures, $secs s, $(du -k "$dumpfile" | cut -f1) KiB dump"
        (cd "$dir/frames" && sha256sum frame_*.ppm 2>/dev/null | sed "s|^|$sample |") >> "$out/$tag/hashes.txt" || true
        grep "^$sample stop " "$out/$dumptag/hashes.txt" >> "$out/$tag/hashes.txt" || true
    done
    exit $rc
    ;;
compare)
    [ $# -eq 2 ] || usage
    a=$out/$1/hashes.txt
    b=$out/$2/hashes.txt
    rc=0
    for sample in $(awk '{print $1}' "$a" "$b" | sort -u); do
        if diff <(grep "^$sample " "$a") <(grep "^$sample " "$b") > /dev/null; then
            echo "PASS $sample: $(grep -c "^$sample [0-9a-f]" "$a") pictures are the same ($1, $2)"
        else
            echo "FAIL $sample: $1 and $2 are different"
            diff <(grep "^$sample " "$a") <(grep "^$sample " "$b") | head -4 | sed 's/^/      /'
            rc=1
        fi
    done
    exit $rc
    ;;
*)
    usage
    ;;
esac

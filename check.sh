#!/usr/bin/env bash
# Looks into a finished package and ends with an error when something is wrong.
#
#   ./check.sh AAR RECORDS            checks the package
#   ./check.sh --selftest AAR RECORDS plants faults into copies of the package and
#                                     ends with an error when one is not found
#
# RECORDS is the folder in which build.sh left one folder for each processor with
#   headers.txt    the licence headers of all source files
#   ffmpeg.txt     how FFmpeg was configured
#   modules.txt    the modules of VLC in the library
#   libraries.txt  the build IDs of the libraries that these files are about
# READELF can name another readelf than the one in the path.

set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd -P)
READELF=${READELF:-readelf}
PAGE=$((0x4000))
# What Android itself brings for native code (libmediandk.so since version 5, which is
# also the first one for 64 bit), and our own three
SYSTEM="libc.so libm.so libdl.so liblog.so libz.so libandroid.so libEGL.so libGLESv2.so
        libOpenSLES.so libjnigraphics.so libmediandk.so libc++_shared.so libvlc.so libvlcjni.so"
DECODERS="MPEG1VIDEO MPEG2VIDEO H264 HEVC AAC AAC_LATM MP2 MP3 AC3 EAC3 DCA"

names() { sed -e 's/#.*//' -e '/^[[:space:]]*$/d' "$1"; }

check() (
    aar=$1 records=$2 problems=0
    problem() { echo "problem: $*"; problems=$((problems + 1)); }

    dir=$(mktemp -d)
    trap 'rm -rf "$dir"' EXIT
    unzip -q "$aar" -d "$dir"
    [ -d "$dir/jni" ] || { echo "problem: no libraries in $aar"; echo "check: 1 problems"; exit 1; }

    for abi in $(ls "$dir/jni"); do
        echo "-- $abi: $(cd "$dir/jni/$abi" && ls | tr '\n' ' ')"

        # One C++ library for each processor, and nothing that is not expected.
        count=$(unzip -Z1 "$aar" | grep -c "$abi/.*libc++_shared\.so\$" || true)
        [ "$count" = 1 ] || problem "$abi holds $count times libc++_shared.so instead of once"
        for lib in libvlc.so libvlcjni.so; do
            [ -f "$dir/jni/$abi/$lib" ] || problem "$abi has no $lib"
        done
        found=$(cd "$dir/jni/$abi" && ls | grep -v -x -e libvlc.so -e libvlcjni.so -e libc++_shared.so || true)
        [ -z "$found" ] || problem "$abi holds more than expected: $found"

        # Android on 64 bit can have memory pages of 16 KB.
        case $abi in *64*)
            for lib in "$dir/jni/$abi"/*.so; do
                count=0
                for align in $("$READELF" -lW "$lib" | awk '$1 == "LOAD" { print $NF }'); do
                    count=$((count + 1))
                    [ $((align)) -ge $PAGE ] || problem "$abi/${lib##*/} is aligned to $align, not to 16 KB"
                done
                [ $count -gt 0 ] || problem "$abi/${lib##*/} has no part to load"
            done ;;
        esac

        # Android refuses a library that asks for one that is not there, and one whose
        # code would have to be changed while it is loaded.
        for lib in "$dir/jni/$abi"/*.so; do
            found=$("$READELF" -dW "$lib")
            for module in $(sed -n 's/.*(NEEDED).*\[\(.*\)\]$/\1/p' <<< "$found"); do
                grep -qw -- "$module" <<< "$SYSTEM" || problem "$abi/${lib##*/} asks for $module"
            done
            ! grep -q TEXTREL <<< "$found" || problem "$abi/${lib##*/} has text relocations"
            echo "   ${lib##*/}: $(wc -c < "$lib" | tr -d ' ') bytes, asks for$(
                sed -n 's/.*(NEEDED).*\[\(.*\)\]$/ \1/p' <<< "$found" | tr -d '\n')"
        done

        # The records are about these libraries and no others.
        for lib in libvlc.so libvlcjni.so; do
            [ -f "$dir/jni/$abi/$lib" ] || continue
            found=$("$READELF" -n "$dir/jni/$abi/$lib" | sed -n 's/^ *Build ID: *//p')
            [ -n "$found" ] && grep -qx "$lib $found" "$records/$abi/libraries.txt" ||
                problem "$abi/$lib is not the library of the records"
        done

        modules=$(cat "$records/$abi/modules.txt" || true)
        echo "   $(echo "$modules" | grep -c . || true) modules"
        [ -n "$modules" ] || problem "$abi: modules.txt is missing or empty"
        for module in $(names "$HERE/modules-off.txt"); do
            ! grep -qx -- "$module" <<< "$modules" || problem "$abi holds the module $module"
        done
        for module in $(names "$HERE/modules-needed.txt"); do
            grep -qx -- "$module" <<< "$modules" || problem "$abi lacks the module $module"
        done

        # FFmpeg: what the build wrote down, and what stands in the library itself.
        found=$records/$abi/ffmpeg.txt
        if [ -f "$found" ]; then
            ! grep -q -e '--enable-gpl' "$found" || problem "$abi: FFmpeg was configured with --enable-gpl"
            ! grep -q -e '--enable-nonfree' "$found" || problem "$abi: FFmpeg was configured with --enable-nonfree"
            grep -qx '#define CONFIG_GPL 0' "$found" || problem "$abi: CONFIG_GPL of FFmpeg is not 0"
            grep -qx '#define CONFIG_NONFREE 0' "$found" || problem "$abi: CONFIG_NONFREE of FFmpeg is not 0"
            grep -q '^#define FFMPEG_LICENSE "LGPL' "$found" || problem "$abi: FFmpeg does not call itself LGPL"
            for module in $DECODERS; do
                grep -qx "#define CONFIG_${module}_DECODER 1" "$found" || problem "$abi: FFmpeg has no decoder $module"
            done
        else
            problem "$abi: ffmpeg.txt is missing"
        fi
        so=$dir/jni/$abi/libvlc.so
        [ -f "$so" ] || continue
        ! grep -aq -e '--enable-gpl' "$so" || problem "$abi: libvlc.so names --enable-gpl"
        ! grep -aq -e '--enable-nonfree' "$so" || problem "$abi: libvlc.so names --enable-nonfree"

        # The licence header of every source file
        found=$records/$abi/headers.txt
        if [ -f "$found" ]; then
            while IFS=$'\t' read -r _ lib module; do
                problem "$abi: $lib: $module"
            done < <(grep '^FAULT' "$found" || true)
            grep -q $'^END\t' "$found" || problem "$abi: headers.txt is not complete"
            echo "   $(grep -c '^ok' "$found" || true) source files read"
        else
            problem "$abi: headers.txt is missing"
        fi
    done

    ! unzip -Z1 "$aar" | grep -q '^assets/.*[^/]$' || problem "the package holds assets"
    ! unzip -p "$aar" classes.jar | grep -aq 'org/videolan/libvlc/RendererDiscoverer' ||
        problem "the package holds the class RendererDiscoverer"

    echo "check: $problems problems"
    [ "$problems" = 0 ]
)

# Changes a text file with an expression of sed.
edit() { sed "$2" "$1" > "$1.new" && mv "$1.new" "$1"; }

# In a library for 64 bit, writes 4 KB as the alignment of the parts to load.
align_to_4k() {
    python3 - "$@" <<'PY'
import struct, sys
data = bytearray(open(sys.argv[1], "rb").read())
start, = struct.unpack_from("<Q", data, 32)
size, count = struct.unpack_from("<HH", data, 54)
for at in range(start, start + size * count, size):
    if struct.unpack_from("<I", data, at)[0] == 1:
        struct.pack_into("<Q", data, at + 48, 0x1000)
open(sys.argv[1], "wb").write(data)
PY
}

# Makes a copy, plants a fault, and expects the check to find just that.
selftest() (
    aar=$(cd "$(dirname "$1")" && pwd -P)/${1##*/} records=$(cd "$2" && pwd -P) missed=0 count=0
    top=$(mktemp -d)
    trap 'rm -rf "$top"' EXIT

    plant() {
        local what=$1 expected=$2 output
        count=$((count + 1))
        rm -rf "$top/aar" "$top/records" "$top/test.aar"
        mkdir "$top/aar"
        unzip -q "$aar" -d "$top/aar"
        cp -R "$records" "$top/records"
        (cd "$top" && eval "$3")
        (cd "$top/aar" && zip -q -r "$top/test.aar" .)
        if output=$(check "$top/test.aar" "$top/records" 2>&1); then
            echo "selftest: MISSED: $what"
            missed=$((missed + 1))
        elif ! grep -q "^problem: .*$expected" <<< "$output"; then
            echo "selftest: MISSED: $what, but found $(grep '^problem' <<< "$output" | head -n 3)"
            missed=$((missed + 1))
        else
            echo "selftest: found: $what: $(grep -m 1 "^problem: .*$expected" <<< "$output")"
        fi
    }

    for abi in $(unzip -Z1 "$aar" | sed -n 's|^jni/\([^/]*\)/libvlc\.so$|\1|p'); do
        plant "$abi: a module of the list" "holds the module lua" \
            "echo lua >> records/$abi/modules.txt"
        plant "$abi: a needed module is gone" "lacks the module telx" \
            "edit records/$abi/modules.txt '/^telx\$/d'"
        plant "$abi: a second C++ library" "2 times libc++_shared.so" \
            "mkdir -p aar/libs/$abi && cp aar/jni/$abi/libc++_shared.so aar/libs/$abi/"
        plant "$abi: no C++ library" "0 times libc++_shared.so" "rm aar/jni/$abi/libc++_shared.so"
        plant "$abi: FFmpeg with --enable-gpl" "configured with --enable-gpl" \
            "edit records/$abi/ffmpeg.txt 's/--enable-static/--enable-static --enable-gpl/'"
        plant "$abi: FFmpeg with --enable-nonfree" "configured with --enable-nonfree" \
            "edit records/$abi/ffmpeg.txt 's/--enable-static/--enable-static --enable-nonfree/'"
        plant "$abi: a source file under the GPL" "cycle.c: GPL" \
            "printf 'FAULT\tvlc/modules/stream_out/cycle.c\tGPL\n' >> records/$abi/headers.txt"
        plant "$abi: records of another library" "libvlc.so is not the library of the records" \
            "edit records/$abi/libraries.txt '/^libvlc.so /s/[0-9a-f]\{8\}\$/00000000/'"
        plant "$abi: no list of source files" "headers.txt is missing" "rm records/$abi/headers.txt"
        case $abi in *64*)
            plant "$abi: pages of 4 KB" "not to 16 KB" \
                "align_to_4k aar/jni/$abi/libvlcjni.so" ;;
        esac
    done
    echo "selftest: $count faults planted, $missed missed"
    [ "$missed" = 0 ]
)

case ${1:-} in
    --selftest) selftest "$2" "$3" ;;
    ''|-h|--help) sed -n '2,15s/^# \{0,1\}//p' "$0"; exit 1 ;;
    *) check "$1" "$2" ;;
esac

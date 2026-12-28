#!/usr/bin/env bash
# Looks into a finished package and ends with an error when something is wrong.
#
#   ./check.sh AAR RECORDS            checks the package
#   ./check.sh --selftest AAR RECORDS plants faults into copies of the package and
#                                     ends with an error when one is not found
#
# RECORDS is the folder in which build.sh left one folder for each processor with
#   headers.txt    the licence headers of the source files
#   ffmpeg.txt     how FFmpeg was configured
#   modules.txt    the modules of VLC in the library
#   libraries.txt  the build IDs of the libraries that these files are about, and of
#                  the C++ library that the build put beside them
# READELF can name another readelf than the one in the path.

set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd -P)
READELF=${READELF:-readelf}
PAGE=$((0x4000))
ABIS="arm64-v8a armeabi-v7a"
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
    trap 'rm -rf "$dir" "$dir.names"' EXIT
    # The names go into a file first: when grep stops reading a pipe early, the program
    # before it fails, and with pipefail a name that was found would count as not found.
    unzip -Z1 "$aar" > "$dir.names"
    unzip -q "$aar" -d "$dir"

    found=$(ls "$dir/jni" 2> /dev/null | tr '\n' ' ' || true)
    [ "$found" = "$ABIS " ] || problem "the package is for \"${found% }\" instead of \"$ABIS\""

    for abi in $found; do
        echo "-- $abi: $(cd "$dir/jni/$abi" && ls | tr '\n' ' ')"

        # One C++ library for each processor, and nothing that is not expected.
        count=$(grep -c "$abi/.*libc++_shared\.so\$" "$dir.names" || true)
        [ "$count" = 1 ] || problem "$abi holds $count times libc++_shared.so instead of once"
        for lib in libvlc.so libvlcjni.so; do
            [ -f "$dir/jni/$abi/$lib" ] || problem "$abi has no $lib"
        done
        found=$(cd "$dir/jni/$abi" && ls | grep -v -x -e libvlc.so -e libvlcjni.so -e libc++_shared.so || true)
        [ -z "$found" ] || problem "$abi holds more than expected: $found"

        case $abi in
            arm64-v8a) expected="ELF64 AArch64" ;;
            armeabi-v7a) expected="ELF32 ARM" ;;
            *) expected="" ;;
        esac
        for lib in "$dir/jni/$abi"/*.so; do
            found=$("$READELF" -hW "$lib" 2> /dev/null | awk '$1 == "Class:" || $1 == "Machine:" { print $2 }' | xargs || true)
            [ "$found" = "$expected" ] || problem "$abi/${lib##*/} is no library for this processor, but \"$found\""
        done

        # Android on 64 bit can have memory pages of 16 KB.
        case $abi in *64*)
            for lib in "$dir/jni/$abi"/*.so; do
                count=0
                for align in $("$READELF" -lW "$lib" 2> /dev/null | awk '$1 == "LOAD" { print $NF }'); do
                    count=$((count + 1))
                    [ $((align)) -ge $PAGE ] || problem "$abi/${lib##*/} is aligned to $align, not to 16 KB"
                done
                [ $count -gt 0 ] || problem "$abi/${lib##*/} has no part to load"
            done ;;
        esac

        # Android refuses a library that asks for one that is not there, and one whose
        # code would have to be changed while it is loaded.
        for lib in "$dir/jni/$abi"/*.so; do
            found=$("$READELF" -dW "$lib" 2> /dev/null || true)
            for module in $(sed -n 's/.*(NEEDED).*\[\(.*\)\]$/\1/p' <<< "$found"); do
                grep -qw -- "$module" <<< "$SYSTEM" || problem "$abi/${lib##*/} asks for $module"
            done
            ! grep -q TEXTREL <<< "$found" || problem "$abi/${lib##*/} has text relocations"
            echo "   ${lib##*/}: $(wc -c < "$lib" | tr -d ' ') bytes, asks for$(
                sed -n 's/.*(NEEDED).*\[\(.*\)\]$/ \1/p' <<< "$found" | tr -d '\n')"
        done

        # The records are about these libraries and no others.
        for lib in libvlc.so libvlcjni.so libc++_shared.so; do
            [ -f "$dir/jni/$abi/$lib" ] || continue
            found=$("$READELF" -n "$dir/jni/$abi/$lib" 2> /dev/null | sed -n 's/^ *Build ID: *//p' || true)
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

        # How FFmpeg was configured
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

        # A module of VLC that is under the GPL brings this sentence (vlc_plugin.h). The
        # linker keeps it for armeabi-v7a, and both processors have the same modules.
        ! grep -aqs "terms of the GNU General Public License, version 2 or later" "$dir/jni/$abi/libvlc.so" ||
            problem "$abi: a module in libvlc.so says that it is under the GPL"

        # The licence headers of the source files
        found=$records/$abi/headers.txt
        if [ -f "$found" ]; then
            while IFS=$'\t' read -r _ lib module; do
                problem "$abi: $lib: $module"
            done < <(grep '^FAULT' "$found" || true)
            grep -q $'^END\t' "$found" || problem "$abi: headers.txt is not complete"
            for module in vlc libvlcjni ffmpeg; do
                grep -q $'^ok\t'"$module/" "$found" || problem "$abi: headers.txt names no file of $module"
            done
            echo "   $(grep -c '^ok' "$found" || true) source files read"
        else
            problem "$abi: headers.txt is missing"
        fi
    done

    ! grep -q '^assets/.*[^/]$' "$dir.names" || problem "the package holds assets"

    mkdir "$dir/classes"
    unzip -q "$dir/classes.jar" -d "$dir/classes" 2> /dev/null || problem "classes.jar is missing or broken"
    found=$dir/classes/org/videolan/libvlc
    for module in LibVLC MediaPlayer Media; do
        [ -f "$found/$module.class" ] || problem "the package lacks the class $module"
    done
    [ ! -f "$found/RendererDiscoverer.class" ] || problem "the package holds the class RendererDiscoverer"
    # The name of a method stands in a class with its length before it.
    ! LC_ALL=C grep -aqs $'\x04exit' "$found/LibVLC.class" || problem "LibVLC can end the process"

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
        rm -rf "$top/aar" "$top/records" "$top/test.aar" "$top/org"
        mkdir "$top/aar"
        unzip -q "$aar" -d "$top/aar"
        cp -R "$records" "$top/records"
        (cd "$top" && eval "$3")
        (cd "$top/aar" && zip -q -1 -r "$top/test.aar" .)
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

    plant "no processor at all" 'is for "" instead' "rm -r aar/jni/*"
    plant "an asset" "holds assets" "mkdir aar/assets && echo x > aar/assets/x"
    plant "no classes" "classes.jar is missing" "rm aar/classes.jar"
    plant "a class is gone" "lacks the class Media" \
        "zip -q -d aar/classes.jar org/videolan/libvlc/Media.class"
    plant "the class under the GPL" "holds the class RendererDiscoverer" \
        "mkdir -p org/videolan/libvlc && echo x > org/videolan/libvlc/RendererDiscoverer.class &&
         zip -q aar/classes.jar org/videolan/libvlc/RendererDiscoverer.class"
    plant "a LibVLC that ends the process" "LibVLC can end the process" \
        "unzip -q aar/classes.jar org/videolan/libvlc/LibVLC.class &&
         printf '\\001\\000\\004exit' >> org/videolan/libvlc/LibVLC.class &&
         zip -q aar/classes.jar org/videolan/libvlc/LibVLC.class"

    for abi in $ABIS; do
        other=$(for name in $ABIS; do [ "$name" = "$abi" ] || echo "$name"; done)
        plant "$abi: this processor is gone" "instead of" "rm -r aar/jni/$abi"
        plant "$abi: a library for the other processor" "libvlcjni.so is no library for this processor" \
            "cp aar/jni/$other/libvlcjni.so aar/jni/$abi/"
        plant "$abi: a file that is no library" "libvlc.so is no library" "echo x > aar/jni/$abi/libvlc.so"
        plant "$abi: another C++ library" "libc++_shared.so is not the library of the records" \
            "edit records/$abi/libraries.txt '/^libc++_shared.so /s/[0-9a-f]\{8\}\$/00000000/'"
        plant "$abi: a module that says GPL" "says that it is under the GPL" \
            "printf 'Licensed under the terms of the GNU General Public License, version 2 or later.' >> aar/jni/$abi/libvlc.so"
        plant "$abi: an empty list of source files" "names no file of vlc" \
            "printf 'END\t0 files\t0 faults\n' > records/$abi/headers.txt"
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
    ''|-h|--help) sed -n '2,16s/^# \{0,1\}//p' "$0"; exit 1 ;;
    *) check "$1" "$2" ;;
esac

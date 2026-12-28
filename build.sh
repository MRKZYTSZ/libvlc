#!/usr/bin/env bash
# Builds LibVLC for Android from VideoLAN's sources, with the option for the LGPL
# and without the parts that this option leaves under the GPL.
#
#   ./build.sh fetch   ABI   gets the NDK, libvlcjni and VLC and changes them
#   ./build.sh native  ABI   builds the libraries with VideoLAN's compile-libvlc.sh
#   ./build.sh package ABI   reads the licence headers and makes out/ABI
#   ./build.sh sources       collects the source archives in out/sources
#   ./build.sh join          puts both processors into one package in out/release
#
# ABI is arm64-v8a or armeabi-v7a. Everything happens below work/ and out/.
# It needs Linux on x86_64, an Android SDK (ANDROID_HOME) with the platform 36 and
# the packages that .github/workflows/build.yml installs.

set -euo pipefail

VERSION=3.7.8
RELEASE=$VERSION-2

# What VideoLAN released as LibVLC 3.7.8: the tag libvlc-3.7.8 of vlc-android names
# this commit of libvlcjni, and libvlcjni names this commit of VLC. The libraries
# that VLC needs, the contribs, stand in contribs.txt.
LIBVLCJNI_URL=https://code.videolan.org/videolan/libvlcjni.git
LIBVLCJNI_COMMIT=0c32e70aff29b01a67f5c734f9f7fd72070bbe7b
VLC_COMMIT=84177b2273abc5c4300234e6e18b55a4d2dd5a03

GRADLE=9.3.1
GRADLE_SHA256=b266d5ff6b90eada6dc3b20cb090e3731302e553a27c5d3e4df1f0d76beaff06

HERE=$(cd "$(dirname "$0")" && pwd -P)
WORK=$HERE/work
OUT=$HERE/out
JNI=$WORK/libvlcjni
VLC=$JNI/vlc

say() { printf '== %s\n' "$*"; }
end() { printf 'build.sh: %s\n' "$*" >&2; exit 1; }

# The compilers that compile-libvlc.sh asks for. Google publishes SHA-1 checksums. These
# SHA-256 checksums were taken from archives that had the right ones.
select_abi() {
    ABI=${1:-}
    case $ABI in
        arm64-v8a)
            HOST=aarch64-linux-android
            NDK=android-ndk-r29
            NDK_FILE=android-ndk-r29-linux.zip
            NDK_SHA256=4abbbcdc842f3d4879206e9695d52709603e52dd68d3c1fff04b3b5e7a308ecf ;;
        armeabi-v7a)
            HOST=arm-linux-androideabi
            NDK=android-ndk-r21e
            NDK_FILE=android-ndk-r21e-linux-x86_64.zip
            NDK_SHA256=ad7ce5467e18d40050dc51b8e7affc3e635c85bd8c59be62de32352328ed467e ;;
        *) end "name a processor: arm64-v8a or armeabi-v7a" ;;
    esac
    export ANDROID_NDK=$WORK/$NDK
}

# The names in a list without its remarks
names() { sed -e 's/#.*//' -e '/^[[:space:]]*$/d' "$1"; }

get() {
    local url=$1 file=$2
    [ -f "$file" ] || { curl -fsSL --retry 5 -o "$file.part" "$url" && mv "$file.part" "$file"; }
}

fetch() {
    mkdir -p "$WORK/downloads"

    if [ ! -d "$ANDROID_NDK" ]; then
        say "NDK $NDK"
        get "https://dl.google.com/android/repository/$NDK_FILE" "$WORK/downloads/$NDK_FILE"
        echo "$NDK_SHA256  $WORK/downloads/$NDK_FILE" | sha256sum -c -
        unzip -q "$WORK/downloads/$NDK_FILE" -d "$WORK"
        rm "$WORK/downloads/$NDK_FILE"
    fi

    [ ! -d "$JNI" ] || return 0
    say "libvlcjni $LIBVLCJNI_COMMIT"
    git init -q "$JNI"
    git -C "$JNI" fetch -q --depth 1 "$LIBVLCJNI_URL" "$LIBVLCJNI_COMMIT"
    git -C "$JNI" checkout -q FETCH_HEAD
    [ "$(git -C "$JNI" rev-parse HEAD)" = "$LIBVLCJNI_COMMIT" ] || end "another libvlcjni than asked for"
    grep -q "^VLC_TESTED_HASH=$VLC_COMMIT\$" "$JNI/buildsystem/get-vlc.sh" || end "libvlcjni names another VLC"

    # get-vlc.sh commits the patches of libvlcjni. VLC shows the name of the last commit
    # as its revision, so with a fixed date it is the same in each build.
    say "VLC $VLC_COMMIT with the patches of libvlcjni"
    (cd "$JNI" && GIT_COMMITTER_NAME=build GIT_COMMITTER_EMAIL=build@localhost \
        GIT_COMMITTER_DATE=2026-09-29T00:00:00Z ./buildsystem/get-vlc.sh) \
        > "$WORK/get-vlc.log" 2>&1 || { tail -n 40 "$WORK/get-vlc.log"; end "VLC could not be fetched"; }

    say "source archives"
    mkdir -p "$WORK/sources"
    git -C "$JNI" archive --prefix="libvlcjni-$LIBVLCJNI_COMMIT/" "$LIBVLCJNI_COMMIT" |
        xz -T1 > "$WORK/sources/libvlcjni-$LIBVLCJNI_COMMIT.tar.xz"
    git -C "$VLC" archive --prefix="vlc-$VLC_COMMIT/" "$VLC_COMMIT" |
        xz -T1 > "$WORK/sources/vlc-$VLC_COMMIT.tar.xz"

    say "our patches"
    local patch
    for patch in "$HERE"/patches/libvlcjni/*.patch; do
        echo "libvlcjni: ${patch##*/}"
        git -C "$JNI" apply "$patch"
    done
    for patch in "$HERE"/patches/vlc/*.patch; do
        echo "vlc: ${patch##*/}"
        git -C "$VLC" apply "$patch"
    done
    cp "$HERE"/patches/ffmpeg/*.patch "$VLC/contrib/src/ffmpeg/"
    # The header of this class is the GPL. Its C part is of no use without it.
    rm "$JNI/libvlc/src/org/videolan/libvlc/RendererDiscoverer.java" \
       "$JNI/libvlc/jni/libvlcjni-rendererdiscoverer.c"
    tar -C "$WORK" --exclude=.git --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -c libvlcjni |
        xz -T1 > "$WORK/sources/changed-libvlcjni-and-vlc-$RELEASE.tar.xz"
    (cd "$WORK/sources" && sha256sum ./* | tee "$WORK/sources.sha256")
}

# The archives of the contribs must be those of contribs.txt, and all of them.
contribs() {
    local list=$WORK/contribs-found.txt file rule sum
    : > "$list"
    for file in "$VLC"/contrib/tarballs/*; do
        case $file in *.githash) continue ;; esac
        if [ -f "${file%.tar.xz}.githash" ]; then
            # Packed by VLC's build from a commit that it checks, so the commit counts.
            rule=${file##*/}
            rule=${rule%-*}
            sum=commit:$(cut -d' ' -f1 "${file%.tar.xz}.githash")
        else
            rule=$(cd "$VLC/contrib/src" && grep -lF -- "  ${file##*/}" ./*/SHA512SUMS | head -n 1 | cut -d/ -f2 || true)
            sum=$(sha512sum "$file" | cut -d' ' -f1)
        fi
        echo "${rule:--} ${file##*/} $sum" >> "$list"
    done
    LC_ALL=C sort -o "$list" "$list"
    if ! diff <(names "$HERE/contribs.txt") "$list"; then
        end "the archives of the contribs are not those of contribs.txt"
    fi
    say "contribs: $(wc -l < "$list") archives, all as in contribs.txt"
}

native() {
    [ -d "$VLC" ] || end "run fetch first"
    export VLC_MODULES_OFF
    VLC_MODULES_OFF=$(names "$HERE/modules-off.txt" | tr '\n' ' ')
    local log=$WORK/native-$ABI.log
    say "compile-libvlc.sh -a $ABI --release --license l"
    if ! (cd "$JNI" && ./buildsystem/compile-libvlc.sh -a "$ABI" --release --license l) > "$log" 2>&1; then
        grep -n -i -E '(^|[^a-z_])error[: ]|\*\*\*|undefined (symbol|reference)' "$log" | tail -n 40 || true
        echo "---- end of the log"
        tail -n 60 "$log"
        end "compile-libvlc.sh failed"
    fi
    sed -n '/^To-be-built packages:/,/^[^ ]*make/p' "$log" | head -n 20
    contribs
}

gradle_home() {
    local home=$WORK/gradle-$GRADLE file=$WORK/downloads/gradle-$GRADLE-bin.zip
    if [ ! -d "$home" ]; then
        get "https://services.gradle.org/distributions/gradle-$GRADLE-bin.zip" "$file"
        echo "$GRADLE_SHA256  $file" | sha256sum -c - >&2
        unzip -q "$file" -d "$WORK"
    fi
    echo "$home"
}

# Copies the licence texts of a source folder.
licence_texts() {
    local from=$1 to=$2 file
    [ -d "$from" ] || end "no folder $from"
    mkdir -p "$to"
    while IFS= read -r file; do
        cp "$from/$file" "$to/$(echo "${file#./}" | tr / _)"
    done < <(cd "$from" && find . -maxdepth 2 -type f \
        \( -iname 'COPYING*' -o -iname 'LICEN[SC]E*' -o -iname 'COPYRIGHT*' -o -iname 'NOTICE*' \
           -o -iname 'FTL.TXT' -o -iname 'PATENTS*' \) ! -name '*.py' ! -name '*.sh' ! -name '*.in' \
        ! -path './test*' ! -path './python-packages/*')
    [ -n "$(ls "$to")" ] || end "no licence text found in $from"
}

package() {
    local out=$OUT/$ABI contrib=$VLC/contrib/contrib-android-$HOST
    [ -f "$JNI/libvlc/jni/libs/$ABI/libvlc.so" ] || end "run native first"
    rm -rf "$out"
    mkdir -p "$out/licences"

    say "licence headers"
    python3 "$HERE/headers.py" selftest --libvlcjni "$JNI"
    cp "$WORK/contribs-found.txt" "$out/contribs.txt"
    cp "$WORK/sources.sha256" "$out/"
    python3 "$HERE/headers.py" scan --abi "$ABI" --libvlcjni "$JNI" \
        --dwarfdump "${DWARFDUMP:-llvm-dwarfdump}" --out "$out"

    say "modules"
    local lib
    readelf -sW "$JNI/libvlc/jni/obj/local/$ABI/libvlc.so" |
        awk '$8 ~ /^vlc_entry__/ && $7 != "UND" { sub("^vlc_entry__", "", $8); print $8 }' | sort -u > "$out/modules.txt"
    tr '\n' ' ' < "$out/modules.txt"; echo
    for lib in libvlc.so libvlcjni.so; do
        echo "$lib $(readelf -n "$JNI/libvlc/jni/obj/local/$ABI/$lib" | sed -n 's/^ *Build ID: *//p')"
    done > "$out/libraries.txt"
    lib=libc++_shared.so
    echo "$lib $(readelf -n "$JNI/libvlc/jni/libs/$ABI/$lib" | sed -n 's/^ *Build ID: *//p')" >> "$out/libraries.txt"
    cat "$out/libraries.txt"

    say "how FFmpeg and VLC were configured"
    grep -E '^#define (FFMPEG_CONFIGURATION|FFMPEG_LICENSE|CONFIG_(GPL|NONFREE|VERSION3|GPLV3|LGPLV3)) ' \
        "$contrib/ffmpeg/vlc_build/config.h" > "$out/ffmpeg.txt"
    grep -E '^#define CONFIG_[A-Z0-9_]+_(DECODER|DEMUXER|PARSER) 1' \
        "$contrib/ffmpeg/vlc_build/config_components.h" >> "$out/ffmpeg.txt"
    grep '^#define CONFIGURE_LINE' "$VLC/build-android-$HOST/config.h" > "$out/vlc.txt"
    head -n 8 "$out/ffmpeg.txt"; cat "$out/vlc.txt"

    say "licence texts"
    licence_texts "$JNI" "$out/licences/libvlcjni"
    licence_texts "$VLC" "$out/licences/vlc"
    local name
    # utfcpp consists of headers alone, so it is not among the linked libraries.
    for name in $(cut -d' ' -f1 "$out/linked.txt") utfcpp; do
        case $name in
            vlc|libvlcjni) ;;
            ndk) licence_texts "$ANDROID_NDK" "$out/licences/$NDK" ;;
            jpeg) mkdir "$out/licences/jpeg"; cp "$contrib/jpeg/README" "$out/licences/jpeg/" ;;
            *) licence_texts "$contrib/$name" "$out/licences/$name" ;;
        esac
    done
    # The compiler for 32 bit adds parts of libgcc. The NDK does not bring its licence.
    [ "$ABI" != armeabi-v7a ] || cp -R "$HERE/licences/libgcc" "$out/licences/"
    mv "$out/notices.txt" "$out/licences/notices-in-source-files-$ABI.txt"
    ls "$out/licences" | tr '\n' ' '; echo; ls "$out/licences/$NDK"

    say "the package"
    # The NDK r29 brings its C++ library with debug information, the older one without.
    [ "$ABI" != arm64-v8a ] || "$ANDROID_NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-strip" \
        --strip-unneeded "$JNI/libvlc/jni/libs/$ABI/libc++_shared.so"
    local gradle
    gradle=$(gradle_home)
    (cd "$JNI" && rm -rf libvlc/build && GRADLE_ABI=$ABI "$gradle/bin/gradle" --no-daemon -q :libvlc:assembleRelease)
    cp "$JNI"/libvlc/build/outputs/aar/libvlc-*.aar "$out/libvlc-$ABI.aar"
    ls -l "$out"
}

# What was fetched for the build of one processor. The other one uses the same.
sources() {
    rm -rf "$OUT/sources"
    mkdir -p "$OUT/sources"
    cp "$WORK"/sources/* "$OUT/sources/"
    tar -C "$VLC/contrib/tarballs" --exclude='*.githash' --exclude=.gitignore --transform "s|^\\.|contribs-$RELEASE|" --sort=name \
        --mtime=@0 --owner=0 --group=0 --numeric-owner -cf "$OUT/sources/contribs-$RELEASE.tar" .
    ls -l "$OUT/sources"
}

# One package with both processors, the sources, the licence texts and checksums.
join() {
    local out=$OUT/release abi first=$OUT/arm64-v8a second=$OUT/armeabi-v7a dir
    rm -rf "$out"
    mkdir -p "$out"
    dir=$(mktemp -d)

    # Both packages hold the same classes and resources, only jni/ differs.
    mkdir "$dir/first" "$dir/second"
    unzip -q "$first/libvlc-arm64-v8a.aar" -d "$dir/first"
    unzip -q "$second/libvlc-armeabi-v7a.aar" -d "$dir/second"
    mkdir "$dir/classes-first" "$dir/classes-second"
    unzip -q "$dir/first/classes.jar" -d "$dir/classes-first"
    unzip -q "$dir/second/classes.jar" -d "$dir/classes-second"
    diff -r "$dir/classes-first" "$dir/classes-second" || end "the classes of the two packages differ"
    diff -r -x jni -x classes.jar "$dir/first" "$dir/second" || end "the two packages differ outside jni/"
    cp -R "$dir/second/jni/armeabi-v7a" "$dir/first/jni/"
    (cd "$dir/first" && find . -type f | LC_ALL=C sort | zip -q -X -9 "$out/libvlc-$RELEASE.aar" -@)
    rm -rf "$dir"

    say "sources"
    diff "$first/sources.sha256" "$second/sources.sha256" || end "the two processors were built from different sources"
    diff "$first/contribs.txt" "$second/contribs.txt" || end "the two processors used different contribs"
    (cd "$OUT/sources" && sha256sum -c "$first/sources.sha256")
    mv "$OUT"/sources/*.tar* "$out/"
    git -C "$HERE" archive --prefix="build-$RELEASE/" HEAD | xz -T1 > "$out/build-$RELEASE.tar.xz"

    say "licence texts"
    mkdir "$OUT/licences-$RELEASE"
    cp -R "$first/licences/." "$second/licences/." "$OUT/licences-$RELEASE/"
    (cd "$OUT" && zip -q -X -r "$out/licences-$RELEASE.zip" "licences-$RELEASE")
    rm -rf "$OUT/licences-$RELEASE"

    say "records"
    for abi in arm64-v8a armeabi-v7a; do
        (cd "$OUT" && zip -q -X -j "$out/records-$RELEASE-$abi.zip" \
            "$abi"/{headers,objects,linked,modules,libraries,ffmpeg,vlc}.txt)
    done
    (cd "$out" && sha256sum ./* | sed 's|\./||' > SHA256SUMS && cat SHA256SUMS && ls -l)
}

case ${1:-} in
    fetch|native|package) select_abi "${2:-}"; "$1" ;;
    sources|join) "$1" ;;
    *) sed -n '2,16s/^# \{0,1\}//p' "$0"; exit 1 ;;
esac

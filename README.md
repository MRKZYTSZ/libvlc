# libvlc

LibVLC 3.7.8 for Android, built from [VideoLAN's sources](https://code.videolan.org/videolan/libvlcjni) with the option for the LGPL, for an Android app. This repository holds the build scripts, the patches and the lists. The packages and their exact sources are in the [releases](https://github.com/MRKZYTSZ/libvlc/releases).

This is not a project of VideoLAN. VLC and LibVLC are names of [VideoLAN](https://www.videolan.org).

## Releases

| Tag | Processors | LibVLC | libvlcjni | VLC | FFmpeg |
| --- | --- | --- | --- | --- | --- |
| [3.7.8-1](https://github.com/MRKZYTSZ/libvlc/releases/tag/3.7.8-1) | arm64-v8a, armeabi-v7a | 3.7.8 | `0c32e70aff29b01a67f5c734f9f7fd72070bbe7b` | `84177b2273abc5c4300234e6e18b55a4d2dd5a03` | 8.1.2 |

Each release holds

- `libvlc-<tag>.aar`, the package with both processors
- `libvlcjni-<commit>.tar.xz`, `vlc-<commit>.tar.xz` and `contribs-<tag>.tar`, the sources as they were fetched. The contribs are the libraries that VLC is built with
- `changed-libvlcjni-and-vlc-<tag>.tar.xz`, the first two with all patches applied
- `build-<tag>.tar.xz`, this repository at the tag
- `licences-<tag>.zip`, the licence texts of all projects in the package
- `records-<tag>-<processor>.zip`, the list of all source files that went in, with the licence that each one names, all linked objects, all modules, and how VLC and FFmpeg were configured
- `SHA256SUMS`

## What is different from VideoLAN's package

VideoLAN's option for the LGPL (`--license l`) leaves some modules in that are under the GPL. They are taken out here:

- the modules in [modules-off.txt](modules-off.txt), among them Lua, zvbi, the RTSP server, the headphone and Dolby Surround mixers, hqdn3d and rotate. Teletext is decoded by VLC's own module telx
- the deinterlacers Yadif and Yadif 2x. Asking for them gives "x" and "linear". Discard, blend, mean, bob, linear, x, phosphor and ivtc stay
- the class `RendererDiscoverer`

Three files of FFmpeg 8.1.2 for 64 bit ARM name the GPL by mistake. FFmpeg has since put the LGPL into them, and these two corrections are applied here ([patches/ffmpeg](patches/ffmpeg)).

Some parts are under the LGPL, but say that they began as code under the GPL, or that this may be so. They are left out as well:

- the decoder for closed captions (CEA-608 and CEA-708)
- the search for subtitle files beside a local film. Subtitles inside a stream and those added with `addSlave` are not touched
- the encoders LAME and TwoLAME, and FFmpeg's decoder for Duck TrueMotion 1

And one change that has nothing to do with licences: when a native library cannot be loaded, `LibVLC.loadLibraries` throws the error. The original ends the process.

All changes to VideoLAN's files are in [patches](patches), and each changed file says so at its top.

## Licence

LibVLC is under the [LGPL 2.1 or later](LICENSE). Some of the libraries in the package, GMP, Nettle and live555, are under the LGPL 3, so the package as a whole can be passed on under the LGPL 3. [licences](licences/README.md) lists all of them, the texts are in the release. FreeType is used under the FreeType License. The package is based in part on the work of the FreeType Team and in part on the work of the Independent JPEG Group, whose licences ask an app to say so.

The scripts in this repository are under the LGPL 2.1 or later, each patch is under the licence of the file that it changes.

## What the build checks

- The commits of libvlcjni and VLC and the checksums of the compilers and of all contribs are pinned, in [build.sh](build.sh) and [contribs.txt](contribs.txt). The build ends when one differs.
- [headers.py](headers.py) finds every source file that went into the libraries and reads its licence header. A file under the GPL is a fault. So is a file that names the GPL in a way that the program does not understand, until it has been read and put into [headers-read.txt](headers-read.txt).
- [check.sh](check.sh) looks into the finished package: one `libc++_shared.so` for each processor, memory pages of 16 KB on 64 bit, no library that asks for one which Android does not have, no module of modules-off.txt, all modules of [modules-needed.txt](modules-needed.txt), FFmpeg without `--enable-gpl` and `--enable-nonfree`, and no fault from headers.py. Each build first plants faults into copies of the package and ends when the check misses one.

These are checks by a program. They are no legal advice.

## Build it again

On Linux on x86_64, with an Android SDK (`ANDROID_HOME`) that has platform 36, and with the packages that [the workflow](.github/workflows/build.yml) installs:

```sh
git clone https://github.com/MRKZYTSZ/libvlc.git
cd libvlc
git checkout 3.7.8-1
./build.sh fetch arm64-v8a
./build.sh native arm64-v8a
./build.sh package arm64-v8a
```

The package is then in `out/arm64-v8a`. For the other processor use `armeabi-v7a` in a second copy of the repository. To change something, change the files in `work/libvlcjni` between `fetch` and `native`. Or fork the repository and let its workflow build.

## Use your own build in an app

The app loads `libvlc.so`, `libvlcjni.so` and `libc++_shared.so` as separate files, so they can be replaced:

- In the source of an app: put your `.aar` in the place of ours.
- In a finished app: unpack the APK, put your files into `lib/arm64-v8a` or `lib/armeabi-v7a`, pack it, align it with `zipalign -P 16 -f 4 in.apk out.apk` and sign it with your own key. Take the libraries from a build of the same version, so that they fit the Java classes in the app.

An app that shrinks its code has to keep the classes that the native code looks for by name:

```
-keep class org.videolan.libvlc.** { *; }
```

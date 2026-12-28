# libvlc

LibVLC 3.7.8 for Android, built from [VideoLAN's sources](https://code.videolan.org/videolan/libvlcjni) with the option for the LGPL, for an Android app. This repository holds the build scripts, the patches and the lists. The packages and their exact sources are in the [releases](https://github.com/MRKZYTSZ/libvlc/releases).

This is not a project of VideoLAN. VLC and LibVLC are names of [VideoLAN](https://www.videolan.org).

## Releases

| Tag | Processors | LibVLC | libvlcjni | VLC | FFmpeg |
| --- | --- | --- | --- | --- | --- |
| [3.7.8-2](https://github.com/MRKZYTSZ/libvlc/releases/tag/3.7.8-2) | arm64-v8a, armeabi-v7a | 3.7.8 | `0c32e70aff29b01a67f5c734f9f7fd72070bbe7b` | `84177b2273abc5c4300234e6e18b55a4d2dd5a03` | 8.1.2 |
| [3.7.8-1](https://github.com/MRKZYTSZ/libvlc/releases/tag/3.7.8-1) | arm64-v8a, armeabi-v7a | 3.7.8 | `0c32e70aff29b01a67f5c734f9f7fd72070bbe7b` | `84177b2273abc5c4300234e6e18b55a4d2dd5a03` | 8.1.2 |

Take the newest one. 3.7.8-1 still holds the modules compressor, equalizer, ty and dtv, see below.

Each release holds

- `libvlc-<tag>.aar`, the package with both processors
- `libvlcjni-<commit>.tar.xz`, `vlc-<commit>.tar.xz` and `contribs-<tag>.tar`, the sources as they were fetched. The contribs are the libraries that VLC is built with
- `changed-libvlcjni-and-vlc-<tag>.tar.xz`, the first two with all patches applied
- `build-<tag>.tar.xz`, this repository at the tag
- `licences-<tag>.zip`, the licence texts of all projects in the package. Since 3.7.8-2 it also holds the terms that stand in single source files
- `records-<tag>-<processor>.zip`, the source files that went in, with the licence that each one names, all linked objects, all modules, and how VLC and FFmpeg were configured
- `SHA256SUMS`

## What is different from VideoLAN's package

VideoLAN's option for the LGPL (`--license l`) leaves some modules in that are under the GPL. They are taken out here:

- the modules in [modules-off.txt](modules-off.txt), among them Lua, zvbi, the RTSP server, the headphone and Dolby Surround mixers, hqdn3d and rotate. Teletext is decoded by VLC's own module telx
- the deinterlacers Yadif and Yadif 2x. Asking for them gives "x" and "linear". Discard, blend, mean, bob, linear, x, phosphor and ivtc stay
- the class `RendererDiscoverer`
- the files that VideoLAN puts beside the libraries: the Lua scripts, which need Lua, and the HRTF file for headphone sound, which has no licence statement beside it

Three files of FFmpeg 8.1.2 for 64 bit ARM name the GPL by mistake. FFmpeg has since put the LGPL into them, and these two corrections are applied here ([patches/ffmpeg](patches/ffmpeg)).

Some parts are under the LGPL, but say that they began as code of a program that is under the GPL, or that this may be so. They are left out as well:

- the decoder for closed captions (CEA-608 and CEA-708)
- the search for subtitle files beside a local film. Subtitles inside a stream and those added with `addSlave` are not touched
- the encoders LAME and TwoLAME, and FFmpeg's decoder for Duck TrueMotion 1
- the equalizer and the compressor. The calls for the equalizer in `MediaPlayer` are still there, but do not change the sound
- the demuxer for TiVo files, and the input from DVB cards

Two parts with such a remark are in the package. VideoLAN publishes them under the LGPL 2.1 or later:

- telx, the decoder for teletext, has "some code converted from" the program ProjectX, which is under the GPL
- mkv, the demuxer for Matroska, has the description of some structures of a DVD from libdvdnav and libdvdread, which are under the GPL

A program cannot find such a remark when it does not name the GPL. These were found by reading, so there may be more.

And one change that has nothing to do with licences: when a native library cannot be loaded, `LibVLC.loadLibraries` throws the error. The original ends the process.

All changes to VideoLAN's files are in [patches](patches), and each changed file says so at its top. [build.sh](build.sh) removes the two files of `RendererDiscoverer`.

## Licence

Each library in the package stays under its own licence, [licences](licences/README.md) lists them all. Whoever passes the package on has to keep to all of them, above all to these two:

- LibVLC, FFmpeg and many others are under the [LGPL 2.1](LICENSE) or later. mpg123 is under the LGPL 2.1 and no other version, TagLib under the LGPL 2.1 or the MPL 1.1.
- live555 is under the [LGPL 3](licences/LGPL-3.0.txt) or later. GMP, Nettle and parts of GnuTLS are under the LGPL 3 or later, or the GPL 2 or later. In an app that is not under the GPL, that means the LGPL 3.

FreeType is used under the FreeType License. The package is based in part on the work of the FreeType Team and in part on the work of the Independent JPEG Group. libsmb2 uses the RSA Data Security, Inc. MD4 Message-Digest Algorithm. Their licences ask an app to say so.

The scripts in this repository are under the LGPL 2.1 or later, each patch is under the licence of the file that it changes.

### What an app has to do

An app under another licence can use the package. This is what the LGPL asks for then, in short (section 6 of version 2.1, section 4 of version 3). Only the texts themselves count, and this is no legal advice.

- Say clearly, with each copy of the app, that it uses these libraries and that they are under the LGPL.
- Bring the texts of the LGPL 2.1, the LGPL 3 and the [GPL 3](licences/libgcc/COPYING3), on which the LGPL 3 builds. The other licences ask for their own texts and notices as well, all are in `licences-<tag>.zip`.
- Where the app shows its own copyright notice, show those of the libraries too, and where the licence texts are.
- Offer the sources of exactly these libraries. Each release holds them, but whoever passes on an app has to see to it that they stay available.
- Keep the libraries as separate files, so that a user can put changed ones in their place, and do not forbid in the terms of the app to change the libraries, or to take the app apart to find mistakes in such changes.

## What the build checks

- The commits of libvlcjni and VLC and the checksums of the compilers and of all contribs are pinned, in [build.sh](build.sh) and [contribs.txt](contribs.txt). The build ends when one differs.
- [headers.py](headers.py) finds the source files of the libraries and reads their licence headers: the files that the debug information and the link map name, and what these include. A file under the GPL is a fault. So is a file that names the GPL in a way that the program does not understand, until it has been read and put into [headers-read.txt](headers-read.txt).
- [check.sh](check.sh) looks into the finished package: both processors, each with its own three libraries and no others, and these are the ones that were built and read. Memory pages of 16 KB on 64 bit, no library that asks for one which Android does not have, no module of modules-off.txt, all modules of [modules-needed.txt](modules-needed.txt), FFmpeg without `--enable-gpl` and `--enable-nonfree`, the Java classes, and no fault from headers.py. Each build first plants faults into copies of the package and ends when the check misses one.

These are checks by a program. They are no legal advice, and none of them plays a stream.

## Build it again

On Linux on x86_64, with an Android SDK (`ANDROID_HOME`) that has platform 36, and with the packages that [the workflow](.github/workflows/build.yml) installs:

```sh
git clone https://github.com/MRKZYTSZ/libvlc.git
cd libvlc
git checkout 3.7.8-2
./build.sh fetch arm64-v8a
./build.sh native arm64-v8a
./build.sh package arm64-v8a
```

The package is then in `out/arm64-v8a`. For the other processor use `armeabi-v7a` in a second copy of the repository. To change something, change the files in `work/libvlcjni` between `fetch` and `native`. Or fork the repository and let its workflow build.

## Use your own build in an app

The app loads `libvlc.so`, `libvlcjni.so` and `libc++_shared.so` as separate files, so they can be replaced:

- In the source of an app: put your `.aar` in the place of ours.
- In a finished app: unpack the APK, put your files into `lib/arm64-v8a` or `lib/armeabi-v7a`, pack it with the libraries stored as they were (without compression when the app loads them from the APK), align it with `zipalign -P 16 -f 4 in.apk out.apk` and sign it with your own key. Take the libraries from a build of the same version, so that they fit the Java classes in the app.

An app that shrinks its code has to keep the classes that the native code looks for by name:

```
-keep class org.videolan.libvlc.** { *; }
```

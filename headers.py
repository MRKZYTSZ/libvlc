#!/usr/bin/env python3
"""Finds the source files that went into the packages and reads their licence headers.

  headers.py scan --abi ABI --libvlcjni DIR --dwarfdump PROGRAM --out DIR
  headers.py selftest [--libvlcjni DIR]

The files come from four places:
  - the debug information of the unstripped libraries, which names the compiled
    files and those headers that left something behind
  - the link map of libvlc.so, which names every object that was linked. The
    assembly sources of these objects are looked up by name, with what they
    include, as they often carry no debug information. So are the sources of
    every object of which the debug information names none
  - what all these files include. The debug information does not name a header
    that holds nothing but macros. The lines of the preprocessor are read as text,
    whether their condition is met or not, so this finds some files too many
  - the Java and resource files of libvlcjni

A file under the GPL alone is a fault. So is a file that names the GPL in a way
that this program does not understand, until somebody has read it and written it
into headers-read.txt together with the checksum of what was read. And so is a
linked object for which no source file is found.

A file that names no licence is under the one of its project, see licences/.

Of the headers of the NDK, only those are read that the debug information names.
Remarks such as "based on" some program are only found when they name the GPL.

The terms that stand in single files, other than those of the LGPL, are collected
in notices.txt.
"""

import argparse
import collections
import hashlib
import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))

ASM = (".s", ".S", ".asm", ".sx")
CODE = ASM + (".c", ".cc", ".cpp", ".cxx")
# Folders with code for other processors, named as the libraries name them.
OTHER_CPUS = {
    "alpha", "alphaev5", "alphaev6", "alphaev67", "avr32", "e2k", "i386", "ia64",
    "loongarch", "mips", "mips32", "mips64", "ppc", "powerpc", "powerpc32",
    "powerpc64", "pa32", "pa64", "m68k", "riscv", "s390", "s390_32", "s390_64",
    "s390x", "sparc", "sparc32", "sparc64", "vax", "wasm", "x86", "x86_64", "win32",
    "win64", "sh", "sh4", "cris", "bfin", "coldfire", "loongson", "altivec",
}
# Folders that no library takes a header from.
NOT_USED = {"test", "tests", "testing", "example", "examples", "fuzz", "windows", "msvc"}
# Files under the GPL without saying so themselves.
GPL_BY_NAME = {
    "Ym2612_MAME": "GPL, as Ym2612_Emu.h of game-music-emu says",
}
HOSTS = {"arm64-v8a": "aarch64-linux-android", "armeabi-v7a": "arm-linux-androideabi"}


# ---------------------------------------------------------------- the headers

def plain(text):
    """The text in small letters without comment signs and line ends."""
    text = re.sub(r"[\s*#/;%|\\-]+", " ", text)
    return re.sub(r"(^| )(dnl|rem) ", " ", text).lower()


GPL_NAMED = re.compile(r"(?<!lesser )(?<!library )general public licen[cs]e"
                       r"|(?<![a-z])(?<!config_)gpl(?!us)|gnu public licen[cs]e|copyleft(?! lesser)")
LGPL_NAMED = re.compile(r"(?:lesser|library) general public licen[cs]e|lgpl")
GRANT = re.compile(r"(?:under|terms of) (?:the terms of )?(?:either:? )?(?:the )?(?:gnu )?"
                   r"(lesser |library )?general public licen[cs]e")
# "He reserves the right to give this file out under the LGPL" gives nothing yet.
RESERVED = re.compile(r"reserves the right.*?(?:without any warranty|see the gnu|$)")
# The closing words of a header, which often name the wrong one of the two licences.
CLOSING = re.compile(r"see the gnu general public licen[cs]e for more details"
                     r"|you should have received a copy of the gnu general public licen[cs]e")
EITHER_OR = re.compile(r"either\b(?! version).{0,300}(?:lesser|library) general public licen[cs]e.{0,400}? or"
                       r".{0,300}general public licen[cs]e"
                       r"|under the terms of either the gnu general public licen[cs]e.{0,80}"
                       r" or the gnu lesser general public licen[cs]e"
                       r"|dual.?licensed under .{0,60}lgpl.{0,60}gpl"
                       r"|dual.?licensed under .{0,60}lesser general public.{0,120}general public")
ALTERNATIVELY = re.compile(r"redistribution and use in source and binary forms.{0,2500}"
                           r"alternatively.{0,250}(?:general public licen[cs]e|gpl)"
                           r"|alternatively.{0,250}(?:general public licen[cs]e|gpl).{0,2500}"
                           r"redistribution and use in source and binary forms")
SPDX_OR = re.compile(r"spdx license identifier: (?:apache|bsd|mit) [\w. ]{0,20}?or gpl ")
EXCEPTION = re.compile(r"as a special exception.{0,80}(?:create a larger work|bison)"
                       r"|gcc runtime library exception"
                       r"|gpl 2\.0(?:\+| or later| only)? with linux syscall note")
ANY_USE = re.compile(r"(?:commercial or non ?commercial|non ?commercial or commercial)")
OTHER_LIMITS = re.compile(r"affero|(?<![a-z])agpl|non commercial|noncommercial"
                          r"|not for commercial|commercial use (?:is )?(?:not|prohibited)")
KINDS = (
    ("LGPL", LGPL_NAMED),
    ("Apache", re.compile(r"apache license|spdx license identifier: apache")),
    ("MPL", re.compile(r"mozilla public license")),
    ("FreeType", re.compile(r"freetype project license")),
    ("BSD", re.compile(r"redistribution and use in source and binary forms|bsd.style|"
                       r"spdx license identifier: bsd|bsd license|clause.? license")),
    ("MIT", re.compile(r"permission is hereby granted|permission to use, copy|"
                       r"spdx license identifier: mit|mit license|permission is granted")),
    ("zlib", re.compile(r"provided 'as is', without any express|altered source versions")),
    ("public domain", re.compile(r"public domain")),
)


def lgpl(text):
    """The version of the LGPL that a header names."""
    found = re.search(r"version (\d(?:\.\d)?)(?: of the licen[cs]e| of the lgpl)?,? or,? "
                      r"\(?(?:at your option\)?,? )?any later version", text)
    if found:
        return "LGPL " + found.group(1) + " or later"
    found = (re.search(r"lgpl ?v?(\d(?:\.\d)?)(?: or later|\+)", text)
             or re.search(r"version (\d(?:\.\d)?) or later", text))
    if found:
        return "LGPL " + found.group(1) + " or later"
    found = re.search(r"version (\d(?:\.\d)?)|lgpl ?v?(\d(?:\.\d)?)", text)
    return "LGPL " + (found.group(1) or found.group(2)) if found else "LGPL"


def judge(text):
    """(fault, what the header says) for the text of one file."""
    text = RESERVED.sub(" ", plain(text))
    if OTHER_LIMITS.search(ANY_USE.sub(" ", text)):
        return True, "names a licence with limits (AGPL or not commercial)"
    if not GPL_NAMED.search(text):
        for name, pattern in KINDS:
            if pattern.search(text):
                return False, lgpl(text) if name == "LGPL" else name
        return False, "no licence named"
    if EXCEPTION.search(text):
        return False, "GPL with an exception for the result"
    if ALTERNATIVELY.search(text):
        return False, "BSD or GPL, as one likes"
    if SPDX_OR.search(text):
        return False, "Apache, BSD or MIT, or GPL, as one likes"
    if EITHER_OR.search(text):
        return False, "LGPL or GPL, as one likes"
    grants = {bool(m.group(1)) for m in GRANT.finditer(text)}
    if False in grants and True not in grants:
        return True, "GPL"
    if grants == {True} and not GPL_NAMED.search(CLOSING.sub(" ", text)):
        return False, lgpl(text) + ", only its closing words name the GPL"
    return True, "names the GPL, has to be read"


COMMENT = re.compile(r"/\*.*?\*/|(?:^[ \t]*(?://|;|@|dnl\b|#(?![ \t]*(?:include|define|undef|if|ifdef|ifndef"
                     r"|else|elif|endif|pragma|error|warning|line)\b))[^\n]*(?:\n|\Z))+", re.M | re.S)
TERMS = re.compile(r"permission|redistribut|licen[cs]e|public domain|for any purpose|use, copy", re.I)


def notices(text):
    """The comments of a file that hold terms other than those of the LGPL. A header
    under the GPL alone was read by hand and is not in the package, see headers-read.txt."""
    for found in COMMENT.finditer(text):
        comment = found.group(0)
        if TERMS.search(comment) and not LGPL_NAMED.search(plain(comment)) and judge(comment) != (True, "GPL"):
            yield comment.strip()


# ------------------------------------------------------------------ the files

class Tree:
    """Knows to which project a path belongs."""

    def __init__(self, libvlcjni, abi):
        self.jni = os.path.realpath(libvlcjni)
        self.vlc = os.path.join(self.jni, "vlc")
        self.host = HOSTS[abi]
        self.build = os.path.join(self.vlc, "build-android-" + self.host)
        self.contribs = os.path.join(self.vlc, "contrib", "contrib-android-" + self.host)
        self.prefix = os.path.join(self.vlc, "contrib", self.host)

    def roots(self, group):
        """The folders in which the headers of a project are looked for."""
        own = {"vlc": [os.path.join(self.vlc, d) for d in ("include", "modules", "src", "lib", "compat")]
                      + [self.build],
               "libvlcjni": [os.path.join(self.jni, "libvlc", "jni")],
               "contrib headers": []}
        return own.get(group, [os.path.join(self.contribs, group)]) + [os.path.join(self.prefix, "include")]

    def split(self, path):
        for name, root in ((None, self.contribs), ("contrib headers", self.prefix),
                           ("vlc", self.vlc), ("libvlcjni", self.jni)):
            if path.startswith(root + os.sep):
                rest = path[len(root) + 1:]
                if name is None:
                    name, _, rest = rest.partition(os.sep)
                return name, rest
        found = re.search(r"/(?:ndk[^/]*|android-ndk[^/]*)/(.*)", path)
        if found:
            return "ndk", found.group(1)
        return "elsewhere", path


def debug_files(program, library):
    """Paths of all sources named in the debug information of a library."""
    out = subprocess.run([program, "--show-sources", library], check=True,
                         stdout=subprocess.PIPE, universal_newlines=True).stdout
    paths = set()
    for line in out.splitlines():
        line = line.strip()
        if line and not line.startswith("<"):
            paths.add(os.path.normpath(line))
    return paths


def linked_objects(link_map):
    """{archive: {member, ...}} and the plain object files of a link map."""
    archives, plain_objects = collections.defaultdict(set), set()
    with open(link_map, encoding="utf-8", errors="replace") as lines:
        for line in lines:
            for archive, member in re.findall(r"(/[^\s:()]+\.a)\(([^()\s]+)\)", line):
                archives[os.path.normpath(archive)].add(member)
            for name in re.findall(r"(/[^\s:()]+\.o)(?=[\s:]|$)", line):
                plain_objects.add(os.path.normpath(name))
    return archives, plain_objects


def stems(member):
    """The names that the source of an object can have, without its ending."""
    name = re.sub(r"\.(?:o|lo|obj)$", "", member)
    names = {name}
    for part in (re.sub(r"\.(?:c|cc|cpp|cxx|S|s|asm)$", "", name),):
        names.add(part)
        # libtool writes "libfoo_la-bar", meson "src_bar.c"
        if "-" in part:
            names.add(part.split("-", 1)[1])
            names.add(part.rsplit("-", 1)[1])
        pieces = part.split("_")
        for i in range(1, len(pieces)):
            names.add("_".join(pieces[i:]))
    return names


C_INCLUDE = re.compile(r'^[ \t]*#[ \t]*include(?:_next)?[ \t]*["<]([^">\n]+)[">]', re.M)


class Sources:
    """The source files below a folder, by name without ending."""

    def __init__(self):
        self.trees = {}

    def below(self, root):
        if root not in self.trees:
            found = collections.defaultdict(list)
            for folder, subs, names in os.walk(root):
                subs[:] = sorted(s for s in subs if s.lower() not in OTHER_CPUS and s != ".git")
                for name in names:
                    found[os.path.splitext(name)[0]].append(os.path.join(folder, name))
            self.trees[root] = found
        return self.trees[root]

    def of(self, member, root, endings):
        """The files from which an object can have been made."""
        return {path for stem in stems(member) for path in self.below(root).get(stem, ())
                if path.endswith(endings)}

    def original(self, path, root):
        """What stands in the project for a file that the build made and deleted."""
        folder, name = os.path.split(path)
        name = re.sub(r"^tmp-(.*)\.s$", r"\1.asm", name)      # gmp, from its m4 files
        name = re.sub(r"\.s\.tmp\.S$", ".s", name)            # gnutls
        if os.path.isfile(os.path.join(folder, name)):
            return {os.path.realpath(os.path.join(folder, name))}
        return {p for p in self.below(root).get(os.path.splitext(name)[0], ())
                if os.path.basename(p) == name}

    def includes(self, path, root):
        """The files that an assembly file includes, and theirs."""
        found, todo = set(), [path]
        while todo:
            here = todo.pop()
            with open(here, encoding="latin-1") as file:
                text = file.read()
            for name in re.findall(r'^\s*(?:#\s*|%|\.)?include\s*\(?[`"<]([^"\'>]+)', text, re.M):
                for base in (os.path.dirname(here), root):
                    path = os.path.normpath(os.path.join(base, name))
                    if os.path.isfile(path) and path not in found:
                        found.add(path)
                        todo.append(path)
        return found

    def included(self, path, roots, folders):
        """The files that a source or header in C or C++ includes. A file beside it comes
        first, then one that is reached from the folders of the files known so far. When
        there is none, all files of that name below roots count."""
        with open(path, encoding="latin-1") as file:
            text = file.read()
        found = set()
        for name in C_INCLUDE.findall(text):
            beside = os.path.normpath(os.path.join(os.path.dirname(path), name))
            if os.path.isfile(beside):
                found.add(beside)
                continue
            end = os.sep + re.sub(r"^(?:\.\./)+", "", os.path.normpath(name))
            stem = os.path.splitext(os.path.basename(name))[0]
            named = [(p, root) for root in roots for p in self.below(root).get(stem, ()) if p.endswith(end)]
            near = {p for p, _ in named if p[:-len(end)] in folders}
            found |= near or {p for p, root in named
                              if not NOT_USED & set(p[len(root):].lower().split(os.sep)[:-1])}
        return found


def follow(paths, tree, sources):
    """Adds what the files include, and what that includes."""
    todo = {os.path.realpath(p) for p in paths if not p.endswith((".java", ".xml", ".png"))}
    seen, folders = set(todo), set()
    while todo:
        for path in todo:
            while path not in folders and len(path) > len(tree.jni):
                path = os.path.dirname(path)
                folders.add(path)
        new = set()
        for path in sorted(todo):
            group, _ = tree.split(path)
            if group not in ("ndk", "elsewhere"):
                new |= {os.path.realpath(p) for p in sources.included(path, tree.roots(group), folders)}
        todo = new - seen
        seen |= todo
        paths |= todo


def package_of(archive, tree, cache={}):
    """The folder of the contrib that made an archive."""
    if not cache:
        for package in sorted(os.listdir(tree.contribs)):
            top = os.path.join(tree.contribs, package)
            if os.path.isdir(top) and not os.path.islink(top):
                for folder, _, names in os.walk(top):
                    for name in names:
                        if name.endswith(".a"):
                            cache.setdefault(name, package)
    return cache.get(os.path.basename(archive))


def read_list(path):
    """headers-read.txt as {checksum: remark}."""
    known = {}
    if os.path.exists(path):
        with open(path, encoding="utf-8") as lines:
            for line in lines:
                if line.strip() and not line.startswith("#"):
                    checksum, _, remark = line.rstrip("\n").split(None, 2)
                    known[checksum] = remark
    return known


def judge_files(paths, tree, known):
    """[(name, fault, what the header says)] for files that exist."""
    result = []
    for path in sorted(paths):
        with open(path, "rb") as file:
            data = file.read()
        group, rest = tree.split(path)
        name = group.replace(" ", "-") + "/" + rest
        fault, says = judge(data.decode("latin-1"))
        checksum = hashlib.sha256(data).hexdigest()
        by_name = GPL_BY_NAME.get(os.path.splitext(os.path.basename(path))[0])
        if by_name:
            fault, says = True, by_name
        if fault and checksum in known:
            fault, says = False, "read: " + known[checksum]
        elif fault:
            says += " (sha256 " + checksum + ")"
        result.append((name, fault, says))
    return result


def write_notices(paths, tree, to):
    """The terms in single files, each one once with the first file that holds it."""
    found = collections.defaultdict(dict)
    for path in sorted(paths):
        group, rest = tree.split(path)
        if group == "contrib headers" or path.endswith(".png"):
            continue                              # copies of what the projects hold
        with open(path, encoding="latin-1") as file:
            for comment in notices(file.read()):
                found[group].setdefault(plain(comment), [comment, rest, 0])[2] += 1
    with open(to, "w", encoding="latin-1") as out:
        out.write("Terms that stand in single source files, besides the licence texts of the projects.\n"
                  "Terms of the LGPL are left out, as its text is among those.\n")
        for group in sorted(found):
            for comment, rest, count in found[group].values():
                more = " and %d more" % (count - 1) if count > 1 else ""
                out.write("\n==== %s/%s%s\n\n%s\n" % (group, rest, more, comment))


# ------------------------------------------------------------------- commands

def scan(args):
    tree = Tree(args.libvlcjni, args.abi)
    libraries = os.path.join(tree.jni, "libvlc", "jni", "obj", "local", args.abi)
    faults, remarks = [], []
    named = set()
    for name in ("libvlc.so", "libvlcjni.so"):
        found = debug_files(args.dwarfdump, os.path.join(libraries, name))
        print("%s: debug information names %d files" % (name, len(found)))
        if not found:
            sys.exit("%s has no debug information" % name)
        named |= found
    paths = {p for p in named if os.path.isfile(p)}
    sources = Sources()

    def root_of(path):
        """The folder of the project to which a path belongs."""
        group, _ = tree.split(path)
        return {"vlc": tree.vlc, "libvlcjni": tree.jni}.get(group, os.path.join(tree.contribs, group))

    # Files that the build made and deleted, or whose name lost its folder
    for path in sorted(named - paths):
        group, rest = tree.split(path)
        if os.path.basename(path) in ("<stdin>", "NONE"):
            continue
        if group in ("ndk", "elsewhere"):
            says = "belongs to the compiler, not in the NDK"
            if "/libgcc/" in path:
                says = "libgcc of GCC 4.9: GPL with the GCC Runtime Library Exception"
            remarks.append((group + "/" + rest, says))
            continue
        found = sources.original(path, root_of(path))
        paths |= found
        if not found:
            faults.append((group + "/" + rest, "named in the debug information, but not found"))

    archives, objects = linked_objects(os.path.join(tree.build, "ndk", "libvlc.map"))
    if not archives:
        sys.exit("the link map names no archive")
    seen = collections.defaultdict(set)         # what was read, by project
    for path in paths:
        seen[tree.split(path)[0]].add(os.path.splitext(os.path.basename(path))[0])
    linked = collections.Counter()
    with open(os.path.join(args.out, "objects.txt"), "w") as out:
        for archive in sorted(archives):
            group, _ = tree.split(archive)
            if group == "contrib headers":        # an archive that a contrib installed
                group = package_of(archive, tree)
                if group is None:
                    faults.append((archive, "archive of an unknown project"))
                    continue
            linked[group] += len(archives[archive])
            for member in sorted(archives[archive]):
                out.write("%s %s %s\n" % (group, os.path.basename(archive), member))
                if group in ("ndk", "elsewhere"):
                    continue
                if group == "vlc":
                    roots = [os.path.join(tree.vlc, d) for d in ("modules", "src", "lib", "compat")]
                else:
                    roots = [os.path.join(tree.contribs, group)]
                found = set()
                for root in roots:
                    for path in sources.of(member, root, ASM):
                        found |= {path} | sources.includes(path, root)
                if not found and not stems(member) & seen[group]:
                    for root in roots:
                        found |= sources.of(member, root, CODE)
                    if not found:
                        faults.append((group + "/" + member, "no source found for this object"))
                paths |= found
        for name in sorted(objects):
            out.write("object %s\n" % name)

    count = len(paths)
    follow(paths, tree, sources)
    print("%d files, and %d more that they include" % (count, len(paths) - count))

    for folder in ("libvlc/src", "libvlc/res"):
        for place, _, names in os.walk(os.path.join(tree.jni, folder)):
            paths |= {os.path.join(place, n) for n in names}
    paths.add(os.path.join(tree.jni, "libvlc", "AndroidManifest.xml"))

    result = judge_files(paths, tree, read_list(os.path.join(HERE, "headers-read.txt")))
    faults += [(name, says) for name, fault, says in result if fault]
    with open(os.path.join(args.out, "headers.txt"), "w", encoding="utf-8") as out:
        for name, fault, says in result:
            if not fault:
                out.write("ok\t%s\t%s\n" % (name, says))
        for name, says in remarks:
            out.write("remark\t%s\t%s\n" % (name, says))
        for name, says in faults:
            out.write("FAULT\t%s\t%s\n" % (name, says))
        out.write("END\t%d files\t%d faults\n" % (len(result), len(faults)))
    write_notices(paths, tree, os.path.join(args.out, "notices.txt"))
    with open(os.path.join(args.out, "linked.txt"), "w") as out:
        for group, count in sorted(linked.items()):
            out.write("%s %d\n" % (group, count))

    table = collections.defaultdict(collections.Counter)
    for name, fault, says in result:
        says = "read by hand" if says.startswith("read: ") else says.split(" (sha256")[0]
        table[name.split("/")[0]][says] += 1
    for group in sorted(table):
        print("%-16s %5d objects  %s" % (group, linked[group], ", ".join(
            "%s: %d" % kv for kv in sorted(table[group].items()))))
    for name, says in faults:
        print("FAULT %s: %s" % (name, says))
    print("headers: %d objects, %d source files, %d faults"
          % (sum(linked.values()), len(result), len(faults)))


GPL = ("under the terms of the GNU General Public License as published by the Free Software "
       "Foundation; either version 2 of the License, or (at your option) any later version. ")
LGPL = GPL.replace("GNU General", "GNU Lesser General")
SAMPLES = (
    ("GPL", True, "/* This program is free software; you can redistribute it\n * and/or modify it " + GPL),
    ("LGPL", False, "/* This program is free software; you can redistribute it " + LGPL),
    ("LGPL with a slip at its end", False,
     LGPL + "See the GNU General Public License for more details. You should have received a copy of the GNU General Public License along with it."),
    ("GPL with a promise", True,
     GPL + "The author reserves the right to redistribute this file under the terms of the GNU "
     "Lesser General Public License as published by the Free Software Foundation; either version "
     "2.1 or the License. Without any warranty."),
    ("LGPL with a GPL origin", True, "This is adapted code from the GPL'ed player. " + LGPL),
    ("both", False, "it can be redistributed under the terms of either: * the GNU Lesser General "
     "Public License as published; or * the GNU General Public License as published"),
    ("one of three", False, "Alternatively, the contents of this file may be used under the terms of "
     "either the GNU General Public License Version 2 or later (the \"GPL\"), or the GNU Lesser "
     "General Public License Version 2.1 or later (the \"LGPL\")"),
    ("GPL and more", True, "either version 2 of the License. " + GPL + "Parts were under the LGPL."),
    ("a macro", True, "#define VLC_MODULE_LICENSE VLC_LICENSE_GPL_2_PLUS"),
    ("one of two, short", False, "SPDX-License-Identifier: Apache-2.0 OR GPL-2.0-or-later"),
    ("both at once, short", True, "SPDX-License-Identifier: BSD-2-Clause AND GPL-2.0-or-later"),
    ("no commercial use", True, "free for non-commercial use"),
    ("any use", False, "for any purpose, commercial or non-commercial, and by any means"),
    ("MIT", False, "Permission is hereby granted, free of charge, to any person"),
)
# Files of VLC that are under the GPL or say that they come from there.
KNOWN = (
    "modules/stream_out/cycle.c", "modules/control/dummy.c", "modules/codec/cc.c",
    "modules/video_filter/deinterlace/yadif.h", "modules/video_filter/hqdn3d.h",
    "modules/audio_filter/channel_mixer/mono.c", "modules/visualization/visual/fft.c",
    "modules/misc/rtsp.c", "src/input/subtitles.c",
)


def selftest_includes():
    """Whether a header is found that no debug information names. Returns the mistakes."""
    with tempfile.TemporaryDirectory() as top:
        tree = Tree(top, "arm64-v8a")
        here = os.path.join(tree.contribs, "some")
        files = {"src/a.c": '#include "a.h"\n#include <stdio.h>\n', "src/a.h": "# include <some/b.h>\n",
                 "include/some/b.h": '#include "c.h"', "include/some/c.h": "", "deep/c.h": "", "src/d.h": ""}
        for name, text in files.items():
            os.makedirs(os.path.dirname(os.path.join(here, name)), exist_ok=True)
            with open(os.path.join(here, name), "w") as out:
                out.write(text)
        paths = {os.path.realpath(os.path.join(here, "src/a.c"))}
        follow(paths, tree, Sources())
        found = {tree.split(p)[1] for p in paths}
        expected = {"src/a.c", "src/a.h", "include/some/b.h", "include/some/c.h"}
        if found != expected:
            print("selftest: the includes led to %s" % sorted(found))
        return found != expected


def selftest(args):
    wrong = int(selftest_includes())
    for name, expected, text in SAMPLES:
        fault, says = judge(text)
        if fault != expected:
            print("selftest: %s was judged as %s" % (name, says))
            wrong += 1
    text = "/* %s */\n#include <a.h>\n// Public domain,\n// by nobody\n/* " + LGPL + "*/\n/* a license */ int b;"
    if list(notices(text % GPL)) != ["// Public domain,\n// by nobody", "/* a license */"]:
        print("selftest: other terms were found than expected")
        wrong += 1
    count = len(SAMPLES) + 2
    if args.libvlcjni:
        tree = Tree(args.libvlcjni, "arm64-v8a")
        paths = [os.path.join(tree.vlc, name) for name in KNOWN]
        for name, fault, says in judge_files(paths, tree, read_list(os.path.join(HERE, "headers-read.txt"))):
            count += 1
            if not fault:
                print("selftest: %s passed as %s" % (name, says))
                wrong += 1
    print("selftest: %d samples, %d judged wrongly" % (count, wrong))
    sys.exit(1 if wrong else 0)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    commands = parser.add_subparsers(dest="command", required=True)
    one = commands.add_parser("scan")
    one.add_argument("--abi", required=True, choices=sorted(HOSTS))
    one.add_argument("--libvlcjni", required=True)
    one.add_argument("--dwarfdump", required=True)
    one.add_argument("--out", required=True)
    two = commands.add_parser("selftest")
    two.add_argument("--libvlcjni")
    args = parser.parse_args()
    (scan if args.command == "scan" else selftest)(args)


if __name__ == "__main__":
    main()

# GNUstep Swift toolchain

Builds of Swift with Objective-C interop for GNUstep's Objective-C runtime
(libobjc2), from danjboyd's `gnustep-swift` branches. With them, Swift on Linux
can subclass AppKit classes (`class MyButton: NSButton`), use `@objc`, and be
used from Objective-C through the generated `<Module>-Swift.h`. Stock Swift
can't do any of that off Apple platforms.

Building Swift takes hours, so each build is published once as a release of
this repository, and ProjectCenter's toolchain setup downloads it.

## The archives

Each release is named `gnustep-swift-<id>`, after the first ten digits of the
swift commit, and holds one archive per platform it was built on, and
`sources.conf`, the commits they were built from:

| Archive | Holds | Used for |
| --- | --- | --- |
| `gnustep-swift-<id>-linux-aarch64.tar.xz` | compiler, and the Swift runtime for Linux aarch64 built against libobjc2 | building on Linux arm64, and the runtime for every arm64 Linux target |
| `gnustep-swift-<id>-linux-x86_64.tar.xz` | the same for x86_64 | the same for x86_64 |
| `gnustep-swift-<id>-macos-arm64.tar.xz` | compiler for the Mac | cross-building for Linux on the Mac, with a Linux archive's runtime |

Each compiler builds for both aarch64 and x86_64. An archive unpacks into a
folder of the same name with a toolchain in `usr/`: `usr/bin/swiftc`, and in
`usr/lib/swift` the clang headers and, on Linux, the runtime.
`usr/share/gnustep-swift` holds the sources it was built from, the licenses
and `BUILD.txt`.

What a build depends on:

- **The Linux runtime** links with `libobjc.so.4.6` and the gnustep-base of
  the GNUstep it was built with, named in `BUILD.txt`. Programs need
  danjboyd's libobjc2 (`holzgestalt/libobjc2`, branch `gnustep-swift`) and
  that gnustep-base version at run time.
- **The Linux compiler** runs its own Swift code on the Swift 6.4.2 runtime
  that it carries in `usr/lib/swift/host-runtime`. It needs no other Swift.
- **The compiler** is a development Swift from April 2026, between 6.3 and
  6.4: the base of the `gnustep-swift` branch.

## Building a release

The sources are listed in [`sources.conf`](sources.conf). swift, swift-driver,
swift-syntax and libobjc2 are built from the `gnustep-swift` branches of the
holzgestalt forks, at their latest commit, so a fix pushed there is in the next
build. The others are pinned to commits; to move one, change it there and
commit. A build writes the commits it used to `dist/gnustep-swift-<id>.sources`
and into its archive.

### On Linux (Debian 12 or 13)

Needs about 45 GB of disk, 8 GB of memory or more (16 GB is better), and a
GNUstep in `/opt/gnustep` (ProjectCenter's `projectcenter-gnustep` package, or
`--gnustep DIR`), for gnustep-base.

```bash
apt-get install clang lld cmake ninja-build python3 git curl xz-utils gnupg patchelf \
  libedit-dev libncurses-dev libsqlite3-dev libxml2-dev uuid-dev libpython3-dev
git clone https://github.com/holzgestalt/gnustep-swift-toolchain.git
cd gnustep-swift-toolchain
./build.sh
```

`build.sh` checks out the sources into `work/src`, downloads and checks
swift.org's Swift 6.4.2 to build the compiler's Swift parts, builds
danjboyd's libobjc2, the compiler, the runtime and swift-driver, and packs
them into `dist/`. It takes many hours; with 4 cores, most of a day. Run it
again after a failure and it continues. `./build.sh --help` lists the options
(`--jobs N` if it runs out of memory).

### On macOS (Apple silicon)

Needs Xcode, `brew install cmake ninja`, and about 60 GB of disk. Same
commands, without `apt-get`.

### Publishing

```bash
gh auth login        # once, signed in as holzgestalt
./release.sh
```

`release.sh` makes the release `gnustep-swift-<id>` of the last build in
`dist/` and uploads its archives with their checksums and `sources.conf`. It
publishes as the repository's owner, whichever of gh's accounts is active
(`--user NAME` for another one), and the release points at the checked-out
commit, so push it first.

The other platforms' archives go into the same release. As the branches move,
build them from the release's commits, then publish:

```bash
./build.sh --release latest      # or --release gnustep-swift-<id>
./release.sh
```

`release.sh` refuses an archive built from other commits. `--draft` keeps a
new release unpublished.

## Licenses

Swift, swift-driver and swift-syntax: Apache License 2.0 with the Runtime
Library Exception. LLVM: Apache License 2.0 with LLVM Exceptions. libobjc2:
MIT. The archives carry them in `usr/share/gnustep-swift/licenses`.

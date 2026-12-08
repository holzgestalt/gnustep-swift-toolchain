#!/bin/sh
# Builds the GNUstep Swift toolchain for this computer from the sources in
# sources.conf, and packs it into dist/:
#
#   dist/gnustep-swift-<id>-<platform>.tar.xz          the toolchain
#   dist/gnustep-swift-<id>-<platform>.tar.xz.sha256   its checksum
#   dist/gnustep-swift-<id>.sources                    the commits it was built from
#
# Sources given by branch (the holzgestalt forks) are built at the branch's
# commit when the run starts.  The commits go into the archive and the
# release, so --release builds another platform's archive for a release from
# the same commits.
#
# <id> is the first ten digits of the swift commit; <platform> is macos-arm64,
# linux-aarch64 or linux-x86_64.  On Linux the archive holds the compiler and
# the Swift runtime for GNUstep's Objective-C runtime (libobjc2); on macOS, the
# compiler only, which builds for Linux with the runtime of a Linux archive.
#
# Usage: ./build.sh [--release TAG] [--work DIR] [--dist DIR] [--jobs N] [--gnustep PREFIX]
#
#   --release TAG    the commits of this release (gnustep-swift-<id>, or latest)
#                    instead of sources.conf, to add this platform's archive to it
#   --work DIR       sources and build products (default: ./work, about 45 GB)
#   --dist DIR       where the archive goes (default: ./dist)
#   --jobs N         parallel compile jobs (default: from cores and memory)
#   --gnustep DIR    Linux: the GNUstep whose gnustep-base the runtime links
#                    with (default: /opt/gnustep)
#
# A second run continues where the first stopped: sources already checked out
# at their commit are kept, and the build reuses what it built.  A branch that
# moved in between is checked out anew.
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
WORK=$HERE/work
DIST=$HERE/dist
JOBS=""
GNUSTEP=/opt/gnustep
RELEASE=""
# The Swift release that builds the compiler's Swift parts on Linux.  On
# macOS, Xcode's Swift does.
BOOTSTRAP_VERSION=6.4.2

die() { echo "error: $*" >&2; exit 1; }
step() { echo; echo "== $*"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --release) RELEASE=$2; shift 2 ;;
    --work) WORK=$2; shift 2 ;;
    --dist) DIST=$2; shift 2 ;;
    --jobs) JOBS=$2; shift 2 ;;
    --gnustep) GNUSTEP=$2; shift 2 ;;
    -h|--help) sed -n '2,31p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option $1 (see --help)" ;;
  esac
done
mkdir -p "$WORK" "$DIST"
WORK=$(cd "$WORK" && pwd)
DIST=$(cd "$DIST" && pwd)
SRC=$WORK/src
STAGE=$WORK/stage

case "$(uname -s)-$(uname -m)" in
  Darwin-arm64) PLATFORM=macos-arm64 ;;
  Linux-aarch64|Linux-arm64) PLATFORM=linux-aarch64 ;;
  Linux-x86_64) PLATFORM=linux-x86_64 ;;
  *) die "unsupported host $(uname -s) $(uname -m)" ;;
esac

# Compile jobs: one per core, but no more than one per 2.5 GB of memory, as
# compiling Swift's C++ takes about that much per job.
if [ -z "$JOBS" ]; then
  if [ "$PLATFORM" = macos-arm64 ]; then
    cores=$(sysctl -n hw.ncpu); memory_kb=$(( $(sysctl -n hw.memsize) / 1024 ))
  else
    cores=$(nproc); memory_kb=$(awk '/^MemTotal:/ { print $2 }' /proc/meminfo)
  fi
  JOBS=$(( memory_kb * 2 / 5 / 1048576 ))
  [ "$JOBS" -ge 1 ] || JOBS=1
  [ "$JOBS" -le "$cores" ] || JOBS=$cores
fi

step "Checking the tools"
echo "build.sh from $(git -C "$HERE" log -1 --format='%h %s' 2>/dev/null || echo 'an unknown commit')"
missing=""
for tool in git cmake ninja python3 curl xz; do
  command -v $tool >/dev/null 2>&1 || missing="$missing $tool"
done
if [ "$PLATFORM" = macos-arm64 ]; then
  xcrun --find swiftc >/dev/null 2>&1 || missing="$missing Xcode"
  [ -z "$missing" ] || die "missing:$missing (brew install cmake ninja; install Xcode)"
  HOST_SWIFT=$(xcrun --find swift)
else
  for tool in clang clang++ ld.lld gpg patchelf; do
    command -v $tool >/dev/null 2>&1 || missing="$missing $tool"
  done
  [ -z "$missing" ] || die "missing:$missing; on Debian:
  apt-get install clang lld cmake ninja-build python3 git curl xz-utils gnupg patchelf \\
    libedit-dev libncurses-dev libsqlite3-dev libxml2-dev uuid-dev libpython3-dev"
  [ -f "$GNUSTEP/lib/libgnustep-base.so" ] \
    || die "no gnustep-base in $GNUSTEP/lib: install GNUstep or pass --gnustep"
fi
echo "host $PLATFORM, $JOBS jobs, work folder $WORK"

# fetch FOLDER URL COMMIT: FOLDER at COMMIT, without history.
fetch() {
  folder=$SRC/$1
  if [ -d "$folder/.git" ] && [ "$(git -C "$folder" rev-parse HEAD 2>/dev/null)" = "$3" ]; then
    echo "$1: $(echo "$3" | cut -c1-10)"
    return
  fi
  rm -rf "$folder"
  git init -q "$folder"
  git -C "$folder" remote add origin "$2"
  git -C "$folder" fetch -q --depth 1 origin "$3"
  git -C "$folder" checkout -q FETCH_HEAD
  if [ -f "$folder/.gitmodules" ]; then
    git -C "$folder" submodule -q update --init --recursive --depth 1
  fi
  echo "$1: $(echo "$3" | cut -c1-10) (checked out)"
}

# The commits to build, one source per line as in sources.conf: from the
# release with --release, else sources.conf with its branches resolved.
step "Sources"
mkdir -p "$SRC"
SOURCES=$WORK/sources
if [ -n "$RELEASE" ]; then
  repo=$(git -C "$HERE" remote get-url origin | sed -E 's#^(https://([^@/]*@)?github\.com/|git@github\.com:|ssh://git@github\.com/)##; s#\.git$##; s#/$##')
  if [ "$RELEASE" = latest ]; then
    RELEASE=$(curl -fsSI --retry 2 -o /dev/null -w '%{redirect_url}' "https://github.com/$repo/releases/latest" | sed -n 's#.*/tag/##p')
    [ -n "$RELEASE" ] || die "github.com/$repo has no release"
  fi
  curl -fsSL --retry 3 -o "$SOURCES" "https://github.com/$repo/releases/download/$RELEASE/sources.conf" \
    || die "$RELEASE has no sources.conf (releases before branches were built from have none)"
  echo "the commits of $RELEASE"
else
  : > "$SOURCES"
  grep -v '^[[:space:]]*\(#\|$\)' "$HERE/sources.conf" | while read -r folder url ref; do
    if printf %s "$ref" | grep -qE '^[0-9a-f]{40}$'; then
      commit=$ref
    else
      commit=$(git ls-remote "$url" "refs/heads/$ref" | cut -f1)
      [ -n "$commit" ] || die "$url has no branch $ref"
    fi
    echo "$folder $url $commit" >> "$SOURCES"
  done
fi
while read -r folder url commit; do
  fetch "$folder" "$url" "$commit"
done < "$SOURCES"
ID=$(awk '$1 == "swift" { print substr($3, 1, 10) }' "$SOURCES")
[ -n "$ID" ] || die "no swift in the sources"
NAME=gnustep-swift-$ID-$PLATFORM

if [ "$PLATFORM" != macos-arm64 ]; then
  step "Bootstrap Swift $BOOTSTRAP_VERSION"
  BOOTSTRAP=$WORK/bootstrap-$BOOTSTRAP_VERSION
  if [ ! -x "$BOOTSTRAP/usr/bin/swiftc" ]; then
    case $PLATFORM in
      linux-aarch64) release=debian12-aarch64 ;;
      linux-x86_64) release=debian12 ;;
    esac
    archive=swift-$BOOTSTRAP_VERSION-RELEASE-$release.tar.gz
    url=https://download.swift.org/swift-$BOOTSTRAP_VERSION-release/$release/swift-$BOOTSTRAP_VERSION-RELEASE/$archive
    rm -rf "$WORK/download" && mkdir -p "$WORK/download/gnupg"
    chmod 700 "$WORK/download/gnupg"
    curl -fL --retry 3 -o "$WORK/download/$archive" "$url"
    curl -fsSL --retry 3 -o "$WORK/download/$archive.sig" "$url.sig"
    curl -fsSL --retry 3 --compressed -o "$WORK/download/keys.asc" https://swift.org/keys/all-keys.asc
    GNUPGHOME=$WORK/download/gnupg gpg --batch --quiet --import "$WORK/download/keys.asc"
    GNUPGHOME=$WORK/download/gnupg gpg --batch --verify "$WORK/download/$archive.sig" "$WORK/download/$archive" \
      || die "$archive: bad signature"
    rm -rf "$BOOTSTRAP" && mkdir -p "$BOOTSTRAP"
    tar -xzf "$WORK/download/$archive" -C "$BOOTSTRAP" --strip-components 1
    rm -rf "$WORK/download"
  fi
  PATH=$BOOTSTRAP/usr/bin:$PATH
  export PATH
  HOST_SWIFT=$BOOTSTRAP/usr/bin/swift
  "$HOST_SWIFT" --version 2>&1 | head -1

  # The runtime is built against danjboyd's libobjc2, whose headers it
  # includes and whose library it links.  The headers go into one folder with
  # the runtime's stand-in Foundation headers, which take precedence:
  # build-script passes CMake options through a shell eval, where the ';' of
  # a CMake list would break.
  step "libobjc2"
  cmake -G Ninja -S "$SRC/libobjc2" -B "$WORK/build/libobjc2" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ \
    -DCMAKE_INSTALL_PREFIX="$WORK/objc" -DTESTS=OFF >/dev/null
  ninja -C "$WORK/build/libobjc2" install >/dev/null
  rm -rf "$WORK/objc-include"
  cp -R "$WORK/objc/include" "$WORK/objc-include"
  cp -R "$SRC/swift/stdlib/public/runtime/GNUstepCompatHeaders/." "$WORK/objc-include/"
  # libobjc2's private protocol.h (with selector.h, which it includes): the
  # runtime needs the complete Protocol type that relative pointers to it
  # require, and includes it where __has_include finds it ("[Runtime] Build
  # the Objective-C parts of the runtime against GNUstep" in swift).  The
  # installed headers only declare it.
  cp "$SRC/libobjc2/protocol.h" "$SRC/libobjc2/selector.h" "$WORK/objc-include/"
  # CMake's find_library: libobjc from here, gnustep-base from GNUstep.
  CMAKE_LIBRARY_PATH=$WORK/objc/lib:$GNUSTEP/lib
  export CMAKE_LIBRARY_PATH
fi

# Only what compiling needs: without SourceKit (the editor service), Swift's
# own test libraries and tools (the private stdlib, swift-reflection-test),
# docs, and LLVM's examples and benchmarks.  Without Embedded Swift too: with
# Objective-C interop on, the gnustep-swift branch passes -enable-objc-interop
# to EmbeddedPlatform's modules, which Embedded Swift rejects.
step "Swift (several hours)"
# CMake's own Release flags, without the warnings about variables and
# functions that only assert() and debug code use: built without
# assertions, LLVM and Swift give thousands.
# build-script sets CMAKE_C(XX)_FLAGS itself, so these go in the Release ones.
RELEASE_FLAGS="-O3 -DNDEBUG -Wno-unused-variable -Wno-unused-but-set-variable -Wno-unused-function"
# --reconfigure: build-script runs CMake only for a new build folder, so
# without it, options changed here wouldn't reach a build that was started.
set -- \
  --reconfigure \
  --release --no-assertions --no-swift-stdlib-assertions \
  --build-subdir=gnustep-swift \
  --jobs="$JOBS" \
  --llvm-targets-to-build="AArch64;X86" \
  --bootstrapping=hosttools \
  --skip-early-swift-driver \
  --skip-build-benchmarks \
  --skip-build-clang-tools-extra --skip-build-compiler-rt --skip-build-lld \
  --build-embedded-stdlib=0 --build-swift-private-stdlib=0 \
  --swift-include-tests=0 --llvm-include-tests=0 \
  --build-swift-static-stdlib=0 \
  --install-swift --install-destdir="$STAGE" --install-prefix=/usr \
  --extra-cmake-options="-DLLVM_PARALLEL_LINK_JOBS=1 -DSWIFT_PARALLEL_LINK_JOBS=1" \
  --extra-cmake-options="-DSWIFT_BUILD_SOURCEKIT=FALSE -DSWIFT_INCLUDE_DOCS=FALSE" \
  --extra-cmake-options="-DSWIFT_INCLUDE_TEST_BINARIES=FALSE" \
  --extra-cmake-options="-DSWIFT_SHOULD_BUILD_EMBEDDED_STDLIB=FALSE" \
  --extra-cmake-options="-DLLVM_INCLUDE_EXAMPLES=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF" \
  --extra-cmake-options="-DCMAKE_C_FLAGS_RELEASE='$RELEASE_FLAGS' -DCMAKE_CXX_FLAGS_RELEASE='$RELEASE_FLAGS'"
if [ "$PLATFORM" = macos-arm64 ]; then
  # The compiler only: it builds for Linux, with the runtime of a Linux
  # archive, and runs on macOS's own Swift runtime, so no standard library
  # for macOS, nor its remote mirror and backtracer (--skip-build-osx, or
  # build-script still asks ninja for the missing stdlib target), nor the
  # C++ interop overlay, which CMake builds on its own and which needs the
  # stdlib's _Builtin_float.  Without zstd, and without looking in
  # Homebrew's folder for libraries, so that the compiler only links with
  # macOS's own.
  set -- "$@" --swift-darwin-supported-archs=arm64 --stdlib-deployment-targets=macosx-arm64 \
    --build-swift-dynamic-stdlib=0 --build-swift-remote-mirror=0 --build-swift-libexec=0 \
    --skip-build-osx \
    --swift-install-components="autolink-driver;compiler;compiler-swift-syntax-lib;clang-builtin-headers;swift-syntax-lib;license" \
    --extra-cmake-options="-DLLVM_ENABLE_ZSTD=OFF -DCMAKE_IGNORE_PREFIX_PATH=/opt/homebrew" \
    --extra-cmake-options="-DSWIFT_BUILD_STDLIB_CXX_MODULE=FALSE"
else
  # Objective-C interop off Apple platforms means GNUstep's runtime.  The
  # last argument goes on to build-script-impl.  libexec is swift-backtrace,
  # the crash backtracer, which the runtime starts from
  # usr/libexec/swift/linux.
  set -- "$@" --use-linker=lld \
    --swift-install-components="autolink-driver;compiler;compiler-swift-syntax-lib;clang-builtin-headers;stdlib;sdk-overlay;libexec;swift-syntax-lib;swift-remote-mirror;license" \
    --extra-cmake-options="-DSWIFT_OBJC_INTEROP_INCLUDE_DIRS=$WORK/objc-include" \
    --swift-objc-interop=1
fi
rm -rf "$STAGE"
SWIFT_BUILD_ROOT=$WORK/build python3 "$SRC/swift/utils/build-script" "$@"

# swift-driver, the compiler's driver, built by the host's Swift with the
# dependencies pinned in sources.conf.  On Linux it carries its own Swift
# runtime, so it doesn't depend on the bootstrap toolchain.
step "swift-driver"
static=""
[ "$PLATFORM" = macos-arm64 ] || static=--static-swift-stdlib
(cd "$SRC/swift-driver" && SWIFTCI_USE_LOCAL_DEPS=1 "$HOST_SWIFT" build -c release \
  --product swift-driver $static --build-path "$WORK/build/swift-driver" -j "$JOBS")
cp "$WORK/build/swift-driver/release/swift-driver" "$STAGE/usr/bin/"
(cd "$STAGE/usr/bin" && ln -sf swift-driver swift && ln -sf swift-driver swiftc \
  && ln -sf swift-frontend swiftc-legacy-driver)

if [ "$PLATFORM" != macos-arm64 ]; then
  # The compiler's Swift code runs on the bootstrap toolchain's runtime, not
  # on the GNUstep interop runtime built here, whose ABI differs (see
  # "[local] Run the compiler on the host Swift runtime" in swift).  Its RPATH
  # names the bootstrap toolchain: take that runtime along, into
  # lib/swift/host-runtime, and point the RPATH there.  It stays an RPATH,
  # which applies to the libraries loaded through it as well.
  step "Host runtime"
  host_runtime=$BOOTSTRAP/usr/lib/swift/linux
  mkdir -p "$STAGE/usr/lib/swift/host-runtime"
  cp -L "$host_runtime"/*.so "$STAGE/usr/lib/swift/host-runtime/"
  find "$STAGE/usr/bin" "$STAGE/usr/lib/swift/host" -type f | while read -r file; do
    rpath=$(patchelf --print-rpath "$file" 2>/dev/null) || continue
    case ":$rpath:" in *":$host_runtime:"*) ;; *) continue ;; esac
    up=$(dirname "${file#$STAGE/usr/}" | sed 's|[^/][^/]*|..|g')
    patchelf --force-rpath --set-rpath \
      "$(echo "$rpath" | sed "s|$host_runtime|\$ORIGIN/$up/lib/swift/host-runtime|")" "$file"
    echo "${file#$STAGE/}: $(patchelf --print-rpath "$file")"
  done
  if grep -rlF "$BOOTSTRAP" "$STAGE/usr/bin" "$STAGE/usr/lib/swift/host" >/dev/null 2>&1; then
    echo "warning: these still name $BOOTSTRAP:" >&2
    grep -rlF "$BOOTSTRAP" "$STAGE/usr/bin" "$STAGE/usr/lib/swift/host" >&2 || true
  fi
fi

if [ "$PLATFORM" = macos-arm64 ]; then
  # The compiler has to run on Macs without Homebrew or MacPorts.
  step "Libraries"
  foreign=$(find "$STAGE/usr/bin" "$STAGE/usr/lib" -type f -perm -u+x -exec otool -L {} + 2>/dev/null \
    | grep -E '^[[:space:]]+(/opt/|/usr/local/)' | sort -u || true)
  [ -z "$foreign" ] || die "the toolchain links with libraries outside macOS:
$foreign"
  echo "only macOS's own libraries"
fi

step "Packing $NAME"
share=$STAGE/usr/share/gnustep-swift
mkdir -p "$share/licenses"
cp "$SOURCES" "$share/sources.conf"
cp "$SOURCES" "$DIST/gnustep-swift-$ID.sources"
cp "$SRC/swift/LICENSE.txt" "$share/licenses/swift.txt"
cp "$SRC/swift-driver/LICENSE.txt" "$share/licenses/swift-driver.txt"
cp "$SRC/swift-syntax/LICENSE.txt" "$share/licenses/swift-syntax.txt"
cp "$SRC/llvm-project/llvm/LICENSE.TXT" "$share/licenses/llvm.txt"
cp "$SRC/libobjc2/COPYING" "$share/licenses/libobjc2.txt" 2>/dev/null || true
{
  echo "GNUstep Swift toolchain $ID for $PLATFORM"
  echo "Built $(date -u +%Y-%m-%dT%H:%M:%SZ) on $(uname -sr)"
  [ "$PLATFORM" = macos-arm64 ] || echo "Runtime linked with $GNUSTEP/lib/$(cd "$GNUSTEP/lib" && ls libgnustep-base.so.* | sort | tail -1)"
} > "$share/BUILD.txt"
rm -rf "$WORK/pack" && mkdir -p "$WORK/pack"
mv "$STAGE" "$WORK/pack/$NAME"
tar -C "$WORK/pack" -cf - "$NAME" | xz -T0 -6 > "$DIST/$NAME.tar.xz"
mv "$WORK/pack/$NAME" "$STAGE" && rmdir "$WORK/pack"
(cd "$DIST" && { sha256sum "$NAME.tar.xz" 2>/dev/null || shasum -a 256 "$NAME.tar.xz"; } > "$NAME.tar.xz.sha256")
echo
echo "Built $DIST/$NAME.tar.xz ($(du -h "$DIST/$NAME.tar.xz" | cut -f1))."
echo "Publish it with ./release.sh."

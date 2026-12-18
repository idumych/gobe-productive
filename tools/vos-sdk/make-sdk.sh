#!/bin/sh
# make-sdk.sh — a link-time SDK for VitruvianOS 0.7.0 from V\OS's own packages (vos for the
# libraries, vos-dev for headers and vos.pc, vos-buildtools for rc/xres/resattr), so an app can
# be compiled, linked and packaged as a .deb without a VitruvianOS machine.
#
#   sh tools/vos-sdk/make-sdk.sh [WORK_DIR]        (default ./.vos-sdk)
#   . WORK_DIR/sdk/env.sh && make deb
#
# Needs curl, sha256sum and dpkg-deb (Arch: pacman -S dpkg). Runs on amd64 or arm64; for the
# release .debs, build in Debian trixie (V\OS's userland, glibc 2.41), as deb.yml does.
#
# None of these libraries go into the package: the app uses the ones installed on
# VitruvianOS. The link proves every symbol the app needs is exported by 0.7.0.
set -eu

VOS_VERSION=0.7.0
# The repo has no release suite, only nightlies, and it keeps one build of each package,
# so take whichever 0.7.x build its index has now, checked against the index's SHA-256.
# The .deb still requires only vos (>= 0.7.0) (build-deb.sh): the release test on 0.7.0's
# own image catches a symbol that only newer builds have.
REPO=https://repo.v-os.dev
WORK=$(mkdir -p "${1:-.vos-sdk}" && cd "${1:-.vos-sdk}" && pwd)
SDK=$WORK/sdk

case "$(uname -m)" in
	x86_64) ARCH=amd64 ;;
	aarch64) ARCH=arm64 ;;
	*) echo "make-sdk: unsupported architecture $(uname -m)" >&2; exit 1 ;;
esac

# "sha256 pool-path version" for vos, vos-dev and vos-buildtools
SUMS=$(curl -fsSL "$REPO/dists/stable-nightly/main/binary-$ARCH/Packages.gz" | gunzip |
	awk -v RS= -F'\n' -v want="${VOS_VERSION%.*}." '
	{ p = f = v = h = ""
	  for (i = 1; i <= NF; i++) {
		if ($i ~ /^Package: /) p = substr($i, 10)
		if ($i ~ /^Filename: /) f = substr($i, 11)
		if ($i ~ /^Version: /) v = substr($i, 10)
		if ($i ~ /^SHA256: /) h = substr($i, 9) }
	  if (p ~ /^vos(-dev|-buildtools)?$/ && index(v, want) == 1) print h, f, v }')
[ "$(echo "$SUMS" | grep -c .)" = 3 ] && [ "$(echo "$SUMS" | cut -d' ' -f3 | sort -u | wc -l)" = 1 ] || {
	echo "make-sdk: no single $VOS_VERSION build of vos, vos-dev and vos-buildtools in the index:" >&2
	echo "$SUMS" >&2; exit 1; }
VOS_DEB=$(echo "$SUMS" | head -1 | cut -d' ' -f3)

rm -rf "$SDK" "$WORK/root"; mkdir -p "$WORK/debs" "$WORK/root" "$SDK/lib" "$SDK/bin"
echo "$SUMS" | while read -r sum path version; do
	deb=$WORK/debs/${path##*/}
	[ -f "$deb" ] || curl -fsSL -o "$deb" "$REPO/$path"
	echo "$sum  $deb" | sha256sum -c --quiet
	dpkg-deb -x "$deb" "$WORK/root"
done

R=$WORK/root
cp -a "$R/usr/include" "$SDK/include"
# vos-dev's private headers (Tracker, app_server, AboutWindow.h…): apps that need them
# use $VOS_PRIVATE, which is /system/develop/headers/private on V\OS itself.
cp -a "$R/system/develop/headers/private" "$SDK/include/private"
cp -a "$R"/lib/lib*.so* "$R"/usr/lib/lib*.so "$R"/lib/*.a "$SDK/lib/"
cp "$R"/usr/lib/vos/buildtools/rc "$R"/usr/lib/vos/buildtools/xres \
	"$R"/usr/lib/vos/buildtools/resattr "$SDK/bin/"
# shortcut: 0.7.0's arm64 vos-buildtools holds x86-64 binaries (Vitruvian#351), so arm64 builds rc, xres and
# resattr from the tag's source (needs git cmake ninja-build bison flex libfl-dev
# zlib1g-dev); drop this once the arm64 package is native.
if [ "$ARCH" = arm64 ]; then
	[ -d "$WORK/src" ] || git clone -q --depth 1 --branch "$VOS_VERSION" \
		https://github.com/VitruvianOS/Vitruvian.git "$WORK/src"
	mkdir -p "$WORK/src/buildtools"
	( cd "$WORK/src/buildtools" &&
	  cmake -DBUILDTOOLS_MODE=1 -DVOS_DYNAMIC_LINKER=/lib/ld-linux-aarch64.so.1 .. -GNinja &&
	  ninja )
	B=$WORK/src/buildtools/src/bin
	cp "$B/rc/rc" "$B/xres" "$B/resattr" "$SDK/bin/"
fi
sed -e "s|^prefix=.*|prefix=$SDK|" -e "s|^libdir=.*|libdir=$SDK/lib|" \
	-e "s|-I/usr/include|-I$SDK/include|g" -e "s|^Version: *$|Version: $VOS_VERSION|" \
	"$R"/usr/lib/*/pkgconfig/vos.pc > "$SDK/lib/vos.pc"

# libbe needs libnm, libre, libvpx and ICU 76, which a build machine needn't have: leave
# them to the V\OS the app runs on. The app's own undefined symbols still fail the link.
cat > "$SDK/env.sh" <<EOF
# source me: . $SDK/env.sh
export PATH="$SDK/bin:\$PATH"
export PKG_CONFIG_PATH="$SDK/lib"
export LDFLAGS="-L$SDK/lib -Wl,-rpath-link=$SDK/lib -Wl,--unresolved-symbols=ignore-in-shared-libs"
export VOS_VERSION=$VOS_VERSION
export VOS_PRIVATE=$SDK/include/private
EOF
echo "VitruvianOS $VOS_VERSION SDK ($ARCH, build $VOS_DEB) in $SDK"
echo "Use it with:   . $SDK/env.sh && make deb"

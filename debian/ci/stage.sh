#!/bin/bash
# SPDX-License-Identifier: BSD-3-Clause
#
# debian/ci/stage.sh COMMAND [ARGS]: one stage of the Debian package build
# on a GitHub-hosted arm64 runner. A full build takes longer than the job
# limit, so it runs as a chain of jobs that hand the build tree and the
# build container on as artifacts.
#
#   prepare              free disk space, add swap
#   toolchain            build the container image with the build
#                        dependencies of the source tree and save it to
#                        $W/toolchain.tar.zst
#   restore              load the container image and unpack $W/state.tar.zst
#   incremental          load the container image, unpack $W/base.tar.zst and
#                        sync it
#   sync                 bring the build tree to the sources of this checkout
#                        (see below)
#   base                 pack the completed build tree into $W/base.tar.zst,
#                        the container image into $W/toolchain.tar.zst and
#                        describe both in $W/BASE
#   build DEADLINE       run dpkg-buildpackage until the epoch DEADLINE; print
#                        done=true or done=false for $GITHUB_OUTPUT, and
#                        failed=true if the build failed (the tree is still
#                        packed, so that a fixed run can resume it)
#   save                 pack the build tree into $W/state.tar.zst
#
# W is the work directory ($RUNNER_TEMP/b by default); the source tree is
# $W/chromium-<version>, created by debian/ci/source.sh $W. Inside the
# container the work directory is /b, so that paths stay the same in every
# stage and ninja can continue where the previous stage stopped.
#
# An incremental build starts from the tree of a completed build (base), a
# resumed one from the tree of an interrupted build (state). The
# sources of this checkout are prepared in a separate tree exactly as for a
# full build (debian/ci/source.sh, quilt patches, configure step) and copied
# over the base tree with rsync --checksum: unchanged files keep their old
# times, changed and new files get the current time, files that are gone are
# deleted, out/ is kept. ninja then rebuilds only what depends on changes, and
# the ThinLTO cache in out/ shortens the final link. A new upstream version
# works the same way and reuses whatever did not change. The base container
# is kept as well; a new toolchain needs a full build (base=none), since
# objects of different compilers, Rust in particular, do not mix.
set -euo pipefail
W=${W:-${RUNNER_TEMP:-/tmp}/b}
IMAGE=chromium-build
SUITE=${SUITE:-forky}
fail() { echo "stage.sh: $*" >&2; exit 1; }
src() {
	set -- "$W"/chromium-*/debian/rules
	[ $# = 1 ] && [ -f "$1" ] || fail "no source tree in $W"
	basename "$(dirname "$(dirname "$1")")"
}

case ${1:-} in
prepare)
	df -h / | tail -1
	sudo rm -rf /usr/local/lib/android /usr/local/.ghcup /usr/share/dotnet /usr/share/swift \
		/opt/ghc /opt/hostedtoolcache /usr/local/share/powershell /usr/local/share/chromium \
		/usr/local/lib/node_modules /usr/lib/jvm || true
	sudo docker image prune -a -f > /dev/null || true
	if ! swapon --show=NAME --noheadings | grep -q /swap-build; then
		sudo fallocate -l 8G /swap-build
		sudo chmod 600 /swap-build
		sudo mkswap /swap-build > /dev/null
		sudo swapon /swap-build
	fi
	df -h / | tail -1
	free -g | head -3
	nproc
	;;
toolchain)
	s=$(src)
	docker rm -f tc > /dev/null 2>&1 || true
	docker run --name tc -v "$W/$s/debian:/src/debian:ro" "debian:$SUITE" sh -c '
set -eu
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends build-essential dpkg-dev ca-certificates zstd > /tmp/apt.log 2>&1 \
	|| { tail -30 /tmp/apt.log; exit 1; }
apt-get build-dep -y --no-install-recommends /src >> /tmp/apt.log 2>&1 || { tail -60 /tmp/apt.log; exit 1; }
apt-get clean
rm -rf /var/lib/apt/lists/*
dpkg-query -W -f "\${Package} \${Version}\n" | grep -E "^(clang|lld|llvm|rustc|libstd-rust-dev|nodejs|libc\+\+-|qt6-base-dev) " || true'
	docker commit tc "$IMAGE" > /dev/null
	docker rm tc > /dev/null
	docker save "$IMAGE" | zstd -q -T0 -3 -o "$W/toolchain.tar.zst"
	ls -la "$W/toolchain.tar.zst"
	;;
restore)
	zstd -q -d -c "$W/toolchain.tar.zst" | docker load -q
	rm -f "$W/toolchain.tar.zst"
	zstd -q -d -c "$W/state.tar.zst" | tar -C "$W" -xf -
	rm -f "$W/state.tar.zst"
	src > /dev/null
	df -h / | tail -1
	;;
incremental)
	zstd -q -d -c "$W/toolchain.tar.zst" | docker load -q
	zstd -q -d -c "$W/base.tar.zst" | tar -C "$W" -xf -
	rm -f "$W/base.tar.zst" "$W/build.log"
	cat "$W/BASE" >&2
	exec "$0" sync
	;;
sync)
	old=$(src)
	mkdir -p "$W/new"
	"$(dirname "$0")/source.sh" "$W/new" > /dev/null
	set -- "$W"/new/chromium-*/debian/rules
	s=$(basename "$(dirname "$(dirname "$1")")")
	# quilt patches and configure step in the new tree, so that the files
	# they generate compare equal with those of the base tree
	mkdir -p "$W/home"
	docker run --rm --user "$(id -u):$(id -g)" -e HOME=/b/home -v "$W:/b" -w "/b/new/$s" "$IMAGE" sh -c '
set -e
dpkg-source --before-build . > /dev/null
debian/rules debian/stamp-configure > /b/configure.log 2>&1 || { tail -40 /b/configure.log; exit 1; }'
	[ "$old" = "$s" ] || mv "$W/$old" "$W/$s"
	rsync -rlpc --delete --exclude=/out/ --stats "$W/new/$s/" "$W/$s/" \
		| grep -E '^(Number of (regular )?files transferred|Number of deleted files)' >&2
	rm -rf "$W/new" "$W/configure.log"
	df -h / | tail -1
	;;
base)
	s=$(src)
	rm -f "$W/base.tar.zst" "$W/toolchain.tar.zst"
	tar -C "$W" -cf - "$s" | zstd -q -T0 -3 -o "$W/base.tar.zst"
	docker save "$IMAGE" | zstd -q -T0 -3 -o "$W/toolchain.tar.zst"
	{
		echo "tree=$s"
		echo "version=$(sed -n '1s/^chromium (\([^)]*\)).*/\1/p' "$W/$s/debian/changelog")"
		echo "commit=$(git -C "$(dirname "$0")" rev-parse HEAD 2>/dev/null || echo unknown)"
		echo "date=$(date -u +%Y-%m-%dT%H:%MZ)"
	} > "$W/BASE"
	cat "$W/BASE"
	ls -la "$W/base.tar.zst" "$W/toolchain.tar.zst"
	;;
build)
	deadline=${2:?deadline}
	s=$(src)
	left=$(( deadline - $(date +%s) ))
	if [ "$left" -lt 900 ]; then
		echo "no time left for building" >&2
		echo done=false
		exit 0
	fi
	echo "building for at most $(( left / 60 )) min" >&2
	mkdir -p "$W/home"
	set +e
	docker run --rm --user "$(id -u):$(id -g)" -e HOME=/b/home -e LEFT="$left" \
		-e DEB_BUILD_OPTIONS="nocheck noautodbgsym terse parallel=$(nproc)" \
		-v "$W:/b" -w "/b/$s" "$IMAGE" sh -c '
timeout -s INT -k 10m "$LEFT" dpkg-buildpackage -b -nc -us -uc >> /b/build.log 2>&1
rc=$?
grep -E "^\[[0-9]+/[0-9]+\]" /b/build.log | tail -1
exit $rc' >&2
	rc=$?
	set -e
	case $rc in
	0)  echo done=true ;;
	124) echo done=false ;;
	*)  tail -150 "$W/build.log" >&2
	    echo "stage.sh: dpkg-buildpackage failed ($rc), the tree is kept for a resumed run" >&2
	    echo done=false
	    echo failed=true ;;
	esac
	;;
save)
	s=$(src)
	rm -f "$W/state.tar.zst"
	tar -C "$W" -cf - "$s" build.log | zstd -q -T0 -3 -o "$W/state.tar.zst"
	ls -la "$W/state.tar.zst"
	;;
*)
	fail "unknown command ${1:-}"
	;;
esac

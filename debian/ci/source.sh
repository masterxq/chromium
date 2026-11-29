#!/bin/bash
# SPDX-License-Identifier: BSD-3-Clause
#
# debian/ci/source.sh DIR: create the source tree DIR/chromium-<version> of
# the committed HEAD. It is the upstream release tarball (with all DEPS
# subprojects) without the Files-Excluded of debian/copyright, plus the diff
# between the upstream tag and HEAD, which brings in the commits of the fork
# and debian/. Run from a clone of the fork; the clone may be shallow and
# partial (blob:none), the tag and the changed blobs are fetched on demand.
set -euo pipefail
cd "$(dirname "$0")/../.."
fail() { echo "source.sh: $*" >&2; exit 1; }
[ $# = 1 ] || fail "usage: source.sh DIR"
mkdir -p "$1"
DIR=$(cd "$1" && pwd)
V=$(sed -n '1s/^chromium (\([^-]*\)-.*/\1/p' debian/changelog)
[ -n "$V" ] || fail "no upstream version in debian/changelog"
TAG=$V
TARBALL=chromium-$V-linux.tar.xz
URL=https://github.com/chromium-linux-tarballs/chromium-tarballs/releases/download/$V/$TARBALL
grep -q " $TARBALL\$" debian/ci/tarball.sha256 || fail "no checksum for $TARBALL in debian/ci/tarball.sha256"
SRC=$DIR/chromium-$V
[ ! -e "$SRC" ] || fail "$SRC exists"

# fork changes against the upstream tag
git rev-parse -q --verify "refs/tags/$TAG^{commit}" > /dev/null \
	|| git fetch -q --no-tags --depth=1 --filter=blob:none origin "refs/tags/$TAG:refs/tags/$TAG"
git diff --binary --full-index "refs/tags/$TAG" HEAD > "$DIR/fork.diff"
echo "fork diff: $(git diff --shortstat "refs/tags/$TAG" HEAD)"

# upstream tarball
if [ ! -f "$DIR/$TARBALL" ]; then
	curl -fsSL --retry 5 -o "$DIR/$TARBALL.part" "$URL"
	mv "$DIR/$TARBALL.part" "$DIR/$TARBALL"
fi
(cd "$DIR" && sha256sum -c --quiet "$OLDPWD/debian/ci/tarball.sha256") || fail "checksum mismatch for $TARBALL"

# Files-Excluded of debian/copyright, as in get-orig-source of debian/rules
top=$( { tar -tf "$DIR/$TARBALL" 2>/dev/null || true; } | head -n1 | cut -d/ -f1)
[ -n "$top" ] || fail "empty $TARBALL"
python3 -I - debian/copyright "$top" > "$DIR/excludes" <<'PY'
import sys
lines = open(sys.argv[1], encoding='utf-8').read().split('\n')
top = sys.argv[2]
out, on = [], False
for l in lines:
    if l.startswith('Files-Excluded:'):
        on = True
        l = l[len('Files-Excluded:'):]
    elif on and not l.startswith(' '):
        break
    if on:
        p = l.strip()
        if p:
            out.append(p if p.startswith('*') else f'{top}/{p}')
print('\n'.join(out))
PY
[ -s "$DIR/excludes" ] || fail "no Files-Excluded in debian/copyright"
tar -C "$DIR" --exclude-from="$DIR/excludes" -xf "$DIR/$TARBALL"
# Debian applies its patches after the exclusion, and some of them recreate
# excluded files; restore the excluded files that the fork diff modifies
git diff --name-status --no-renames "refs/tags/$TAG" HEAD | awk '$1 == "M" {print $2}' \
	| while read -r f; do [ -e "$DIR/$top/$f" ] || printf '%s/%s\n' "$top" "$f"; done > "$DIR/restore"
if [ -s "$DIR/restore" ]; then
	echo "restoring excluded files that the fork modifies:"; cat "$DIR/restore"
	tar -C "$DIR" -xf "$DIR/$TARBALL" --files-from="$DIR/restore" || fail "cannot restore excluded files"
fi
[ "$top" = "chromium-$V" ] || mv "$DIR/$top" "$SRC"
find "$SRC" -depth -type d -empty -delete
rm -f "$DIR/excludes" "$DIR/restore"

(cd "$SRC" && GIT_CEILING_DIRECTORIES="$DIR" git apply -p1 --whitespace=nowarn "$DIR/fork.diff") \
	|| fail "fork diff does not apply to $TARBALL"
rm -f "$DIR/fork.diff" "$DIR/$TARBALL"
chmod +x "$SRC/debian/rules"
echo "$SRC"

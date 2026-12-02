#!/usr/bin/env bash
# Make ./bin/yabai the running yabai: sign it into $DEPLOY_DIR, point
# $DEPLOY_LINK at it, restart the service, and reinstall the scripting addition
# when OSAX_VERSION changed. Run through `make deploy`, which builds first.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
dir="${DEPLOY_DIR:-$HOME/.config/yabai/compatibility/dev}"
link="${DEPLOY_LINK:-/opt/homebrew/bin/yabai}"
cert="${DEPLOY_CERT:-JankyBorders Local Code Signing}"
osax_plist=/Library/ScriptingAdditions/yabai.osax/Contents/Resources/payload.bundle/Contents/Info.plist

die() { echo "deploy: $*" >&2; exit 1; }

[ -x "$repo/bin/yabai" ] || die "$repo/bin/yabai is missing; build first"
[ ! -e "$link" ] || [ -L "$link" ] || die "$link is a regular file, not a symlink; refusing to replace it"
mkdir -p "$dir"

# Accessibility is granted per path and signing certificate, so always land on
# $dir/yabai signed with the same identity. Sign a copy and rename it over the
# old one: overwriting a running binary in place gets it killed.
cp "$repo/bin/yabai" "$dir/yabai.new"
codesign -f -s "$cert" -i com.asmvik.yabai "$dir/yabai.new"
sig="$(codesign -dvv "$dir/yabai.new" 2>&1)"
grep -qF "Authority=$cert" <<<"$sig" || die "$dir/yabai.new isn't signed with '$cert'"

new_sa="$(sed -n 's/^#define OSAX_VERSION *"\(.*\)"/\1/p' "$repo/src/osax/common.h")"
old_sa="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$osax_plist" 2>/dev/null || true)"

"$dir/yabai.new" --stop-service || true
[ -f "$dir/yabai" ] && cp -p "$dir/yabai" "$dir/yabai.prev"
mv -f "$dir/yabai.new" "$dir/yabai"

current="$(readlink "$link" 2>/dev/null || true)"
if [ "$current" != "$dir/yabai" ]; then
    [ -n "$current" ] && echo "$current" > "$dir/original-symlink.txt"
    ln -sfn "$dir/yabai" "$link"
    echo "==> $link now points to $dir/yabai (was: ${current:-nothing})"
fi

rev="$(git -C "$repo" rev-parse --short HEAD)"
[ -z "$(git -C "$repo" status --porcelain -- src makefile)" ] || rev="$rev+dirty"
echo "$rev $(date +%Y-%m-%dT%H:%M:%S%z)" > "$dir/deployed.txt"

# yabai reinstalls the addition only when the version string differs. The
# first --load-sa reinstalls and restarts the Dock; the second injects the new
# payload into the restarted Dock and validates it.
if [ "$new_sa" != "$old_sa" ]; then
    echo "==> scripting addition ${old_sa:-none} -> $new_sa (restarts the Dock)"
    sudo "$link" --load-sa
    for _ in $(seq 1 40); do pgrep -x Dock >/dev/null && break; sleep 0.25; done
    sleep 2
    sudo "$link" --load-sa
fi

"$link" --start-service
echo "==> deployed $rev to $dir/yabai (rollback: mv $dir/yabai.prev $dir/yabai && yabai --restart-service)"

#!/bin/sh
set -eu
cd "$(dirname "$0")"
target="${1:-$HOME/.openclaw/workspace/skills}/photo-curator"
mkdir -p "$target"
if [ -e "$target/SKILL.md" ] || [ -e "$target/photo-curator" ]; then
    echo "Existing skill at $target, refusing to overwrite." >&2
    exit 1
fi
cp "$PWD/skills/photo-curator/SKILL.md" "$target/SKILL.md"
ln -s "$PWD" "$target/source"
install -m 755 "$PWD/skills/photo-curator/photo-curator" "$target/photo-curator"

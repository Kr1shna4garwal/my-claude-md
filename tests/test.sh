#!/usr/bin/env bash
# Tests for install.sh and the statusline. Every test runs against a
# throwaway HOME, so the real ~/.claude is never touched.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0

ok() {
    PASS=$((PASS + 1))
    printf '  pass  %s\n' "$1"
}
bad() {
    FAIL=$((FAIL + 1))
    printf '  FAIL  %s\n' "$1"
}
check() {
    local name="$1"
    shift
    if "$@" >/dev/null 2>&1; then ok "$name"; else bad "$name"; fi
}
check_not() {
    local name="$1"
    shift
    if "$@" >/dev/null 2>&1; then bad "$name"; else ok "$name"; fi
}

# The installer runs from a copy of the public files, so private additions in
# this checkout never reach these tests.
PUB="$WORK/public"
mkdir -p "$PUB"
cp -R "$ROOT/claude" "$ROOT/install.sh" "$PUB/"

# A second copy with a private folder next to the installer.
PRIV="$WORK/with-private"
mkdir -p "$PRIV/private/skills/demo/notes"
cp -R "$ROOT/claude" "$ROOT/install.sh" "$PRIV/"
printf '## Private rules\n\nKept on this machine.\n' >"$PRIV/private/CLAUDE.md"
printf -- '---\nname: demo\n---\n' >"$PRIV/private/skills/demo/SKILL.md"
echo "a note" >"$PRIV/private/skills/demo/notes/a.md"

# A stand-in npx keeps a run with skills on off the network.
mkdir -p "$WORK/bin"
printf '#!/bin/sh\nexit 0\n' >"$WORK/bin/npx"
chmod +x "$WORK/bin/npx"

# Run the installer with HOME pointed at a sandbox folder.
install_in() {
    local home="$1"
    shift
    env -u CLAUDE_CONFIG_DIR HOME="$home" bash "$PUB/install.sh" --no-skills "$@"
}
# Run a copy of the installer (first argument) with skills on.
install_from() {
    local src="$1" home="$2"
    shift 2
    env -u CLAUDE_CONFIG_DIR HOME="$home" PATH="$WORK/bin:$PATH" bash "$src/install.sh" "$@"
}
backup_count() {
    find "$1/.claude/backups" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l | tr -d ' '
}

echo "statusline"
out="$(jq --arg dir "$WORK" '.workspace.current_dir = $dir' "$ROOT/tests/fixtures/statusline-input.json" |
    bash "$ROOT/claude/hooks/statusline.sh" | sed $'s/\033\\[[0-9;]*m//g')"
check "shows the model" grep -qF "[Opus 4.8]" <<<"$out"
check "shows the folder" grep -qF "$(basename "$WORK")" <<<"$out"
check "shows context used" grep -qF "42%" <<<"$out"
# shellcheck disable=SC2016
check "shows cost" grep -qF '$1.23' <<<"$out"
check "shows session time" grep -qF "1h 2m" <<<"$out"
check "shows cache hit rate" grep -qF "↻90%" <<<"$out"
check "survives empty input" bash -c "echo '{}' | bash '$ROOT/claude/hooks/statusline.sh'"

echo "fresh install"
H="$WORK/fresh"
mkdir -p "$H"
check "installer exits 0" install_in "$H"
check "CLAUDE.md copied" cmp -s "$ROOT/claude/CLAUDE.md" "$H/.claude/CLAUDE.md"
check "statusline copied" cmp -s "$ROOT/claude/hooks/statusline.sh" "$H/.claude/hooks/statusline.sh"
check "statusline is executable" test -x "$H/.claude/hooks/statusline.sh"
check "settings has only statusLine" jq -e 'keys == ["statusLine"]' "$H/.claude/settings.json"
check "statusLine points at the hook" jq -e '.statusLine.command == "bash ~/.claude/hooks/statusline.sh"' "$H/.claude/settings.json"

echo "second run changes nothing"
before="$(backup_count "$H")"
sum_before="$(cat "$H/.claude/CLAUDE.md" "$H/.claude/settings.json" | cksum)"
install_in "$H" >/dev/null 2>&1
check "no new backup" test "$(backup_count "$H")" = "$before"
check "files unchanged" test "$(cat "$H/.claude/CLAUDE.md" "$H/.claude/settings.json" | cksum)" = "$sum_before"

echo "existing config"
H="$WORK/existing"
mkdir -p "$H/.claude"
echo "my own rules" >"$H/.claude/CLAUDE.md"
echo '{"model":"mine","statusLine":{"type":"command","command":"old.sh"},"env":{"KEEP":"1"}}' >"$H/.claude/settings.json"
cp "$H/.claude/CLAUDE.md" "$WORK/orig-CLAUDE.md"
cp "$H/.claude/settings.json" "$WORK/orig-settings.json"
check "installer exits 0" install_in "$H"
check "own model kept" jq -e '.model == "mine"' "$H/.claude/settings.json"
check "own env kept" jq -e '.env.KEEP == "1"' "$H/.claude/settings.json"
check "statusLine replaced" jq -e '.statusLine.command == "bash ~/.claude/hooks/statusline.sh"' "$H/.claude/settings.json"
B="$(find "$H/.claude/backups" -mindepth 1 -maxdepth 1 -type d | head -1)"
check "old CLAUDE.md in backup" cmp -s "$WORK/orig-CLAUDE.md" "$B/CLAUDE.md"
check "old settings in backup" cmp -s "$WORK/orig-settings.json" "$B/settings.json"

echo "uninstall"
check "uninstall exits 0" install_in "$H" --uninstall
check "CLAUDE.md restored" cmp -s "$WORK/orig-CLAUDE.md" "$H/.claude/CLAUDE.md"
check "settings restored" cmp -s "$WORK/orig-settings.json" "$H/.claude/settings.json"
check_not "statusline removed" test -e "$H/.claude/hooks/statusline.sh"
check_not "uninstall with no backup fails" install_in "$H" --uninstall

echo "--settings"
check "installer exits 0" install_in "$H" --settings
check "repo keys merged" jq -e '.permissions.defaultMode == "auto"' "$H/.claude/settings.json"
check "repo env merged" jq -e '.env.DISABLE_ERROR_REPORTING == "1"' "$H/.claude/settings.json"
check "own env still kept" jq -e '.env.KEEP == "1"' "$H/.claude/settings.json"

echo "--dry-run"
H="$WORK/dry"
mkdir -p "$H"
check "installer exits 0" install_in "$H" --dry-run
check_not "nothing written" test -e "$H/.claude"

echo "broken settings.json"
H="$WORK/broken"
mkdir -p "$H/.claude"
echo '{not json' >"$H/.claude/settings.json"
check "installer exits 0" install_in "$H"
check "broken file left untouched" test "$(cat "$H/.claude/settings.json")" = "{not json"

echo "CLAUDE_CONFIG_DIR"
H="$WORK/custom"
mkdir -p "$H"
check "installer exits 0" env HOME="$H" CLAUDE_CONFIG_DIR="$H/cfg" bash "$PUB/install.sh" --no-skills
check "installed into the custom folder" test -f "$H/cfg/CLAUDE.md"
# shellcheck disable=SC2016
check "statusLine uses the custom folder" jq -e --arg c "bash \"$H/cfg/hooks/statusline.sh\"" '.statusLine.command == $c' "$H/cfg/settings.json"

echo "no private folder"
H="$WORK/no-private"
mkdir -p "$H"
check "installer exits 0" install_from "$PUB" "$H"
check "CLAUDE.md is the public file" cmp -s "$ROOT/claude/CLAUDE.md" "$H/.claude/CLAUDE.md"
check_not "no skills copied" test -e "$H/.claude/skills"

echo "private additions"
H="$WORK/private"
mkdir -p "$H/.claude"
echo "my own rules" >"$H/.claude/CLAUDE.md"
{
    cat "$ROOT/claude/CLAUDE.md"
    printf '\n<!-- private additions: start -->\n\n'
    cat "$PRIV/private/CLAUDE.md"
    printf '\n<!-- private additions: end -->\n'
} >"$WORK/expected-CLAUDE.md"
check "installer exits 0" install_from "$PRIV" "$H"
check "private part appended after the public file" cmp -s "$WORK/expected-CLAUDE.md" "$H/.claude/CLAUDE.md"
check "private skills copied" diff -r "$PRIV/private/skills" "$H/.claude/skills"
before="$(backup_count "$H")"
install_from "$PRIV" "$H" >/dev/null 2>&1
check "second run appends nothing" cmp -s "$WORK/expected-CLAUDE.md" "$H/.claude/CLAUDE.md"
check "second run makes no new backup" test "$(backup_count "$H")" = "$before"
check "uninstall exits 0" install_from "$PRIV" "$H" --uninstall
check "CLAUDE.md restored" grep -qx "my own rules" "$H/.claude/CLAUDE.md"
check_not "private skills removed" test -e "$H/.claude/skills/demo"

H="$WORK/private-edit"
mkdir -p "$H/.claude/skills/demo"
echo "my own notes" >"$H/.claude/skills/demo/SKILL.md"
check "installer exits 0 over an existing skill" install_from "$PRIV" "$H"
check "existing skill replaced" cmp -s "$PRIV/private/skills/demo/SKILL.md" "$H/.claude/skills/demo/SKILL.md"
check "uninstall exits 0" install_from "$PRIV" "$H" --uninstall
check "existing skill restored" grep -qx "my own notes" "$H/.claude/skills/demo/SKILL.md"
check_not "added skill files removed" test -e "$H/.claude/skills/demo/notes"

H="$WORK/private-no-skills"
mkdir -p "$H"
check "installer exits 0 with --no-skills" install_from "$PRIV" "$H" --no-skills
check "private part still appended" cmp -s "$WORK/expected-CLAUDE.md" "$H/.claude/CLAUDE.md"
check_not "private skills skipped" test -e "$H/.claude/skills"

H="$WORK/private-dry"
mkdir -p "$H"
check "dry run exits 0" install_from "$PRIV" "$H" --dry-run
check_not "dry run writes nothing" test -e "$H/.claude"

echo "piped install (curl | bash)"
if command -v git >/dev/null 2>&1; then
    R="$WORK/remote"
    mkdir -p "$R"
    cp -R "$ROOT/claude" "$ROOT/install.sh" "$R/"
    (cd "$R" && git init -q && git add -A &&
        git -c user.name=test -c user.email=test@example.com commit -qm init) >/dev/null 2>&1
    H="$WORK/piped"
    mkdir -p "$H"
    check "installer exits 0" env -u CLAUDE_CONFIG_DIR HOME="$H" MY_CLAUDE_MD_REPO="file://$R" \
        bash -s -- --no-skills <"$ROOT/install.sh"
    check "CLAUDE.md copied" cmp -s "$ROOT/claude/CLAUDE.md" "$H/.claude/CLAUDE.md"
else
    echo "  skip  git not found"
fi

echo "repo hygiene"
check "settings.json is valid JSON" jq -e . "$ROOT/claude/settings.json"
check_not "no personal paths" grep -rIE "/(Users|home)/[A-Za-z0-9._-]+/" \
    "$ROOT/claude" "$ROOT/install.sh" "$ROOT/README.md"
check_not "unknown option is rejected" install_in "$WORK/fresh" --nope
if command -v git >/dev/null 2>&1 && git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
    check "private/ is ignored by git" git -C "$ROOT" check-ignore -q private/CLAUDE.md
    check "nothing in private/ is tracked" test -z "$(git -C "$ROOT" ls-files private)"
else
    echo "  skip  not a git checkout"
fi

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]

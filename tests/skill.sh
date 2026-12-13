#!/usr/bin/env bash
# Skill installer tests. No WordPress site and no network required.
#
# Covers:
#   - A released binary installs the SKILL.md from its own version tag.
#   - The installer never falls back to the main branch.
#   - A local checkout wins over the network and matches the edited code.
#   - A failed download exits with network_error and names the version.
#   - Bare `skill install` targets only the global destination; any
#     argument (a legacy per-agent destination) is a usage error.
#   - A Homebrew keg layout supplies the skill locally, through the bin symlink.
#   - Ordinary runs auto-sync the global skill when missing or stale, stay
#     silent, respect WPMCP_NO_SKILL=1 and never break the actual command.
#
# SPDX-FileCopyrightText: 2026 Plak Solutions S.A.C. <info@plak.io>
# SPDX-License-Identifier: AGPL-3.0-or-later

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WPMCP="${WPMCP:-$ROOT_DIR/wp-mcp.sh}"
TEST_DIR=$(mktemp -d "${TMPDIR:-/tmp}/wpmcp-skill.XXXXXX")
trap 'rm -rf "$TEST_DIR"' EXIT

if [ ! -x "$WPMCP" ]; then
    echo "Compiling wp-mcp.sh..."
    (cd "$ROOT_DIR" && ./compile.sh >/dev/null)
fi

# Ordinary runs auto-sync the global skill; keep the suite hermetic and let
# the sync cases below opt back in with WPMCP_NO_SKILL=0.
export WPMCP_NO_SKILL=1

if ! command -v jq >/dev/null 2>&1; then
    echo "jq is required for the skill tests." >&2
    exit 1
fi

VERSION="$(jq -r '.version' <<<"$("$WPMCP" --json version)")"
EXPECTED_URL="https://raw.githubusercontent.com/plakio/wp-mcp-cli/v${VERSION}/skills/wp-mcp/SKILL.md"

PASS=0
FAIL=0

pass() {
    PASS=$((PASS + 1))
    echo "  PASS  $1"
}

fail() {
    FAIL=$((FAIL + 1))
    echo "  FAIL  $1"
    shift
    local line
    for line in "$@"; do
        echo "        $line"
    done
}

assert_eq() {
    local label="$1" actual="$2" expected="$3"
    if [ "$actual" = "$expected" ]; then
        pass "$label"
    else
        fail "$label" "expected: $expected" "actual:   $actual"
    fi
}

assert_contains() {
    local label="$1" file="$2" needle="$3"
    if grep -Fq -- "$needle" "$file"; then
        pass "$label"
    else
        fail "$label" "missing in $file: $needle"
    fi
}

assert_not_contains() {
    local label="$1" file="$2" needle="$3"
    if grep -Fq -- "$needle" "$file"; then
        fail "$label" "unexpected in $file: $needle"
    else
        pass "$label"
    fi
}

# Fake curl: records argv and writes a sentinel to the -o target.
FAKE_BIN="$TEST_DIR/bin"
mkdir -p "$FAKE_BIN"
cat > "$FAKE_BIN/curl" <<'SH'
#!/usr/bin/env bash
set -u
printf '%s\n' "$@" >> "${WPMCP_TEST_CURL_LOG:?WPMCP_TEST_CURL_LOG is required}"

out=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o)
            out="${2:-}"
            shift 2
            ;;
        *)
            shift
            ;;
    esac
done

if [ "${WPMCP_TEST_CURL_FAIL:-0}" = "1" ]; then
    exit 22
fi
printf '%s\n' "downloaded skill" > "$out"
SH
chmod +x "$FAKE_BIN/curl"

HOME_DIR="$TEST_DIR/home"
mkdir -p "$HOME_DIR/skills-target"
CURL_LOG="$TEST_DIR/curl.log"

# An installed binary: no skills/ next to the script.
INSTALLED_DIR="$TEST_DIR/installed"
mkdir -p "$INSTALLED_DIR"
cp "$WPMCP" "$INSTALLED_DIR/wp-mcp.sh"
chmod +x "$INSTALLED_DIR/wp-mcp.sh"

install_installed() {
    HOME="$HOME_DIR" \
    WPMCP_HOME="$HOME_DIR/.wp-mcp" \
    WPMCP_TEST_CURL_LOG="$CURL_LOG" \
    PATH="$FAKE_BIN:$PATH" \
    "$INSTALLED_DIR/wp-mcp.sh" skill install
}

echo "Running wp-mcp-cli skill installer tests"

# 1. Installed binary downloads from the matching tag.
: > "$CURL_LOG"
set +e
OUT=$(install_installed 2>&1)
RC=$?
set -e

assert_eq "install exits 0" "$RC" "0"
assert_contains "downloads from the version tag" "$CURL_LOG" "$EXPECTED_URL"
assert_not_contains "does not download from main" "$CURL_LOG" "/cli/main/skills/"
assert_contains "reports the destination" <(printf '%s\n' "$OUT") ".agents/skills/wp-mcp/SKILL.md"
assert_eq "installed skill content" \
    "$(cat "$HOME_DIR/.agents/skills/wp-mcp/SKILL.md")" \
    "downloaded skill"
assert_eq "install writes the version marker" \
    "$(cat "$HOME_DIR/.agents/skills/wp-mcp/.wp-mcp-version")" "$VERSION"

# 2. A failed download is a network error that names the version.
rm -rf "$HOME_DIR/.agents"
: > "$CURL_LOG"
set +e
ERR=$(WPMCP_TEST_CURL_FAIL=1 install_installed 2>&1 >/dev/null)
RC=$?
set -e

assert_eq "failed download exits 4" "$RC" "4"
assert_contains "failed download names the version" <(printf '%s\n' "$ERR") "v$VERSION"
assert_eq "failed download installs nothing" \
    "$([ -f "$HOME_DIR/.agents/skills/wp-mcp/SKILL.md" ] && echo yes || echo no)" "no"

# 3. A checkout uses its local skill and never touches the network.
LOCAL_DIR="$TEST_DIR/local"
mkdir -p "$LOCAL_DIR/skills/wp-mcp"
cp "$WPMCP" "$LOCAL_DIR/wp-mcp.sh"
chmod +x "$LOCAL_DIR/wp-mcp.sh"
printf '%s\n' "local checkout skill" > "$LOCAL_DIR/skills/wp-mcp/SKILL.md"
: > "$CURL_LOG"

set +e
HOME="$HOME_DIR" \
WPMCP_HOME="$HOME_DIR/.wp-mcp" \
WPMCP_TEST_CURL_LOG="$CURL_LOG" \
WPMCP_TEST_CURL_FAIL=1 \
PATH="$FAKE_BIN:$PATH" \
"$LOCAL_DIR/wp-mcp.sh" skill install >/dev/null 2>&1
RC=$?
set -e

assert_eq "local install exits 0" "$RC" "0"
assert_eq "local skill wins" \
    "$(cat "$HOME_DIR/.agents/skills/wp-mcp/SKILL.md")" \
    "local checkout skill"
assert_eq "local install makes no network call" "$(wc -l < "$CURL_LOG" | tr -d ' ')" "0"
assert_eq "global install writes the version marker" \
    "$(cat "$HOME_DIR/.agents/skills/wp-mcp/.wp-mcp-version")" "$VERSION"

# 4. An extra argument fails before downloading anything (no destinations).
: > "$CURL_LOG"
set +e
install_installed_nope() {
    HOME="$HOME_DIR" \
    WPMCP_HOME="$HOME_DIR/.wp-mcp" \
    WPMCP_TEST_CURL_LOG="$CURL_LOG" \
    PATH="$FAKE_BIN:$PATH" \
    "$INSTALLED_DIR/wp-mcp.sh" skill install nope
}
install_installed_nope >/dev/null 2>&1
RC=$?
set -e

assert_eq "extra argument exits 2" "$RC" "2"
assert_eq "extra argument makes no network call" "$(wc -l < "$CURL_LOG" | tr -d ' ')" "0"

# 5. A Homebrew keg supplies the skill locally, even through the bin symlink.
KEG="$TEST_DIR/cellar/wp-mcp-cli/$VERSION"
mkdir -p "$KEG/bin" "$KEG/share/wp-mcp-cli" "$TEST_DIR/prefix/bin"
cp "$WPMCP" "$KEG/bin/wp-mcp"
chmod +x "$KEG/bin/wp-mcp"
printf '%s\n' "keg skill" > "$KEG/share/wp-mcp-cli/SKILL.md"
ln -s "$KEG/bin/wp-mcp" "$TEST_DIR/prefix/bin/wp-mcp"
: > "$CURL_LOG"

set +e
HOME="$HOME_DIR" \
WPMCP_HOME="$HOME_DIR/.wp-mcp" \
WPMCP_TEST_CURL_LOG="$CURL_LOG" \
WPMCP_TEST_CURL_FAIL=1 \
PATH="$FAKE_BIN:$PATH" \
"$TEST_DIR/prefix/bin/wp-mcp" skill install >/dev/null 2>&1
RC=$?
set -e

assert_eq "keg install exits 0" "$RC" "0"
assert_eq "keg skill wins offline" \
    "$(cat "$HOME_DIR/.agents/skills/wp-mcp/SKILL.md")" \
    "keg skill"
assert_eq "keg install makes no network call" "$(wc -c < "$CURL_LOG" | tr -d ' ')" "0"

# 6. An ordinary run auto-syncs a missing global skill, then no-ops.
SYNC_HOME="$TEST_DIR/sync-home"
mkdir -p "$SYNC_HOME"
: > "$CURL_LOG"

sync_version() {
    HOME="$SYNC_HOME" \
    WPMCP_HOME="$SYNC_HOME/.wp-mcp" \
    WPMCP_NO_SKILL="${WPMCP_SYNC_NO_SKILL:-0}" \
    WPMCP_TEST_CURL_LOG="$CURL_LOG" \
    WPMCP_TEST_CURL_FAIL="${WPMCP_SYNC_CURL_FAIL:-0}" \
    PATH="$FAKE_BIN:$PATH" \
    "$INSTALLED_DIR/wp-mcp.sh" --json version
}

set +e
OUT=$(sync_version 2>/dev/null)
RC=$?
set -e

assert_eq "sync run exits 0" "$RC" "0"
assert_contains "sync run keeps stdout clean" <(printf '%s\n' "$OUT") "\"version\":\"$VERSION\""
assert_eq "sync installs the global skill" \
    "$(cat "$SYNC_HOME/.agents/skills/wp-mcp/SKILL.md")" \
    "downloaded skill"
assert_eq "sync writes the version marker" \
    "$(cat "$SYNC_HOME/.agents/skills/wp-mcp/.wp-mcp-version")" "$VERSION"
assert_contains "sync downloads from the version tag" "$CURL_LOG" "$EXPECTED_URL"

: > "$CURL_LOG"
set +e
sync_version >/dev/null 2>&1
RC=$?
set -e

assert_eq "current skill run exits 0" "$RC" "0"
assert_eq "current skill is not re-downloaded" "$(wc -c < "$CURL_LOG" | tr -d ' ')" "0"

# 7. A stale version marker refreshes the global skill on the next run.
printf '%s\n' "stale skill" > "$SYNC_HOME/.agents/skills/wp-mcp/SKILL.md"
printf '%s\n' "0.0.0" > "$SYNC_HOME/.agents/skills/wp-mcp/.wp-mcp-version"
set +e
sync_version >/dev/null 2>&1
RC=$?
set -e

assert_eq "stale sync exits 0" "$RC" "0"
assert_eq "stale sync refreshes the skill" \
    "$(cat "$SYNC_HOME/.agents/skills/wp-mcp/SKILL.md")" \
    "downloaded skill"
assert_eq "stale sync refreshes the marker" \
    "$(cat "$SYNC_HOME/.agents/skills/wp-mcp/.wp-mcp-version")" "$VERSION"

# 8. WPMCP_NO_SKILL=1 disables the auto-sync.
SKIP_HOME="$TEST_DIR/skip-home"
mkdir -p "$SKIP_HOME"
: > "$CURL_LOG"
set +e
HOME="$SKIP_HOME" \
WPMCP_HOME="$SKIP_HOME/.wp-mcp" \
WPMCP_NO_SKILL=1 \
WPMCP_TEST_CURL_LOG="$CURL_LOG" \
PATH="$FAKE_BIN:$PATH" \
"$INSTALLED_DIR/wp-mcp.sh" --json version >/dev/null 2>&1
RC=$?
set -e

assert_eq "opt-out run exits 0" "$RC" "0"
assert_eq "opt-out installs no skill" \
    "$([ -f "$SKIP_HOME/.agents/skills/wp-mcp/SKILL.md" ] && echo yes || echo no)" "no"
assert_eq "opt-out makes no network call" "$(wc -c < "$CURL_LOG" | tr -d ' ')" "0"

# 9. A failed sync download never breaks the actual command.
FAIL_HOME="$TEST_DIR/fail-home"
mkdir -p "$FAIL_HOME"
set +e
OUT=$(HOME="$FAIL_HOME" \
    WPMCP_HOME="$FAIL_HOME/.wp-mcp" \
    WPMCP_NO_SKILL=0 \
    WPMCP_TEST_CURL_LOG="$CURL_LOG" \
    WPMCP_TEST_CURL_FAIL=1 \
    PATH="$FAKE_BIN:$PATH" \
    "$INSTALLED_DIR/wp-mcp.sh" --json version 2>/dev/null)
RC=$?
set -e

assert_eq "failed sync still exits 0" "$RC" "0"
assert_contains "failed sync keeps the command output" <(printf '%s\n' "$OUT") "\"version\":\"$VERSION\""
assert_eq "failed sync installs no skill" \
    "$([ -f "$FAIL_HOME/.agents/skills/wp-mcp/SKILL.md" ] && echo yes || echo no)" "no"

echo
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

#!/usr/bin/env bash
# Installer tests. No WordPress site required; remote cases use a fake curl.
#
# Covers:
#   - `--dev` installs the binary and the global skill from the checkout.
#   - Re-running `--dev` refreshes a stale global skill.
#   - `--no-skill` and WPMCP_NO_SKILL=1 skip the skill (binary still installs).
#   - A remote install fetches the skill from the same ref as the binary URL.
#   - A failed skill download warns but does not fail the binary install.
#
# SPDX-FileCopyrightText: 2026 Plak Solutions S.A.C. <info@plak.io>
# SPDX-License-Identifier: AGPL-3.0-or-later

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR=$(mktemp -d "${TMPDIR:-/tmp}/wpmcp-install.XXXXXX")
trap 'rm -rf "$TEST_DIR"' EXIT

if [ ! -x "$ROOT_DIR/wp-mcp.sh" ]; then
    echo "Compiling wp-mcp.sh..."
    (cd "$ROOT_DIR" && ./compile.sh >/dev/null)
fi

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

exists() {
    [ -e "$1" ] && echo yes || echo no
}

HOME_DIR="$TEST_DIR/home"
BIN_DIR="$TEST_DIR/bin-install"
BINARY="$BIN_DIR/wp-mcp"
DEST_SKILL="$HOME_DIR/.agents/skills/wp-mcp/SKILL.md"
mkdir -p "$HOME_DIR"

# Fake curl: records argv, serves a sentinel binary or skill by URL, and can
# be told to fail only the skill download.
FAKE_BIN="$TEST_DIR/bin"
mkdir -p "$FAKE_BIN"
cat > "$FAKE_BIN/curl" <<'SH'
#!/usr/bin/env bash
set -u
printf '%s\n' "$@" >> "${WPMCP_TEST_CURL_LOG:?WPMCP_TEST_CURL_LOG is required}"

out=""
url=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) out="${2:-}"; shift 2 ;;
        --max-time) shift 2 ;;
        -*) shift ;;
        *) url="$1"; shift ;;
    esac
done

case "$url" in
    *skills/wp-mcp/SKILL.md)
        if [ "${WPMCP_TEST_CURL_SKILL_FAIL:-0}" = "1" ]; then
            exit 22
        fi
        printf '%s\n' "remote skill" > "$out"
        ;;
    *wp-mcp.sh)
        printf '%s\n' "remote binary" > "$out"
        ;;
    *)
        exit 22
        ;;
esac
SH
chmod +x "$FAKE_BIN/curl"
CURL_LOG="$TEST_DIR/curl.log"
: > "$CURL_LOG"

echo "Running wp-mcp-cli installer tests"

# 1. --dev installs the binary and the global skill from the checkout.
set +e
OUT=$(HOME="$HOME_DIR" WPMCP_INSTALL_DIR="$BIN_DIR" "$ROOT_DIR/install.sh" --dev 2>&1)
RC=$?
set -e

assert_eq "--dev install exits 0" "$RC" "0"
assert_eq "--dev installs the binary" "$(exists "$BINARY")" "yes"
assert_eq "--dev global skill matches the checkout" \
    "$(cmp -s "$DEST_SKILL" "$ROOT_DIR/skills/wp-mcp/SKILL.md" && echo yes || echo no)" "yes"
assert_eq "--dev writes the skill version marker" \
    "$(cat "$HOME_DIR/.agents/skills/wp-mcp/.wp-mcp-version")" \
    "$(sed -n 's/^WPMCP_VERSION="\([^"]*\)".*/\1/p' "$ROOT_DIR/main" | head -n 1)"
assert_contains "--dev reports the skill destination" <(printf '%s\n' "$OUT") \
    "Installed wp-mcp skill to $DEST_SKILL"

# 2. Re-running --dev refreshes a stale global skill.
printf '%s\n' "stale skill" > "$DEST_SKILL"
set +e
HOME="$HOME_DIR" WPMCP_INSTALL_DIR="$BIN_DIR" "$ROOT_DIR/install.sh" --dev >/dev/null 2>&1
RC=$?
set -e

assert_eq "re-run exits 0" "$RC" "0"
assert_eq "re-run refreshes the global skill" \
    "$(cmp -s "$DEST_SKILL" "$ROOT_DIR/skills/wp-mcp/SKILL.md" && echo yes || echo no)" "yes"

# 3. --no-skill installs the binary without touching the skill.
rm -f "$DEST_SKILL"
set +e
OUT=$(HOME="$HOME_DIR" WPMCP_INSTALL_DIR="$BIN_DIR" "$ROOT_DIR/install.sh" --dev --no-skill 2>&1)
RC=$?
set -e

assert_eq "--no-skill exits 0" "$RC" "0"
assert_eq "--no-skill installs the binary" "$(exists "$BINARY")" "yes"
assert_eq "--no-skill installs no skill" "$(exists "$DEST_SKILL")" "no"

# 4. WPMCP_NO_SKILL=1 leaves an existing skill untouched.
HOME="$HOME_DIR" WPMCP_INSTALL_DIR="$BIN_DIR" "$ROOT_DIR/install.sh" --dev >/dev/null 2>&1
printf '%s\n' "keep me" > "$DEST_SKILL"
set +e
HOME="$HOME_DIR" WPMCP_INSTALL_DIR="$BIN_DIR" WPMCP_NO_SKILL=1 \
    "$ROOT_DIR/install.sh" --dev >/dev/null 2>&1
RC=$?
set -e

assert_eq "WPMCP_NO_SKILL=1 exits 0" "$RC" "0"
assert_eq "WPMCP_NO_SKILL=1 leaves the skill untouched" "$(cat "$DEST_SKILL")" "keep me"

# 5. A remote install fetches the skill from the same ref as the binary.
rm -f "$DEST_SKILL" "$BINARY"
: > "$CURL_LOG"
set +e
OUT=$(HOME="$HOME_DIR" \
    WPMCP_INSTALL_DIR="$BIN_DIR" \
    WPMCP_INSTALL_URL="https://example.invalid/v9.9.9/wp-mcp.sh" \
    WPMCP_TEST_CURL_LOG="$CURL_LOG" \
    PATH="$FAKE_BIN:$PATH" \
    "$ROOT_DIR/install.sh" 2>&1)
RC=$?
set -e

assert_eq "remote install exits 0" "$RC" "0"
assert_eq "remote install installs the binary" "$(cat "$BINARY")" "remote binary"
assert_eq "remote install installs the skill" "$(cat "$DEST_SKILL")" "remote skill"
assert_contains "remote install downloads the binary URL" "$CURL_LOG" \
    "https://example.invalid/v9.9.9/wp-mcp.sh"
assert_contains "remote install downloads the skill from the same ref" "$CURL_LOG" \
    "https://example.invalid/v9.9.9/skills/wp-mcp/SKILL.md"

# 6. A failed skill download warns but does not fail the binary install.
rm -f "$DEST_SKILL" "$BINARY"
set +e
OUT=$(HOME="$HOME_DIR" \
    WPMCP_INSTALL_DIR="$BIN_DIR" \
    WPMCP_INSTALL_URL="https://example.invalid/v9.9.9/wp-mcp.sh" \
    WPMCP_TEST_CURL_LOG="$CURL_LOG" \
    WPMCP_TEST_CURL_SKILL_FAIL=1 \
    PATH="$FAKE_BIN:$PATH" \
    "$ROOT_DIR/install.sh" 2>&1)
RC=$?
set -e

assert_eq "failed skill download still exits 0" "$RC" "0"
assert_eq "failed skill download installs the binary" "$(cat "$BINARY")" "remote binary"
assert_eq "failed skill download installs no skill" "$(exists "$DEST_SKILL")" "no"
assert_contains "failed skill download warns" <(printf '%s\n' "$OUT") \
    "Warning: could not download the wp-mcp skill"

echo
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

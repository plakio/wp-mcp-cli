#!/usr/bin/env bash

# Install wp-mcp-cli from raw.githubusercontent.com or a local checkout.
# Also installs/updates the global agent skill (~/.agents/skills/wp-mcp/);
# pass --no-skill (or set WPMCP_NO_SKILL=1) to skip that part.
# Mirrors plak-cli's install.sh conventions.

# SPDX-FileCopyrightText: 2026 Plak Solutions S.A.C. <info@plak.io>
# SPDX-License-Identifier: AGPL-3.0-or-later

set -euo pipefail

DEV_MODE=false
NO_SKILL=false
for arg in "$@"; do
    case "$arg" in
        --dev) DEV_MODE=true ;;
        --no-skill) NO_SKILL=true ;;
        *) echo "Unknown option: $arg" >&2; exit 1 ;;
    esac
done

if [ "${WPMCP_NO_SKILL:-0}" = "1" ]; then
    NO_SKILL=true
fi

os_name=$(uname -s)
install_dir="${WPMCP_INSTALL_DIR:-/usr/local/bin}"

if [ -z "${WPMCP_INSTALL_DIR:-}" ] && [ "$os_name" = "Darwin" ]; then
    if [ "$(uname -m)" = "arm64" ]; then
        install_dir="/opt/homebrew/bin"
    fi
fi

destination="$install_dir/wp-mcp"
download_url="${WPMCP_INSTALL_URL:-https://raw.githubusercontent.com/plakio/wp-mcp-cli/main/wp-mcp.sh}"
script_dir=""

if [ "$DEV_MODE" = true ]; then
    script_path="${BASH_SOURCE[0]:-}"
    if [ -z "$script_path" ]; then
        echo "--dev requires running ./install.sh --dev from a local checkout." >&2
        exit 1
    fi

    script_dir=$(cd "$(dirname "$script_path")" && pwd)
    source_script="$script_dir/wp-mcp.sh"

    if [ ! -f "$source_script" ]; then
        echo "wp-mcp.sh not found. Run ./compile.sh first." >&2
        exit 1
    fi
else
    if ! command -v curl >/dev/null 2>&1; then
        echo "curl is required to install wp-mcp." >&2
        exit 1
    fi

    source_script=$(mktemp)
    trap 'rm -f "$source_script"' EXIT
    curl -fsSL "$download_url" -o "$source_script"
fi

needs_sudo=false
if [ "$(id -u)" -ne 0 ]; then
    install_parent=$(dirname "$install_dir")
    if { [ -d "$install_dir" ] && [ ! -w "$install_dir" ]; } ||
        { [ ! -d "$install_dir" ] && [ ! -w "$install_parent" ]; }; then
        needs_sudo=true
    fi
fi

run_install_command() {
    if [ "$needs_sudo" = true ]; then
        sudo "$@"
    else
        "$@"
    fi
}

if [ ! -d "$install_dir" ]; then
    run_install_command mkdir -p "$install_dir"
fi

run_install_command cp "$source_script" "$destination"
run_install_command chmod +x "$destination"

echo "Installed wp-mcp to $destination"

# Install (or refresh) the agent skill at the global destination, mirroring
# `wp-mcp skill install global`: ~/.agents/skills/wp-mcp/SKILL.md. Keep the
# path in sync with commands/skill. A skill failure never fails the binary
# install: warn and point at the manual command instead.
install_global_skill() {
    if [ "$NO_SKILL" = true ]; then
        echo "Skipping wp-mcp skill installation (--no-skill)."
        return 0
    fi

    if [ -z "${HOME:-}" ]; then
        echo "Warning: HOME is not set; skipping wp-mcp skill installation." >&2
        echo "Run 'wp-mcp skill install global' to install the skill later." >&2
        return 0
    fi

    local dest="$HOME/.agents/skills/wp-mcp/SKILL.md"
    local src=""
    local tmp=""

    if [ "$DEV_MODE" = true ]; then
        src="${script_dir}/skills/wp-mcp/SKILL.md"
        if [ ! -f "$src" ]; then
            echo "Warning: local skill not found at $src; skipping wp-mcp skill installation." >&2
            return 0
        fi
    else
        # Fetch the skill from the same ref as the binary being installed so
        # the pair always matches (main pairs with main, a pinned tag or
        # mirror URL pairs with its own skills/ tree).
        local skill_url="${WPMCP_SKILL_URL:-}"
        if [ -z "$skill_url" ]; then
            case "$download_url" in
                */wp-mcp.sh) skill_url="${download_url%/wp-mcp.sh}/skills/wp-mcp/SKILL.md" ;;
                *)
                    echo "Warning: cannot derive the skill URL from $download_url; skipping wp-mcp skill installation." >&2
                    echo "Run 'wp-mcp skill install global' to install the skill later." >&2
                    return 0
                    ;;
            esac
        fi

        tmp=$(mktemp)
        if ! curl -fsSL --max-time 30 "$skill_url" -o "$tmp" || [ ! -s "$tmp" ]; then
            rm -f "$tmp"
            echo "Warning: could not download the wp-mcp skill from $skill_url." >&2
            echo "Run 'wp-mcp skill install global' to install the skill later." >&2
            return 0
        fi
        src="$tmp"
    fi

    if ! mkdir -p "$(dirname "$dest")" || ! cp "$src" "$dest"; then
        echo "Warning: could not install the wp-mcp skill to $dest." >&2
        echo "Run 'wp-mcp skill install global' to install the skill later." >&2
    else
        # Record the installed CLI version next to the skill so later runs
        # know it is current without re-downloading (best-effort).
        local installed_version
        installed_version=$(sed -n 's/^WPMCP_VERSION="\([^"]*\)".*/\1/p' "$source_script" | head -n 1)
        if [ -n "$installed_version" ]; then
            printf '%s\n' "$installed_version" > "$(dirname "$dest")/.wp-mcp-version" || true
        fi
        echo "Installed wp-mcp skill to $dest"
    fi

    if [ -n "$tmp" ]; then
        rm -f "$tmp"
    fi
}

install_global_skill

echo "Next: run 'wp-mcp auth login' or 'wp-mcp doctor' to verify your environment."

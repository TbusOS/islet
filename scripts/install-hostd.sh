#!/bin/sh
# Install or upgrade islet-hostd, islet's service for direct connections over Tailscale, on the Mac where the
# sessions run:
#
#   curl -fsSL https://raw.githubusercontent.com/TbusOS/islet/main/scripts/install-hostd.sh | sh
#
# It downloads one program, checks its SHA-256 against the value below, and runs `islet-hostd install`: that copies
# the program to ~/.local/bin, starts it now and at every login, and prints the address, port and a pairing code.
# No sudo. Running it again upgrades; paired devices stay paired. Arguments go to `islet-hostd install`:
#
#   curl -fsSL … | sh -s -- --port 5000
#
# Remove it with: ~/.local/bin/islet-hostd uninstall
set -eu

VERSION="0.2.0"
SHA256="f589b8ecdf466d3ea75ad1885c2fff40b6bfe3e28f40bdef80f101a519632337"
# Another place to download from (a mirror, or a test server). The checksum still has to match
BASE_URL="${ISLET_HOSTD_BASE_URL:-https://github.com/TbusOS/islet/releases/download/hostd-v$VERSION}"

# say <English> <Chinese>
say() { if [ "$ZH" = 1 ]; then printf '%s\n' "$2"; else printf '%s\n' "$1"; fi; }
die() { say "islet-hostd: $1" "islet-hostd：$2" >&2; exit 1; }

# Everything is inside main, called on the last line: a script cut off halfway through the download does nothing
main() {
    ZH=0
    [ "$(uname -s)" = Darwin ] || die "this service needs macOS" "这个服务只能装在 macOS 上"
    case "$(defaults read -g AppleLanguages 2>/dev/null | sed -n '2p')" in *zh*) ZH=1 ;; esac
    [ "$(id -u)" != 0 ] || die "don't use sudo: the service runs as you" "不要用 sudo：这个服务以你自己的身份跑"
    os="$(sw_vers -productVersion)"
    [ "${os%%.*}" -ge 26 ] || die "macOS 26 or later is needed; this Mac has $os" "需要 macOS 26 或更新，这台是 $os"

    tmp="$(mktemp -d "${TMPDIR:-/tmp}/islet-hostd.XXXXXX")"
    trap 'rm -rf "$tmp"' EXIT
    trap 'exit 1' HUP INT TERM

    say "Downloading islet-hostd ${VERSION}…" "正在下载 islet-hostd ${VERSION}…"
    curl -fsSL --retry 2 --connect-timeout 15 -o "$tmp/islet-hostd" "$BASE_URL/islet-hostd" ||
        die "download failed: $BASE_URL/islet-hostd. Nothing was changed" "下载失败：$BASE_URL/islet-hostd。什么都没改"
    got="$(shasum -a 256 "$tmp/islet-hostd" | cut -d ' ' -f 1)"
    [ "$got" = "$SHA256" ] ||
        die "the download is damaged or not the expected file (SHA-256 $got). Nothing was changed" "下载的文件不完整或不对（SHA-256 ${got}）。什么都没改"
    chmod 755 "$tmp/islet-hostd"
    # stdin is this script when piped from curl; keep it away from the program
    "$tmp/islet-hostd" install "$@" </dev/null
}

main "$@"

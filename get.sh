#!/usr/bin/env bash
# Jarvis one-line installer for macOS (Windows uses get.ps1).
#
#   curl -fsSL https://raw.githubusercontent.com/ShadowNam/jarvis-updates/main/get.sh | bash
#
# macOS: downloads the latest release's DMG for this Mac's chip, puts Jarvis.app in /Applications (or
# ~/Applications when /Applications isn't writable) and opens it. Files curl downloads carry no Gatekeeper
# quarantine flag, so the unsigned build opens without the "damaged" warning.
# Linux: Jarvis isn't built for Linux any more. v0.2.28 is the last Linux release (the beta, x86_64) and is still
# installed with --version v0.2.28: the AppImage goes in ~/Applications with a menu entry, and Jarvis starts.
#
# Options:
#   --version <tag>   install that release (for example v0.2.0) instead of the latest
#   --no-open         install only, don't start Jarvis
#   -h, --help        show this help
#
# Environment:
#   JARVIS_VERSION    same as --version
#   JARVIS_REPO       GitHub owner/repo to download from (default ShadowNam/jarvis-updates, the public copy of this build's releases)
#   JARVIS_URL        exact file URL to install instead (file:// works; used for testing). It's checked the same way,
#                     against a SHA256SUMS in the same folder; with none there, it's installed with a warning
#   JARVIS_APP_DIR    folder to install into (default /Applications on macOS, ~/Applications on Linux)
#
# The check: every release lists its files' SHA-256 checksums in SHA256SUMS, and a download that doesn't match is not
# installed. That catches a damaged, cut off or mixed up download. It's no proof of who made it: the list sits beside
# the files, so someone able to change the release (or this script) could change both. Releases before 0.2.13 have no
# list: they're installed with a warning. From 0.2.13 on, a missing list stops the install.
#
# --help prints usage() below: keep the two in step.
#
# Written for bash 3.2 (stock macOS). The whole script lives in main(), called on the last line, so a
# download cut off halfway through runs nothing.

set -euo pipefail

say()  { printf '%s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die()  { printf 'error: %s\n' "$1" >&2; exit "${2:-1}"; }
have() { command -v "$1" >/dev/null 2>&1; }

# Written out here: piped into bash, there's no script file to read the text above from.
usage() {
  cat <<'EOF'
Jarvis one-line installer for macOS (Windows uses get.ps1).

  curl -fsSL https://raw.githubusercontent.com/ShadowNam/jarvis-updates/main/get.sh | bash

Downloads the latest release for this Mac's chip, puts Jarvis.app in /Applications (or ~/Applications when
/Applications isn't writable) and opens it. Needs macOS 13.5 or newer.

Options (after bash, as in: | bash -s -- --version v0.2.0):
  --version <tag>   install that release (for example v0.2.0) instead of the latest
  --no-open         install only, don't start Jarvis
  -h, --help        show this help

Environment:
  JARVIS_VERSION    same as --version
  JARVIS_REPO       GitHub owner/repo to download from (default ShadowNam/jarvis-updates)
  JARVIS_URL        exact file URL to install instead (file:// works)
  JARVIS_APP_DIR    folder to install into (default /Applications)
EOF
}

# Release asset names. Keep in step with the "Attach to a draft release" step in .github/workflows/release.yml.
asset_for() {
  case "$1" in
    Darwin-arm64) echo "Jarvis-macos-arm64.dmg" ;;
    Darwin-x86_64) echo "Jarvis-macos-x64.dmg" ;;
    Linux-x86_64) echo "Jarvis-linux-x64.AppImage" ;;
    *) return 1 ;;
  esac
}

# The first release that comes with SHA256SUMS. Keep in step with get.ps1.
FIRST_SUMS="0.2.13"

# Whether a release of this tag has to have SHA256SUMS. A tag that isn't a version has to.
needs_sums() {
  local IFS=. v="${1#v}" i
  local -a a b
  v="${v%%[-+]*}"
  case "$v" in ''|*[!0-9.]*) return 0 ;; esac
  # shellcheck disable=SC2206
  a=($v) b=($FIRST_SUMS)
  for i in 0 1 2; do
    if [ "${a[$i]:-0}" -gt "${b[$i]}" ]; then return 0; fi
    if [ "${a[$i]:-0}" -lt "${b[$i]}" ]; then return 1; fi
  done
  return 0
}

# releases/latest/download/<file> -> releases/download/<tag>/<file>, so the file and its checksum always come from the
# same release, even when a new one is published in between. Prints nothing when it can't be worked out.
resolve_latest() {
  local url="$1" next
  for _ in 1 2 3 4; do
    next="$(curl -sS --proto "$PROTO" --retry 2 -o /dev/null -w '%{redirect_url}' "$url" 2>/dev/null)" || return 0
    case "$next" in
      */releases/download/*/*) printf '%s' "$next"; return 0 ;;
      */releases/latest/download/*) url="$next" ;; # the repository was renamed
      *) return 0 ;;
    esac
  done
}

# Downloads SHA256SUMS: prints ok, none (it isn't there: HTTP 404, or no such file) or failed (anything else).
fetch_sums() {
  local url="$1" out="$2" code rc=0
  code="$(curl -sSL --proto "$PROTO" --retry 2 -o "$out" -w '%{http_code}' "$url" 2>/dev/null)" || rc=$?
  case "$url|$rc|$code" in
    file://*"|0|"*) echo ok ;;
    file://*"|37|"*) echo none ;;
    *"|0|200") echo ok ;;
    *"|0|404") echo none ;;
    *) echo failed ;;
  esac
}

# A file's checksum in a SHA256SUMS ("<hash>  <name>" lines), or nothing.
sum_for() {
  tr -d '\r' < "$1" | awk -v n="$2" '$2 == n || $2 == "*" n { print tolower($1); exit }' | grep -E '^[0-9a-f]{64}$' || true
}

sha256_of() {
  if have sha256sum; then sha256sum < "$1" | awk '{ print $1 }'
  elif have shasum; then shasum -a 256 < "$1" | awk '{ print $1 }'
  elif have openssl; then openssl dgst -sha256 < "$1" | awk '{ print $NF }'
  fi
}

install_macos() {
  local file="$1" tmp="$2" open="$3" verified="$4" mnt app dest
  mnt="$tmp/mnt"
  mkdir -p "$mnt"
  hdiutil attach -nobrowse -readonly -noautoopen -mountpoint "$mnt" "$file" >/dev/null 2>&1 \
    || die "couldn't open the downloaded disk image."
  app=""
  for app in "$mnt"/*.app; do break; done
  if [ -z "$app" ] || [ ! -d "$app" ]; then
    hdiutil detach -quiet "$mnt" || true
    die "the disk image has no app inside."
  fi

  dest="${JARVIS_APP_DIR:-/Applications}"
  if [ -z "${JARVIS_APP_DIR:-}" ] && [ ! -w "$dest" ]; then
    dest="$HOME/Applications"
    mkdir -p "$dest"
    warn "/Applications isn't writable for this user, so Jarvis goes in $dest."
  fi

  # The new one is copied in full beside the old one first: a copy that fails (a full disk) leaves Jarvis as it was.
  say "-> installing to $dest/Jarvis.app"
  rm -rf "$dest/.Jarvis.new"
  ditto "$app" "$dest/.Jarvis.new" || {
    rm -rf "$dest/.Jarvis.new"
    hdiutil detach -quiet "$mnt" || true
    if [ -d "$dest/Jarvis.app" ]; then die "couldn't copy Jarvis to $dest (is the disk full?). Your old version is still there."; fi
    die "couldn't copy Jarvis to $dest (is the disk full?)."
  }
  hdiutil detach -quiet "$mnt" || true

  # Quit a running copy first so the new one replaces it cleanly.
  osascript -e 'tell application id "com.erictech.jarvis" to quit' >/dev/null 2>&1 || true
  # The menu bar app keeps running after that quit, so the old version would stay in memory: end it and its helpers
  # (the Node sidecar leads its own process group and outlives it otherwise), waiting up to 5 s.
  pkill -f '/Jarvis\.app/Contents/MacOS/' >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5; do pgrep -f '/Jarvis\.app/Contents/MacOS/' >/dev/null 2>&1 || break; sleep 1; done

  if ! { rm -rf "$dest/Jarvis.app" && mv "$dest/.Jarvis.new" "$dest/Jarvis.app"; }; then
    die "couldn't put the new Jarvis in $dest. It's in $dest/.Jarvis.new: run this again."
  fi
  # Belt and braces: curl sets no quarantine flag, but clear one if something else did. Only on a download that matched
  # its checksum: anything else is left for Gatekeeper to judge.
  if [ "$verified" -eq 1 ]; then xattr -dr com.apple.quarantine "$dest/Jarvis.app" 2>/dev/null || true; fi

  if [ "$open" -eq 1 ]; then open "$dest/Jarvis.app"; fi
  say "Jarvis is installed in $dest/Jarvis.app"
}

install_linux() {
  local file="$1" open="$2" dir bin apps
  dir="${JARVIS_APP_DIR:-$HOME/Applications}"
  mkdir -p "$dir"
  bin="$dir/Jarvis.AppImage"
  apps="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
  mkdir -p "$apps"

  pkill -f "$bin" >/dev/null 2>&1 || true
  say "-> installing to $bin"
  cp "$file" "$bin.new"
  chmod +x "$bin.new"
  mv -f "$bin.new" "$bin"

  cat > "$apps/jarvis.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Jarvis
Comment=AI desktop companion
Exec="$bin" %U
Terminal=false
Categories=Utility;
EOF

  if ! ldconfig -p 2>/dev/null | grep -q 'libfuse\.so\.2'; then
    warn "AppImages need FUSE 2 (libfuse2 / fuse-libs). If Jarvis doesn't start, install it with your package manager."
  fi

  if [ "$open" -eq 1 ]; then
    if [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]; then
      nohup "$bin" >/dev/null 2>&1 &
    else
      say "No desktop session found, so Jarvis wasn't started. Start it from your app menu."
    fi
  fi
  say "Jarvis is installed in $bin"
}

main() {
  local version="${JARVIS_VERSION:-}" open=1
  local repo="${JARVIS_REPO:-ShadowNam/jarvis-updates}"

  while [ $# -gt 0 ]; do
    case "$1" in
      --version) [ $# -ge 2 ] || die "--version needs a release tag, for example v0.2.0" 64; version="$2"; shift 2 ;;
      --version=*) version="${1#--version=}"; shift ;;
      --no-open) open=0; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "unknown option: $1 (try --help)" 64 ;;
    esac
  done

  if [ "$(id -u)" -eq 0 ]; then
    die "please don't run this as root (or with sudo). Run it as your normal user."
  fi
  have curl || die "curl is missing. Install it and run this again." 69
  # Releases are tagged v0.2.36; the number alone will do.
  case "$version" in [0-9]*) version="v$version" ;; esac

  local os arch
  os="$(uname -s)"
  arch="$(uname -m)"
  case "$arch" in aarch64) arch="arm64" ;; amd64) arch="x86_64" ;; esac
  # A shell running under Rosetta reports x86_64 on Apple silicon; install the native build anyway.
  if [ "$os" = Darwin ] && [ "$(sysctl -n sysctl.proc_translated 2>/dev/null || echo 0)" = 1 ]; then arch="arm64"; fi

  local name
  name="$(asset_for "$os-$arch")" || die "there's no Jarvis build for $os $arch. Builds exist for macOS (Apple silicon and Intel); Windows uses get.ps1." 1
  if [ "$os" = Linux ] && [ -z "$version" ] && [ -z "${JARVIS_URL:-}" ]; then
    die "Jarvis isn't built for Linux any more: v0.2.28 is the last Linux release. To install it anyway, run this again with --version v0.2.28 (curl -fsSL https://raw.githubusercontent.com/$repo/main/get.sh | bash -s -- --version v0.2.28)." 1
  fi
  if [ "$os" = Darwin ] && ! { have hdiutil && have ditto; }; then die "hdiutil and ditto are missing; is this really macOS?" 69; fi
  # Keep in step with bundle.macOS.minimumSystemVersion in tauri.conf.json.
  if [ "$os" = Darwin ]; then
    local mac major minor
    mac="$(sw_vers -productVersion 2>/dev/null || true)"
    major="${mac%%.*}"
    minor="$(printf '%s' "$mac" | cut -d. -f2)"
    case "$major$minor" in
      ''|*[!0-9]*) ;; # can't tell: go on
      *) if [ "$major" -lt 13 ] || { [ "$major" -eq 13 ] && [ "$minor" -lt 5 ]; }; then die "Jarvis needs macOS 13.5 or newer; this Mac has $mac."; fi ;;
    esac
  fi

  local url="${JARVIS_URL:-}" latest
  PROTO="=https"
  if [ -n "$url" ]; then PROTO="=https,http,file"
  elif [ -n "$version" ]; then url="https://github.com/$repo/releases/download/$version/$name"
  else url="https://github.com/$repo/releases/latest/download/$name"
  fi

  local tmp
  tmp="$(mktemp -d 2>/dev/null || mktemp -d -t jarvis)"
  # shellcheck disable=SC2064
  trap "hdiutil detach -quiet '$tmp/mnt' >/dev/null 2>&1 || true; rm -rf '$tmp'" EXIT INT TERM

  say "Jarvis installer"
  case "$url" in
    https://github.com/*/releases/latest/download/*)
      latest="$(resolve_latest "$url")"
      [ -n "$latest" ] || die "couldn't find the latest release at $url. Check your internet connection, or that the release exists."
      url="$latest" ;;
  esac

  # The checksum first: it's tiny, and without it there's no point in the big download. (See the top of this file.)
  local base="${url%%[?#]*}" tag="" sums want="" verified=0
  case "$url" in https://github.com/*/releases/download/*/*) tag="${base%/*}"; tag="${tag##*/}" ;; esac
  sums="${base%/*}/SHA256SUMS"
  case "$(fetch_sums "$sums" "$tmp/SHA256SUMS")" in
    ok)
      want="$(sum_for "$tmp/SHA256SUMS" "${base##*/}")"
      [ -n "$want" ] || die "$sums has no checksum for ${base##*/}, so nothing was installed. Please try again later." ;;
    none)
      if [ -n "$tag" ] && needs_sums "$tag"; then
        die "there's no list of checksums at $sums, so the download can't be checked and nothing was installed. Check that the release exists, or try again later."
      fi
      warn "this download has no published checksum, so it can't be checked." ;;
    *) die "couldn't download the checksum: $sums. Check your internet connection and run this again. Nothing was installed." ;;
  esac

  say "-> downloading $url"
  curl -fL --proto "$PROTO" --progress-bar "$url" -o "$tmp/$name" \
    || die "download failed: $url. Check your internet connection, or that the release exists." 1

  if [ -n "$want" ]; then
    local got
    got="$(sha256_of "$tmp/$name")"
    if [ -z "$got" ]; then warn "no sha256sum, shasum or openssl here, so the download can't be checked."
    elif [ "$got" = "$want" ]; then verified=1; say "-> checksum OK"
    else die "the download doesn't match its published checksum, so nothing was installed. It may be damaged: run this again. If it keeps happening, please report it: https://github.com/$repo/issues"
    fi
  fi

  if [ "$os" = Darwin ]; then install_macos "$tmp/$name" "$tmp" "$open" "$verified"
  else install_linux "$tmp/$name" "$open"
  fi
}

main "$@"

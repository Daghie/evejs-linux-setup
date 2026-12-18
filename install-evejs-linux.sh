#!/usr/bin/env bash
# ==============================================================================
# EveJS Universal Linux Setup v1.24 — Stock EveJS + Living Universe (standard Linux + SteamOS portable for stock)
# Target: EveJS 261126.2 and newer releases / EVE build named by each release's recipes
# Architecture baseline: live-accepted v0.12.4.1 Universal Linux Installer v1.4
#
# Goals:
#   * Portable across mainstream x86_64 Linux distributions with Steam installed.
#   * GUI wizard with Zenity/KDialog when available; text fallback otherwise.
#   * Detect official Steam Proton installations across Steam libraries, plus community Proton
#     builds installed in compatibilitytools.d (GE-Proton, UMU-Proton, ProtonUp-Qt downloads).
#   * Default to the newest numbered official Proton, with user confirmation; community builds
#     are listed below every official build and need an extra confirmation of their own.
#   * Ask for the EVE TQ client and EveJS destination.
#   * Preserve EveJS core as a clean baseline by default.
#   * Install and update Living Universe (LU) from its GitHub releases through LU's own lu-update tool.
#   * Support removable mods through mods/*/loader.js.
#   * Reproduce the Linux fixes validated during Bazzite testing:
#       - market daemon starts before the main game server
#       - SteamOS uses an unprivileged localhost port without sudo/system changes
#       - XMPP advertises 127.0.0.1 rather than localhost
#       - stale EveJS CAs removed from client cacert.pem bundles
#       - live TLS verification for XMPP 5222 and gateway 26003
#       - Windows-visible Z:\ path supplied for the EveJS CA under Proton
#
# Stock EveJS installs/updates use the EveJS release zips. Living Universe is a separate action that
# installs a verified LU release package; X-Patch and unknown source states still fail closed.
# Client preparation modifies only the copied EVE client selected by the user.
# ==============================================================================

set -Eeuo pipefail
IFS=$'\n\t'

# Oldest EveJS release this Setup installs. Newer releases are accepted too; the updater
# (tools/update-evejs-linux.sh) follows each release's own update policy.
INSTALLER_MIN_VERSION="261126.2"
INSTALLER_TESTED_BUILD="3724492"
# EveJS 261126.2 declares engines.node ^26.13.1 in both package.json files.
NODE_TARGET_MAJOR="26"
NODE_TARGET_MIN="26.13.1"
INSTALLER_CANDIDATE_NAME="v1.24 Stock + Living Universe Edition"

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LAUNCHER_SOURCE="$SCRIPT_DIR/evejs-linux-launcher.sh"
LU_LAUNCHER_SOURCE="$SCRIPT_DIR/evejs-linux-launcher-lu.sh"
LU_RELEASE_SOURCE="$SCRIPT_DIR/evejs-linux-lu-release.py"
LU_RELEASE_CACHE="$HOME/.local/share/evejs-linux/lu-releases"
LU_SANDBOX_PY="$SCRIPT_DIR/evejs-linux-lu-sandbox.py"
LU_SANDBOX_JS="$SCRIPT_DIR/evejs-linux-lu-sandbox.js"
STALE_CLEANUP_SOURCE="$SCRIPT_DIR/evejs-stale-processes.sh"
UPDATER_SOURCE="$SCRIPT_DIR/evejs-linux-update.py"
UPDATER_WRAPPER_SOURCE="$SCRIPT_DIR/update-evejs-linux.sh"
COMPAT_SOURCE="$SCRIPT_DIR/evejs-linux-lu-compat.py"
STATIC_DATA_SOURCE="$SCRIPT_DIR/evejs-linux-static-data.py"
WINPY_RUNNER_SOURCE="$SCRIPT_DIR/tools/winpy-runner.py"
CLIENT_PREFLIGHT_SOURCE="$SCRIPT_DIR/evejs-linux-client-preflight.py"
COMPAT_DATA_SOURCE="$SCRIPT_DIR/compatibility"
PORTABLE_PAYLOAD_DIR="$SCRIPT_DIR/portable/steamos-x86_64"
PORTABLE_PAYLOAD_MANIFEST="$PORTABLE_PAYLOAD_DIR/manifest.json"
PORTABLE_PAYLOAD_ARCHIVE="$PORTABLE_PAYLOAD_DIR/payload.tar.xz"
PLATFORM_MODE="standard-linux"
CDN_PORT="443"

FORCE_TEXT=0
ARG_ZIP=""
ARG_CLIENT=""
ARG_DEST=""
ARG_PROTON=""
ARG_MARKET=""
ARG_NO_LAUNCH=0
ARG_NO_DESKTOP=0
ARG_MODE=""
ARG_EXISTING=""
ARG_BACKUP=""
ARG_PREFIX=""
ARG_CLIENT_RECORDS=""
ARG_LU_PACKAGE=""
ARG_LU_SHA256=""
ARG_LU_TAG=""
ARG_LU_PLAN=""
ARG_LU_CLIENT=""
ARG_LU_DEST=""
ARG_LU_MARKET=""
ARG_LU_SANDBOX=""
LU_MODE=0

while (($#)); do
    case "$1" in
        --text) FORCE_TEXT=1; shift ;;
        --zip) ARG_ZIP="${2:-}"; shift 2 ;;
        --client) ARG_CLIENT="${2:-}"; shift 2 ;;
        --dest) ARG_DEST="${2:-}"; shift 2 ;;
        --proton) ARG_PROTON="${2:-}"; shift 2 ;;
        --market) ARG_MARKET="${2:-}"; shift 2 ;;
        --no-launch) ARG_NO_LAUNCH=1; shift ;;
        --no-desktop) ARG_NO_DESKTOP=1; shift ;;
        --mode) ARG_MODE="${2:-}"; shift 2 ;;
        --existing) ARG_EXISTING="${2:-}"; shift 2 ;;
        --backup) ARG_BACKUP="${2:-}"; shift 2 ;;
        --prefix) ARG_PREFIX="${2:-}"; shift 2 ;;
        --client-records) ARG_CLIENT_RECORDS="${2:-}"; shift 2 ;;
        --lu-package) ARG_LU_PACKAGE="${2:-}"; shift 2 ;;
        --lu-sha256) ARG_LU_SHA256="${2:-}"; shift 2 ;;
        --lu-tag) ARG_LU_TAG="${2:-}"; shift 2 ;;
        --lu-plan) ARG_LU_PLAN="${2:-}"; shift 2 ;;
        --lu-client) ARG_LU_CLIENT="${2:-}"; shift 2 ;;
        --lu-dest) ARG_LU_DEST="${2:-}"; shift 2 ;;
        --lu-market) ARG_LU_MARKET="${2:-}"; shift 2 ;;
        --lu-sandbox) ARG_LU_SANDBOX="${2:-}"; shift 2 ;;
        -h|--help)
            cat <<'EOF'
Usage:
  ./install-evejs-linux.sh [options]

Options:
  --text              Force text-only wizard.
  --zip PATH          EveJS release ZIP.
  --client PATH       EVE tq directory or copied shared-cache root.
  --dest PATH         Destination for clean EveJS installation.
  --proton PATH       Proton directory or proton executable: an official Steam Proton or a
                      community build from compatibilitytools.d (GE-Proton, UMU-Proton).
  --market PROFILE    Market seed profile: v1, v2, v3, or v4 (v4 needs EveJS 261108.1 or newer).
  --no-launch         Do not launch EveJS when setup finishes.
  --no-desktop        Do not offer/create a desktop-menu shortcut.
  --mode MODE         install, lu-install, update, restore, reseed, compat, backups, prefix, or proton.
                      lu-install installs EveJS and Living Universe combined (one folder, latest LU release from GitHub).
  --existing PATH     Existing EveJS installation for update/restore/reseed/backups.
  --backup NAME       Backup folder name (under _backup/) for restore; default: newest.
  --client-records DIR  Folder of EVE client records for the release's client build (holds
                      records.json). Default: look in $EVEJS_CLIENT_RECORDS_ROOT/<build>, beside this
                      Setup in client-records/<build>, then extract them through Proton.
  --lu-tag TAG        lu-install / update of a Living Universe install: release tag (default: latest).
  --lu-plan PLAN      lu-install: lu (EveJS + Living Universe combined, one new folder) or both (stock EveJS, then
                      Living Universe in a second folder). Default: ask. With both, --client/--dest/--market
                      belong to the stock EveJS install and --lu-client/--lu-dest/--lu-market to LU.
  --lu-market CHOICE  Market for a new LU install: lu (the LU Standard Market, default) or a stock
                      seed v1, v2, v3, v4 (LU's market rules may not work as intended on those).
  --lu-sandbox CHOICE Sandbox options of a new LU world: default (the release's defaults, no questions) or a
                      JSON file {"<option id>": value, ...} (ids and ranges: the LU Monitor's Sandbox tab).
                      Default: ask whether to customize them.
  --lu-package FILE   lu-install / LU update from a local LU-<release>.tar.zst (needs --lu-sha256).
  --lu-sha256 HEX|FILE  Expected SHA-256 of --lu-package (the release's .sha256 file also works).
  --prefix CHOICE     Proton prefix: reuse (best existing EveJS prefix), new, or a prefix PATH.
                      Default: ask when a reusable EveJS prefix exists.
EOF
            exit 0
            ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done

if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    echo "Do not run this installer as root. Conventional Linux may request sudo only for its established prerequisite/port path; SteamOS portable mode never does." >&2
    exit 1
fi

# ── UI abstraction ────────────────────────────────────────────────────────────
UI="text"
if (( ! FORCE_TEXT )) && [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
    if command -v zenity >/dev/null 2>&1; then
        UI="zenity"
    elif command -v kdialog >/dev/null 2>&1; then
        UI="kdialog"
    fi
fi

# Zenity 4 (libadwaita) prints an Adwaita-WARNING on every dialog when the desktop sets
# the legacy gtk-application-prefer-dark-theme option (KDE writes it to
# ~/.config/gtk-4.0/settings.ini). It is harmless; drop just that line, keep real errors.
zenity() {
    command zenity "$@" 2> >(grep -v -e 'Adwaita-WARNING' -e 'gtk-application-prefer-dark-theme' >&2)
}

ui_info() {
    # Messages may carry \n escapes; expand them once for every dialog backend.
    local title="$1" msg
    msg="$(printf '%b' "$2")"
    case "$UI" in
        zenity) zenity --info --title="$title" --width=620 --text="$msg" ;;
        kdialog) kdialog --title "$title" --msgbox "$msg" ;;
        *) printf '\n=== %s ===\n%s\n\n' "$title" "$msg" ;;
    esac
}

ui_warn() {
    # Messages may carry \n escapes; expand them once for every dialog backend.
    local title="$1" msg
    msg="$(printf '%b' "$2")"
    case "$UI" in
        zenity) zenity --warning --title="$title" --width=650 --text="$msg" ;;
        kdialog) kdialog --title "$title" --sorry "$msg" ;;
        *) printf '\n[WARNING] %s\n%s\n\n' "$title" "$msg" >&2 ;;
    esac
}

ui_error() {
    # Messages may carry \n escapes; expand them once for every dialog backend.
    local title="$1" msg
    msg="$(printf '%b' "$2")"
    case "$UI" in
        zenity) zenity --error --title="$title" --width=680 --text="$msg" ;;
        kdialog) kdialog --title "$title" --error "$msg" ;;
        *) printf '\n[ERROR] %s\n%s\n\n' "$title" "$msg" >&2 ;;
    esac
}

ui_yesno() {
    # Messages may carry \n escapes; expand them once for every dialog backend.
    local title="$1" msg
    msg="$(printf '%b' "$2")"
    case "$UI" in
        zenity) zenity --question --title="$title" --width=650 --text="$msg" ;;
        kdialog) kdialog --title "$title" --yesno "$msg" ;;
        *)
            local ans
            printf '\n%s\n%s\n' "$title" "$msg"
            read -r -p "Continue? [y/N]: " ans
            [[ "${ans,,}" == "y" || "${ans,,}" == "yes" ]]
            ;;
    esac
}

ui_entry() {
    local title="$1" prompt="$2" default="${3:-}"
    case "$UI" in
        zenity) zenity --entry --title="$title" --width=720 --text="$prompt" --entry-text="$default" ;;
        kdialog) kdialog --title "$title" --inputbox "$prompt" "$default" ;;
        *)
            local ans
            printf '\n%s\n%s\n' "$title" "$prompt" >&2
            read -r -p "[$default] " ans
            printf '%s\n' "${ans:-$default}"
            ;;
    esac
}

ui_file() {
    local title="$1" start="${2:-$HOME}"
    case "$UI" in
        zenity) zenity --file-selection --title="$title" --filename="$start/" ;;
        kdialog) kdialog --title "$title" --getopenfilename "$start" ;;
        *)
            local ans
            printf '\n%s\n' "$title" >&2
            # EOF must fail: the selectors below loop until they get a usable path, and a
            # closed stdin (piped or non-interactive run) would spin forever otherwise.
            read -r -p "File path: " ans || return 1
            printf '%s\n' "$ans"
            ;;
    esac
}

ui_dir() {
    local title="$1" start="${2:-$HOME}"
    case "$UI" in
        zenity) zenity --file-selection --directory --title="$title" --filename="$start/" ;;
        kdialog) kdialog --title "$title" --getexistingdirectory "$start" ;;
        *)
            local ans
            printf '\n%s\n' "$title" >&2
            read -r -p "Directory path: " ans || return 1
            printf '%s\n' "$ans"
            ;;
    esac
}

ui_choose_proton() {
    local records_file="$1"
    local score name path steamroot channel version origin prefix_version
    case "$UI" in
        zenity)
            local rows=()
            while IFS=$'\t' read -r score name path steamroot channel version origin prefix_version; do
                rows+=(FALSE "$name" "$origin $channel" "${prefix_version:-unknown}" "$path")
            done < "$records_file"
            zenity --list --radiolist \
                --title="Choose Proton" --width=1150 --height=520 \
                --text="Choose the Proton build EveJS should use. Official builds are Valve's Steam Proton releases; community builds come from compatibilitytools.d (GE-Proton, UMU-Proton, ProtonUp-Qt)." \
                --column="Use" --column="Proton" --column="Source" --column="Prefix" --column="Path" \
                "${rows[@]}" --print-column=5
            ;;
        kdialog)
            local args=()
            local idx=0
            while IFS=$'\t' read -r score name path steamroot channel version origin prefix_version; do
                idx=$((idx+1))
                args+=("$idx" "$name — $origin $channel — prefix ${prefix_version:-unknown} — $path")
            done < "$records_file"
            local pick
            pick="$(kdialog --title "Choose Proton" --menu "Choose the Proton build EveJS should use:" "${args[@]}")" || return 1
            sed -n "${pick}p" "$records_file" | cut -f3
            ;;
        *)
            local idx=0
            declare -a paths=()
            printf '\nInstalled Proton builds — official Steam Proton first, then compatibilitytools.d community builds:\n' >&2
            while IFS=$'\t' read -r score name path steamroot channel version origin prefix_version; do
                idx=$((idx+1)); paths[$idx]="$path"
                printf '  [%d] %s — %s %s — prefix %s\n      %s\n' \
                    "$idx" "$name" "$origin" "$channel" "${prefix_version:-unknown}" "$path" >&2
            done < "$records_file"
            printf '\nCommunity builds are third-party runtime builds, not Valve releases; picking one asks for an extra confirmation.\n' >&2
            local pick
            read -r -p "Choose Proton [1-$idx]: " pick
            [[ "$pick" =~ ^[0-9]+$ ]] && [[ -n "${paths[$pick]:-}" ]] || return 1
            printf '%s\n' "${paths[$pick]}"
            ;;
    esac
}

# Prints "official" or "community" for a Proton path. The scan records answer for scanned
# builds; a path outside them (custom --proton PATH) is judged by its parent directory.
proton_origin() {
    local records="$1" path="$2" origin
    origin="$(awk -F'\t' -v p="$path" '$3==p {print $7; exit}' "$records")"
    if [[ -z "$origin" ]]; then
        [[ "$(basename "$(dirname "$path")")" == "compatibilitytools.d" ]] && origin="community" || origin="official"
    fi
    printf '%s\n' "$origin"
}

# compatibilitytools.d builds (GE-Proton, UMU-Proton, …) are third-party runtime builds that
# the launcher runs with the EVE client, so they need an explicit OK of their own.
confirm_unofficial_proton() {
    local records="$1" path="$2"
    [[ "$(proton_origin "$records" "$path")" == "community" ]] || return 0
    local name channel prefix_version
    name="$(awk -F'\t' -v p="$path" '$3==p {print $2; exit}' "$records")"
    channel="$(awk -F'\t' -v p="$path" '$3==p {print $5; exit}' "$records")"
    prefix_version="$(awk -F'\t' -v p="$path" '$3==p {print $8; exit}' "$records")"
    ui_yesno "Community Proton build" "Use a community Proton build instead of an official Steam Proton?

${name:-$path}
Family: ${channel:-community}
Prefix version: ${prefix_version:-unknown}
$path

Community builds live in compatibilitytools.d — ProtonUp-Qt and similar tools install them. Neither Valve nor this Setup verifies them, and the launcher runs them with the EVE client. Only continue with a build from a source you trust."
}

# Sets PROTON_CHOICE to the Proton path to use. The text dialogs print their prompts on
# stdout, so this must not run inside a command substitution. --proton PATH skips the questions.
select_proton() {
    local records="$1" pick attempt=""
    PROTON_CHOICE=""
    if [[ -n "$ARG_PROTON" ]]; then
        PROTON_CHOICE="$ARG_PROTON"
        return 0
    fi
    while true; do
        local auto_name auto_path auto_channel auto_origin auto_prefix
        auto_name="$(awk -F'\t' 'NR==1 {print $2}' "$records")"
        auto_path="$(awk -F'\t' 'NR==1 {print $3}' "$records")"
        auto_channel="$(awk -F'\t' 'NR==1 {print $5}' "$records")"
        auto_origin="$(awk -F'\t' 'NR==1 {print $7}' "$records")"
        auto_prefix="$(awk -F'\t' 'NR==1 {print $8}' "$records")"
        if ui_yesno "Proton detected" "Use the automatically selected Proton?

$auto_name
Source: ${auto_origin:-official} ($auto_channel)
Prefix version: ${auto_prefix:-unknown}
$auto_path

The installer prefers the newest numbered official Steam Proton. Proton Experimental and community builds from compatibilitytools.d stay selectable from the list."; then
            pick="$auto_path"
        else
            pick="$(ui_choose_proton "$records")" || return 1
        fi
        [[ -n "$pick" ]] || return 1
        if [[ "$(proton_origin "$records" "$pick")" == "community" ]]; then
            # Declining the same community build twice means no other choice is wanted;
            # stop instead of asking forever.
            [[ "$pick" != "$attempt" ]] || die "No Proton version was selected."
            attempt="$pick"
            confirm_unofficial_proton "$records" "$pick" || continue
        fi
        PROTON_CHOICE="$pick"
        return 0
    done
}


# $1 = 1 when the release ships the v4 (Iron Man) seeder config.
ui_choose_market() {
    local with_v4="${1:-0}"
    local -a v4_row=()
    (( with_v4 )) && v4_row=(FALSE "v4" "Iron Man — only authentic NPC station orders (BPOs, skillbooks, trade goods); downloads TQ snapshot")
    case "$UI" in
        zenity)
            zenity --list --radiolist \
                --title="Choose EveJS market" --width=960 --height=390 \
                --text="Choose one market seed strategy. v1 is recommended for the first Linux acceptance run because it is deterministic, offline, and removes live market downloads as an extra variable." \
                --column="Use" --column="Profile" --column="Description" \
                TRUE  "v1" "Synthetic Jita + New Caldari — deterministic, offline, recommended first test" \
                FALSE "v2" "Live Tranquility snapshot — Jita live market + NPC catalog; downloads current snapshot" \
                FALSE "v3" "Jita 4-4 manufacturing-cost index + authentic TQ NPC catalog; audited" \
                "${v4_row[@]}" \
                --print-column=2
            ;;
        kdialog)
            local pick
            local -a v4_item=()
            (( with_v4 )) && v4_item=(v4 "Iron Man — authentic NPC station orders only")
            pick="$(kdialog --title "Choose EveJS market" --menu \
                "Choose one market seed strategy. v1 is recommended for the first Linux acceptance run." \
                v1 "Synthetic Jita + New Caldari — deterministic/offline" \
                v2 "Live TQ snapshot — Jita + NPC catalog" \
                v3 "Cost-priced Jita 4-4 + authentic NPC catalog" \
                "${v4_item[@]}")" || return 1
            printf '%s\n' "$pick"
            ;;
        *)
            local pick
            printf '\nChoose EveJS market profile:\n' >&2
            printf '  [1] v1 — Synthetic Jita + New Caldari (recommended first test)\n' >&2
            printf '  [2] v2 — Live TQ snapshot, Jita + NPC catalog\n' >&2
            printf '  [3] v3 — Cost-priced Jita 4-4 + authentic NPC catalog\n' >&2
            (( with_v4 )) && printf '  [4] v4 — Iron Man: authentic NPC station orders only\n' >&2
            read -r -p "Choose [1-$((3 + with_v4)), default 1]: " pick
            case "${pick:-1}" in
                1) printf 'v1\n' ;;
                2) printf 'v2\n' ;;
                3) printf 'v3\n' ;;
                4) (( with_v4 )) && printf 'v4\n' || return 1 ;;
                *) return 1 ;;
            esac
            ;;
    esac
}


ui_choose_setup_action() {
    case "$UI" in
        zenity)
            zenity --list --radiolist \
                --title="EveJS Universal Linux Setup v1.24" --width=980 --height=540 \
                --text="Install EveJS or Living Universe, update an existing installation, or look after one." \
                --column="Use" --column="Action" --column="Description" \
                TRUE  "install"  "Install EveJS into an existing empty folder" \
                FALSE "lu-install" "Install EveJS + Living Universe combined (latest LU release from GitHub) into an existing empty folder" \
                FALSE "update"   "Update an existing installation: EveJS from a release ZIP, Living Universe from GitHub (keeps your world)" \
                FALSE "restore"  "Undo an update or reseed: restore program files and/or world from a backup" \
                FALSE "reseed"   "Reseed the Market of an existing installation (v1, v2, v3 or v4)" \
                FALSE "compat"   "Prepare/verify runtime compatibility and refresh the launcher and tools" \
                FALSE "backups"  "List or delete update/reseed backups" \
                FALSE "prefix"   "Make an existing installation use a shared Proton prefix (keeps EVE settings)" \
                FALSE "proton"   "Change which Proton build an existing installation uses" \
                --print-column=2
            ;;
        kdialog)
            kdialog --title "EveJS Universal Linux Setup v1.24" --menu \
                "Choose what you want to do:" \
                install "Install EveJS into an empty folder" \
                lu-install "Install EveJS + Living Universe combined (latest LU release) into an empty folder" \
                update "Update an existing installation (keeps your world)" \
                restore "Undo an update or reseed from a backup" \
                reseed "Reseed the Market of an existing installation" \
                compat "Prepare/verify runtime compatibility, refresh launcher and tools" \
                backups "List or delete backups" \
                prefix "Use a shared Proton prefix for an existing installation" \
                proton "Change which Proton build an existing installation uses"
            ;;
        *)
            local pick
            printf '\nEveJS Universal Linux Setup v1.24\n' >&2
            printf '  [1] Install EveJS\n' >&2
            printf '  [10] Install EveJS + Living Universe combined (latest LU release, one empty folder)\n' >&2
            printf '  [2] Update an existing installation (keeps your world)\n' >&2
            printf '  [3] Undo an update or reseed from a backup\n' >&2
            printf '  [4] Reseed the Market of an existing installation\n' >&2
            printf '  [5] Prepare/verify runtime compatibility, refresh launcher and tools\n' >&2
            printf '  [6] List or delete backups\n' >&2
            printf '  [7] Use a shared Proton prefix for an existing installation\n' >&2
            printf '  [8] Change which Proton build an existing installation uses\n' >&2
            printf '  [9] Exit\n' >&2
            read -r -p "Choose [1-10]: " pick
            case "$pick" in
                1) printf 'install\n' ;;
                2) printf 'update\n' ;;
                3) printf 'restore\n' ;;
                4) printf 'reseed\n' ;;
                5) printf 'compat\n' ;;
                6) printf 'backups\n' ;;
                7) printf 'prefix\n' ;;
                8) printf 'proton\n' ;;
                10) printf 'lu-install\n' ;;
                9|'') printf 'exit\n' ;;
                *) return 1 ;;
            esac
            ;;
    esac
}

# 0 when the EveJS version is this Setup's minimum or newer (EveJS's own comparison:
# digits and dots, four parts).
version_supported() {
    python3 -c '
import re, sys
def v(t):
    parts = [p for p in re.sub(r"[^0-9.]", "", t).split(".") if p]
    return tuple(int(p) for p in (parts + ["0"] * 4)[:4]) if parts else None
a, b = v(sys.argv[1]), v(sys.argv[2])
sys.exit(0 if a is not None and a >= b else 1)
' "$1" "$INSTALLER_MIN_VERSION"
}

stage() {
    printf '\n\033[1;36m==> %s\033[0m\n' "$*"
}

ok() {
    printf '    \033[0;32m✓\033[0m %s\n' "$*"
}

warn() {
    printf '    \033[1;33m!\033[0m %s\n' "$*" >&2
}

die() {
    local msg="$*"
    ui_error "EveJS Linux Installer" "$msg"
    printf '\n[ERROR] %s\n' "$msg" >&2
    exit 1
}

# ── System dependency handling ────────────────────────────────────────────────
detect_os_family() {
    local id="" like=""
    if [[ -r /etc/os-release ]]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        id="${ID:-}"
        like="${ID_LIKE:-}"
    fi
    printf '%s %s\n' "$id" "$like"
}


is_steamos() {
    local id="" like="" name=""
    if [[ -r /etc/os-release ]]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        id="${ID:-}"
        like="${ID_LIKE:-}"
        name="${NAME:-}"
    fi

    [[ "$id" == "steamos" ]] \
        || [[ "$like" == *"steamos"* ]] \
        || [[ "$name" == *"SteamOS"* ]] \
        || command -v steamos-unminimize >/dev/null 2>&1
}

configure_platform_mode() {
    PLATFORM_MODE="standard-linux"
    CDN_PORT="443"
    if is_steamos; then
        [[ "$(uname -m)" == "x86_64" ]] \
            || die "The bundled SteamOS portable runtime currently supports x86_64 Steam Deck/SteamOS systems only. Detected: $(uname -m)"
        [[ -f "$PORTABLE_PAYLOAD_MANIFEST" && -f "$PORTABLE_PAYLOAD_ARCHIVE" ]] \
            || die "The verified SteamOS portable runtime is missing beside this installer."
        PLATFORM_MODE="steamos-portable"
        CDN_PORT="8443"
    fi
}

is_steamos_portable() {
    [[ "$PLATFORM_MODE" == "steamos-portable" ]]
}

native_toolchain_report() {
    local destination="$1"
    {
        echo "EveJS Linux native build environment"
        echo "===================================="
        echo "Timestamp: $(date -Is 2>/dev/null || date)"
        echo
        echo "/etc/os-release:"
        if [[ -r /etc/os-release ]]; then
            cat /etc/os-release
        else
            echo "(not available)"
        fi
        echo
        echo "Kernel:"
        uname -a || true
        echo
        echo "Filesystem:"
        df -h / 2>/dev/null || true
        echo
        echo "Compiler commands:"
        echo "cc:  $(command -v cc 2>/dev/null || echo missing)"
        echo "c++: $(command -v c++ 2>/dev/null || echo missing)"
        cc --version 2>/dev/null | head -n 2 || true
        c++ --version 2>/dev/null | head -n 2 || true
        echo
        echo "Core header state:"
        for h in /usr/include/stdio.h /usr/include/stdlib.h /usr/include/string.h /usr/include/c++; do
            if [[ -e "$h" ]]; then
                echo "present: $h"
            else
                echo "MISSING: $h"
            fi
        done
        echo
        if command -v pacman >/dev/null 2>&1; then
            echo "Pacman package state:"
            pacman -Q glibc 2>&1 || true
            pacman -Q base-devel 2>&1 || true
            echo
            echo "Does installed glibc metadata expect stdio.h?"
            pacman -Ql glibc 2>/dev/null | grep -F 'usr/include/stdio.h' || true
            echo
        fi
        if command -v steamos-readonly >/dev/null 2>&1; then
            echo "SteamOS read-only state:"
            steamos-readonly status 2>&1 || true
            echo
        fi
    } > "$destination"
}

native_c_probe() {
    local tmp log
    tmp="$(mktemp -d)"
    log="$tmp/c-probe.log"

    cat > "$tmp/probe.c" <<'EOF'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(void) {
    const char *value = "evejs";
    printf("%zu\n", strlen(value));
    return value[0] == 'e' ? EXIT_SUCCESS : EXIT_FAILURE;
}
EOF

    NATIVE_C_LAST_ERROR=""
    if ! cc "$tmp/probe.c" -o "$tmp/probe-c" >"$log" 2>&1; then
        NATIVE_C_LAST_ERROR="$(cat "$log")"
        rm -rf "$tmp"
        return 1
    fi
    if ! "$tmp/probe-c" >/dev/null 2>&1; then
        NATIVE_C_LAST_ERROR="C compiler produced a test binary, but it did not execute successfully."
        rm -rf "$tmp"
        return 1
    fi
    rm -rf "$tmp"
    return 0
}

native_cpp_probe() {
    local tmp log
    tmp="$(mktemp -d)"
    log="$tmp/cpp-probe.log"

    cat > "$tmp/probe.cpp" <<'EOF'
#include <iostream>
#include <string>
int main() {
    std::string value = "evejs";
    std::cout << value.size() << std::endl;
    return value.empty();
}
EOF

    NATIVE_CPP_LAST_ERROR=""
    if ! c++ "$tmp/probe.cpp" -o "$tmp/probe-cpp" >"$log" 2>&1; then
        NATIVE_CPP_LAST_ERROR="$(cat "$log")"
        rm -rf "$tmp"
        return 1
    fi
    if ! "$tmp/probe-cpp" >/dev/null 2>&1; then
        NATIVE_CPP_LAST_ERROR="C++ compiler produced a test binary, but it did not execute successfully."
        rm -rf "$tmp"
        return 1
    fi
    rm -rf "$tmp"
    return 0
}

native_build_probe() {
    NATIVE_BUILD_LAST_ERROR=""
    NATIVE_BUILD_FAILED_STAGE=""

    if ! native_c_probe; then
        NATIVE_BUILD_FAILED_STAGE="c"
        NATIVE_BUILD_LAST_ERROR="$NATIVE_C_LAST_ERROR"
        return 1
    fi

    if ! native_cpp_probe; then
        NATIVE_BUILD_FAILED_STAGE="cpp"
        NATIVE_BUILD_LAST_ERROR="$NATIVE_CPP_LAST_ERROR"
        return 1
    fi

    return 0
}

declare -A STEAMOS_REPAIR_DONE=()
STEAMOS_REPAIR_LOG=""

steamos_installed_version() {
    LC_ALL=C pacman -Q "$1" 2>/dev/null | awk '{print $2; exit}'
}

steamos_sync_version() {
    LC_ALL=C pacman -Si "$1" 2>/dev/null | awk -F': *' '$1 ~ /^Version[[:space:]]*$/ {print $2; exit}'
}

steamos_sync_repo() {
    LC_ALL=C pacman -Si "$1" 2>/dev/null | awk -F': *' '$1 ~ /^Repository[[:space:]]*$/ {print $2; exit}'
}

steamos_sync_download_size() {
    LC_ALL=C pacman -Si "$1" 2>/dev/null | awk -F': *' '$1 ~ /^Download Size[[:space:]]*$/ {print $2; exit}'
}

steamos_preview_single_package() {
    local pkg="$1" line
    local -a transaction=()

    mapfile -t transaction < <(
        LC_ALL=C pacman -Sp --print-format '%n|%v' "$pkg" 2>/dev/null | awk 'NF'
    )

    ((${#transaction[@]} > 0)) || return 1

    # Absolute guard: This setup will not approve a dependency cascade. The dry-run
    # must contain exactly the single package we deliberately requested.
    ((${#transaction[@]} == 1)) || return 2

    line="${transaction[0]}"
    [[ "${line%%|*}" == "$pkg" ]] || return 2
    printf '%s\n' "$line"
}

steamos_reinstall_exact_package() {
    local pkg="$1" purpose="$2"
    local installed sync repo download preview preview_version ro_state=""

    [[ -n "${STEAMOS_REPAIR_DONE[$pkg]:-}" ]] && return 0

    command -v pacman >/dev/null 2>&1 \
        || die "SteamOS minimal repair requires Pacman, but pacman was not found."

    installed="$(steamos_installed_version "$pkg")"
    [[ -n "$installed" ]] || die "SteamOS minimal repair expected '$pkg' to already be installed, but it is not.

This setup will not add an unbounded package/dependency set automatically. Please send the installer output so this case can be reviewed."

    sync="$(steamos_sync_version "$pkg")"
    repo="$(steamos_sync_repo "$pkg")"
    download="$(steamos_sync_download_size "$pkg")"

    [[ -n "$sync" ]] || die "Could not read the SteamOS repository version for '$pkg'.

This setup deliberately does not run 'pacman -Sy' because refreshing only the package database and then changing core packages can create a partial-upgrade situation.

Update SteamOS normally, reboot if requested, then rerun the EveJS installer."

    if [[ "$installed" != "$sync" ]]; then
        die "SteamOS package-version safety check refused to repair '$pkg'.

Installed version:
  $installed

Configured SteamOS repository version:
  $sync

This setup only reinstalls the EXACT version SteamOS already has installed. It will not partially upgrade a core system package.

Update SteamOS normally first, then rerun the installer."
    fi

    local preview_rc=0
    preview="$(steamos_preview_single_package "$pkg")" || preview_rc=$?
    case "$preview_rc" in
        0) ;;
        1)
            die "Pacman could not preview a reinstall of '$pkg'. No system changes were made."
            ;;
        2)
            local full_preview
            full_preview="$(LC_ALL=C pacman -Sp --print-format '%n %v' "$pkg" 2>/dev/null || true)"
            die "SteamOS minimal-repair safety guard STOPPED the operation.

EveJS requested only:
  $pkg

But Pacman proposed more than that one package:
$full_preview

This setup will not approve a dependency cascade or broad SteamOS restoration. No system changes were made."
            ;;
        *)
            die "Unexpected Pacman preview error for '$pkg'. No system changes were made."
            ;;
    esac

    preview_version="${preview#*|}"
    [[ "$preview_version" == "$installed" ]] || die "Pacman preview version for '$pkg' changed unexpectedly.

Installed: $installed
Preview:   $preview_version

No system changes were made."

    if command -v steamos-readonly >/dev/null 2>&1; then
        ro_state="$(steamos-readonly status 2>&1 || true)"
    fi

    if ! ui_yesno "Repair one SteamOS package?" \
"EveJS proved that a native development file is missing.

Required repair:
  $purpose

This setup proposes to REINSTALL exactly ONE already-installed SteamOS package:

  Package:     $pkg
  Version:     $installed
  Repository:  ${repo:-unknown}
  Download:    ${download:-unknown}

Pacman's dry-run contains exactly this one package and no dependency cascade.

This is NOT steamos-unminimize.
This is NOT base-devel.
This is NOT a 959-package restoration.

SteamOS read-only status:
${ro_state:-unknown}

SteamOS updates may replace system-image changes later.

Reinstall this one exact package and retry the compiler test?"; then
        die "The required SteamOS development file is still missing. Installation stopped without changing '$pkg'."
    fi

    stage "SteamOS minimal repair: reinstalling only $pkg"

    sudo -v || die "sudo authentication failed."

    if command -v steamos-readonly >/dev/null 2>&1; then
        sudo steamos-readonly disable \
            || die "Could not disable SteamOS read-only mode."
    fi

    # Re-run the transaction preview immediately before the write.
    local second_preview second_rc=0
    second_preview="$(steamos_preview_single_package "$pkg")" || second_rc=$?
    [[ "$second_rc" == "0" && "$second_preview" == "$pkg|$installed" ]] \
        || die "Pacman transaction changed after approval. the setup aborted before modifying '$pkg'."

    sudo pacman -S --noconfirm "$pkg" \
        || die "SteamOS failed to reinstall the single approved package '$pkg'."

    STEAMOS_REPAIR_DONE["$pkg"]=1
    STEAMOS_REPAIR_LOG+="${pkg} ${installed} — ${purpose}"$'\n'
    ok "Reinstalled only $pkg $installed."
}

steamos_repair_from_c_failure() {
    local err="$1"

    # The exact tester failure: bundled SQLite -> cc -> stdio.h missing.
    if [[ ! -e /usr/include/stdio.h ]] || grep -Eq 'fatal error: (stdio\.h|stdlib\.h|string\.h): No such file or directory' <<<"$err"; then
        steamos_reinstall_exact_package \
            "glibc" \
            "restore the standard C library development headers (including stdio.h)"
        return 0
    fi

    # Kernel-facing userspace headers are a separate package.
    if grep -Eq 'fatal error: (linux/|asm/|asm-generic/)[^:]*: No such file or directory' <<<"$err"; then
        steamos_reinstall_exact_package \
            "linux-api-headers" \
            "restore Linux userspace API headers required by native compilation"
        return 0
    fi

    # Missing linker binary.
    if ! command -v ld >/dev/null 2>&1 \
        || grep -Eq '(cannot find .*ld|cannot execute .*ld|linker .* not found)' <<<"$err"; then
        steamos_reinstall_exact_package \
            "binutils" \
            "restore the native linker/toolchain utilities"
        return 0
    fi

    # Startup objects and libc link files belong to glibc too.
    if grep -Eq '(cannot find (Scrt1\.o|crt1\.o|crti\.o|crtn\.o)|cannot find -lc)' <<<"$err"; then
        steamos_reinstall_exact_package \
            "glibc" \
            "restore libc startup/link files required by the C compiler"
        return 0
    fi

    return 1
}

steamos_repair_from_cpp_failure() {
    local err="$1"

    if grep -Eq 'fatal error: (iostream|string|bits/[^:]+): No such file or directory' <<<"$err"; then
        steamos_reinstall_exact_package \
            "gcc" \
            "restore the GCC C++ standard-library development headers"
        return 0
    fi

    if ! command -v ld >/dev/null 2>&1 \
        || grep -Eq '(cannot find .*ld|cannot execute .*ld|linker .* not found)' <<<"$err"; then
        steamos_reinstall_exact_package \
            "binutils" \
            "restore the native linker/toolchain utilities"
        return 0
    fi

    if grep -Eq '(cannot find (Scrt1\.o|crt1\.o|crti\.o|crtn\.o)|cannot find -lc)' <<<"$err"; then
        steamos_reinstall_exact_package \
            "glibc" \
            "restore libc startup/link files required by the C++ compiler"
        return 0
    fi

    return 1
}

repair_steamos_native_build_environment() {
    local attempts=0 max_attempts=5

    while (( attempts < max_attempts )); do
        if native_c_probe; then
            break
        fi

        warn "SteamOS C compiler probe failed:"
        printf '%s\n' "$NATIVE_C_LAST_ERROR" >&2

        steamos_repair_from_c_failure "$NATIVE_C_LAST_ERROR" \
            || die "The SteamOS C compiler still fails, but this setup cannot prove that one of its approved minimal packages is the cause.

No broad SteamOS repair will be attempted.

Compiler output:
$NATIVE_C_LAST_ERROR"

        attempts=$((attempts + 1))
    done

    native_c_probe || die "SteamOS C compiler did not recover after minimal targeted repair."

    attempts=0
    while (( attempts < max_attempts )); do
        if native_cpp_probe; then
            break
        fi

        warn "SteamOS C++ compiler probe failed:"
        printf '%s\n' "$NATIVE_CPP_LAST_ERROR" >&2

        steamos_repair_from_cpp_failure "$NATIVE_CPP_LAST_ERROR" \
            || die "The SteamOS C++ compiler still fails, but this setup cannot prove that one of its approved minimal packages is the cause.

No broad SteamOS repair will be attempted.

Compiler output:
$NATIVE_CPP_LAST_ERROR"

        attempts=$((attempts + 1))
    done

    native_cpp_probe || die "SteamOS C++ compiler did not recover after minimal targeted repair."

    ok "SteamOS native C/C++ environment passed after minimal targeted repair."
}

ensure_native_build_environment() {
    if is_steamos_portable; then
        HOST_TOOLCHAIN_REPORT=""
        ok "SteamOS portable mode: no host C/C++ compiler is required."
        return 0
    fi
    HOST_TOOLCHAIN_REPORT="$(mktemp)"
    native_toolchain_report "$HOST_TOOLCHAIN_REPORT"

    if native_build_probe; then
        ok "Native C/C++ build environment passed compile + run probes."
        return 0
    fi

    local first_error="$NATIVE_BUILD_LAST_ERROR"

    if is_steamos; then
        die "SteamOS safety guard: the installer refused to enter the conventional native-build repair path. No operating-system change was attempted."
    fi

    local family install_cmd
    family="$(detect_os_family)"
    install_cmd="$(dependency_install_command)"

    die "The compiler command exists, but the Linux native development environment is incomplete.

Compiler output:
$first_error

This usually means libc/C/C++ development headers are missing or the compiler/sysroot is incomplete.

Detected package family:
$family

Suggested dependency command:
${install_cmd:-No automatic command is available for this distribution.}

Install/repair the native development packages and rerun the installer."
}

dependency_install_command() {
    local family
    family="$(detect_os_family)"
    if [[ "$family" == *"debian"* || "$family" == *"ubuntu"* ]]; then
        printf '%s\n' 'sudo apt-get update && sudo apt-get install -y python3 curl unzip openssl xz-utils iproute2 procps build-essential pkg-config'
    elif [[ "$family" == *"fedora"* || "$family" == *"rhel"* || "$family" == *"centos"* ]]; then
        if command -v dnf >/dev/null 2>&1; then
            printf '%s\n' 'sudo dnf install -y python3 curl unzip openssl xz iproute procps-ng gcc gcc-c++ make pkgconf-pkg-config'
        else
            printf '%s\n' ''
        fi
    elif [[ "$family" == *"arch"* || "$family" == *"manjaro"* ]]; then
        printf '%s\n' 'sudo pacman -S --needed python curl unzip openssl xz iproute2 procps-ng base-devel'
    elif [[ "$family" == *"suse"* ]]; then
        printf '%s\n' 'sudo zypper install -y python3 curl unzip openssl xz iproute2 procps gcc gcc-c++ make pkg-config'
    else
        printf '%s\n' ''
    fi
}

steamos_package_for_command() {
    case "$1" in
        python3) printf 'python\n' ;;
        curl) printf 'curl\n' ;;
        unzip) printf 'unzip\n' ;;
        openssl) printf 'openssl\n' ;;
        tar) printf 'tar\n' ;;
        xz) printf 'xz\n' ;;
        ss) printf 'iproute2\n' ;;
        sysctl) printf 'procps-ng\n' ;;
        sudo) printf 'sudo\n' ;;
        sha256sum) printf 'coreutils\n' ;;
        awk) printf 'gawk\n' ;;
        grep) printf 'grep\n' ;;
        sed) printf 'sed\n' ;;
        find) printf 'findutils\n' ;;
        make) printf 'make\n' ;;
        cc|c++) printf 'gcc\n' ;;
        *) return 1 ;;
    esac
}

# v1.15 hard safety overrides. The preceding repair helpers are retained only
# as historical context from v1.14; no v1.15 path may mutate SteamOS.
steamos_reinstall_exact_package() {
    die "SteamOS package repair is disabled in v1.15 portable mode. No operating-system change was attempted."
}

repair_steamos_native_build_environment() {
    die "SteamOS native-toolchain repair is disabled in v1.15 portable mode. No operating-system change was attempted."
}

check_system_tools() {
    local missing=()
    local cmd
    if is_steamos_portable; then
        for cmd in python3 curl unzip openssl tar xz ss sha256sum awk grep sed find timeout pgrep; do
            command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
        done
        if ((${#missing[@]} > 0)); then
            die "This SteamOS installation is missing standard runtime command(s): ${missing[*]}

The portable path will not unlock SteamOS, run Pacman, or modify the operating system. Update SteamOS normally and rerun the installer."
        fi
        ok "SteamOS portable prerequisites passed; no compiler, Cargo, sudo, Pacman, or read-only change is required."
        return 0
    fi
    for cmd in python3 curl unzip openssl tar xz ss sysctl sudo sha256sum awk grep sed find make cc c++; do
        command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
    done
    if ((${#missing[@]} == 0)); then
        return 0
    fi

    if is_steamos; then
        die "SteamOS safety guard: the installer refused to enter the conventional package-repair path. No operating-system change was attempted."
    fi

    local install_cmd
    install_cmd="$(dependency_install_command)"
    local msg="The following host tools are missing:

${missing[*]}

EveJS needs them for database creation, native Node modules, Rust market compilation, TLS verification and local networking."

    if [[ -n "$install_cmd" ]]; then
        msg+="

Detected package-family command:
$install_cmd"
        if ui_yesno "Install Linux prerequisites?" "$msg

The installer can run that package-manager command now."; then
            bash -lc "$install_cmd" || die "Package-manager dependency installation failed."
        else
            die "Required Linux tools are missing. Install them and run the installer again."
        fi
    else
        die "$msg

This distribution was not recognized for automatic package installation. Install the equivalent packages with your distro's package manager, then run the installer again."
    fi

    missing=()
    for cmd in python3 curl unzip openssl tar xz ss sysctl sudo sha256sum awk grep sed find make cc c++; do
        command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
    done
    ((${#missing[@]} == 0)) || die "Some prerequisites are still missing: ${missing[*]}"
}

# 0 when the Node.js at $1 is at least NODE_TARGET_MIN and the same major (EveJS 261126.2:
# engines.node ^26.13.1).
node_meets_target() {
    local bin="$1" v
    [[ -x "$bin" ]] || return 1
    v="$("$bin" --version 2>/dev/null)" || return 1
    python3 -c '
import re, sys
m = re.fullmatch(r"v?(\d+)\.(\d+)\.(\d+)", sys.argv[1].strip())
w = tuple(int(x) for x in sys.argv[3].split("."))
sys.exit(0 if m and int(m[1]) == int(sys.argv[2]) and tuple(int(x) for x in m.groups()) >= w else 1)
' "$v" "$NODE_TARGET_MAJOR" "$NODE_TARGET_MIN"
}

ensure_node() {
    local node_home="$HOME/.local/share/evejs-linux/node$NODE_TARGET_MAJOR" bin=""

    # A private copy from an earlier run of this Setup, then whatever is on PATH.
    for bin in "$node_home/bin/node" "$(command -v node 2>/dev/null || true)"; do
        [[ -n "$bin" ]] || continue
        if node_meets_target "$bin" && [[ -x "$(dirname "$bin")/npm" ]]; then
            NODE_BIN="$bin"
            NPM_BIN="$(dirname "$bin")/npm"
            export PATH="$(dirname "$bin"):$PATH"
            export EVEJS_SETUP_NODE_BIN="$NODE_BIN"
            ok "Using Node $("$bin" --version) from $NODE_BIN"
            return 0
        fi
    done

    local found
    found="$(command -v node 2>/dev/null && node --version 2>/dev/null | head -n1 || true)"
    ui_warn "Node.js $NODE_TARGET_MAJOR needed" \
"EveJS 261126.2 and later need Node.js $NODE_TARGET_MAJOR LTS ($NODE_TARGET_MIN or newer).
${found:+
Found: $(printf '%s' "$found" | tr '\n' ' ')
}
The installer will offer a private Node $NODE_TARGET_MAJOR for EveJS. Your own Node and any older EveJS install are left alone."

    local arch
    case "$(uname -m)" in
        x86_64|amd64) arch="x64" ;;
        aarch64|arm64) arch="arm64" ;;
        *) die "Automatic Node installation does not support architecture $(uname -m)." ;;
    esac

    if ! ui_yesno "Install Node.js $NODE_TARGET_MAJOR LTS?" \
"Install the newest Node $NODE_TARGET_MAJOR.x binary (checked against nodejs.org's SHA-256 list) in your user account under:

$node_home

No system Node packages will be replaced."; then
        die "A compatible Node.js runtime is required."
    fi

    stage "Installing user-local Node.js $NODE_TARGET_MAJOR LTS"
    local base="https://nodejs.org/dist/latest-v$NODE_TARGET_MAJOR.x"
    local tmp
    tmp="$(mktemp -d)"
    curl -fL --retry 3 "$base/SHASUMS256.txt" -o "$tmp/SHASUMS256.txt"
    local filename
    filename="$(awk -v a="$arch" -v m="$NODE_TARGET_MAJOR" '$2 ~ ("^node-v" m "\\..*-linux-" a "\\.tar\\.xz$") {print $2; exit}' "$tmp/SHASUMS256.txt")"
    [[ -n "$filename" ]] || die "Could not resolve the latest Node $NODE_TARGET_MAJOR.x Linux $arch archive."
    curl -fL --retry 3 "$base/$filename" -o "$tmp/$filename"
    (
        cd "$tmp"
        grep "  $filename\$" SHASUMS256.txt | sha256sum -c -
    ) || die "Node.js download checksum verification failed."

    rm -rf "$node_home"
    mkdir -p "$node_home"
    tar -xJf "$tmp/$filename" --strip-components=1 -C "$node_home"
    rm -rf "$tmp"

    export PATH="$node_home/bin:$PATH"
    NODE_BIN="$node_home/bin/node"
    NPM_BIN="$node_home/bin/npm"
    [[ -x "$NODE_BIN" && -x "$NPM_BIN" ]] || die "User-local Node installation failed."
    node_meets_target "$NODE_BIN" || die "The downloaded Node $("$NODE_BIN" --version) does not meet Node $NODE_TARGET_MAJOR >= $NODE_TARGET_MIN."
    export EVEJS_SETUP_NODE_BIN="$NODE_BIN"
    ok "Installed $("$NODE_BIN" --version) at $node_home"
}

ensure_rust() {
    if is_steamos_portable; then
        CARGO_BIN=""
        ok "SteamOS portable mode: using bundled static Rust executables."
        return 0
    fi
    [[ -f "$HOME/.cargo/env" ]] && . "$HOME/.cargo/env"
    if command -v cargo >/dev/null 2>&1 && command -v rustc >/dev/null 2>&1; then
        CARGO_BIN="$(command -v cargo)"
        ok "Using $(cargo --version)"
        return 0
    fi

    if ! ui_yesno "Install Rust?" "EveJS includes a Rust standalone market daemon.

Rust/Cargo was not found. Install the official rustup toolchain in your user account under ~/.cargo and ~/.rustup?"; then
        die "Rust/Cargo is required for the standalone market server."
    fi

    stage "Installing Rust through rustup"
    local tmp
    tmp="$(mktemp)"
    curl --proto '=https' --tlsv1.2 -fL https://sh.rustup.rs -o "$tmp"
    sh "$tmp" -y --profile minimal
    rm -f "$tmp"
    # shellcheck disable=SC1091
    . "$HOME/.cargo/env"
    command -v cargo >/dev/null 2>&1 || die "Rustup finished but cargo is still unavailable."
    CARGO_BIN="$(command -v cargo)"
    ok "Installed $(cargo --version)"
}

install_steamos_portable_payload() {
    local repo="$1"
    python3 - "$PORTABLE_PAYLOAD_MANIFEST" "$PORTABLE_PAYLOAD_ARCHIVE" "$repo" "$COMPAT_SOURCE" <<'PY'
import hashlib, importlib.util, json, os, pathlib, posixpath, sys, tarfile

manifest_path, archive_path, repo, compat_path = map(pathlib.Path, sys.argv[1:])
spec = importlib.util.spec_from_file_location("compat", compat_path)
compat = importlib.util.module_from_spec(spec); spec.loader.exec_module(compat)
manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
payload = manifest.get("payload") or {}

def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()

if archive_path.stat().st_size != int(payload.get("size", -1)):
    raise SystemExit("SteamOS portable payload size does not match its bundled manifest.")
if digest(archive_path) != str(payload.get("sha256", "")).lower():
    raise SystemExit("SteamOS portable payload SHA-256 does not match its manifest.")

# The bundle is bound to what it was built from: the Node packages each lockfile
# installs (its own version field ignored) and each Rust program's source digest.
if manifest.get("schema") != "evejs-steamos-portable-payload/2":
    raise SystemExit("This SteamOS portable bundle predates Setup v1.16; rebuild it with tools/build-steamos-payload.sh.")
for relative, expected in (manifest.get("dependencyFingerprints") or {}).items():
    if compat.dependency_fingerprint(repo / relative) != expected:
        raise SystemExit(f"The SteamOS bundle's Node packages do not match this release's {relative}.")
for artifact in manifest.get("artifacts") or []:
    crate = artifact.get("crate")
    if crate and compat.build_source_digest(compat.build_input_records(repo / crate)) != artifact.get("sourceDigest"):
        raise SystemExit(f"The SteamOS bundle's {crate} program was built from different source than this release.")

allowed = {"node_modules", "server", "externalservices", "tools"}
with tarfile.open(archive_path, "r:xz") as archive:
    for member in archive.getmembers():
        name = member.name.removeprefix("./")
        pure = pathlib.PurePosixPath(name)
        if name in ("", ".") and member.isdir():
            continue
        if not name or pure.is_absolute() or ".." in pure.parts or not pure.parts or pure.parts[0] not in allowed:
            raise SystemExit(f"Unsafe SteamOS payload member: {member.name}")
        if member.issym() or member.islnk():
            target = posixpath.normpath(posixpath.join(posixpath.dirname(name), member.linkname))
            if target == ".." or target.startswith("../") or target.startswith("/"):
                raise SystemExit(f"Unsafe SteamOS payload link: {member.name} -> {member.linkname}")
print("SteamOS portable payload identity and path-safety checks PASS")
PY

    tar --no-same-owner -xJf "$PORTABLE_PAYLOAD_ARCHIVE" -C "$repo"

    python3 - "$PORTABLE_PAYLOAD_MANIFEST" "$repo" <<'PY'
import hashlib, json, os, pathlib, sys
manifest = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
repo = pathlib.Path(sys.argv[2])
for artifact in manifest.get("artifacts") or []:
    path = repo / artifact["path"]
    if not path.is_file() or path.stat().st_size != int(artifact["size"]):
        raise SystemExit(f"Missing/changed portable artifact: {artifact['path']}")
    actual = hashlib.sha256(path.read_bytes()).hexdigest()
    if actual != artifact["sha256"]:
        raise SystemExit(f"Portable artifact SHA-256 mismatch: {artifact['path']}")
    if artifact["path"].endswith(("market-server", "market-seed", "market-seederv2", "market-seederv3")):
        path.chmod(path.stat().st_mode | 0o111)
print("SteamOS portable artifact verification PASS")
PY

    (
        cd "$repo/server"
        "$NODE_BIN" -e "const DB=require('better-sqlite3');const db=new DB(':memory:');db.exec('CREATE TABLE t(x INTEGER)');db.close();require('protobufjs');console.log('SteamOS portable Node dependency smoke test PASS')"
    )
}

# Prints 1 when the EveJS tree at $1 ships the Iron Man (v4) seeder config, else 0.
release_has_v4_seeder() {
    [[ -f "$1/tools/market-seederv4/config/market-seederv4.local.toml" ]] && echo 1 || echo 0
}

run_market_tool() {
    local directory="$1" binary_name="$2"
    shift 2
    if is_steamos_portable; then
        local binary="$directory/target/release/$binary_name"
        [[ -x "$binary" ]] || die "Bundled SteamOS executable is missing: $binary"
        (cd "$directory" && "$binary" "$@")
    else
        (cd "$directory" && "$CARGO_BIN" run --release -- "$@")
    fi
}

# ── Steam + Proton discovery ──────────────────────────────────────────────────
scan_steam_protons() {
    local out="$1"
    python3 - "$out" <<'PY'
from pathlib import Path
import os, re, sys

out = Path(sys.argv[1])
home = Path.home()

roots = [
    home / ".steam" / "steam",
    home / ".steam" / "debian-installation",
    home / ".local" / "share" / "Steam",
    home / ".var" / "app" / "com.valvesoftware.Steam" / "data" / "Steam",
]
xdg = os.environ.get("XDG_DATA_HOME")
if xdg:
    roots.append(Path(xdg) / "Steam")

# Preserve realpath uniqueness.
steam_roots = []
seen = set()
for r in roots:
    try:
        rr = r.resolve()
    except Exception:
        rr = r
    if rr.is_dir() and str(rr) not in seen:
        steam_roots.append(rr)
        seen.add(str(rr))

libraries = []
for root in steam_roots:
    libraries.append((root, root))
    vdf = root / "steamapps" / "libraryfolders.vdf"
    if vdf.is_file():
        raw = vdf.read_text(errors="replace")
        for match in re.finditer(r'"path"\s*"([^"]+)"', raw):
            p = Path(match.group(1).replace(r"\\", "\\"))
            if p.is_dir():
                libraries.append((p, root))

# Reads the prefix version a Proton build creates (CURRENT_PREFIX_VERSION in its proton
# script): "11.0-100" for Proton 11 and GE-Proton 11, "UMU-Proton-10.0-4" for UMU-Proton.
def prefix_version(proton_script):
    try:
        text = proton_script.read_text(errors="replace")
    except OSError:
        return ""
    match = re.search(r'^CURRENT_PREFIX_VERSION="([^"]*)"', text, re.M)
    return match.group(1) if match else ""

# Best-effort (major, minor, build) for version-ish strings, so community builds can be
# ranked and compared with official ones. Proton's prefix format is "major.minor" with a
# build tag after the dash ("11.0-100"); community builds write their own name instead
# ("UMU-Proton-10.0-4", or "GE-Proton11-11" where the second number is a release counter).
def version_key(text):
    text = text or ""
    m = re.search(r"(\d+)\.(\d+)(?:[-._](\d+))?", text)
    if m:
        return (int(m[1]), int(m[2]), int(m[3] or 0))
    m = re.search(r"proton\D{0,3}(\d+)[-._](\d+)", text, re.I)
    if m:
        return (int(m[1]), 0, int(m[2]))
    m = re.search(r"proton\D{0,3}(\d+)", text, re.I)
    return (int(m[1]), 0, 0) if m else None

# compatibilitytools.d is where ProtonUp-Qt and friends install community builds. Their
# directory names are unconstrained (GE-Proton11-12-x86_64), so anything holding an
# executable ./proton counts there; steamapps/common keeps the strict "Proton*" name rule.
COMMUNITY_FAMILIES = ("ge-proton", "proton-ge", "umu-proton", "luxtorpeda", "steamtinkerlaunch")

records = []
seen_paths = set()

def add_build(directory, steam_root, origin):
    proton = directory / "proton"
    if not proton.is_file():
        return
    path = str(directory.resolve())
    if path in seen_paths:
        return
    seen_paths.add(path)

    name = directory.name
    low = name.lower()
    # No empty TSV fields: the bash readers use `IFS=$'\t' read`, which collapses runs of tabs
    # and would shift every later column left.
    prefix_ver = prefix_version(proton) or "unknown"
    if origin == "official":
        m = re.search(r'proton\s+(\d+(?:\.\d+)*)', name, re.I)
        if m and "experimental" not in low and "hotfix" not in low:
            channel = "stable"
            version = m.group(1)
            nums = tuple(int(x) for x in version.split("."))
            # Stable numbered Proton is the installer's preferred automatic pick.
            score = 300000000 + sum(v * (1000 ** (4-i)) for i, v in enumerate(nums[:4]))
        elif "experimental" in low:
            channel, version, score = "experimental", "-", 200000000
        elif "hotfix" in low:
            channel, version, score = "hotfix", "-", 100000000
        else:
            channel, version, score = "other", "-", 50000000
    else:
        channel = next((f for f in COMMUNITY_FAMILIES if f in low), "community")
        version = "-"
        # Community builds never outrank an official one; among themselves the newest
        # prefix version wins.
        key = version_key(prefix_ver) or version_key(name)
        score = 40000000 + (key[0] * 10000 + key[1] * 100 + min(key[2], 99) if key else 0)
    records.append((score, name, path, str(steam_root), channel, version, origin, prefix_ver))

for library, steam_root in libraries:
    common = library / "steamapps" / "common"
    if not common.is_dir():
        continue
    for p in common.iterdir():
        if p.is_dir() and p.name.lower().startswith("proton"):
            add_build(p, steam_root, "official")

for root in steam_roots:
    tools = root / "compatibilitytools.d"
    if not tools.is_dir():
        continue
    for p in tools.iterdir():
        if p.is_dir():
            add_build(p, root, "community")

records.sort(key=lambda x: (x[0], x[1]), reverse=True)
out.write_text("\n".join("\t".join(map(str, r)) for r in records) + ("\n" if records else ""))
PY
}

resolve_proton() {
    local proton_path="$1" records="$2"
    if [[ -f "$proton_path" && "$(basename "$proton_path")" == "proton" ]]; then
        PROTON_BIN="$(readlink -f "$proton_path")"
        PROTON_DIR="$(dirname "$PROTON_BIN")"
    elif [[ -d "$proton_path" && -f "$proton_path/proton" ]]; then
        PROTON_DIR="$(readlink -f "$proton_path")"
        PROTON_BIN="$PROTON_DIR/proton"
    else
        die "Selected Proton path does not contain a proton executable: $proton_path"
    fi

    STEAM_ROOT="$(awk -F'\t' -v p="$PROTON_DIR" '$3==p {print $4; exit}' "$records")"
    if [[ -z "$STEAM_ROOT" ]]; then
        # Custom path override: use the first detected Steam root as client root.
        STEAM_ROOT="$(awk -F'\t' 'NR==1 {print $4}' "$records")"
    fi
    [[ -d "$STEAM_ROOT" ]] || die "Could not determine the Steam installation root for Proton."
}

# ── EveJS archive inspection ──────────────────────────────────────────────────
verify_evejs_zip_safety() {
    local zip="$1"
    python3 - "$zip" <<'PYZIP'
import pathlib, re, stat, sys, zipfile
zpath=pathlib.Path(sys.argv[1])
seen=set()
with zipfile.ZipFile(zpath) as z:
    bad=[]
    for info in z.infolist():
        raw=info.filename
        name=raw.replace('\\','/')
        p=pathlib.PurePosixPath(name)
        parts=p.parts
        mode=(info.external_attr >> 16) & 0xFFFF
        if not name or name.startswith('/') or name.startswith('\\') or re.match(r'^[A-Za-z]:', name):
            bad.append(raw); continue
        if any(part in ('..','') for part in parts):
            bad.append(raw); continue
        key='/'.join(parts).rstrip('/')
        if key in seen and not info.is_dir():
            bad.append(raw); continue
        if not info.is_dir(): seen.add(key)
        if stat.S_ISLNK(mode): bad.append(raw)
    if bad:
        print('Unsafe ZIP member(s):', file=sys.stderr)
        for x in bad[:30]: print('  '+x, file=sys.stderr)
        raise SystemExit(1)
print('EveJS ZIP path-safety check PASS')
PYZIP
}

# EveJS 261126 and later are delivered as a wrapper zip holding the release zip, the
# Windows updater zip and SHA256SUMS.txt. Return the inner release zip (verified against
# SHA256SUMS.txt) for a wrapper, or the same path for anything else.
unwrap_release_zip() {
    local zip="$1" out
    out="$(python3 "$COMPAT_SOURCE" unwrap --zip "$zip" --out "$WRAP_TMP" 2>&1)" || { printf '%s\n' "$out" >&2; return 1; }
    printf '%s\n' "$out"
}

unzip_evejs_release() {
    local zip="$1" dest="$2" rc=0
    verify_evejs_zip_safety "$zip" || return 1
    unzip -q "$zip" -d "$dest" || rc=$?
    # Info-ZIP can return 1 for a warning when older Windows-created EveJS
    # archives use backslashes as path separators. Extraction is accepted only
    # after the explicit path-safety gate above; v0.12.9 itself is a flat,
    # forward-slash archive.
    if (( rc > 1 )); then
        return "$rc"
    fi
    return 0
}

resolve_archive_root() {
    local root="$1"

    # Flat archive layout.
    if [[ -f "$root/config/version.json" && -f "$root/package.json" && -d "$root/server" ]]; then
        printf '%s\n' "$root"
        return 0
    fi

    # Older releases used a top-level version directory. Search a shallow
    # bounded depth so those archives and future packaging wrappers remain
    # unambiguous; v0.12.9 is handled by the flat-layout branch above.
    local config_file candidate
    mapfile -t version_files < <(
        find "$root" -mindepth 2 -maxdepth 5 -type f -path '*/config/version.json' -print 2>/dev/null | sort
    )

    local -a candidates=()
    for config_file in "${version_files[@]}"; do
        candidate="$(dirname "$(dirname "$config_file")")"
        if [[ -f "$candidate/package.json" && -d "$candidate/server" && -d "$candidate/tools" ]]; then
            candidates+=("$candidate")
        fi
    done

    # De-duplicate.
    mapfile -t candidates < <(printf '%s\n' "${candidates[@]}" | awk 'NF && !seen[$0]++')

    if ((${#candidates[@]} == 1)); then
        printf '%s\n' "${candidates[0]}"
        return 0
    fi

    return 1
}

inspect_evejs_archive() {
    SOURCE_ZIP="$1"
    [[ -f "$SOURCE_ZIP" ]] || die "EveJS ZIP not found: $SOURCE_ZIP"
    INSPECT_TMP="$(mktemp -d)"
    unzip_evejs_release "$SOURCE_ZIP" "$INSPECT_TMP" || die "Could not safely extract the selected EveJS ZIP."
    SOURCE_ROOT="$(resolve_archive_root "$INSPECT_TMP")" || die "Could not locate an EveJS repository root inside the selected ZIP."

    EVEJS_VERSION="$(python3 - "$SOURCE_ROOT/config/version.json" <<'PY'
import json, sys
c=json.load(open(sys.argv[1]))
print(c.get("evejsVersion") or c.get("version") or "")
PY
)"
    [[ -n "$EVEJS_VERSION" ]] || die "Could not read EveJS version from config/version.json."
    version_supported "$EVEJS_VERSION" || die "Selected archive is EveJS $EVEJS_VERSION; this Setup installs EveJS $INSTALLER_MIN_VERSION or newer."

    BLUE_RECIPE="$SOURCE_ROOT/tools/ClientSETUP/blue_patch_recipe.json"
    [[ -f "$BLUE_RECIPE" ]] || die "This release does not contain tools/ClientSETUP/blue_patch_recipe.json."
    SUPPORTED_BUILD="$(python3 - "$BLUE_RECIPE" <<'PY'
import json,sys
print(json.load(open(sys.argv[1]))["supportedBuild"])
PY
)"
    [[ "$SUPPORTED_BUILD" =~ ^[0-9]+$ ]] || die "Invalid supportedBuild in blue patch recipe."
    if [[ "$SUPPORTED_BUILD" != "$INSTALLER_TESTED_BUILD" ]]; then
        warn "EveJS $EVEJS_VERSION targets EVE client build $SUPPORTED_BUILD; this Setup was tested with build $INSTALLER_TESTED_BUILD. The release's own patch recipes are used."
    fi
}

# ── EVE client resolution and preparation ─────────────────────────────────────
resolve_tq() {
    local selected="$1" c
    for c in "$selected" "$selected/tq" "$selected/EVE/tq" "$selected/SharedCache/tq"; do
        if [[ -f "$c/bin64/exefile.exe" && -f "$c/start.ini" ]]; then
            readlink -f "$c"
            return 0
        fi
    done
    return 1
}

resolve_cache_root() {
    local selected="$1" tq="$2" c
    for c in "$selected" "$(dirname "$tq")" "$(dirname "$(dirname "$tq")")"; do
        if [[ -d "$c/ResFiles" && -f "$c/index_tranquility.txt" ]]; then
            readlink -f "$c"; return 0
        fi
    done
    return 1
}

read_client_build() {
    awk -F= 'tolower($1) ~ /^[[:space:]]*build[[:space:]]*$/ {gsub(/[[:space:]]/, "", $2); print $2; exit}' "$1/start.ini"
}

patch_start_ini() {
    local tq="$1"
    local ini="$tq/start.ini"
    [[ -f "$ini" ]] || die "start.ini not found: $ini"
    [[ -f "$ini.original" ]] || cp -a "$ini" "$ini.original"

    python3 - "$ini" <<'PY'
from pathlib import Path
import re, sys
p=Path(sys.argv[1])
lines=p.read_text(encoding="utf-8",errors="replace").splitlines()
out=[]
seen_crypto=False
seen_server=False
for line in lines:
    if re.match(r"^\s*cryptopack\s*=", line, re.I):
        if not seen_crypto:
            out.append("cryptoPack = Placebo"); seen_crypto=True
        continue
    if re.match(r"^\s*(server|serverip)\s*=", line, re.I):
        if not seen_server:
            out.append("server = 127.0.0.1"); seen_server=True
        continue
    out.append(line)
if not seen_crypto: out.append("cryptoPack = Placebo")
if not seen_server: out.append("server = 127.0.0.1")
p.write_text("\n".join(out)+"\n",encoding="utf-8")
PY

    grep -Eiq '^[[:space:]]*cryptopack[[:space:]]*=[[:space:]]*Placebo[[:space:]]*$' "$ini" \
        || die "start.ini cryptoPack verification failed."
    grep -Eiq '^[[:space:]]*(server|serverip)[[:space:]]*=[[:space:]]*127\.0\.0\.1[[:space:]]*$' "$ini" \
        || die "start.ini local-server verification failed."
}

patch_blue_dll() {
    local tq="$1" recipe="$2"
    python3 - "$tq/bin64/blue.dll" "$recipe" <<'PY'
from pathlib import Path
import hashlib, json, shutil, struct, sys

dll=Path(sys.argv[1])
recipe=json.load(open(sys.argv[2], encoding="utf-8"))
data=bytearray(dll.read_bytes())

def sha(b): return hashlib.sha256(b).hexdigest()

def pe_info(b):
    if len(b) < 0x100 or b[:2] != b"MZ":
        raise SystemExit("ERROR: blue.dll is not a valid MZ/PE image.")
    peoff=struct.unpack_from("<I", b, 0x3c)[0]
    if b[peoff:peoff+4] != b"PE\0\0":
        raise SystemExit("ERROR: blue.dll PE signature is invalid.")
    opt=peoff+4+20
    magic=struct.unpack_from("<H", b, opt)[0]
    if magic == 0x20b:
        dd=opt+112
    elif magic == 0x10b:
        dd=opt+96
    else:
        raise SystemExit("ERROR: unsupported blue.dll PE optional header.")
    checksum=opt+64
    sec=dd+(4*8)
    off,size=struct.unpack_from("<II", b, sec)
    return checksum, sec, off, size

def checksum_pe(b, checksum_off):
    total=0
    n=len(b)
    i=0
    while i<n:
        if checksum_off <= i < checksum_off+4:
            i += 2
            continue
        word=b[i]
        if i+1<n:
            word |= b[i+1]<<8
        total += word
        total=(total & 0xffffffff)+(total>>32)
        i += 2
    total=(total & 0xffff)+(total>>16)
    total=total+(total>>16)
    total=(total & 0xffff)+n
    return total & 0xffffffff

source=recipe["source"]
known=recipe.get("knownPatchedVariants",[])
h=sha(data)

for v in known:
    if len(data)==int(v["size"]) and h.lower()==v["sha256"].lower():
        print(f"blue.dll already patched: {v.get('name','known variant')}")
        raise SystemExit(0)

patches=recipe.get("patches",[])
after_ok=True
for p in patches:
    off=int(p["offset"]); after=bytes.fromhex(p["afterHex"])
    if bytes(data[off:off+len(after)]) != after:
        after_ok=False; break

try:
    _,_,sec_off,sec_size=pe_info(data)
    stripped=(sec_off==0 and sec_size==0)
except Exception:
    stripped=False

if after_ok and stripped:
    print("blue.dll already patched with stripped PE security directory.")
    raise SystemExit(0)

if len(data)!=int(source["size"]) or h.lower()!=source["sha256"].lower():
    raise SystemExit(
        "ERROR: blue.dll does not match the exact supported original or a known patched variant.\n"
        f"size={len(data)} sha256={h}\n"
        "The installer will not apply a relaxed binary patch automatically."
    )

backup=Path(str(dll)+".original")
if not backup.exists():
    shutil.copy2(dll, backup)

for p in patches:
    off=int(p["offset"])
    before=bytes.fromhex(p["beforeHex"])
    after=bytes.fromhex(p["afterHex"])
    current=bytes(data[off:off+len(before)])
    if current==after:
        continue
    if current!=before:
        raise SystemExit(f"ERROR: patch precondition failed at {p.get('offsetHex',hex(off))}")
    data[off:off+len(after)]=after

checksum_off, sec_dir, sec_file, sec_size=pe_info(data)
if sec_file>0 and sec_size>0:
    if sec_file>len(data):
        raise SystemExit("ERROR: PE security directory points outside blue.dll.")
    data=data[:sec_file]

checksum_off, sec_dir, _, _=pe_info(data)
struct.pack_into("<II", data, sec_dir, 0, 0)
struct.pack_into("<I", data, checksum_off, 0)
struct.pack_into("<I", data, checksum_off, checksum_pe(data, checksum_off))

for p in patches:
    off=int(p["offset"]); after=bytes.fromhex(p["afterHex"])
    if bytes(data[off:off+len(after)]) != after:
        raise SystemExit("ERROR: patched blue.dll failed branch-byte verification.")
_,_,so,ss=pe_info(data)
if so!=0 or ss!=0:
    raise SystemExit("ERROR: patched blue.dll still contains a PE security directory.")

dll.write_bytes(data)
print(f"blue.dll patch complete: {dll}")
print(f"backup: {backup}")
print(f"patched sha256: {sha(data)}")
PY
}

verify_resource_cache() {
    python3 - "$1/ResFiles" "$1/index_tranquility.txt" <<'PY'
from pathlib import Path
import sys
res=Path(sys.argv[1]); idx=Path(sys.argv[2])
if not res.is_dir() or not idx.is_file():
    raise SystemExit("ERROR: ResFiles/index_tranquility.txt missing.")
hex_dirs=sum(1 for p in res.iterdir() if p.is_dir() and len(p.name)==2 and all(c in "0123456789abcdefABCDEF" for c in p.name))
if hex_dirs < 240:
    raise SystemExit(f"ERROR: resource cache appears incomplete ({hex_dirs} hexadecimal directories).")
count=0
for p in res.rglob("*"):
    if p.is_file():
        count+=1
        if count>=50000: break
if count<50000:
    raise SystemExit(f"ERROR: resource cache appears incomplete ({count} files sampled).")
print(f"Resource cache sanity check passed: {hex_dirs} hexadecimal directories; >=50,000 files sampled.")
PY
}

repair_client_ca_bundles() {
    local tq="$1" ca="$2"
    python3 - "$tq" "$ca" <<'PY'
from pathlib import Path
import datetime, re, subprocess, sys, tempfile

tq=Path(sys.argv[1])
ca_path=Path(sys.argv[2])
ca=ca_path.read_bytes().strip()
PEM=re.compile(rb"-----BEGIN CERTIFICATE-----\s*.*?-----END CERTIFICATE-----", re.S)

def meta(block):
    with tempfile.NamedTemporaryFile(suffix=".pem") as f:
        f.write(block+b"\n"); f.flush()
        p=subprocess.run(["openssl","x509","-in",f.name,"-noout","-subject","-issuer","-fingerprint","-sha256"],
                         capture_output=True,text=True)
        if p.returncode: return None
        d={"subject":"","issuer":"","fp":""}
        for line in p.stdout.splitlines():
            low=line.lower()
            if low.startswith("subject="): d["subject"]=line.split("=",1)[1].strip()
            elif low.startswith("issuer="): d["issuer"]=line.split("=",1)[1].strip()
            elif "fingerprint=" in low: d["fp"]=line.split("=",1)[1].replace(":","").strip().upper()
        return d

cam=meta(ca)
if not cam: raise SystemExit("ERROR: could not parse current EveJS CA.")
cafp=cam["fp"]

fixed=[
    tq/"bin64"/"cacert.pem",
    tq/"bin64"/"packages"/"certifi"/"cacert.pem",
    tq/"bin"/"cacert.pem",
    tq/"bin"/"packages"/"certifi"/"cacert.pem",
]
bundles={p.resolve() for p in fixed if p.is_file()}
bundles.update(p.resolve() for p in tq.rglob("cacert.pem") if p.is_file())
bundles=sorted(bundles)
if not bundles:
    raise SystemExit(f"ERROR: no client cacert.pem bundles found under {tq}")

stamp=datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
for bundle in bundles:
    original=bundle.read_bytes()
    pieces=[]; cursor=0; have=False
    for m in PEM.finditer(original):
        pieces.append(original[cursor:m.start()])
        block=m.group(0).strip()
        cm=meta(block)
        keep=True
        if cm:
            subject=cm["subject"].lower(); issuer=cm["issuer"].lower(); fp=cm["fp"]
            local=("evejs local" in subject or "evejs local" in issuer
                   or "eve.js public gateway tls" in subject
                   or "eve.js public gateway tls" in issuer)
            if fp==cafp:
                if have: keep=False
                else: have=True
            elif local:
                keep=False
        if keep: pieces.append(block)
        cursor=m.end()
    pieces.append(original[cursor:])
    updated=b"".join(pieces).rstrip()+b"\n"
    if not have:
        updated += b"\n"+ca+b"\n"
    if updated != original:
        backup=bundle.with_name(bundle.name+f".pre-evejs-linux-{stamp}")
        backup.write_bytes(original)
        bundle.write_bytes(updated)

    current=0; stale=0
    for m in PEM.finditer(bundle.read_bytes()):
        cm=meta(m.group(0).strip())
        if not cm: continue
        if cm["fp"]==cafp:
            current+=1; continue
        subject=cm["subject"].lower(); issuer=cm["issuer"].lower()
        if ("evejs local" in subject or "evejs local" in issuer
            or "eve.js public gateway tls" in subject
            or "eve.js public gateway tls" in issuer):
            stale+=1
    if current != 1 or stale:
        raise SystemExit(f"ERROR: certificate bundle reconciliation failed: {bundle} current={current} stale={stale}")

print(f"Client certificate bundles reconciled: {len(bundles)} bundle(s).")
PY
}

verify_leaf_against_ca() {
    local label="$1" leaf="$2" ca="$3" tmp
    tmp="$(mktemp)"
    python3 - "$leaf" "$tmp" <<'PY'
from pathlib import Path
import re,sys
raw=Path(sys.argv[1]).read_text(errors="replace")
m=re.search(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----",raw,re.S)
if not m: raise SystemExit("no certificate found")
Path(sys.argv[2]).write_text(m.group(0)+"\n")
PY
    openssl verify -CAfile "$ca" "$tmp" >/dev/null || {
        rm -f "$tmp"; die "$label certificate does not validate against the current EveJS CA."
    }
    rm -f "$tmp"
}


# ── Interactive selection helpers ─────────────────────────────────────────────
# In interactive mode, invalid selections never terminate the installer.
# The user is told what was wrong and the relevant chooser is reopened.
# Explicit CLI arguments remain strict/non-interactive and fail immediately.

choose_valid_evejs_zip() {
    local selected=""
    while true; do
        selected="$(ui_file "Select the EveJS release ZIP" "$SCRIPT_DIR")" || return 1
        [[ -n "$selected" ]] || continue
        if [[ -f "$selected" ]]; then
            selected="$(unwrap_release_zip "$selected")" || {
                ui_warn "Release package problem" "$selected"
                continue
            }
        fi

        if [[ ! -f "$selected" ]]; then
            ui_warn "Invalid EveJS file" \
"The selected path is not a file:

$selected

Please select an EveJS release ZIP."
            continue
        fi

        # inspect_evejs_archive exits via die() on invalid archives, so probe
        # the structure/version in a subshell-like temporary inspection here
        # and only commit to the normal inspection once it passes.
        local probe_tmp probe_root probe_version
        probe_tmp="$(mktemp -d)"
        if ! unzip_evejs_release "$selected" "$probe_tmp" >/dev/null 2>&1; then
            rm -rf "$probe_tmp"
            ui_warn "Invalid EveJS ZIP" \
"The selected file could not be opened as a ZIP archive:

$selected

Please select an EveJS release ZIP."
            continue
        fi

        probe_root="$(resolve_archive_root "$probe_tmp" 2>/dev/null || true)"
        if [[ -z "$probe_root" || ! -f "$probe_root/config/version.json" ]]; then
            rm -rf "$probe_tmp"
            ui_warn "Wrong ZIP selected" \
"The selected ZIP does not contain a recognizable EveJS repository.

Please select an EveJS release ZIP."
            continue
        fi

        probe_version="$(python3 - "$probe_root/config/version.json" <<'PY'
import json, sys
try:
    c=json.load(open(sys.argv[1]))
    print(c.get("evejsVersion") or c.get("version") or "")
except Exception:
    print("")
PY
)"
        rm -rf "$probe_tmp"

        if ! version_supported "$probe_version"; then
            ui_warn "Wrong EveJS version" \
"The selected ZIP reports EveJS version:

${probe_version:-unknown}

This Setup installs EveJS $INSTALLER_MIN_VERSION or newer.

Please select the correct release ZIP."
            continue
        fi

        printf '%s\n' "$(readlink -f "$selected")"
        return 0
    done
}

choose_valid_client() {
    local selected tq cache build
    while true; do
        selected="$(ui_dir "Select the copied EVE client or its tq directory" "$HOME")" || return 1
        [[ -n "$selected" ]] || continue
        selected="$(readlink -f "$selected" 2>/dev/null || true)"

        if [[ -z "$selected" || ! -d "$selected" ]]; then
            ui_warn "Invalid EVE client location" \
"The selected path is not an existing directory.

Please select either:
• the copied EVE client root, or
• its tq directory."
            continue
        fi

        tq="$(resolve_tq "$selected" 2>/dev/null || true)"
        if [[ -z "$tq" ]]; then
            ui_warn "EVE client not found" \
"The selected directory does not contain a usable EVE TQ client.

The installer could not find:
  bin64/exefile.exe
  start.ini

Please select the copied EVE client root or its tq directory."
            continue
        fi

        cache="$(resolve_cache_root "$selected" "$tq" 2>/dev/null || true)"
        if [[ -z "$cache" ]]; then
            ui_warn "EVE resource cache not found" \
"The selected EVE client was found, but its required shared resource cache was not.

The installer needs:
  ResFiles/
  index_tranquility.txt

Please select the copied EVE client/shared-cache root or its tq directory."
            continue
        fi

        build="$(read_client_build "$tq")"
        if [[ "$build" != "$SUPPORTED_BUILD" ]]; then
            ui_warn "Wrong EVE client build" \
"The selected EVE client is build:

${build:-unknown}

This EveJS release requires build:

$SUPPORTED_BUILD

Please select the correct copied EVE client."
            continue
        fi

        if ! verify_resource_cache "$cache" >/dev/null 2>&1; then
            ui_warn "Incomplete EVE resource cache" \
"The selected client appears to have an incomplete ResFiles cache.

Please select a complete copied EVE shared-cache/client."
            continue
        fi

        CLIENT_SELECTED="$selected"
        TQ_PATH="$tq"
        CACHE_ROOT="$cache"
        return 0
    done
}

choose_existing_empty_destination() {
    local selected
    while true; do
        selected="$(ui_dir "Select an existing EMPTY folder for EveJS" "$HOME")" || return 1
        [[ -n "$selected" ]] || continue
        selected="$(readlink -f "$selected" 2>/dev/null || true)"

        if [[ -z "$selected" || ! -d "$selected" ]]; then
            ui_warn "Destination must already exist" \
"The installer will not create the EveJS destination folder.

Please create the folder yourself in the file chooser or file manager, then select that existing folder."
            continue
        fi

        if [[ -n "$(find "$selected" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]]; then
            if [[ -d "$selected/_local/runtime-performance" ]] && \
               [[ -z "$(find "$selected" -mindepth 1 -maxdepth 1 ! -name '_local' -print -quit 2>/dev/null)" ]] && \
               [[ -z "$(find "$selected/_local" -mindepth 1 -maxdepth 1 ! -name 'runtime-performance' -print -quit 2>/dev/null)" ]]; then
                ui_warn "Destination contains stale EveJS runtime telemetry" \
"The selected folder contains only:

_local/runtime-performance/

This is not something the installer creates before installation. It strongly suggests an older EveJS process is/was still writing telemetry to this path and recreated the folder after it had been removed.

Run evejs-stale-processes.sh, remove the leftover folder after the process is stopped, then select the empty folder again.

The installer will not delete this data automatically."
            else
                ui_warn "Destination is not empty" \
"The selected EveJS installation folder already contains files or directories:

$selected

Please select an existing EMPTY folder.

The installer will not create, rename, delete, or replace the destination folder."
            fi
            continue
        fi

        printf '%s\n' "$selected"
        return 0
    done
}



preflight_existing_evejs_processes() {
    local ports_re=":(${CDN_PORT}|443|5222|26000|26001|26002|26003|26400|40110|40111)([[:space:]]|$)"
    local listeners
    listeners="$(ss -H -ltnp 2>/dev/null | grep -E "$ports_re" || true)"
    [[ -n "$listeners" ]] || return 0

    if ui_yesno "Existing EveJS-related listeners detected" \
"One or more ports used by EveJS are already listening before installation begins:

$listeners

A previous EveJS session may still be running. A stale session can recreate a deleted old EveJS folder by continuing to write runtime telemetry, and it can block services in the new installation.

Run the bundled safe stale-process cleanup tool now?

The cleanup tool will refuse to kill a port owner it cannot identify as EveJS."; then
        if ! "$STALE_CLEANUP_SOURCE"; then
            ui_warn "Some listeners remain" \
"The cleanup tool could not safely clear every listener.

You may continue installing, but the new EveJS launcher can fail later and an old EveJS process may recreate its previous runtime directory.

Review the terminal output before proceeding."
        fi
    else
        ui_warn "Existing services left running" \
"The installer will continue without stopping them.

Be aware that a stale EveJS process can recreate its old folder and can occupy ImageEdge, chat, gateway, game, Redshift, or market ports."
    fi
}


# 0 when the folder is a Living Universe install (made by lu-update, or an older direct deploy).
is_lu_install() {
    [[ -f "$1/_local/lu-install/install.json" || -f "$1/_local/living-universe-direct-deploy/install.json" ]]
}

die_if_lu_install() {
    local repo="$1" what="$2"
    is_lu_install "$repo" || return 0
    die "$repo is a Living Universe install. $what for Living Universe uses LU's own tool:\n  node tools/lu-update.js <backup|restore|list|undo-update|status> --install \"$repo\"\n(use Node 26). Nothing was changed."
}

install_runtime_compatibility_files() {
    local repo="$1"
    local tools="$repo/.evejs-linux-tools"
    mkdir -p "$tools/compatibility"
    rm -rf "$tools/integrated-lu"
    rm -f "$tools/evejs-linux-integrated-lu.py"
    cp -a "$COMPAT_SOURCE" "$tools/evejs-linux-lu-compat.py"
    cp -a "$CLIENT_PREFLIGHT_SOURCE" "$tools/evejs-linux-client-preflight.py"
    cp -a "$UPDATER_SOURCE" "$tools/evejs-linux-update.py"
    cp -a "$STATIC_DATA_SOURCE" "$tools/evejs-linux-static-data.py"
    cp -a "$WINPY_RUNNER_SOURCE" "$tools/winpy-runner.py"
    cp -a "$COMPAT_DATA_SOURCE"/. "$tools/compatibility/"
    chmod +x "$tools/evejs-linux-static-data.py" "$tools/evejs-linux-lu-compat.py" "$tools/evejs-linux-client-preflight.py" "$tools/evejs-linux-update.py"
    mkdir -p "$repo/tools"
    cp -a "$UPDATER_WRAPPER_SOURCE" "$repo/tools/update-evejs-linux.sh"
    chmod +x "$repo/tools/update-evejs-linux.sh"
    if is_lu_install "$repo"; then
        [[ -f "$LU_LAUNCHER_SOURCE" && -f "$LU_RELEASE_SOURCE" ]] || die "The Living Universe launcher files are missing beside the installer."
        cp -a "$LU_RELEASE_SOURCE" "$tools/evejs-linux-lu-release.py"
        cp -a "$LU_SANDBOX_PY" "$LU_SANDBOX_JS" "$tools/"
        chmod +x "$tools/evejs-linux-lu-release.py"
        cp -a "$LU_LAUNCHER_SOURCE" "$repo/evejs-linux-launcher.sh"
    else
        cp -a "$LAUNCHER_SOURCE" "$repo/evejs-linux-launcher.sh"
    fi
    cp -a "$STALE_CLEANUP_SOURCE" "$repo/evejs-stale-process-cleanup.sh"
    chmod +x "$repo/evejs-linux-launcher.sh" "$repo/evejs-stale-process-cleanup.sh"
}

# Rewrites KEY=VALUE lines of <repo>/.evejs-linux.conf atomically; other lines stay.
set_launcher_config() {
    local config="$1/.evejs-linux.conf"; shift
    [[ -f "$config" ]] || die "Missing Linux launcher configuration: $config"
    python3 - "$config" "$@" <<'PY'
from pathlib import Path
import shlex, sys, tempfile, os
path = Path(sys.argv[1])
pairs = [arg.split("=", 1) for arg in sys.argv[2:]]
keys = tuple(key + "=" for key, _ in pairs)
lines = [line for line in path.read_text(encoding="utf-8").splitlines() if not line.startswith(keys)]
lines.extend(f"{key}={shlex.quote(value)}" for key, value in pairs)
mode = path.stat().st_mode
with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=path.parent, prefix=f".{path.name}.", delete=False) as stream:
    temporary = Path(stream.name)
    stream.write("\n".join(lines) + "\n")
    stream.flush()
    os.fsync(stream.fileno())
temporary.chmod(mode)
os.replace(temporary, path)
PY
}

write_platform_config() {
    set_launcher_config "$1" "EVEJS_PLATFORM_MODE=$PLATFORM_MODE" "EVEJS_CDN_PORT=$CDN_PORT"
}

# ── Shared Proton prefix ──────────────────────────────────────────────────────
# Every EveJS installation used to get its own prefix, so EVE graphics and UI settings
# (stored inside the prefix) had to be redone after each install. Setup v1.17 offers to
# reuse an existing EveJS prefix instead and remembers the choice in SHARED_PREFIX_MARKER.
PREFIX_ROOT="$HOME/.local/share/evejs-linux/prefixes"
SHARED_PREFIX_MARKER="$HOME/.local/share/evejs-linux/shared-prefix"

# Prefix version ("11.0-100") a Proton build creates; empty when unknown.
proton_prefix_version() {
    sed -n 's/^CURRENT_PREFIX_VERSION="\([^"]*\)".*/\1/p' "$1" 2>/dev/null | head -n1
}

# Writes reusable EveJS prefixes to $1 as TSV, best first:
#   path, name, last EVE use, EVE settings files, prefix version, pinned (1/0)
# A prefix qualifies when it has the shape of a prefix the EveJS launcher initialized
# (Proton version file, registry, drive_c, Z: drive) and holds EVE client settings.
# Prefixes made by a newer Proton than $2 are left out: Proton deletes a prefix it
# considers newer than itself. Extra candidate paths may follow (e.g. --prefix PATH).
list_reusable_prefixes() {
    local out="$1" proton_version="$2"; shift 2
    python3 - "$out" "$PREFIX_ROOT" "$SHARED_PREFIX_MARKER" "$proton_version" "$@" <<'PY'
import os, re, sys, time
from pathlib import Path

out, root, marker, proton_version = sys.argv[1:5]
extra = sys.argv[5:]

def version_key(text):
    # Same best-effort parse as the Proton scan: (major, minor, build). "11.0-100" -> (11, 0, 100),
    # "UMU-Proton-10.0-4" -> (10, 0, 4), "GE-Proton11-11" -> (11, 0, 11).
    text = text or ""
    match = re.search(r"(\d+)\.(\d+)(?:[-._](\d+))?", text)
    if match:
        return (int(match[1]), int(match[2]), int(match[3] or 0))
    match = re.search(r"proton\D{0,3}(\d+)[-._](\d+)", text, re.I)
    if match:
        return (int(match[1]), 0, int(match[2]))
    match = re.search(r"proton\D{0,3}(\d+)", text, re.I)
    return (int(match[1]), 0, 0) if match else None

pinned = ""
try:
    if os.path.isfile(marker):
        pinned = os.path.realpath(Path(marker).read_text(encoding="utf-8").strip())
except OSError:
    pinned = ""

candidates = []
if os.path.isdir(root):
    candidates += [os.path.join(root, name) for name in sorted(os.listdir(root))]
candidates += [path for path in [pinned, *extra] if path]

current = version_key(proton_version)
if proton_version and not re.match(r"^\d+\.\d+-", proton_version) and current is not None:
    print(f"    Proton prefix version {proton_version!r} is not a plain Valve version; "
          f"comparing it as {'.'.join(map(str, current[:2]))}.", file=sys.stderr)
rows, seen = [], set()
for candidate in candidates:
    if os.path.islink(candidate) or not os.path.isdir(candidate):
        continue
    path = os.path.realpath(candidate)
    if path in seen or "\t" in path or "\n" in path:
        continue
    seen.add(path)
    try:
        if os.stat(path).st_uid != os.getuid() or not os.access(path, os.W_OK):
            continue
        pfx = os.path.join(path, "pfx")
        if not all(os.path.exists(os.path.join(*parts)) for parts in (
                (path, "version"), (pfx, "system.reg"), (pfx, "user.reg"),
                (pfx, "drive_c", "windows"))):
            continue
        if not os.path.islink(os.path.join(pfx, "dosdevices", "z:")):
            continue
        eve = os.path.join(pfx, "drive_c", "users", "steamuser", "AppData", "Local", "CCP", "EVE")
        settings, newest = 0, 0.0
        if os.path.isdir(eve):
            for folder, _, files in os.walk(eve):
                in_settings = any(part.startswith("settings") for part in folder[len(eve):].split("/"))
                for name in files:
                    newest = max(newest, os.lstat(os.path.join(folder, name)).st_mtime)
                    settings += in_settings
        if settings == 0:
            continue
        version = Path(path, "version").read_text(encoding="utf-8").strip()
    except OSError:
        continue
    made_by = version_key(version)
    # Only major.minor decides: Proton rebuilds a prefix whose format generation is newer than
    # its own, while the build tag after the dash just names the release that wrote it.
    if current is None or made_by is None or made_by[:2] > current[:2]:
        print(f"    Skipping prefix {path}: made by Proton {version or 'unknown'}, "
              f"the selected Proton is {proton_version or 'unknown'}.", file=sys.stderr)
        continue
    rows.append((path == pinned, newest, path, version, settings))

rows.sort(key=lambda row: (row[0], row[1]), reverse=True)
with open(out, "w", encoding="utf-8") as stream:
    for is_pinned, newest, path, version, settings in rows:
        when = time.strftime("%Y-%m-%d %H:%M", time.localtime(newest))
        stream.write(f"{path}\t{os.path.basename(path)}\t{when}\t{settings}\t{version}\t{int(is_pinned)}\n")
PY
}

# "0.12.9-97ff901ca799" -> "0.12.9-97ff901ca799 (EveJS 0.12.9, shared)".
prefix_label() {
    local name="$1" pinned="$2" notes=""
    [[ "$name" =~ ^(.+)-[0-9a-f]{12}$ ]] && notes="EveJS ${BASH_REMATCH[1]}"
    (( pinned )) && notes="${notes:+$notes, }shared"
    printf '%s%s\n' "$name" "${notes:+ ($notes)}"
}

# Prints the chosen prefix path, or "new". $1 = TSV from list_reusable_prefixes.
ui_choose_prefix() {
    local records="$1" path name when settings version pinned label
    local intro="Your EVE graphics and UI settings live inside the Proton prefix. Reusing an existing EveJS prefix keeps them, including prefixes made for earlier EveJS versions; a new prefix starts from EVE defaults."
    case "$UI" in
        zenity)
            local rows=() first=TRUE
            while IFS=$'\t' read -r path name when settings version pinned; do
                label="$(prefix_label "$name" "$pinned")"
                rows+=("$first" "$label" "$when" "$settings" "$version" "$path"); first=FALSE
            done < "$records"
            zenity --list --radiolist \
                --title="Choose the Proton prefix" --width=1100 --height=520 \
                --text="$intro" \
                --column="Use" --column="Prefix" --column="Last EVE use" --column="Settings files" \
                --column="Proton" --column="Path" \
                "${rows[@]}" FALSE "New prefix" "-" "-" "-" "new" --print-column=6
            ;;
        kdialog)
            local args=()
            while IFS=$'\t' read -r path name when settings version pinned; do
                label="$(prefix_label "$name" "$pinned")"
                args+=("$path" "$label — last EVE use $when — $settings settings files")
            done < "$records"
            kdialog --title "Choose the Proton prefix" --menu "$intro" "${args[@]}" new "Create a new prefix (EVE defaults)"
            ;;
        *)
            local idx=0 pick
            local -a paths=()
            printf '\n%s\n\nReusable EveJS Proton prefixes (best first):\n' "$intro" >&2
            while IFS=$'\t' read -r path name when settings version pinned; do
                idx=$((idx+1)); paths[$idx]="$path"
                label="$(prefix_label "$name" "$pinned")"
                printf '  [%d] %s — last EVE use %s, %s settings files, Proton %s\n' \
                    "$idx" "$label" "$when" "$settings" "$version" >&2
            done < "$records"
            printf '  [%d] Create a new prefix (EVE defaults)\n' "$((idx+1))" >&2
            read -r -p "Choose [1-$((idx+1)), default 1]: " pick
            pick="${pick:-1}"
            if [[ "$pick" == "$((idx+1))" ]]; then
                printf 'new\n'
            elif [[ "$pick" =~ ^[0-9]+$ && -n "${paths[$pick]:-}" ]]; then
                printf '%s\n' "${paths[$pick]}"
            else
                return 1
            fi
            ;;
    esac
}

# Chooses the prefix for a Proton binary: --prefix reuse|new|PATH, otherwise asks when a
# reusable prefix exists. Prints the chosen path, or "new".
choose_proton_prefix() {
    local proton_bin="$1" request="${ARG_PREFIX:-}" records version chosen=""
    version="$(proton_prefix_version "$proton_bin")"
    records="$(mktemp)"
    case "$request" in
        ''|reuse|new) list_reusable_prefixes "$records" "$version" ;;
        *) list_reusable_prefixes "$records" "$version" "$request" ;;
    esac
    case "$request" in
        new) chosen="new" ;;
        reuse) chosen="$(awk -F'\t' 'NR==1 {print $1}' "$records")"; chosen="${chosen:-new}" ;;
        '')
            if [[ -s "$records" ]]; then
                chosen="$(ui_choose_prefix "$records")" || chosen=""
            else
                chosen="new"
            fi
            ;;
        *)
            chosen="$(readlink -f "$request" 2>/dev/null || true)"
            awk -F'\t' -v p="$chosen" '$1==p {found=1} END {exit !found}' "$records" || chosen="invalid"
            ;;
    esac
    rm -f "$records"
    [[ "$chosen" != "invalid" ]] || die "--prefix $request is not a reusable EveJS Proton prefix for this Proton (prefix version ${version:-unknown})."
    [[ -n "$chosen" ]] || return 1
    printf '%s\n' "$chosen"
}

# Remembers the prefix later installations should offer first.
remember_shared_prefix() {
    mkdir -p "$(dirname "$SHARED_PREFIX_MARKER")"
    printf '%s\n' "$1" > "$SHARED_PREFIX_MARKER.tmp" && mv -f "$SHARED_PREFIX_MARKER.tmp" "$SHARED_PREFIX_MARKER"
}

# Points an existing installation's launcher at a reusable prefix. The old prefix stays
# on disk untouched.
switch_existing_prefix() {
    local repo current proton_bin chosen
    repo="$(choose_existing_repo)" || return 1
    current="$(bash -c 'source "$1" >/dev/null 2>&1 || exit 1; printf "%s" "${PROTON_PREFIX:-}"' _ "$repo/.evejs-linux.conf" 2>/dev/null || true)"
    proton_bin="$(bash -c 'source "$1" >/dev/null 2>&1 || exit 1; printf "%s" "${PROTON_BIN:-}"' _ "$repo/.evejs-linux.conf" 2>/dev/null || true)"
    [[ -f "$proton_bin" ]] || die "The Proton this installation uses is missing: ${proton_bin:-not configured}. Nothing was changed."
    if ss -H -ltn 2>/dev/null | awk '{print $4}' | grep -Eq ":(${CDN_PORT}|443|5222|26000|26001|26002|26003|26400|40110|40111)$"; then
        die "EveJS is running. Stop the EVE client, Game server and Market server first. Nothing was changed."
    fi
    chosen="$(choose_proton_prefix "$proton_bin")" || return 1
    if [[ "$chosen" == "new" ]]; then
        ui_info "Prefix unchanged" "No other prefix was chosen. $repo keeps\n$current"
        exit 0
    fi
    if [[ "$(readlink -f "$current" 2>/dev/null || true)" == "$chosen" ]]; then
        remember_shared_prefix "$chosen"
        ui_info "Already shared" "$repo already uses\n$chosen\n\nNew installations will now offer it first."
        exit 0
    fi
    ui_yesno "Use this Proton prefix?" "Point the launcher of\n$repo\nat\n$chosen ?\n\nThe EVE client will use that prefix's graphics and UI settings. The current prefix stays on disk:\n${current:-none}" || exit 0
    set_launcher_config "$repo" "PROTON_PREFIX=$chosen"
    if [[ -f "$repo/INSTALL-LINUX-SUMMARY.txt" ]]; then
        sed -i "s|^Proton prefix: .*|Proton prefix:     $chosen|" "$repo/INSTALL-LINUX-SUMMARY.txt" || true
    fi
    remember_shared_prefix "$chosen"
    ui_info "Shared prefix set" "$repo now uses\n$chosen\n\nThe old prefix was kept:\n${current:-none}\nDelete it yourself once you no longer need it."
    exit 0
}

# major.minor of a Proton prefix version, for comparing across build families:
# "11.0-100" -> 11.0, "UMU-Proton-10.0-4" -> 10.0, "GE-Proton11-11" -> 11.0, "" if unknown.
# The build tag after the dash names the release that wrote it, not the prefix generation.
proton_version_number() {
    local text="$1"
    if [[ "$text" =~ ([0-9]+)\.([0-9]+) ]]; then
        printf '%s.%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
    elif [[ "$text" =~ [Pp]roton[^0-9]{0,3}([0-9]+) ]]; then
        printf '%s.0\n' "${BASH_REMATCH[1]}"
    else
        printf '\n'
    fi
}

# Points an existing installation's launcher at a different Proton build. The old Proton stays
# installed and untouched; only PROTON_DIR/PROTON_BIN/STEAM_ROOT in .evejs-linux.conf change,
# so the next launcher run starts the EVE client with the new build.
switch_existing_proton() {
    local repo current_bin current_dir prefix chosen note=""
    repo="$(choose_existing_repo)" || return 1
    current_dir="$(bash -c 'source "$1" >/dev/null 2>&1 || exit 1; printf "%s" "${PROTON_DIR:-}"' _ "$repo/.evejs-linux.conf" 2>/dev/null || true)"
    current_bin="$(bash -c 'source "$1" >/dev/null 2>&1 || exit 1; printf "%s" "${PROTON_BIN:-}"' _ "$repo/.evejs-linux.conf" 2>/dev/null || true)"
    prefix="$(bash -c 'source "$1" >/dev/null 2>&1 || exit 1; printf "%s" "${PROTON_PREFIX:-}"' _ "$repo/.evejs-linux.conf" 2>/dev/null || true)"
    [[ -f "$current_bin" ]] || die "The Proton this installation uses is missing: ${current_bin:-not configured}. Nothing was changed."
    if ss -H -ltn 2>/dev/null | awk '{print $4}' | grep -Eq ":(${CDN_PORT}|443|5222|26000|26001|26002|26003|26400|40110|40111)$"; then
        die "EveJS is running. Stop the EVE client, Game server and Market server first. Nothing was changed."
    fi

    local records
    records="$(mktemp)"
    scan_steam_protons "$records"
    [[ -s "$records" ]] || { rm -f "$records"; die "No Steam Proton installation was found.\n\nOpen Steam → Settings → Compatibility and install a numbered Proton release."; }
    chosen=""
    select_proton "$records" || { rm -f "$records"; return 1; }
    chosen="$PROTON_CHOICE"
    local chosen_origin chosen_prefix_version
    chosen_origin="$(proton_origin "$records" "$chosen")"
    resolve_proton "$chosen" "$records"
    chosen_prefix_version="$(proton_prefix_version "$PROTON_BIN")"
    rm -f "$records"

    if [[ "$(readlink -f "$current_bin" 2>/dev/null || true)" == "$PROTON_BIN" ]]; then
        ui_info "Proton unchanged" "$repo already uses\n$(basename "$PROTON_DIR")\n$PROTON_DIR"
        exit 0
    fi

    # Reusing the prefix is fine, but an older Proton opening a prefix a newer one used
    # rebuilds Proton's own files in it (EVE settings stay) — say so before asking.
    local made_by made_num wants_num
    made_by="$(cat "$prefix/version" 2>/dev/null || true)"
    made_num="$(proton_version_number "$made_by")"
    wants_num="$(proton_version_number "$chosen_prefix_version")"
    if [[ -n "$made_num" && -n "$wants_num" && "$made_num" != "$wants_num" ]] \
        && [[ "$(printf '%s\n%s\n' "$made_num" "$wants_num" | sort -V | tail -n1)" == "$made_num" ]]; then
        note="The prefix $prefix was last used by a newer Proton ($made_by) than the build you picked (${chosen_prefix_version:-unknown}). Proton will rebuild its own files in it; EVE settings stay."
    fi

    ui_yesno "Change Proton?" "Run the EVE client of\n$repo\nwith a different Proton build?\n\nNow:  $(basename "$current_dir")\n$current_dir\n\nNew:  $(basename "$PROTON_DIR") — $chosen_origin (prefix ${chosen_prefix_version:-unknown})\n$PROTON_DIR\n\nThe prefix stays:\n${prefix:-none}\n${note:+$note\n\n}The previous Proton stays installed; only this installation's launcher configuration changes.\nStart the launcher again afterwards for the change to take effect." || exit 0
    set_launcher_config "$repo" "PROTON_DIR=$PROTON_DIR" "PROTON_BIN=$PROTON_BIN" "STEAM_ROOT=$STEAM_ROOT"
    if [[ -f "$repo/INSTALL-LINUX-SUMMARY.txt" ]]; then
        # The summary lists the build under a "Steam Proton:" heading (name on the next line).
        sed -i "/^Steam Proton:\$/{n;s|.*|$(basename "$PROTON_DIR")|}" "$repo/INSTALL-LINUX-SUMMARY.txt" || true
    fi
    ui_info "Proton changed" "$repo now runs the EVE client with\n$(basename "$PROTON_DIR")\n$PROTON_DIR\n\nStart the launcher again for the change to take effect.\nThe previous Proton is still installed:\n$current_dir"
    exit 0
}

choose_existing_repo() {
    local chosen configured
    while true; do
        if [[ -n "$ARG_EXISTING" ]]; then
            chosen="$(readlink -f "$ARG_EXISTING" 2>/dev/null || true)"
            ARG_EXISTING=""
        else
            chosen="$(ui_dir "Select the existing EveJS installation" "$HOME")" || {
                ui_warn "No installation selected" "No folder was entered, so no installation was chosen.\n\nNothing was changed."
                return 1
            }
        fi
        [[ -d "$chosen" && -f "$chosen/config/version.json" && -f "$chosen/server/index.js" ]] || {
            ui_warn "Not an EveJS installation" "The selected folder is not a recognizable EveJS installation.\n\n$chosen"
            continue
        }
        [[ -f "$chosen/.evejs-linux.conf" ]] || {
            ui_warn "Universal Linux setup not detected" "Missing $chosen/.evejs-linux.conf\n\nUse this Installer for the initial Linux setup first."
            continue
        }
        configured="$(bash -c 'source "$1" >/dev/null 2>&1 || exit 1; printf "%s" "${EVEJS_REPO:-}"' _ "$chosen/.evejs-linux.conf" 2>/dev/null || true)"
        [[ -n "$configured" && "$(readlink -f "$configured" 2>/dev/null || true)" == "$chosen" ]] || {
            ui_warn "Launcher configuration mismatch" "The selected folder's .evejs-linux.conf points at a different EveJS path.\n\nNothing was changed."
            continue
        }
        printf '%s\n' "$chosen"
        return 0
    done
}

# Runs the updater engine from this Setup package (so its newest compatibility data and
# SteamOS bundle are used) against an existing installation.
run_updater() {
    local repo="$1"; shift
    EVEJS_SETUP_PORTABLE_MANIFEST="$PORTABLE_PAYLOAD_MANIFEST" \
        python3 "$UPDATER_SOURCE" --repo "$repo" "$@"
}

choose_backup_name() {
    local repo="$1" listing
    listing="$(run_updater "$repo" list 2>/dev/null | sed -n 's/^ *\(pre-[^ ]*\).*/\1/p' | tac)"
    [[ -n "$listing" ]] || { ui_warn "No backups" "There are no update or reseed backups in\n$repo/_backup"; return 1; }
    case "$UI" in
        zenity) zenity --list --title="Choose a backup to restore" --width=760 --height=420 \
                    --text="Newest first. Restoring keeps a copy of the current state, so it can be undone." \
                    --column="Backup" $listing ;;
        kdialog) local -a kargs=(); local b
                 while read -r b; do kargs+=("$b" "$b"); done <<<"$listing"
                 kdialog --title "Choose a backup to restore" --menu "Newest first:" "${kargs[@]}" ;;
        *) local i=0 pick b; local -a names=()
           while read -r b; do names+=("$b"); i=$((i+1)); printf '  [%d] %s\n' "$i" "$b" >&2; done <<<"$listing"
           read -r -p "Choose a backup [1-$i, default 1]: " pick
           pick="${pick:-1}"; [[ "$pick" =~ ^[0-9]+$ ]] && (( pick >= 1 && pick <= i )) || return 1
           printf '%s\n' "${names[$((pick-1))]}" ;;
    esac
}

prepare_existing_runtime_compatibility() {
    local repo version detection
    repo="$(choose_existing_repo)" || return 1
    if ss -H -ltn 2>/dev/null | awk '{print $4}' | grep -Eq ":(${CDN_PORT}|443|5222|26000|26001|26002|26003|26400|40110|40111)$"; then
        die "EveJS/Market listeners are active. Stop the EVE client, Game server and Market server before preparing runtime compatibility. No files were changed."
    fi
    install_runtime_compatibility_files "$repo"
    write_platform_config "$repo"
    detection="$(python3 "$repo/.evejs-linux-tools/evejs-linux-lu-compat.py" detect --repo "$repo" 2>&1)" || die "$detection\n\nThis Setup refuses X-Patch, older-loader Living Universe and unknown/partial source states."
    stage "Preparing source-matched stock Market runtime"
    if is_steamos_portable; then
        install_steamos_portable_payload "$repo" \
            || die "SteamOS portable runtime installation or verification failed."
        python3 "$repo/.evejs-linux-tools/evejs-linux-lu-compat.py" prepare \
            --repo "$repo" \
            --candidate-binary "$repo/externalservices/market-server/target/release/market-server" \
            || die "Runtime compatibility preparation failed."
    else
        python3 "$repo/.evejs-linux-tools/evejs-linux-lu-compat.py" prepare --repo "$repo" --cargo "$CARGO_BIN" \
            || die "Runtime compatibility preparation failed."
    fi
    python3 "$repo/.evejs-linux-tools/evejs-linux-lu-compat.py" verify-runtime --repo "$repo" \
        || die "Stock runtime verification failed."
    ui_info "Stock runtime compatibility ready" "The EveJS installation is ready for the v1.24 Launcher.\nLauncher, client pre-check and tools/update-evejs-linux.sh were refreshed.\n\n$repo\n\n$detection"
    exit 0
}



# ── Living Universe (LU) ──────────────────────────────────────────────────────
# LU is installed and updated by the release's own tools/lu-update.js; this Setup fetches and
# verifies the release package, runs that tool, and does the Linux-side steps around it.

# Sets SOURCE_ROOT (unpacked release), LU_RELEASE, LU_TAG for the requested or latest release.
lu_fetch_release() {
    [[ -f "$LU_RELEASE_SOURCE" ]] || die "The LU release helper is missing beside the installer: $LU_RELEASE_SOURCE"
    local tag="$ARG_LU_TAG" info
    local -a fetch_args=()
    if [[ -n "$ARG_LU_PACKAGE" ]]; then
        [[ -f "$ARG_LU_PACKAGE" ]] || die "LU package not found: $ARG_LU_PACKAGE"
        [[ -n "$ARG_LU_SHA256" ]] || die "--lu-package needs --lu-sha256 (the SHA-256 or the release's .sha256 file)."
        if [[ -z "$tag" ]]; then
            tag="$(basename "$ARG_LU_PACKAGE" | sed -n 's/^LU-\([0-9]\{6\}\.[0-9]\+\)\.tar\.zst$/\1/p')"
            [[ -n "$tag" ]] || die "Could not read the release from $(basename "$ARG_LU_PACKAGE"); pass --lu-tag."
        fi
        fetch_args+=(--package "$(readlink -f "$ARG_LU_PACKAGE")" --sha256 "$ARG_LU_SHA256")
    elif [[ -z "$tag" ]]; then
        info="$(python3 -I "$LU_RELEASE_SOURCE" latest)" \
            || die "Could not find the latest Living Universe release on GitHub (offline?). Nothing was changed."
        tag="$(python3 -I -c 'import json,sys;print(json.loads(sys.argv[1])["tag"])' "$info")"
    fi
    command -v zstd >/dev/null 2>&1 || die "'zstd' is required to unpack the Living Universe release. Install it with your package manager and rerun."
    LU_TAG="v${tag#v}"
    LU_RELEASE="${tag#v}"
    SOURCE_ROOT="$(python3 -I "$LU_RELEASE_SOURCE" fetch --tag "$LU_TAG" --cache "$LU_RELEASE_CACHE" "${fetch_args[@]}")" \
        || die "Could not download and verify Living Universe $LU_RELEASE. Nothing was changed."
    [[ -d "$SOURCE_ROOT" ]] || die "The unpacked Living Universe release is missing: $SOURCE_ROOT"
}

# Reads EVEJS_VERSION and SUPPORTED_BUILD from an unpacked release folder.
read_release_identity() {
    local root="$1"
    EVEJS_VERSION="$(python3 - "$root/config/version.json" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
print(c.get("evejsVersion") or c.get("version") or "")
PY
)"
    [[ -n "$EVEJS_VERSION" ]] || die "Could not read the EveJS version from $root/config/version.json."
    version_supported "$EVEJS_VERSION" || die "This release is EveJS $EVEJS_VERSION; this Setup supports EveJS $INSTALLER_MIN_VERSION or newer."
    SUPPORTED_BUILD="$(python3 - "$root/tools/ClientSETUP/blue_patch_recipe.json" <<'PY'
import json, sys
print(json.load(open(sys.argv[1]))["supportedBuild"])
PY
)"
    [[ "$SUPPORTED_BUILD" =~ ^[0-9]+$ ]] || die "Invalid supportedBuild in the release's blue patch recipe."
    if [[ "$SUPPORTED_BUILD" != "$INSTALLER_TESTED_BUILD" ]]; then
        warn "This release targets EVE client build $SUPPORTED_BUILD; this Setup was tested with build $INSTALLER_TESTED_BUILD. The release's own patch recipes are used."
    fi
}

# Builds and verifies the Market program for an LU install (Cargo; SteamOS portable is not supported for LU yet).
lu_prepare_market_runtime() {
    local repo="$1" market_dir="$1/externalservices/market-server" bin
    stage "Building the Living Universe Market program"
    ( cd "$market_dir" && "$CARGO_BIN" build --release ) || die "The Market program did not build."
    bin="$market_dir/target/release/market-server"
    [[ -x "$bin" ]] || die "Market server release binary was not created."
    ( cd "$market_dir" && "$bin" --config config/market-server.local.toml doctor ) || die "The Market program failed its doctor check."
    python3 "$repo/.evejs-linux-tools/evejs-linux-lu-compat.py" prepare --repo "$repo" --candidate-binary "$bin" --cargo "$CARGO_BIN" \
        || die "Could not prepare the verified Living Universe Market runtime."
    python3 "$repo/.evejs-linux-tools/evejs-linux-lu-compat.py" verify-runtime --repo "$repo" \
        || die "Final Market runtime verification failed."
}


# What kind of Living Universe install: LU alone, or stock EveJS and LU side by side.
ui_choose_lu_plan() {
    local note="Living Universe comes as a complete EveJS with Living Universe already combined in it, always as a NEW world in a NEW folder. Adding it to an existing EveJS world is not possible until LU 1.0.1; an existing EveJS folder is never touched."
    case "$UI" in
        zenity)
            zenity --list --radiolist --title="Install Living Universe" --width=900 --height=330 \
                --text="$note" --column="Use" --column="Choice" --column="Description" \
                TRUE  "lu"   "EveJS + Living Universe combined: one install in one new empty folder (LU already includes EveJS)" \
                FALSE "both" "Two separate installs: stock EveJS in one folder AND EveJS + Living Universe in another (two clients; run one server at a time)" \
                --print-column=2
            ;;
        kdialog)
            kdialog --title "Install Living Universe" --menu "$note" \
                lu "EveJS + Living Universe combined: one install in one new empty folder" \
                both "Two separate installs: stock EveJS and EveJS + Living Universe (two folders; run one server at a time)"
            ;;
        *)
            local pick
            printf '\n%s\n' "$note" >&2
            printf '  [1] EveJS + Living Universe combined: one install in one new empty folder (LU already includes EveJS)\n' >&2
            printf '  [2] Two separate installs: stock EveJS in one folder AND EveJS + Living Universe in another (two EVE client copies; run one server at a time)\n' >&2
            read -r -p "Choose [1-2, default 1]: " pick
            case "${pick:-1}" in 1) printf 'lu\n' ;; 2) printf 'both\n' ;; *) return 1 ;; esac
            ;;
    esac
}

# Market for a new LU world: the LU Standard Market (recommended) or one of the stock seeds.
ui_choose_lu_market() {
    case "$UI" in
        zenity)
            zenity --list --radiolist --title="Choose the Living Universe market" --width=980 --height=420 \
                --text="The LU Standard Market is what LU is built and tested for. Stock seeds are allowed, but LU's market rules (starter shops, start stock, seed stations) may not work as intended on them." \
                --column="Use" --column="Market" --column="Description" \
                TRUE  "lu" "LU Standard Market (ships with the release) — recommended" \
                FALSE "v1" "Stock v1: Synthetic Jita + New Caldari" \
                FALSE "v2" "Stock v2: live TQ snapshot, Jita + NPC catalog (downloads; installs on LU)" \
                FALSE "v3" "Stock v3: cost-priced Jita 4-4 + authentic NPC catalog (installs on LU)" \
                FALSE "v4" "Stock v4: Iron Man, authentic NPC station orders only (downloads; installs on LU)" \
                --print-column=2
            ;;
        kdialog)
            kdialog --title "Choose the Living Universe market" --menu \
                "LU Standard Market is recommended; stock seeds may break LU's market rules." \
                lu "LU Standard Market (recommended)" v1 "Stock v1: Synthetic Jita + New Caldari" \
                v2 "Stock v2: live TQ snapshot" v3 "Stock v3: cost-priced Jita 4-4" v4 "Stock v4: Iron Man"
            ;;
        *)
            local pick
            printf '\nChoose the market for this Living Universe world:\n' >&2
            printf '  [1] LU Standard Market (ships with the release) - recommended\n' >&2
            printf '  [2] Stock v1 - Synthetic Jita + New Caldari\n' >&2
            printf '  [3] Stock v2 - live TQ snapshot, Jita + NPC catalog (downloads)\n' >&2
            printf '  [4] Stock v3 - cost-priced Jita 4-4 + authentic NPC catalog\n' >&2
            printf '  [5] Stock v4 - Iron Man, authentic NPC station orders only (downloads)\n' >&2
            read -r -p "Choose [1-5, default 1]: " pick
            case "${pick:-1}" in 1) printf 'lu\n' ;; 2) printf 'v1\n' ;; 3) printf 'v2\n' ;; 4) printf 'v3\n' ;; 5) printf 'v4\n' ;; *) return 1 ;; esac
            ;;
    esac
}

# Asks until the player takes the LU market or confirms a stock seed. Prints lu-standard or v1..v4.
choose_lu_market() {
    local pick
    while true; do
        if [[ -n "$LU_MARKET_ARG" ]]; then
            pick="${LU_MARKET_ARG,,}"; LU_MARKET_ARG=""
        else
            pick="$(ui_choose_lu_market)" || return 1
        fi
        case "$pick" in
            lu|lu-standard) printf 'lu-standard\n'; return 0 ;;
            v1|v2|v3|v4)
                if ui_yesno "Stock market seed on Living Universe" "You chose the stock market seed $pick.\n\nLU's market rules (starter shops, start stock, seed stations, price correction) apply only to the LU Standard Market and may not work as intended on a stock seed. The Setup installs all four on LU, but LU's market rules were only designed for its own Standard Market.\n\nUse stock seed $pick anyway?" >&2; then
                    printf '%s\n' "$pick"; return 0
                fi
                ;;
            *) ui_warn "Unknown market" "Choose lu, v1, v2, v3 or v4." >&2 ;;
        esac
    done
}


# The LU Monitor's Sandbox options (skill speed, rat loot, starting ISK, pilot count, feature switches) are chosen
# BEFORE the install proceeds, so the new world's first start already runs with them. Sets LU_SANDBOX_FILE
# (a JSON file of the values that differ from the defaults; empty file = all defaults).
choose_lu_sandbox() {
    LU_SANDBOX_FILE="$(mktemp -p "$WRAP_TMP")"
    echo '{}' > "$LU_SANDBOX_FILE"
    [[ -f "$LU_SANDBOX_PY" && -f "$LU_SANDBOX_JS" ]] || die "The LU Sandbox helper files are missing beside the installer."
    if [[ "${ARG_LU_SANDBOX,,}" == "default" ]]; then
        return 0
    elif [[ -n "$ARG_LU_SANDBOX" ]]; then
        [[ -f "$ARG_LU_SANDBOX" ]] || die "--lu-sandbox file not found: $ARG_LU_SANDBOX"
        cp "$ARG_LU_SANDBOX" "$LU_SANDBOX_FILE"
    else
        ui_yesno "Living Universe Sandbox options" "The LU Monitor's Sandbox tab can change how your LU world plays: skill training speed, industry speed, rat loot, starting ISK, the number of AI pilots and several feature switches.\n\nChoose them now so the new world starts with them?\n\nChoose No to use the release's defaults. You can still change most of them later in the LU Monitor." || return 0
        local ui_kind="text"
        [[ "$UI" == "zenity" ]] && ui_kind="zenity"
        python3 "$LU_SANDBOX_PY" choose --node "$NODE_BIN" --repo "$SOURCE_ROOT" --ui "$ui_kind" --out "$LU_SANDBOX_FILE" \
            || die "The Sandbox options were not chosen. Nothing was changed."
    fi
    python3 "$LU_SANDBOX_PY" apply --dry --node "$NODE_BIN" --repo "$SOURCE_ROOT" --choices "$LU_SANDBOX_FILE" \
        || die "Some Sandbox options are not allowed by this release (see above). Nothing was changed."
}

lu_sandbox_summary() {
    python3 -I - "$LU_SANDBOX_FILE" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
print("default" if not d else ", ".join(f"{k}={v}" for k, v in d.items()))
PY
}


# Update an existing LU install from the latest (or --lu-tag) release.
lu_update_existing() {
    local repo="$1" installed plan plan_rc plan_hash update_status
    installed="$(python3 -I "$LU_RELEASE_SOURCE" installed --install "$repo")" \
        || die "$repo has no readable config/lu-version.json; it is not a Living Universe install this Setup can update."
    if ss -H -ltn 2>/dev/null | awk '{print $4}' | grep -Eq ":(443|8443|5222|26000|26001|26002|26003|26400|40110|40111)$"; then
        die "EveJS/Market listeners are active. Stop the EVE client, Game server and Market server before updating Living Universe. No files were changed."
    fi
    lu_fetch_release
    if ! python3 -I "$LU_RELEASE_SOURCE" newer "$LU_RELEASE" "$installed"; then
        if [[ -z "$ARG_LU_TAG" && -z "$ARG_LU_PACKAGE" ]]; then
            ui_info "Living Universe is up to date" "Installed: $installed\nLatest release: $LU_RELEASE\n\nNothing to do."
            exit 0
        fi
        ui_yesno "Not a newer release" "LU $LU_RELEASE is not newer than the installed LU $installed. LU's update tool will refuse a downgrade unless it is a rollback it supports.\n\nShow its plan anyway?" || exit 0
    fi
    stage "Checking the Living Universe update plan (nothing is changed)"
    set +e
    plan="$("$NODE_BIN" "$SOURCE_ROOT/tools/lu-update.js" update --install "$repo" --dry-run 2>&1)"; plan_rc=$?
    set -e
    printf '%s\n' "$plan"
    (( plan_rc == 0 )) || die "The update cannot run (see above). Nothing was changed."
    plan_hash="$(printf '%s\n' "$plan" | sed -n 's/^ *Plan hash \([0-9a-f]\{64\}\).*/\1/p' | head -n 1)"
    [[ -n "$plan_hash" ]] || die "The plan carried no hash; refusing to run an unbound update."
    ui_yesno "Update Living Universe" "Update $repo\nfrom LU $installed to LU $LU_RELEASE?\n\n$(printf '%s\n' "$plan" | head -n 12)\n\nYour world, market and settings are kept. A verified backup is taken first, and the update can be undone." || exit 0
    set +e
    "$NODE_BIN" "$SOURCE_ROOT/tools/lu-update.js" update --install "$repo" --yes --expect-plan "$plan_hash"
    update_status=$?
    set -e
    (( update_status == 0 )) || die "The Living Universe update did not complete (exit $update_status). See the messages above; LU puts everything back on failure."
    stage "Refreshing the Linux launcher and tools"
    install_runtime_compatibility_files "$repo"
    if ! python3 "$repo/.evejs-linux-tools/evejs-linux-lu-compat.py" verify-runtime --repo "$repo" >/dev/null 2>&1; then
        lu_prepare_market_runtime "$repo"
    fi
    lu_offer_corp_ops "$repo"
    ui_info "Living Universe updated" "$repo is now LU $LU_RELEASE.\n\nThe first start is checked automatically and a bad first start is rolled back. To undo by hand:\n  node tools/lu-update.js undo-update --install \"$repo\""
}

# 261218.2 ships LU Corp Operations OFF and the update keeps the player's settings, so a world that
# already ran Operations needs the key set before its first start (LU's set-corp-ops-on.py).
lu_offer_corp_ops() {
    local repo="$1" helper="$1/tools/lu-update/set-corp-ops-on.py" check
    [[ -f "$helper" ]] || return 0
    check="$(python3 -I "$helper" "$repo" --add-missing --dry-run 2>&1)" || return 0
    [[ "$check" == *"already true"* ]] && return 0
    if ui_yesno "Switch LU Corp Operations on?" "LU Corp Operations are off by default in this release.\nA world that already used them loses them on its next start unless they are switched on now.\n\nSwitch them on?"; then
        python3 -I "$helper" "$repo" --add-missing || warn "Could not switch Operations on; the settings file was not changed."
    fi
}

# ── Main wizard ───────────────────────────────────────────────────────────────
trap '[[ -n "${WRAP_TMP:-}" ]] && rm -rf "$WRAP_TMP"; [[ -n "${INSPECT_TMP:-}" ]] && rm -rf "$INSPECT_TMP"; [[ -n "${HOST_TOOLCHAIN_REPORT:-}" && -f "${HOST_TOOLCHAIN_REPORT:-}" ]] && rm -f "$HOST_TOOLCHAIN_REPORT"; [[ -n "${PROTON_RECORDS:-}" && -f "${PROTON_RECORDS:-}" ]] && rm -f "$PROTON_RECORDS"' EXIT
WRAP_TMP="$(mktemp -d)"

configure_platform_mode
if is_steamos_portable; then
    ok "SteamOS detected: selecting the verified portable x86_64 path (localhost HTTPS port $CDN_PORT)."
else
    ok "Conventional Linux detected: preserving the established source-build path."
fi

SETUP_ACTION="${ARG_MODE,,}"
if [[ -z "$SETUP_ACTION" ]]; then
    SETUP_ACTION="$(ui_choose_setup_action)" || exit 1
fi

case "$SETUP_ACTION" in
    exit) exit 0 ;;
    compat)
        check_system_tools
        ensure_native_build_environment
        ensure_node
        ensure_rust
        prepare_existing_runtime_compatibility
        ;;
    update)
        check_system_tools
        ensure_native_build_environment
        ensure_node
        ensure_rust
        UPDATE_REPO="$(choose_existing_repo)" || exit 1
        if is_lu_install "$UPDATE_REPO"; then
            lu_update_existing "$UPDATE_REPO"
            exit 0
        fi
        if [[ -n "$ARG_ZIP" ]]; then
            UPDATE_ZIP="$(unwrap_release_zip "$(readlink -f "$ARG_ZIP")")" || die "Could not use $ARG_ZIP as an EveJS release."
        else
            UPDATE_ZIP="$(choose_valid_evejs_zip)" || exit 1
        fi
        stage "Previewing the update"
        run_updater "$UPDATE_REPO" update "$UPDATE_ZIP" --preview || die "The update cannot run. Nothing was changed."
        ui_yesno "Update EveJS" "Install $(basename "$UPDATE_ZIP") over\n$UPDATE_REPO ?\n\nYour world, Market, settings and certificates stay in place. Old program files move to _backup/, and a verified copy of your data is kept there so the update can be undone with 'Undo an update'." || exit 0
        set +e
        run_updater "$UPDATE_REPO" update "$UPDATE_ZIP" --yes
        update_status=$?
        set -e
        (( update_status == 0 || update_status == 3 )) || die "The update did not complete (exit $update_status). See the messages above."
        stage "Refreshing the Linux launcher and tools"
        install_runtime_compatibility_files "$UPDATE_REPO"
        if (( update_status == 3 )); then
            ui_warn "Update finished with warnings" "The program files were updated, but some follow-up steps need attention (see the terminal).\nTo undo: choose 'Undo an update' in this Setup."
        else
            ui_info "Update finished" "$UPDATE_REPO is updated.\n\nTo undo it, choose 'Undo an update' in this Setup or run tools/update-evejs-linux.sh restore."
        fi
        exit 0
        ;;
    restore)
        command -v python3 >/dev/null 2>&1 || die "Python 3 is required for restore."
        RESTORE_REPO="$(choose_existing_repo)" || exit 1
        die_if_lu_install "$RESTORE_REPO" "Restore"
        RESTORE_NAME="${ARG_BACKUP:-}"
        [[ -n "$RESTORE_NAME" ]] || RESTORE_NAME="$(choose_backup_name "$RESTORE_REPO")" || exit 1
        ui_yesno "Restore backup" "Restore $RESTORE_NAME into\n$RESTORE_REPO ?\n\nProgram files and data (world, Market, settings) go back to that backup. Progress made since then is lost, but the current state is kept as a new backup, so this can be undone too." || exit 0
        ensure_node; ensure_rust
        set +e; run_updater "$RESTORE_REPO" restore "$RESTORE_NAME" --yes; rc=$?; set -e
        (( rc == 0 || rc == 3 )) || die "The restore did not complete (exit $rc). See the messages above."
        install_runtime_compatibility_files "$RESTORE_REPO"
        exit 0
        ;;
    reseed)
        command -v python3 >/dev/null 2>&1 || die "Python 3 is required for reseeding."
        check_system_tools
        ensure_node
        ensure_rust
        RESEED_REPO="$(choose_existing_repo)" || exit 1
        die_if_lu_install "$RESEED_REPO" "Reseeding (the LU Standard Market ships with the release; LU does not build a market seed)"
        if [[ -n "$ARG_MARKET" ]]; then
            RESEED_PROFILE="${ARG_MARKET,,}"
        else
            RESEED_PROFILE="$(ui_choose_market "$(release_has_v4_seeder "$RESEED_REPO")")" || exit 1
        fi
        ui_yesno "Reseed the Market" "Reseed the Market of\n$RESEED_REPO\nwith profile $RESEED_PROFILE?\n\nEvery buy and sell order is replaced by the fresh seed, including your own orders and the items/ISK held in them. Hangars, wallets and the rest of the world are not touched. The current Market is backed up first and can be restored." || exit 0
        run_updater "$RESEED_REPO" reseed-market "$RESEED_PROFILE" --yes || die "Reseeding failed; the previous Market was put back."
        ui_info "Market reseeded" "The Market of $RESEED_REPO was reseeded with profile $RESEED_PROFILE."
        exit 0
        ;;
    backups)
        command -v python3 >/dev/null 2>&1 || die "Python 3 is required for backup management."
        BACKUP_REPO="$(choose_existing_repo)" || exit 1
        die_if_lu_install "$BACKUP_REPO" "Backups"
        run_updater "$BACKUP_REPO" list
        if ui_yesno "Delete old backups?" "Keep only the newest 3 backups in\n$BACKUP_REPO/_backup and delete the rest?"; then
            run_updater "$BACKUP_REPO" prune --keep 3 --yes
        fi
        exit 0
        ;;
    prefix)
        command -v python3 >/dev/null 2>&1 || die "Python 3 is required to choose a prefix."
        switch_existing_prefix || exit 1
        ;;
    proton)
        command -v python3 >/dev/null 2>&1 || die "Python 3 is required to choose a Proton build."
        switch_existing_proton || exit 1
        ;;
    install) ;;
    lu-install) LU_MODE=1 ;;
    *)
        die "Unknown setup mode '$SETUP_ACTION'. Choose install, lu-install, update, restore, reseed, compat, backups, prefix, or proton."
        ;;
esac

# Living Universe: choose the plan; "both" first installs stock EveJS in a child run.
LU_MARKET_ARG="${ARG_LU_MARKET:-}"
if (( LU_MODE )); then
    is_steamos_portable && die "Living Universe is not supported on SteamOS portable mode yet (its Market program needs a Rust build that the portable runtime does not carry). Nothing was changed."
    LU_PLAN="${ARG_LU_PLAN,,}"
    [[ -n "$LU_PLAN" ]] || LU_PLAN="$(ui_choose_lu_plan)" || exit 1
    case "$LU_PLAN" in
        lu) [[ -n "$LU_MARKET_ARG" ]] || LU_MARKET_ARG="$ARG_MARKET"; ARG_MARKET="" ;;
        both)
            child=("$SCRIPT_DIR/install-evejs-linux.sh" --mode install --no-launch)
            (( FORCE_TEXT )) && child+=(--text)
            [[ -n "$ARG_ZIP" ]] && child+=(--zip "$ARG_ZIP")
            [[ -n "$ARG_CLIENT" ]] && child+=(--client "$ARG_CLIENT")
            [[ -n "$ARG_DEST" ]] && child+=(--dest "$ARG_DEST")
            [[ -n "$ARG_PROTON" ]] && child+=(--proton "$ARG_PROTON")
            [[ -n "$ARG_MARKET" ]] && child+=(--market "$ARG_MARKET")
            [[ -n "$ARG_PREFIX" ]] && child+=(--prefix "$ARG_PREFIX")
            [[ -n "$ARG_CLIENT_RECORDS" ]] && child+=(--client-records "$ARG_CLIENT_RECORDS")
            (( ARG_NO_DESKTOP )) && child+=(--no-desktop)
            stage "Step 1 of 2: installing stock EveJS"
            "${child[@]}" || die "The stock EveJS install did not complete, so Living Universe was not started. See the messages above."
            stage "Step 2 of 2: installing Living Universe in its own folder"
            ARG_CLIENT="$ARG_LU_CLIENT"; ARG_DEST="$ARG_LU_DEST"; ARG_MARKET=""; ARG_ZIP=""
            # The second install can reuse the Proton build and prefix chosen for the first one.
            [[ -n "$ARG_PREFIX" ]] || ARG_PREFIX="reuse"
            ;;
        *) die "Unknown --lu-plan '$LU_PLAN'. Choose lu or both." ;;
    esac
fi
# Fresh installation continues through the established v1.7 path.
if (( LU_MODE )) && is_steamos_portable; then
    die "Living Universe is not supported on SteamOS portable mode yet (its Market program needs a Rust build that the portable runtime does not carry). Nothing was changed."
fi
check_system_tools
ensure_native_build_environment
ensure_node
ensure_rust

(( LU_MODE )) && { [[ -f "$LU_LAUNCHER_SOURCE" && -f "$LU_RELEASE_SOURCE" ]] || die "The Living Universe launcher files are missing beside the installer."; }
[[ -f "$LAUNCHER_SOURCE" ]] || die "Launcher template is missing beside the installer: $LAUNCHER_SOURCE"
[[ -f "$STALE_CLEANUP_SOURCE" ]] || die "Stale-process cleanup tool is missing beside the installer: $STALE_CLEANUP_SOURCE"
[[ -f "$UPDATER_SOURCE" && -f "$UPDATER_WRAPPER_SOURCE" ]] || die "Updater is missing beside the installer: $UPDATER_SOURCE"
[[ -f "$COMPAT_SOURCE" ]] || die "Runtime compatibility helper is missing beside the installer: $COMPAT_SOURCE"
[[ -f "$STATIC_DATA_SOURCE" && -f "$WINPY_RUNNER_SOURCE" ]] || die "Static data helper is missing beside the installer: $STATIC_DATA_SOURCE"
[[ -f "$CLIENT_PREFLIGHT_SOURCE" ]] || die "Client preflight helper is missing beside the installer: $CLIENT_PREFLIGHT_SOURCE"
[[ -d "$COMPAT_DATA_SOURCE" ]] || die "Runtime compatibility data is missing beside the installer: $COMPAT_DATA_SOURCE"

preflight_existing_evejs_processes

ui_info "EveJS Universal Linux Setup" \
"This Setup installs a clean EveJS release ($INSTALLER_MIN_VERSION or newer), or the latest Living Universe release from GitHub, and prepares a copied EVE client for local play.

It is designed for mainstream x86_64 Linux distributions with Steam installed. SteamOS automatically uses a verified portable runtime and an unprivileged localhost HTTPS port.

The installer:
• installs clean EveJS (with tools/update-evejs-linux.sh for later updates) or Living Universe (updated by LU's own tool);
• creates a fresh database and certificates;
• prepares the standalone market;
• supports removable mods through mods/*/loader.js;
• configures a Steam Proton launch environment;
• copies the standalone stale-process cleanup tool into the completed EveJS folder;
• preserves the established source-build path on conventional Linux;
• requires no compiler, Cargo, sudo, Pacman, read-only toggle, or system networking change on SteamOS.

For the EveJS destination, create/select an existing EMPTY folder. The installer
will not create the destination folder for you.

Do not select the EVE installation you use for normal Tranquility play."

# EveJS ZIP (or, for Living Universe, the verified LU release package)
if (( LU_MODE )); then
    lu_fetch_release
    read_release_identity "$SOURCE_ROOT"
    SOURCE_ZIP=""
elif [[ -n "$ARG_ZIP" ]]; then
    SOURCE_ZIP="$(readlink -f "$ARG_ZIP" 2>/dev/null || true)"
    [[ -f "$SOURCE_ZIP" ]] || die "EveJS ZIP not found: $ARG_ZIP"
    SOURCE_ZIP="$(unwrap_release_zip "$SOURCE_ZIP")" || die "Could not use $ARG_ZIP as an EveJS release."
    inspect_evejs_archive "$SOURCE_ZIP"
else
    mapfile -t nearby_zips < <(find "$SCRIPT_DIR" -maxdepth 1 -type f -iname 'EveJS*.zip' -print | sort)
    if ((${#nearby_zips[@]} == 1)) && ui_yesno "EveJS release detected" "Use this EveJS release ZIP?

${nearby_zips[0]}"; then
        # Even an auto-detected ZIP gets validated. If it is wrong, fall back
        # into the chooser instead of terminating the installer.
        candidate="$(unwrap_release_zip "$(readlink -f "${nearby_zips[0]}")" 2>/dev/null || readlink -f "${nearby_zips[0]}")"
        probe_tmp="$(mktemp -d)"
        probe_ok=0
        if unzip_evejs_release "$candidate" "$probe_tmp" >/dev/null 2>&1; then
            probe_root="$(resolve_archive_root "$probe_tmp" 2>/dev/null || true)"
            if [[ -n "$probe_root" && -f "$probe_root/config/version.json" ]]; then
                probe_version="$(python3 - "$probe_root/config/version.json" <<'PY'
import json,sys
try:
    c=json.load(open(sys.argv[1]))
    print(c.get("evejsVersion") or c.get("version") or "")
except Exception:
    print("")
PY
)"
                version_supported "$probe_version" && probe_ok=1
            fi
        fi
        rm -rf "$probe_tmp"

        if (( probe_ok )); then
            SOURCE_ZIP="$candidate"
        else
            ui_warn "Detected ZIP is not a supported EveJS release" \
"The ZIP beside the installer is not EveJS $INSTALLER_MIN_VERSION or newer.

Please select the correct file."
            SOURCE_ZIP="$(choose_valid_evejs_zip)" || exit 1
        fi
    else
        SOURCE_ZIP="$(choose_valid_evejs_zip)" || exit 1
    fi
    inspect_evejs_archive "$SOURCE_ZIP"
fi
if (( LU_MODE )); then
    ok "Selected Living Universe $LU_RELEASE on EveJS v$EVEJS_VERSION (client build $SUPPORTED_BUILD)"
else
    ok "Selected EveJS v$EVEJS_VERSION (client build $SUPPORTED_BUILD)"
fi

# Steam Proton: official Steam releases plus community builds from compatibilitytools.d.
PROTON_RECORDS="$(mktemp)"
scan_steam_protons "$PROTON_RECORDS"
[[ -s "$PROTON_RECORDS" ]] || die "No Steam Proton installation was found.

Open Steam → Settings → Compatibility, install a numbered Proton release, then rerun this installer.
Community builds (GE-Proton, UMU-Proton) are also picked up when they live in
<Steam>/compatibilitytools.d."

select_proton "$PROTON_RECORDS" || die "No Proton version was selected."
resolve_proton "$PROTON_CHOICE" "$PROTON_RECORDS"
PROTON_ORIGIN="$(proton_origin "$PROTON_RECORDS" "$PROTON_DIR")"
PROTON_PREFIX_VERSION="$(proton_prefix_version "$PROTON_BIN")"
ok "Selected Proton: $(basename "$PROTON_DIR") — $PROTON_ORIGIN, prefix version ${PROTON_PREFIX_VERSION:-unknown}"

# Proton prefix: reuse an existing EveJS prefix (keeps EVE graphics/UI settings) or make one.
PREFIX_CHOICE="$(choose_proton_prefix "$PROTON_BIN")" || die "No Proton prefix was selected."
if [[ "$PREFIX_CHOICE" == "new" ]]; then
    ok "A new Proton prefix will be created for this installation."
else
    ok "Reusing Proton prefix: $PREFIX_CHOICE"
fi

# Market profile
if (( LU_MODE )); then
    MARKET_PROFILE="$(choose_lu_market)" || die "No market was selected."
    if [[ "$MARKET_PROFILE" == "lu-standard" ]]; then
        MARKET_LABEL="Living Universe Standard Market (ships with the release)"
    else
        LU_STOCK_SEED=1
    fi
elif [[ -n "$ARG_MARKET" ]]; then
    MARKET_PROFILE="${ARG_MARKET,,}"
else
    MARKET_PROFILE="$(ui_choose_market "$(release_has_v4_seeder "$SOURCE_ROOT")")" || die "No market profile was selected."
fi

case "$MARKET_PROFILE" in
    lu-standard) ;;
    v1)
        MARKET_LABEL="v1 — Synthetic Jita + New Caldari"
        ;;
    v2)
        MARKET_LABEL="v2 — Live TQ Jita market + NPC catalog"
        ;;
    v3)
        MARKET_LABEL="v3 — Cost-priced Jita 4-4 + authentic NPC catalog"
        ;;
    v4)
        (( $(release_has_v4_seeder "$SOURCE_ROOT") )) \
            || die "EveJS $EVEJS_VERSION has no Iron Man (v4) Market seeder. Choose v1, v2, or v3."
        MARKET_LABEL="v4 — Iron Man: authentic NPC station orders only"
        ;;
    *)
        die "Unknown market profile '$MARKET_PROFILE'. Choose v1, v2, v3, or v4."
        ;;
esac
(( ${LU_STOCK_SEED:-0} )) && MARKET_LABEL="$MARKET_LABEL (stock seed on Living Universe: LU market rules may not apply)"
ok "Market profile: $MARKET_LABEL"

if (( LU_MODE )); then
    choose_lu_sandbox
    ok "Sandbox options: $(lu_sandbox_summary)"
fi

# Client
if [[ -n "$ARG_CLIENT" ]]; then
    CLIENT_SELECTED="$(readlink -f "$ARG_CLIENT" 2>/dev/null || true)"
    [[ -d "$CLIENT_SELECTED" ]] || die "EVE client directory not found: $ARG_CLIENT"
    TQ_PATH="$(resolve_tq "$CLIENT_SELECTED")" || die "Could not find bin64/exefile.exe and start.ini under the selected EVE path."
    CACHE_ROOT="$(resolve_cache_root "$CLIENT_SELECTED" "$TQ_PATH")" || die "Could not find ResFiles and index_tranquility.txt beside the selected client."
    CLIENT_BUILD="$(read_client_build "$TQ_PATH")"
    [[ "$CLIENT_BUILD" == "$SUPPORTED_BUILD" ]] || die "The selected EVE client is build '$CLIENT_BUILD', but this EveJS release requires build '$SUPPORTED_BUILD'."
    verify_resource_cache "$CACHE_ROOT"
else
    choose_valid_client || exit 1
fi
ok "EVE client: $TQ_PATH"
ok "Resource cache: $CACHE_ROOT/ResFiles"

# Destination
# v1.2 deliberately NEVER creates the destination root. The researcher creates
# and selects an existing empty folder. This avoids leaving behind an automatic
# EveJS-v0.12.9-Clean directory that then interferes with their own naming.
if [[ -n "$ARG_DEST" ]]; then
    EVEJS_REPO="$(readlink -f "$ARG_DEST" 2>/dev/null || true)"
    [[ -d "$EVEJS_REPO" ]] || die "Destination must already exist as a directory: $ARG_DEST"
    [[ -z "$(find "$EVEJS_REPO" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]] || die "Destination must be empty: $EVEJS_REPO"
else
    EVEJS_REPO="$(choose_existing_empty_destination)" || exit 1
fi

SUMMARY="$( if (( LU_MODE )); then printf 'Living Universe release:\n  LU %s on EveJS v%s\n  %s' "$LU_RELEASE" "$EVEJS_VERSION" "$SOURCE_ROOT"; else printf 'EveJS release:\n  v%s\n  %s' "$EVEJS_VERSION" "$SOURCE_ZIP"; fi)

Required EVE build:
  $SUPPORTED_BUILD

EVE tq client:
  $TQ_PATH

EVE resource cache:
  $CACHE_ROOT/ResFiles

EveJS destination:
  $EVEJS_REPO

Steam Proton:
  $(basename "$PROTON_DIR")
  $PROTON_ORIGIN build, prefix version ${PROTON_PREFIX_VERSION:-unknown}
  $PROTON_DIR

Market:
  $MARKET_LABEL
$( if (( LU_MODE )); then printf '\nSandbox options:\n  %s\n' "$(lu_sandbox_summary)"; fi)
Linux runtime mode:
  $PLATFORM_MODE

Local HTTPS/CDN port:
  $CDN_PORT

Steam root:
  $STEAM_ROOT

The selected EVE client will be backed up before start.ini/blue.dll/certificate-bundle changes."

ui_yesno "Confirm EveJS Linux installation" "$SUMMARY

Proceed with installation?" || exit 0

# ── Install EveJS cleanly ─────────────────────────────────────────────────────
stage "Extracting clean EveJS v$EVEJS_VERSION"
[[ -d "$EVEJS_REPO" ]] || die "Selected EveJS destination no longer exists: $EVEJS_REPO"
[[ -z "$(find "$EVEJS_REPO" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]] || die "Selected EveJS destination is no longer empty: $EVEJS_REPO"
if (( LU_MODE )); then
    # LU's installer makes the folder itself: it needs a destination that does not exist yet.
    rmdir "$EVEJS_REPO" || die "Could not prepare the empty destination $EVEJS_REPO."
    if ! "$NODE_BIN" "$SOURCE_ROOT/tools/lu-update.js" install --install "$EVEJS_REPO" --yes; then
        if [[ -e "$EVEJS_REPO" ]]; then
            die "LU's installer did not complete and left $EVEJS_REPO behind. Check it before reusing the folder."
        fi
        mkdir -p "$EVEJS_REPO"
        die "LU's installer did not complete. The empty destination folder was recreated; nothing else was changed."
    fi
else
    cp -a "$SOURCE_ROOT"/. "$EVEJS_REPO"/
fi
mkdir -p "$EVEJS_REPO/mods"

if [[ -n "${HOST_TOOLCHAIN_REPORT:-}" && -f "$HOST_TOOLCHAIN_REPORT" ]]; then
    cp -a "$HOST_TOOLCHAIN_REPORT" "$EVEJS_REPO/LINUX-HOST-TOOLCHAIN.txt"
fi
if [[ -n "${STEAMOS_REPAIR_LOG:-}" ]]; then
    {
        echo "SteamOS packages minimally repaired by EveJS installer"
        echo "====================================================="
        printf '%s' "$STEAMOS_REPAIR_LOG"
    } > "$EVEJS_REPO/STEAMOS-MINIMAL-REPAIR.txt"
fi
if (( LU_MODE )); then
    ok "Living Universe $LU_RELEASE installed by LU's own installer."
    if [[ "$(python3 -I -c 'import json,sys;print(len(json.load(open(sys.argv[1]))))' "$LU_SANDBOX_FILE")" != "0" ]]; then
        stage "Applying the Sandbox options to the new world"
        python3 "$LU_SANDBOX_PY" apply --node "$NODE_BIN" --repo "$EVEJS_REPO" --choices "$LU_SANDBOX_FILE" \
            || die "The Sandbox options could not be saved (see above)."
        ok "Sandbox options saved: $(lu_sandbox_summary)"
    fi
else
    ok "Clean repository extracted."
fi

export PATH="$(dirname "$NODE_BIN"):$HOME/.cargo/bin:$PATH"

if is_steamos_portable; then
    stage "Installing verified SteamOS portable runtime"
    install_steamos_portable_payload "$EVEJS_REPO" \
        || die "SteamOS portable runtime installation or verification failed."
    ok "Verified SteamOS portable Node modules and static Rust executables installed."
else
    stage "Installing EveJS root dependencies"
    (
        cd "$EVEJS_REPO"
        npm ci --no-audit --no-fund
    )
    ok "Root dependencies installed."
fi

stage "Generating fresh EveJS local certificates"
CERT_BUILDER="$EVEJS_REPO/tools/ClientSETUP/scripts/build-gateway-cert.js"
CERT_DIR="$EVEJS_REPO/_local/certs"
CA_CERT="$CERT_DIR/xmpp-ca-cert.pem"
CA_KEY="$CERT_DIR/xmpp-ca-key.pem"
XMPP_CERT="$CERT_DIR/xmpp-dev-cert.pem"
XMPP_KEY="$CERT_DIR/xmpp-dev-key.pem"
GW_CERT="$CERT_DIR/gateway-dev-cert.pem"
GW_KEY="$CERT_DIR/gateway-dev-key.pem"
GW_DNS_CERT="$CERT_DIR/gateway-dns-cert.pem"
GW_DNS_KEY="$CERT_DIR/gateway-dns-key.pem"
TLS_DNS_NAMES="app.launchdarkly.com,clientstream.launchdarkly.com,clientsdk.launchdarkly.com,dev-public-gateway.evetech.net,events.launchdarkly.com,mobile.launchdarkly.com,public-gateway.evetech.net,sdk.launchdarkly.com,sentry.io,stream.launchdarkly.com,localhost"
mkdir -p "$CERT_DIR"

node "$CERT_BUILDER" \
    --ensure-ca \
    --ca-cert "$CA_CERT" \
    --ca-key "$CA_KEY" \
    --dns "localhost" \
    --ip "127.0.0.1" \
    --out-cert "$XMPP_CERT" \
    --out-key "$XMPP_KEY"

node "$CERT_BUILDER" \
    --ca-cert "$CA_CERT" \
    --ca-key "$CA_KEY" \
    --dns "$TLS_DNS_NAMES" \
    --ip "127.0.0.1" \
    --out-cert "$GW_CERT" \
    --out-key "$GW_KEY"

node "$CERT_BUILDER" \
    --ca-cert "$CA_CERT" \
    --ca-key "$CA_KEY" \
    --dns-only \
    --dns "$TLS_DNS_NAMES" \
    --out-cert "$GW_DNS_CERT" \
    --out-key "$GW_DNS_KEY"

verify_leaf_against_ca "XMPP" "$XMPP_CERT" "$CA_CERT"
verify_leaf_against_ca "Gateway numeric" "$GW_CERT" "$CA_CERT"
verify_leaf_against_ca "Gateway DNS" "$GW_DNS_CERT" "$CA_CERT"
ok "Fresh constrained local CA, XMPP and dual gateway certificates created under _local/certs."

if ! is_steamos_portable; then
    stage "Installing EveJS server dependencies"
    (
        cd "$EVEJS_REPO/server"
        npm ci --no-audit --no-fund
    )
fi
[[ -f "$EVEJS_REPO/server/node_modules/express/package.json" ]] || die "Server dependency installation did not produce express."
ok "Server dependencies installed."

stage "Building clean EveJS static/runtime database"
# EveJS 261126.2 pins the client build and the CCP SDE archive separately, and needs EVE client
# records: evejs-linux-static-data.py downloads/stamps the SDE and finds or extracts the records.
stage "Preparing the CCP static data and EVE client records"
STATIC_ASSIGNMENTS="$(python3 "$STATIC_DATA_SOURCE" prepare --repo "$EVEJS_REPO" --node "$NODE_BIN" \
    --supported-build "$SUPPORTED_BUILD" --client-records "${ARG_CLIENT_RECORDS:-}" \
    --proton "${PROTON_BIN:-}" --prefix "${PROTON_PREFIX:-}" --steam-root "${STEAM_ROOT:-}" --cache-root "${CACHE_ROOT:-}" --shell)" \
    || die "Could not prepare the static data inputs (see the message above)."
eval "$STATIC_ASSIGNMENTS"
ok "SDE: $SDE_DIR (build $SDE_BUILD)"
creator_args=()
if [[ -n "$CLIENT_RECORDS_DIR" ]]; then
    ok "Client records: $CLIENT_RECORDS_DIR"
    creator_args=(--client-build "$CLIENT_RECORDS_BUILD" --client-records "$CLIENT_RECORDS_DIR")
fi
node --max-old-space-size=8192 \
    "$EVEJS_REPO/tools/DatabaseCreator/database-creator.js" \
    --sde-dir "$SDE_DIR" \
    --out "$EVEJS_REPO/_local/gameStore/data" \
    --build "$SDE_BUILD" \
    --sde-url "$SDE_URL" \
    "${creator_args[@]}" \
    --force
[[ -f "$EVEJS_REPO/_local/gameStore/manifest.json" ]] || die "Game database manifest was not created."
if [[ -f "$EVEJS_REPO/server/src/gameStore/startupSharedStore.js" ]]; then
    node "$EVEJS_REPO/server/src/gameStore/startupSharedStore.js" "$EVEJS_REPO/_local/gameStore/gamestore.sqlite" \
        || die "Could not initialize the runtime game database."
fi
if [[ -f "$EVEJS_REPO/tools/moon-data/generate-moon-composition-pack.js" ]]; then
    EVEJS_GAMESTORE_DATA_DIR="$EVEJS_REPO/_local/gameStore/data" \
        node "$EVEJS_REPO/tools/moon-data/generate-moon-composition-pack.js" --if-missing \
        --out "$EVEJS_REPO/_local/gameStore/moon-compositions.json" \
        || warn "The moon composition pack was not generated; the server can still start."
fi
ok "Clean game database created."

stage "Building standalone market: $MARKET_LABEL"
MARKET_DIR="$EVEJS_REPO/externalservices/market-server"
MARKET_DB="$MARKET_DIR/data/generated/market.sqlite"
mkdir -p "$(dirname "$MARKET_DB")"

# LU's own seeders dropped the stock --yes (v2/v3/v4) and --force (v1) flags; the LU folder is new, so
# there is nothing to confirm or overwrite.
SEEDER_YES_ARGS=(--yes)
(( LU_MODE )) && SEEDER_YES_ARGS=()
if (( LU_MODE )) && [[ "$MARKET_PROFILE" == "lu-standard" ]]; then
    # The LU Standard Market is a sealed file in the release: LU's own tool copies and verifies it.
    node "$EVEJS_REPO/tools/lu-update/standardMarket.js" install --root "$EVEJS_REPO" \
        || die "Could not install the LU Standard Market."
else
case "$MARKET_PROFILE" in
    v1)
        MARKET_SEED_DIR="$EVEJS_REPO/tools/market-seed"
        V1_FORCE_ARGS=(--force)
        (( LU_MODE )) && V1_FORCE_ARGS=()
        run_market_tool "$MARKET_SEED_DIR" market-seed \
            --config config/market-seed.local.toml \
            build "${V1_FORCE_ARGS[@]}" --preset jita_new_caldari
        ;;
    v2)
        MARKET_SEED_DIR="$EVEJS_REPO/tools/market-seederv2"
        [[ -f "$MARKET_SEED_DIR/Cargo.toml" ]] || die "This release's market-seederv2 is missing."
        run_market_tool "$MARKET_SEED_DIR" market-seederv2 \
            --config config/market-seederv2.local.toml \
            build "${SEEDER_YES_ARGS[@]}" --reuse-download
        ;;
    v3)
        MARKET_SEED_DIR="$EVEJS_REPO/tools/market-seederv3"
        [[ -f "$MARKET_SEED_DIR/Cargo.toml" ]] || die "This release's market-seederv3 is missing."
        # Validate config/static data first.
        run_market_tool "$MARKET_SEED_DIR" market-seederv3 \
            --config config/market-seederv3.local.toml doctor

        # v3 build never downloads. Explicitly cache/reuse the TQ snapshot
        # needed for the authentic NPC catalog overlay.
        run_market_tool "$MARKET_SEED_DIR" market-seederv3 \
            --config config/market-seederv3.local.toml \
            snapshot-info --download --reuse-download

        # The seeder contract keeps the pump audit as the meaningful build
        # gate and should be run before every direct seeder build.
        run_market_tool "$MARKET_SEED_DIR" market-seederv3 \
            --config config/market-seederv3.local.toml audit

        run_market_tool "$MARKET_SEED_DIR" market-seederv3 \
            --config config/market-seederv3.local.toml build "${SEEDER_YES_ARGS[@]}"
        ;;
    v4)
        # Iron Man reuses the v2 importer and snapshot cache with its own config; the
        # strict filter is passed explicitly, as EveJS's own launcher does.
        MARKET_SEED_DIR="$EVEJS_REPO/tools/market-seederv2"
        [[ -f "$MARKET_SEED_DIR/Cargo.toml" ]] || die "This release's market-seederv2 is missing."
        run_market_tool "$MARKET_SEED_DIR" market-seederv2 \
            --config ../market-seederv4/config/market-seederv4.local.toml \
            build "${SEEDER_YES_ARGS[@]}" --reuse-download --order-filter iron-man
        ;;
esac
fi

[[ -s "$MARKET_DB" ]] || die "Selected market seeder did not produce market.sqlite."

MARKET_BIN="$MARKET_DIR/target/release/market-server"
if ! is_steamos_portable; then
    (
        cd "$MARKET_DIR"
        "$CARGO_BIN" build --release
    )
fi
[[ -x "$MARKET_BIN" ]] || die "Market server release binary was not created."
(
    cd "$MARKET_DIR"
    "$MARKET_BIN" --config config/market-server.local.toml doctor
)
ok "Standalone market '$MARKET_PROFILE' seeded, built and validated."

stage "Preparing the copied EVE client"
patch_blue_dll "$TQ_PATH" "$EVEJS_REPO/tools/ClientSETUP/blue_patch_recipe.json"
patch_start_ini "$TQ_PATH"
python3 "$CLIENT_PREFLIGHT_SOURCE" apply \
    --repo "$EVEJS_REPO" --tq "$TQ_PATH" --build "$SUPPORTED_BUILD" --cdn-port "$CDN_PORT"
repair_client_ca_bundles "$TQ_PATH" "$CA_CERT"
ok "EVE client is configured for local EveJS, exact-hash offline patched, and trusts the constrained CA."

# ── Write portable launcher config ─────────────────────────────────────────────
stage "Installing portable Linux launcher"
PREFIX_HASH="$(printf '%s' "$EVEJS_REPO" | sha256sum | awk '{print substr($1,1,12)}')"
if [[ "$PREFIX_CHOICE" == "new" ]]; then
    PROTON_PREFIX="$PREFIX_ROOT/${EVEJS_VERSION}-${PREFIX_HASH}"
    mkdir -p "$PROTON_PREFIX"
else
    PROTON_PREFIX="$PREFIX_CHOICE"
    remember_shared_prefix "$PROTON_PREFIX"
fi

install_runtime_compatibility_files "$EVEJS_REPO"
if (( ! LU_MODE )); then
    python3 "$EVEJS_REPO/.evejs-linux-tools/evejs-linux-update.py" --repo "$EVEJS_REPO" \
        record-install --release-dir "$SOURCE_ROOT" --zip "$SOURCE_ZIP" \
        || die "Could not record the installed EveJS release."
fi

CONFIG="$EVEJS_REPO/.evejs-linux.conf"
{
    printf 'EVEJS_REPO=%q\n' "$EVEJS_REPO"
    printf 'EVEJS_VERSION=%q\n' "$EVEJS_VERSION"
    printf 'SUPPORTED_BUILD=%q\n' "$SUPPORTED_BUILD"
    printf 'EVE_CLIENT_SELECTED=%q\n' "$CLIENT_SELECTED"
    printf 'TQ_PATH=%q\n' "$TQ_PATH"
    printf 'CACHE_ROOT=%q\n' "$CACHE_ROOT"
    printf 'RESFILES=%q\n' "$CACHE_ROOT/ResFiles"
    printf 'STEAM_ROOT=%q\n' "$STEAM_ROOT"
    printf 'PROTON_DIR=%q\n' "$PROTON_DIR"
    printf 'PROTON_BIN=%q\n' "$PROTON_BIN"
    printf 'PROTON_PREFIX=%q\n' "$PROTON_PREFIX"
    printf 'NODE_BIN=%q\n' "$NODE_BIN"
    printf 'NODE_BIN_DIR=%q\n' "$(dirname "$NODE_BIN")"
    printf 'CARGO_BIN=%q\n' "$CARGO_BIN"
    printf 'EVEJS_PLATFORM_MODE=%q\n' "$PLATFORM_MODE"
    printf 'EVEJS_CDN_PORT=%q\n' "$CDN_PORT"
    printf 'MARKET_PROFILE=%q\n' "$MARKET_PROFILE"
    printf 'MARKET_LABEL=%q\n' "$MARKET_LABEL"
} > "$CONFIG"
chmod 600 "$CONFIG"

FINAL_LU_JSON="$(python3 "$EVEJS_REPO/.evejs-linux-tools/evejs-linux-lu-compat.py" detect --repo "$EVEJS_REPO" --json 2>&1)" || die "$FINAL_LU_JSON"
FINAL_LU_MODE="$(python3 -c 'import json,sys; print(json.load(sys.stdin).get("mode",""))' <<<"$FINAL_LU_JSON")"
FINAL_LU_DETECTION="$(python3 "$EVEJS_REPO/.evejs-linux-tools/evejs-linux-lu-compat.py" detect --repo "$EVEJS_REPO" 2>&1)" || die "$FINAL_LU_DETECTION"

stage "Preparing source-matched stock Market runtime"
compat_prepare_args=(
    prepare --repo "$EVEJS_REPO" --candidate-binary "$MARKET_BIN"
)
[[ -n "$CARGO_BIN" ]] && compat_prepare_args+=(--cargo "$CARGO_BIN")
python3 "$EVEJS_REPO/.evejs-linux-tools/evejs-linux-lu-compat.py" "${compat_prepare_args[@]}" \
    || die "Could not prepare the verified stock external Market runtime."
ok "Stock EveJS $EVEJS_VERSION external Market runtime prepared from the official source identity."
python3 "$EVEJS_REPO/.evejs-linux-tools/evejs-linux-lu-compat.py" verify-runtime --repo "$EVEJS_REPO" \
    || die "Final source-matched Market runtime verification failed."

cat > "$EVEJS_REPO/INSTALL-LINUX-SUMMARY.txt" <<EOF
EveJS Linux installation
========================
EveJS version:     $EVEJS_VERSION
EVE client build:  $SUPPORTED_BUILD
EveJS repository:  $EVEJS_REPO
EVE tq path:       $TQ_PATH
Resource cache:    $CACHE_ROOT/ResFiles
Steam root:        $STEAM_ROOT
Proton:            $PROTON_DIR
Proton prefix:     $PROTON_PREFIX
Market:            $MARKET_LABEL
Platform mode:     $PLATFORM_MODE
Local HTTPS/CDN:   127.0.0.1:$CDN_PORT
Launcher:          $EVEJS_REPO/evejs-linux-launcher.sh
Stale cleanup:     $EVEJS_REPO/evejs-stale-process-cleanup.sh
Runtime helper:    $EVEJS_REPO/.evejs-linux-tools/evejs-linux-lu-compat.py (stock-state verifier)
Runtime mode:      $FINAL_LU_DETECTION
Host toolchain:    conventional Linux only
SteamOS changes:   NONE (portable user-space runtime)
Mods directory:    $EVEJS_REPO/mods

Mod convention:
  mods/<mod-name>/loader.js

The launcher discovers ordinary immediate mods/*/loader.js and supplies them through
Node --require before the normal EveJS server entry point. $( if (( LU_MODE )); then echo "This is a Living Universe install (LU $LU_RELEASE). Update it with this Setup (Update) or when the launcher offers it; LU's own tool is tools/lu-update.js."; else echo "This Stock-only install does not contain Living Universe. Living Universe (older loader/X-Patch) and unknown source states fail closed."; fi)
EOF

ok "Launcher installed: $EVEJS_REPO/evejs-linux-launcher.sh"

# Optional desktop entry
if (( ! ARG_NO_DESKTOP )); then
    if ui_yesno "Create application shortcut?" "Create an application-menu shortcut for this EveJS installation?"; then
        mkdir -p "$HOME/.local/share/applications"
        DESKTOP_FILE="$HOME/.local/share/applications/evejs-${EVEJS_VERSION}-${PREFIX_HASH}.desktop"
        cat > "$DESKTOP_FILE" <<EOF
[Desktop Entry]
Type=Application
Name=$( (( LU_MODE )) && echo "Living Universe $LU_RELEASE" || echo "EveJS $EVEJS_VERSION" )
Comment=Local EveJS server + EVE client
Exec=/bin/bash "$EVEJS_REPO/evejs-linux-launcher.sh"
Terminal=true
Categories=Game;
StartupNotify=false
EOF
        chmod +x "$DESKTOP_FILE"
        command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$HOME/.local/share/applications" >/dev/null 2>&1 || true
        ok "Application shortcut created."
    fi
fi

FINAL="Installation complete.

EveJS:
$EVEJS_REPO

Launcher:
$EVEJS_REPO/evejs-linux-launcher.sh

Stale-process cleanup:
$EVEJS_REPO/evejs-stale-process-cleanup.sh

Steam Proton:
$(basename "$PROTON_DIR")

Market:
$MARKET_LABEL

Runtime mode:
$FINAL_LU_DETECTION

Mods:
$EVEJS_REPO/mods/<mod-name>/loader.js

On SteamOS the launcher uses unprivileged localhost port 8443 and never asks
for sudo or changes the operating system. Conventional Linux retains the
established port-443 behavior."

ui_info "EveJS installation complete" "$FINAL"

if (( ! ARG_NO_LAUNCH )); then
    if ui_yesno "Launch EveJS now?" "Start the new EveJS Linux launcher now?"; then
        exec "$EVEJS_REPO/evejs-linux-launcher.sh"
    fi
fi

printf '\n%s\n' "$FINAL"

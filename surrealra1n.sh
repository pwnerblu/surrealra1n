#!/bin/bash
CURRENT_VERSION="v2.4 beta 5"

if [ "$EUID" -eq 0 ]; then
  echo "ERROR: Do not run this script with sudo or as root."
  exit 1
fi

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

clear

IPSW_PATH=""
IPSW_PATH_LATEST=""
SHSH_PATH=""
dfu_instructions=""
restorefiles_remake=""
VERSION=""
BUILD=""
VERSION_LATEST=""
BREW_MIN="15.0"
outdated=""
override_because_mini4_16="0"
do_not_use_libdmg_apfs="0" # 0 = libdmg-apfs (apfs-tool, default), 1 = DEPRECATED linux-apfs-rw

# Command line flags
for arg in "$@"; do
    case "$arg" in
        --legacy-apfs-handling)
            # DEPRECATED: use the linux-apfs-rw kernel module instead of libdmg-apfs
            do_not_use_libdmg_apfs="1"
            ;;
        *)
            echo "[!] Unknown option: $arg (ignored)"
            ;;
    esac
done

set -euo pipefail

error_handler() {
    local exit_code=$?
    local failed_command="${BASH_COMMAND:-unknown}"
    local line_number="${BASH_LINENO[0]:-unknown}"
    local script_file="${BASH_SOURCE[1]:-$0}"
    # Strip escape sequences from failed command to prevent terminal corruption
    failed_command=$(printf '%s' "$failed_command" | sed 's/\x1b\[[0-9;]*[a-zA-Z]//g' | tr -d '\r' | head -c 512)

    {
        echo "[!] surrealra1n has crashed due to an issue"
        echo "[!] Exit code: $exit_code"
        echo "[!] Script: $script_file"
        echo "[!] Line: $line_number"
        echo "[!] Failed command: $failed_command"
        echo
        echo "[!] It is recommended to report this issue here:"
        echo "    https://github.com/pwnerblu/surrealra1n/issues"
        echo "Here's the recommended way to report this:"
        echo "Title should be a brief and clear summary of the issue you are trying to report"
        echo "Issue description should mention all relevant details to such issue if possible, and also a full terminal log attached."
        echo "[!] Issues THAT DO NOT CONTAIN PROPER LOGS, DETAILS, OR ANYTHING RELEVANT, WILL BE CLOSED AS INVALID."
        echo 
        echo "[!] To attach this log into your issue, do the following:"
        if [[ "${dist:-0}" == 3 || "${dist:-0}" == 4 ]]; then
            echo "Cmd + A -> Cmd + C, then paste the entire log into your issue you're opening"
        else
            echo "Ctrl + Shift + A -> Ctrl + Shift + C, then paste the entire log into the issue you're opening"
        fi
    } 2>/dev/null || true

    exit "$exit_code"
}

trap 'error_handler $LINENO' ERR

# Download a file with retry and validate it's not an HTML error page
# Usage: download_with_retry <url> <output_path> [min_size_bytes]
download_with_retry() {
    local url="$1"
    local output="$2"
    local min_size="${3:-1024}"
    local max_attempts=3
    local attempt=1
    while [[ $attempt -le $max_attempts ]]; do
        set +e
        curl -L -f -o "$output" "$url" 2>/dev/null
        local curl_exit=$?
        set -e
        if [[ $curl_exit -eq 0 ]] && [[ -f "$output" ]]; then
            local file_size
            file_size=$(wc -c < "$output" | tr -d ' ')
            if [[ $file_size -ge $min_size ]]; then
                # Check if file is HTML (GitHub error page)
                if file "$output" 2>/dev/null | grep -qi "text\|html\|ascii"; then
                    local head_bytes
                    head_bytes=$(head -c 64 "$output" 2>/dev/null)
                    if echo "$head_bytes" | grep -qi "<!doctype\|<html\|<head"; then
                        echo "[!] Warning: $output appears to be an HTML page, retrying... (attempt $attempt/$max_attempts)"
                        rm -f "$output"
                        attempt=$((attempt + 1))
                        sleep 2
                        continue
                    fi
                fi
                return 0
            else
                echo "[!] Warning: $output is too small (${file_size} bytes, minimum ${min_size}), retrying... (attempt $attempt/$max_attempts)"
                rm -f "$output"
            fi
        else
            echo "[!] Warning: Failed to download $output (curl exit $curl_exit), retrying... (attempt $attempt/$max_attempts)"
            rm -f "$output"
        fi
        attempt=$((attempt + 1))
        sleep 2
    done
    echo "[!] Error: Failed to download $output after $max_attempts attempts"
    return 0
}

echo "Your surrealra1n version: $CURRENT_VERSION"
# Request sudo password upfront
echo "Enter your user password when prompted to"
sudo -v || exit 1

sudo rm -rf "tmp"
sudo rm -rf "tmp1"
sudo rm -rf "tmp2"
sudo rm -rf "tmp3"
sudo rm -rf "work"
sudo rm -rf "tarwork"

dist=0

JAILBREAK=0

DISTRO="Unsupported"
ARCH="$(uname -m)"

# macOS detection
if [[ "$(uname)" == "Darwin" ]]; then
    DISTRO="macOS"
    if [[ "$ARCH" == "arm64" ]]; then
        echo "You are running surrealra1n on an Apple Silicon Mac."
        dist=3
        echo
    elif [[ "$ARCH" == "x86_64" ]]; then
        echo "You are running surrealra1n on Intel macOS."
        dist=4
        echo
    fi
# Linux detection
elif [[ -r /etc/os-release ]]; then
    . /etc/os-release

    if [[ "$ID" == "arch" || "${ID_LIKE:-}" == *arch* ]]; then
        DISTRO="Arch"
        dist=2
    elif [[ "$ID" == "debian" || "${ID_LIKE:-}" == *debian* ]]; then
        DISTRO="Debian"
        dist=1
        read -n 1 -s -r -p "Press any key to continue"
    elif [[ "$ID" == "fedora" || "${ID_LIKE:-}" == *fedora* || "${ID_LIKE:-}" == *rhel* ]]; then
        DISTRO="Fedora"
        dist=5
        read -n 1 -s -r -p "Press any key to continue"
    # generic Linux fallback
    elif command -v apt-get &>/dev/null; then
        DISTRO="Debian"
        dist=1
        echo "Unrecognized distro; treating as Debian-based (apt-get detected)."
        read -n 1 -s -r -p "Press any key to continue"
    elif command -v pacman &>/dev/null; then
        DISTRO="Arch"
        dist=2
        echo "Unrecognized distro; treating as Arch-based (pacman detected)."
    elif command -v dnf &>/dev/null; then
        DISTRO="Fedora"
        dist=5
        echo "Unrecognized distro; treating as Fedora-based (dnf detected)."
        read -n 1 -s -r -p "Press any key to continue"
    elif command -v zypper &>/dev/null; then
        DISTRO="Fedora"
        dist=5
        echo "Unrecognized distro; treating as Fedora-based (zypper detected, using dnf flow)."
        read -n 1 -s -r -p "Press any key to continue"
    fi
fi

if [[ $do_not_use_libdmg_apfs == 1 ]]; then
    if [[ $dist == 1 || $dist == 2 || $dist == 5 ]]; then
        echo ""
        echo "WARNING: --legacy-apfs-handling was passed, linux-apfs-rw will be used instead of libdmg-apfs."
        echo "WARNING: Linux-apfs-rw implementation is DEPRECATED and will no longer get support."
        echo "WARNING: It is scheduled to be removed eventually."
        echo "         Relaunch surrealra1n without --legacy-apfs-handling to use libdmg-apfs instead."
        echo ""
        read -p "Press enter to continue"
    elif [[ $dist == 3 || $dist == 4 ]]; then
        echo "NOTE: --legacy-apfs-handling has no effect on macOS (hdiutil is always used)."
    fi
fi

if [[ $dist == 3 || $dist == 4 ]]; then
    # prevent finder from annoying you
    killall -STOP AMPDevicesAgent AMPDeviceDiscoveryAgent MobileDeviceUpdater 2>/dev/null || true
fi

# Run macOS version check only if you're on macOS, should fix Linux
if [[ $dist == 3 || $dist == 4 ]]; then
    macmodel=$(sysctl -n hw.model) 

    # Outdated macOS ver check
    macos_ver=$(sw_vers -productVersion) 
fi

if [[ $dist == 3 || $dist == 4 ]]; then
    if [[ "$(printf '%s\n' "10.15" "$macos_ver" | sort -V | head -n1)" == "10.15" ]]; then
        echo "Your macOS version $macos_ver is supported."
    else
        echo "surrealra1n only supports macOS 10.15 and later."
        exit 1
    fi
fi

if [[ $dist == 3 || $dist == 4 ]]; then
    # Check for Xcode Command Line Tools
    if ! xcode-select -p &>/dev/null; then
        echo "Xcode Command Line Tools are not installed. Installing..."
        xcode-select --install
        echo "Please re-run surrealra1n after the installation completes."
        exit 1
    else
        echo "Xcode Command Line Tools are installed."
    fi

    # Check if either Homebrew or MacPorts is installed. brew is prioritized, might be worth changing this though.
   
    if command -v brew &>/dev/null; then
        echo "Using Homebrew"
        darwin_package_manager=1
        if [[ "$(printf '%s\n' "$BREW_MIN" "$macos_ver" | sort -V | head -n1)" != "$BREW_MIN" ]]; then
            echo "Using Homebrew is not recommended on your macOS version ($macos_ver)."
        fi
        # Need to see if there's a way of doing this that doesn't prompt the user on every start
        if command -v port &>/dev/null; then
            read -r -p "Use MacPorts instead? [y/n] " yn
            if [[ $yn =~ ^[yY] ]]; then
                darwin_package_manager=2
            fi
        fi
    elif command -v port &>/dev/null; then
        echo "Using MacPorts"
        darwin_package_manager=2
    else
        echo "No package manager installed. Please install Homebrew or MacPorts."
        if [[ $dist == 3 ]] && [[ "$(printf '%s\n' "$BREW_MIN" "$macos_ver" | sort -V | head -n1)" == "$BREW_MIN" ]]; then
            echo "Homebrew is recommended on this Mac: https://brew.sh"
            echo "You can also use MacPorts: https://macports.org"
        else
            echo "MacPorts is recommended on this Mac: https://macports.org"
        fi
        exit 1
    fi

    # Install dependencies using either brew or port. Both package managers conveniently use the same names for each package.
    DEPS=("libimobiledevice" "libirecovery" "binutils" "libusb" "jq" "aria2")
    if [[ $darwin_package_manager -eq 1 ]]; then
       for dep in "${DEPS[@]}"; do
           if ! brew list "$dep" &>/dev/null; then
               echo "[$dep] is not installed. Installing..."
               brew install "$dep"
           else
               echo "[$dep] is installed."
           fi
       done
    else
       for dep in "${DEPS[@]}"; do
       if ! port installed | grep "$dep" &>/dev/null; then
           echo "[$dep] is not installed. Installing..."
           sudo port -N install "$dep"
           else
           echo "[$dep] is installed."
           fi
       done
    fi
fi  


# Check for Rosetta 2 (Apple Silicon only)
if [[ $dist == 3 ]]; then
    if ! /usr/bin/pgrep -q oahd; then
        echo "Rosetta 2 is not installed. Installing..."
        softwareupdate --install-rosetta --agree-to-license
    else
        echo "Rosetta 2 is installed."
    fi
fi

# Unsupported check
if [[ "$DISTRO" == "Unsupported" ]]; then
    echo "Unsupported Linux distribution."
    echo "Could not detect a compatible package manager (apt-get, pacman, dnf, or zypper)."
    echo "This script only supports Debian-based, Arch-based, Fedora-based and macOS systems."
    exit 1
fi

echo "Detected distro family: $DISTRO"

if [[ $dist == 3 || $dist == 4 ]]; then
    zenity="./bin/zenity"
else
    zenity="zenity"
fi

pick_file() {
    local p
    p=$($zenity --file-selection --title="$1" 2>/dev/null) || true
    if [[ -z "$p" ]]; then
        read -e -r -p "$1 - enter absolute path (blank to cancel): " p </dev/tty
    fi
    echo "$p"
}


# Dependency check
echo "Checking for required dependencies..."

if [[ $dist == 1 ]]; then
    DEPENDENCIES=(libusb-1.0-0-dev libusbmuxd-tools libimobiledevice-utils usbmuxd zenity git curl make gcc python3-pip python3-usb jq bc aria2)
    MISSING_PACKAGES=()

    for pkg in "${DEPENDENCIES[@]}"; do
        if ! dpkg -s "$pkg" &>/dev/null; then
            MISSING_PACKAGES+=("$pkg")
        fi
    done

    if [ ${#MISSING_PACKAGES[@]} -ne 0 ]; then
        echo "Missing packages detected: ${MISSING_PACKAGES[*]}"
        echo "Installing missing dependencies..."
        sudo apt update || true # issue workarounds
        sudo apt install -y "${MISSING_PACKAGES[@]}" || true # issue workarounds
    else
        echo "All dependencies are installed." 
    fi
elif [[ $dist == 2 ]]; then
    DEPENDENCIES=(libusb libusbmuxd libimobiledevice usbmuxd zenity git curl make gcc base-devel python-pip jq bc aria2)
    MISSING_PACKAGES=()


    for pkg in "${DEPENDENCIES[@]}"; do
        if ! pacman -Qi "$pkg" &>/dev/null; then
            MISSING_PACKAGES+=("$pkg")
        fi
    done

    if [ ${#MISSING_PACKAGES[@]} -ne 0 ]; then
        echo "Missing packages detected: ${MISSING_PACKAGES[*]}"
        echo "Installing missing dependencies..."
        sudo pacman -Syu --needed "${MISSING_PACKAGES[@]}"
    else
        echo "All dependencies are already installed."
    fi
elif [[ $dist == 5 ]]; then
    DEPENDENCIES=(libusb1-devel usbmuxd libimobiledevice-utils zenity git curl make gcc python3-pip python3-pyusb jq bc aria2)
    MISSING_PACKAGES=()

    for pkg in "${DEPENDENCIES[@]}"; do
        if ! rpm -q "$pkg" &>/dev/null; then
            MISSING_PACKAGES+=("$pkg")
        fi
    done

    if [ ${#MISSING_PACKAGES[@]} -ne 0 ]; then
        echo "Missing packages detected: ${MISSING_PACKAGES[*]}"
        echo "Installing missing dependencies..."
        sudo dnf install -y "${MISSING_PACKAGES[@]}"
    else
        echo "All dependencies are already installed."
    fi
elif [[ "$DISTRO" == "unknown" ]]; then
    echo "Unsupported Linux distribution."
    echo "This script only supports Debian-based, Arch-based, Fedora-based and macOS systems."
    exit 1
fi

#
stat_size() {
    if stat -c %s "$1" >/dev/null 2>&1; then
        stat -c %s "$1"     # Linux (GNU)
    else
        stat -f %z "$1"     # macOS / BSD
    fi
}

find_dmg() {
    dir="$1"          # directory to search
    mode="$2"         # smallest | largest
    max_size="${3:-}"     # optional (bytes)

    find "$dir" -type f -name '*.dmg' ! -name '._*' -print |
    while IFS= read -r f; do
        size=$(stat_size "$f") || continue
        if [[ -n "$max_size" && "$size" -ge "$max_size" ]]; then
            continue
        fi
        printf '%s %s\n' "$size" "$f"
    done |
    if [[ "$mode" == "smallest" ]]; then
        sort -n
    else
        sort -nr
    fi |
    head -n 1 |
    cut -d' ' -f2-
}

find_dmg_arm64e() {
    dir="$1"          # directory to search
    mode="$2"         # smallest | largest
    max_size="${3:-}"     # optional (bytes)

    find "$dir" -type f -name '*.dmg*' ! -name '._*' -print |
    while IFS= read -r f; do
        size=$(stat_size "$f") || continue
        if [[ -n "$max_size" && "$size" -ge "$max_size" ]]; then
            continue
        fi
        printf '%s %s\n' "$size" "$f"
    done |
    if [[ "$mode" == "smallest" ]]; then
        sort -n
    else
        sort -nr
    fi |
    head -n 1 |
    cut -d' ' -f2-
}

# boot file error handling improvements

require_file() {
    if [[ ! -f "$1" ]]; then
        echo "[!] Required file missing: $1"
        exit 1
    fi
}

require_dir() {
    if [[ ! -d "$1" ]]; then
        echo "[!] Required directory missing: $1"
        exit 1
    fi
}

verify_checksum() {
    local file_path=$1
    local md5_expected=$2
    local sha1_expected=$3
    
    # Try MD5 first if available
    if [ -n "$md5_expected" ] && [ "$md5_expected" != "null" ]; then
        echo "Verifying MD5 checksum..."
        local local_md5=$(md5sum "$file_path" | awk '{print $1}')
        if [ "$local_md5" = "$md5_expected" ]; then
            echo "MD5 checksum verified successfully!"
            return 0
        else
            echo "Error: MD5 checksum mismatch!" >&2
            echo "Expected: $md5_expected" >&2
            echo "Actual: $local_md5" >&2
            return 1
        fi
    fi
    
    # Fall back to SHA1 if MD5 is not available
    if [ -n "$sha1_expected" ] && [ "$sha1_expected" != "null" ]; then
        echo "MD5 not available, verifying SHA1 checksum..."
        local local_sha1=$(sha1sum "$file_path" | awk '{print $1}')
        if [ "$local_sha1" = "$sha1_expected" ]; then
            echo "SHA1 checksum verified successfully!"
            return 0
        else
            echo "Error: SHA1 checksum mismatch!" >&2
            echo "Expected: $sha1_expected" >&2
            echo "Actual: $local_sha1" >&2
            return 1
        fi
    fi
    
    echo "Warning: No valid checksums available for verification" >&2
    return 0
}

fetch_firmware() {
    if [[ $1 == "18A5342e" ]] && [[ $IDENTIFIER == iPhone11* || $IDENTIFIER == iPad11* || $IDENTIFIER == iPhone10* ]]; then
        local json_url="https://remedgit.github.io/files/14b4.json"
        local json
        local url
        json=$(curl -s -H 'Accept: application/json' "$json_url") || {
            echo "Error: Failed to fetch data from $json_url" >&2
            return 1
        }
        if ! echo "$json" | jq empty 2>/dev/null; then
            echo "Error: Invalid JSON data" >&2
            return 1
        fi
        url=$(echo "$json" | jq -r --arg dev "$IDENTIFIER" '.[] | select(.devices | index($dev)) | .url' | head -1)
        if [ -z "$url" ] || [ "$url" = "null" ]; then
            echo "Error: Firmware not found for device '$IDENTIFIER'" >&2
            return 1
        fi

        mkdir -p firmware_downloads/$IDENTIFIER
        IPSW_PATH="firmware_downloads/$IDENTIFIER/18A5342e.ipsw"

        if [ -f "$IPSW_PATH" ]; then
            echo "IPSW file already exists at $IPSW_PATH"
            echo "Skipping download..."
            rm -rf work/BuildManifest.plist
            unzip -j "$IPSW_PATH" "BuildManifest.plist" -d work
            BUILD=$(grep -A1 "ProductBuildVersion" work/BuildManifest.plist | grep -o '<string>[^<]*</string>' | head -1 | sed 's/<[^>]*>//g')
            VERSION=$(grep -A1 "ProductVersion" work/BuildManifest.plist | grep -o '<string>[^<]*</string>' | head -1 | sed 's/<[^>]*>//g')
            return 0
        fi

        echo "Downloading firmware..."
        echo "Source: $url"
        echo "Downloading to $IPSW_PATH"

        if command -v aria2c >/dev/null 2>&1; then
            echo "Using aria2c with 16 connections for faster download..."
            aria2c -x 16 -s 16 -o "$IPSW_PATH" $url || {
                echo "Error: Download failed (aria2c)" >&2
                return 1
            }
        else
            echo "aria2c not found, using curl..."
            curl -L -o "$IPSW_PATH" $url || {
                echo "Error: Download failed (curl)" >&2
                return 1
            }
        fi

        echo "Download complete."
        rm -rf work/BuildManifest.plist
        unzip -j "$IPSW_PATH" "BuildManifest.plist" -d work
        BUILD=$(grep -A1 "ProductBuildVersion" work/BuildManifest.plist | grep -o '<string>[^<]*</string>' | head -1 | sed 's/<[^>]*>//g')
        VERSION=$(grep -A1 "ProductVersion" work/BuildManifest.plist | grep -o '<string>[^<]*</string>' | head -1 | sed 's/<[^>]*>//g')
        return 0
    elif [[ $override_because_mini4_16 == 1 ]] && [[ $IDENTIFIER == iPad5,1 ]]; then
        mkdir -p firmware_downloads/$IDENTIFIER
        IPSW_PATH="firmware_downloads/$IDENTIFIER/$download_version.ipsw"

        if [ -f "$IPSW_PATH" ]; then
            echo "IPSW file already exists at $IPSW_PATH"
            echo "Skipping download..."
            rm -rf work/BuildManifest.plist
            unzip -j "$IPSW_PATH" "BuildManifest.plist" -d work
            BUILD=$(grep -A1 "ProductBuildVersion" work/BuildManifest.plist | grep -o '<string>[^<]*</string>' | head -1 | sed 's/<[^>]*>//g')
            VERSION=$(grep -A1 "ProductVersion" work/BuildManifest.plist | grep -o '<string>[^<]*</string>' | head -1 | sed 's/<[^>]*>//g')
            return 0
        fi
        if [[ $download_version == 16.0b2 ]]; then
            url="https://updates.cdn-apple.com/2022SummerSeed/fullrestores/012-26209/175A6A7C-6E52-438A-8326-FC9DFEBB4E20/iPad_64bit_TouchID_ASTC_16.0_20A5303i_Restore.ipsw"
        elif [[ $download_version == 16.1 ]]; then
            url="https://updates.cdn-apple.com/2022FallFCS/fullrestores/012-93170/0E98AA01-052C-470B-9A14-7D610C1A97C6/iPad_64bit_TouchID_ASTC_16.1_20B82_Restore.ipsw"
        elif [[ $download_version == 16.1.1 ]]; then
            url="https://updates.cdn-apple.com/2022FallFCS/fullrestores/012-96729/5F958E1B-4510-4755-B4C0-8AC5ED286F73/iPad_64bit_TouchID_ASTC_16.1.1_20B101_Restore.ipsw"
        fi

        echo "Downloading firmware..."
        echo "Source: $url"
        echo "Downloading to $IPSW_PATH"

        if command -v aria2c >/dev/null 2>&1; then
            echo "Using aria2c with 16 connections for faster download..."
            aria2c -x 16 -s 16 -o "$IPSW_PATH" $url || {
                echo "Error: Download failed (aria2c)" >&2
                return 1
            }
        else
            echo "aria2c not found, using curl..."
            curl -L -o "$IPSW_PATH" $url || {
                echo "Error: Download failed (curl)" >&2
                return 1
            }
        fi
    fi
    
    local version_request="$1"
    local api_url="https://api.ipsw.me/v4/ipsw/device/$IDENTIFIER"
    local json
    local filter
    local url md5 identifier2 version2 buildid filesize sha256 sha1 is_signed
    json=$(curl -s -H 'accept: application/json' "$api_url")
    if [ -z "$json" ]; then
        echo "Error: API returned empty content" >&2
        return 1
    fi
    if ! echo "$json" | jq empty 2>/dev/null; then
        echo "Error: API returned invalid JSON, content:" >&2
        echo "$json" | head -n 10 >&2
        return 1
    fi
    filter='first(.firmwares[] | select(.version == "'"$version_request"'"))'
    url=$(echo "$json" | jq -r "$filter | .url")
    md5=$(echo "$json" | jq -r "$filter | .md5sum")
    identifier2=$(echo "$json" | jq -r "$filter | .identifier")
    version2=$(echo "$json" | jq -r "$filter | .version")
    buildid=$(echo "$json" | jq -r "$filter | .buildid")
    filesize=$(echo "$json" | jq -r "$filter | .filesize")
    sha256=$(echo "$json" | jq -r "$filter | .sha256sum")
    sha1=$(echo "$json" | jq -r "$filter | .sha1sum")
    is_signed=$(echo "$json" | jq -r "$filter | .signed")
    # b to gb
    filesize=$(echo "scale=2; $filesize / 1024 / 1024 / 1024" | bc)

    if [ -z "$url" ] || [ "$url" = "null" ]; then
        echo "Error: Firmware not found (IDENTIFIER: %s, version: %s)" >&2
        return 1
    fi
    
    mkdir -p firmware_downloads/$IDENTIFIER
    local ipsw_file="firmware_downloads/$IDENTIFIER/${version2}.ipsw"

    # Check if file already exists
    if [ -f "$ipsw_file" ]; then
        echo "IPSW file already exists at $ipsw_file"
        echo "Verifying integrity..."
        if verify_checksum "$ipsw_file" "$md5" "$sha1"; then
            echo "File integrity verified. Skipping download."
            return 0
        else
            echo "File integrity check failed. Re-downloading..."
            rm -f "$ipsw_file"
        fi
    fi
    #if [[ $version2 == $LATEST_VERSION ]]; then
    #    echo "IPSW is latest, redirecting path"
    #    IPSW_PATH_LATEST="firmware_downloads/$IDENTIFIER/$LATEST_VERSION.ipsw"
    #fi

    echo
    echo "Information:"
    echo "Identifier: $identifier2"
    echo "Version: $version2"
    echo "BuildID: $buildid"
    echo "sha1sum: $sha1"
    echo "md5sum: $md5"
    echo "sha256sum: $sha256"
    echo "Filesize: $filesize GB"
    echo "Is signed: $is_signed"
    echo "URL: $url"

    echo
    read -p "Firmware details are listed above. Press Enter to proceed with download."

    echo "Downloading firmware..."
    echo "Source: $url"
    echo "Downloading to $ipsw_file"

    if command -v aria2c >/dev/null 2>&1; then
        echo "Using aria2c with 16 connections for faster download..."
        aria2c -x 16 -s 16 -o "$ipsw_file" $url || {
            echo "Error: Download failed (aria2c)" >&2
            return 1
        }
    else
        echo "aria2c not found, using curl..."
        curl -L -o "$ipsw_file" $url || {
            echo "Error: Download failed (curl)" >&2
            return 1
        }
    fi

    echo "Download complete."
    
    if ! verify_checksum "$ipsw_file" "$md5" "$sha1"; then
        rm -f "$ipsw_file"
        return 1
    fi

    echo "File saved to: $ipsw_file"
    return 0
}

ipsw_selector(){
    echo "Please select a method to obtain the $1 ipsw."
    echo "1. Select an IPSW file"
    echo "2. Download an IPSW file Online"
    echo "3. Exit"
    read -p "Please input an option (1-3): " fw_select_opts
    if [[ $fw_select_opts == 1 ]]; then
        if [[ $1 == "target" ]]; then
            IPSW_PATH=$(pick_file "Select an IPSW file")
            if [[ -z "$IPSW_PATH" ]]; then
                echo "No IPSW selected. Aborting."
                exit 1
            fi
            rm -rf work/BuildManifest.plist
            unzip -j "$IPSW_PATH" "BuildManifest.plist" -d work
            BUILD=$(grep -A1 "ProductBuildVersion" work/BuildManifest.plist | grep -o '<string>[^<]*</string>' | head -1 | sed 's/<[^>]*>//g')
            VERSION=$(grep -A1 "ProductVersion" work/BuildManifest.plist | grep -o '<string>[^<]*</string>' | head -1 | sed 's/<[^>]*>//g')
        elif [[ $1 == "base" ]]; then
            IPSW_PATH_LATEST=$(pick_file "Select iOS $LATEST_VERSION IPSW file")
            if [[ -z "$IPSW_PATH_LATEST" ]]; then
                echo "No IPSW selected. Aborting."
                exit 1
            fi
            rm -rf work/BuildManifest.plist
            unzip -j "$IPSW_PATH_LATEST" "BuildManifest.plist" -d work
            VERSION_LATEST=$(grep -A1 "ProductVersion" work/BuildManifest.plist | grep -o '<string>[^<]*</string>' | head -1 | sed 's/<[^>]*>//g')
            if [[ $VERSION_LATEST != $LATEST_VERSION ]]; then
                echo "Invalid IPSW. You must select IPSW for iOS $LATEST_VERSION, not iOS $VERSION_LATEST"
                exit 1
            fi
        elif [[ $1 == "donor" ]]; then
            IPSW_PATH_DONOR=$(pick_file "Select an IPSW file")
            if [[ -z "$IPSW_PATH_DONOR" ]]; then
                echo "No IPSW selected. Aborting."
                exit 1
            fi
            rm -rf work/BuildManifest.plist
            unzip -j "$IPSW_PATH_DONOR" "BuildManifest.plist" -d work
            VERSION_DONOR=$(grep -A1 "ProductVersion" work/BuildManifest.plist | grep -o '<string>[^<]*</string>' | head -1 | sed 's/<[^>]*>//g')
        fi
    elif [[ $fw_select_opts == 2 ]]; then
        if [[ $1 == "target" ]]; then
            if [[ $IDENTIFIER == iPhone11* || $IDENTIFIER == iPad11* || $IDENTIFIER == iPhone10* ]]; then
                echo "If you want to Download iOS14.0 beta4(18A5342e) IPSW, Please enter 18A5342e below"
            fi
            if [[ $override_because_mini4_16 == 1 ]] && [[ $IDENTIFIER == iPad5,1 ]]; then
                read -p "Which 16.x version would you like to download: " download_version
                if [[ $download_version != 16.* ]]; then
                    echo "Version inputted is not 16.x!"
                    echo "Not continuing!"
                    exit 1
                fi
            else
                read -p "Which version would you like to download: " download_version
            fi
            fetch_firmware $download_version
            IPSW_PATH="firmware_downloads/$IDENTIFIER/${download_version}.ipsw"
            rm -rf work/BuildManifest.plist
            unzip -j "$IPSW_PATH" "BuildManifest.plist" -d work
            BUILD=$(grep -A1 "ProductBuildVersion" work/BuildManifest.plist | grep -o '<string>[^<]*</string>' | head -1 | sed 's/<[^>]*>//g')
            VERSION=$(grep -A1 "ProductVersion" work/BuildManifest.plist | grep -o '<string>[^<]*</string>' | head -1 | sed 's/<[^>]*>//g')
        elif [[ $1 == "base" ]]; then
            fetch_firmware $LATEST_VERSION
            IPSW_PATH_LATEST="firmware_downloads/$IDENTIFIER/$LATEST_VERSION.ipsw"
            rm -rf work/BuildManifest.plist
            unzip -j "$IPSW_PATH_LATEST" "BuildManifest.plist" -d work
            VERSION_LATEST=$(grep -A1 "ProductVersion" work/BuildManifest.plist | grep -o '<string>[^<]*</string>' | head -1 | sed 's/<[^>]*>//g')
        fi
    elif [[ $fw_select_opts == 3 ]]; then
        exit 0
    fi
}

#

echo "Checking for updates..."
rm -rf update/latest.txt
curl -L -o update/latest.txt https://github.com/pwnerblu/surrealra1n/raw/refs/heads/development/update/latest.txt
LATEST_VERSION=$(head -n 1 "update/latest.txt" | tr -d '\r\n')
RELEASE_NOTES=$(awk '/^RELEASE NOTES:/{flag=1; next} flag' "update/latest.txt")

if [[ $LATEST_VERSION != $CURRENT_VERSION ]]; then
    echo "A new version of surrealra1n is available: $LATEST_VERSION"
    echo "RELEASE NOTES:"
    echo "$RELEASE_NOTES"
    echo ""
    echo "It is strongly recommended to update to get the latest features + bug fixes."
    read -p "Would you like to update now? (y/n): " update
    if [[ $update == y || $update == Y ]]; then
        rm -rf "updatefiles"
        mkdir updatefiles
        rm -rf "updatefiles/repo"
        git clone --branch development https://github.com/pwnerblu/surrealra1n updatefiles/repo --recursive
        if [[ ! -d updatefiles/repo ]]; then
            echo "Failed to clone repository."
            exit 1
        fi
        rm -rf "surrealra1n.old"
        mkdir -p surrealra1n.old # make folder to back up old surrealra1n installation
        echo "$CURRENT_VERSION" > surrealra1n.old/oldversion.txt
        echo "Backing up your current surrealra1n installation..."
        mv -v bin surrealra1n.old/
        mv -v futurerestore surrealra1n.old/
        mv -v keys surrealra1n.old/
        mv -v surrealra1n.sh surrealra1n.old/
        rm -rf "bin"
        rm -rf "futurerestore"
        rm -rf "keys"
        echo "Copying new files..."
        cp -av updatefiles/repo/. ./
        chmod +x surrealra1n.sh

        rm -rf "updatefiles"
        echo "surrealra1n has been updated! Please run the script again"
        exit 0
    else
        echo "You have declined the update."
        echo "This version of surrealra1n is no longer supported, so it is recommended to update as soon as possible."
        outdated=1
        read -p "Press enter to continue"
    fi
else
    echo "surrealra1n is up to date."
    sleep 1
fi

echo "Checking for existing binaries..."

#!/bin/bash

# Check if all required binaries exist
if [[ -f "./bin/img4" && \
      -f "./bin/img4tool" && \
      -f "./bin/irecovery" && \
      -f "./bin/kairos" && \
      -f "./bin/kerneldiff" && \
      -f "./bin/KPlooshFinder" && \
      -f "./bin/gaster" && \
      -f "./bin/Kernel64Patcher" && \
      -f "./bin/Kernel64Patcher2" && \
      -f "./bin/dmg" && \
      -f "./bin/pzb" && \
      -f "./bin/iBoot64Patcher" && \
      -f "./bin/asr64_patcher" && \
      -f "./bin/ipx_restored_patcher" && \
      -f "./bin/restored_external64_patcher" && \
      -f "./bin/restoredpatcher" && \
      -f "./bin/hfsplus" && \
      -f "./bin/tsschecker" && \
      -f "./bin/ipatcher" && \
      -f "./bin/iproxy" && \
      -f "./bin/dtree_patcher" && \
      -f "./bin/sshpass" && \
      -f "./bin/dsc64patcher" && \
      -f "./bin/idevicerestore" && \
      -f "./bin/ldid" && \
      -f "./activate.sh" && \
      -f "./backup.sh" && \
      -f "./futurerestore/futurerestore" ]]; then
    echo "Found necessary binaries."
elif [[ $dist == 3 ]]; then
    echo "Binaries do not exist"
    echo "Downloading binaries..."

    mkdir -p bin futurerestore

    curl -L -o bin/img4 https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/img4
    curl -L -o bin/img4tool https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/img4tool
    curl -L -o bin/pzb https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/pzb
    curl -L -o bin/KPlooshFinder https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/KPlooshFinder
    curl -L -o bin/dsc64patcher https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/dsc64patcher
    curl -L -o bin/kerneldiff https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/kerneldiff
    # kerneldiff modified
    curl -L -o kerneldiff.c https://gist.githubusercontent.com/pwnerblu/46021f9d633d579bf9e950f66679e37c/raw/93fc81591cfb4b04b5fab13144f68d877a42769d/kerneldiff.c
    gcc kerneldiff.c -o bin/kerneldiff2
    rm -rf kerneldiff.c
    git clone https://github.com/pwnerblu/ipadmini4-ipados16-patches -b ios18-work
    gcc ipadmini4-ipados16-patches/pmuhax.c -o bin/pmupatcher
    gcc ipadmini4-ipados16-patches/sandboxpatcher.c -o bin/sbxpatcher
    gcc ipadmini4-ipados16-patches/touch-kextfix.c -o bin/mtkextpatcher
    gcc ipadmini4-ipados16-patches/wlanhashfix.c -o bin/wlanhashfix
    gcc ipadmini4-ipados16-patches/agxextractor.c -o bin/agxextractor
    gcc ipadmini4-ipados16-patches/agxextractor17.c -o bin/agxextractor17
    gcc ipadmini4-ipados16-patches/agxextractor18.c -o bin/agxextractor18
    gcc ipadmini4-ipados16-patches/trustcachefix.c -o bin/trustcachefix
    gcc ipadmini4-ipados16-patches/trm.c -o bin/trmdisable
    gcc ipadmini4-ipados16-patches/locationdpatcher.c -o bin/locationdpatcher
    gcc ipadmini4-ipados16-patches/oscardpatcher.c -o bin/oscardpatcher
    cc -O2 -Wall -Wextra -Werror ipadmini4-ipados16-patches/launchdhax.c -framework CoreFoundation -o bin/oscarlaunchd
    gcc ipadmini4-ipados16-patches/kextport/kextport-tvos.c -o bin/kextport-tvos
    gcc ipadmini4-ipados16-patches/metallibpatcher.c -o bin/metallibpatcher
    gcc ipadmini4-ipados16-patches/passcodepatcher.c -o bin/passcodepatcher
    gcc ipadmini4-ipados16-patches/dtmerge.c -o bin/dtmerge
    rm -rf "ipadmini4-ipados16-patches"
    #
    curl -L -o bin/dtree_patcher https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/dtree_patcher
    curl -L -o bin/irecovery https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/irecovery
    curl -L -o bin/iBoot64Patcher https://github.com/edwin170/downr1n/raw/refs/heads/main/binaries/Darwin/iBoot64Patcher
    curl -L -o bin/Kernel64Patcher2 https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/Kernel64Patcher
    # compile sep-bridge by dethr1der
    gcc sep-bridge/sep-bridge.c -o bin/sepbridge
    gcc sep-bridge/ascm-bridge-a12-a13.c -o bin/sepfix
    #
    curl -L -o bin/hfsplus https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/macos/hfsplus
    #
    curl -L -o bin/primepwn https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/macos/primepwn
    mkdir -p bin/lib
    curl -L -o bin/lib/libirecovery-1.0.5.dylib https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/test/bin/macos/lib/libirecovery-1.0.5.dylib
    curl -L -o bin/lib/libimobiledevice-glue-1.0.0.dylib https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/test/bin/macos/lib/libimobiledevice-glue-1.0.0.dylib
    curl -L -o bin/lib/libplist-2.0.12.dylib https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/test/bin/macos/lib/libplist-2.0.12.dylib
    #
    curl -L -o bin/zenity https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/macos/zenity
    # iboot patcher oops
    curl -L -o ibootpatch.c https://gist.githubusercontent.com/pwnerblu/c759c0060b5167a411b3b3adfcd07572/raw/07f60ba89b5fc8ab9a5715ddc9a85f6b114f2bd2/patch.c
    gcc ibootpatch.c -o bin/iBootPatch
    rm -rf ibootpatch.c
    curl -L -o dtpatcher.c https://gist.githubusercontent.com/pwnerblu/a2018a502c5cc3ada96f58122ef8aae4/raw/424ecb07f51b2aabfc8c5c1d5a16d5499dac9760/dtpatcher.c
    gcc dtpatcher.c -o bin/dtpatcher
    rm -rf dtpatcher.c
    # from spironolactone oops
    curl -L -o bin/trustcache https://github.com/Orangera1n/spironolactone/raw/refs/heads/main/Darwin/trustcache
    curl -L -o bin/iBoot64Patcher2 https://github.com/Orangera1n/spironolactone/raw/refs/heads/main/Darwin/iBoot64Patcher_cryptic
    # sshpass
    curl -L -o bin/sshpass https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/macos/sshpass
    curl -L -o bin/iproxy https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/iproxy
    curl -L -o bin/dmg https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/dmg
    curl -L -o bin/ipatcher https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/iPatcher
    # install additional restored_external patcher (iPhone X only)
    curl -L -o bin/ipx_restored_patcher https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/macos/ipx_restored_patcher
    # restored patcher for seprmvr64 A8+ restores, my fork of mineek's restored patcher but repurposed
    curl -L -o main.c https://gist.githubusercontent.com/pwnerblu/d2adc5adee74a679704577ddd64508bf/raw/9c26c0c0edf306c69000c9d38d4a923c33a6a780/main.c
    gcc main.c -o bin/restoredpatcher
    rm -rf main.c
    # new containermanagerd patcher belongs here
    git clone https://github.com/pwnerblu/containermanagerdpatcher
    gcc containermanagerdpatcher/containermanagerdpatcher.c -o bin/containermanagerdpatcher
    gcc containermanagerdpatcher/installdpatcher.c -o bin/installdpatcher
    gcc containermanagerdpatcher/coredatadscpatcher.c -o bin/coredatadscpatcher
    rm -rf "containermanagerdpatcher"
    #
    git clone https://github.com/TheRealClarity/daibutsu
    ( cd daibutsu/dyld/dsc_patch && gcc -DARM64 haxx.c export_stuff/export_stuff.c -Iexport_stuff/ -o ../../../bin/dyld_haxx )
    rm -rf "daibutsu"
    # install asr patcher for tethered restores
    git clone https://github.com/iSuns9/asr64_patcher --recursive
    cd asr64_patcher
    make
    mv asr64_patcher ../bin/asr64_patcher
    cd ..
    rm -rf "asr64_patcher"
    # install restored_external patcher for tethered restores to iOS 14+
    git clone https://github.com/iSuns9/restored_external64patcher --recursive
    cd restored_external64patcher
    make
    mv restored_external64_patcher ../bin/restored_external64_patcher
    cd ..
    rm -rf "restored_external64patcher"
    # install libimg4 patcher for tethered restores to iOS 14/15, primarily convert to localboot
    git clone https://github.com/iSuns9/libimg4_patcher --recursive
    cd libimg4_patcher
    make
    mv libimg4_patcher ../bin/libimg4_patcher
    cd ..
    rm -rf "libimg4_patcher"
    # install Kernel64Patcher for tether booting iOS 13+
    curl -L -o bin/Kernel64Patcher https://github.com/edwin170/downr1n/raw/refs/heads/main/binaries/Darwin/Kernel64Patcher
    # fetch pwnerblu fork of Kernel64Patcher and iBootpatch2 for tether booting iOS 14.x on A12 device.
    if [[ $macos_ver == 12.* || $macos_ver == 13.* || $macos_ver == 14.* || $macos_ver == 15.* || $macos_ver == 26.* || $macos_ver == 27.* ]]; then
        git clone https://github.com/pwnerblu/Kernel64Patcher --recursive -b dev
        cd Kernel64Patcher
        make
        cp Kernel64Patcher ../bin/Kernel64Patcher3
        cd ..
        rm -rf "Kernel64Patcher"
        git clone https://github.com/pwnerblu/iBootpatch2 -b ipad6
        cd iBootpatch2
        make
        cp iBootpatch2 ../bin/iBootpatch2
        cd ..
        rm -rf "iBootpatch2"
        git clone https://github.com/pwnerblu/iBootpatch2 -b funny
        cd iBootpatch2
        make
        cp iBootpatch2 ../bin/iBootpatch3
        cd ..
        rm -rf "iBootpatch2"
        git clone https://github.com/crystall1nedev/ipad6-ipados18 -b ssv-patch
        cd ipad6-ipados18
        make
        cp iBootpatch2 ../bin/iBootpatch4
        cd ..
        rm -rf "ipad6-ipados18"
        # compile libdmg-apfs from source
        git clone https://github.com/LukeZGD/libdmg-apfs
        cd libdmg-apfs
        make
        cp -v build/apfs-tool ../bin/apfs-tool
        cp -v build/dmg ../bin/apfs-dmg
        cd ..
        rm -rf "libdmg-apfs"
        git clone https://github.com/pwnerblu/ipodtouch6-ios13
        gcc ipodtouch6-ios13/pmuhax.c -o bin/pmuipodhax
        gcc ipodtouch6-ios13/kextport.c -o bin/kextport
        gcc ipodtouch6-ios13/mthax.c -o bin/mthaxipod
        gcc ipodtouch6-ios13/bluetoothdhax.c -o bin/bluetoothdpatcher
        gcc ipodtouch6-ios13/wifihax.c -o bin/wifihax
        # ios 14 beta 2
        gcc ipodtouch6-ios13/pmuhax-iOS14.c -o bin/pmuipodhax-14
        gcc ipodtouch6-ios13/kextport-iOS14.c -o bin/kextport-14
        gcc ipodtouch6-ios13/rtbridge-ios14.c -o bin/rtbridge
        gcc ipodtouch6-ios13/mthax-iOS14.c -o bin/mthaxipod-14
        gcc ipodtouch6-ios13/bluetoothdhax-iOS14.c -o bin/bluetoothdpatcher-14
        gcc ipodtouch6-ios13/wifihax-iOS14.c -o bin/wifihax-14
        gcc ipodtouch6-ios13/restoredpatcher-iOS14.c -o bin/skipssv
        rm -rf "ipodtouch6-ios13"
    fi
    # done!
    curl -L -o bin/gaster https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/macos/gaster
    curl -L -o bin/ipwnder https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/macos/ipwnder
    curl -L -o bin/tsschecker https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/macos/tsschecker
    curl -L -o bin/ldid https://github.com/ProcursusTeam/ldid/releases/download/v2.1.5-procursus7/ldid_macosx_arm64
    curl -L -o bin/kairos https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/kairos
    # download activate.sh and backup.sh from hiylx's eclipsera1n, for backing up and restoring iOS 16+ activation files on 14.0-15.7(.2)
    curl -L -o activate.sh https://github.com/hiylx/eclipsera1n/raw/refs/heads/main/activate.sh
    curl -L -o backup.sh https://github.com/hiylx/eclipsera1n/raw/refs/heads/main/backup.sh
    curl -L -o futurerestore/futurerestore.zip https://github.com/LukeeGD/futurerestore/releases/download/latest/futurerestore-macOS-RELEASE-main.zip
    # fetch idevicerestore for 7.0-9.3.5 restores 
    curl -L -o bin/idevicerestore https://github.com/NyanSatan/SundanceInH2A/raw/refs/heads/master/executables/Darwin/idevicerestore
    # libs
    chmod +x bin/*
    chmod +x *.sh

    cd futurerestore || exit
    unzip -o futurerestore.zip
    tar -xf futurerestore-macOS-v2.0.0-Build_329-RELEASE.tar.xz
    cp futurerestore-macOS-v2.0.0-Build_329-RELEASE/* . || true
    chmod +x futurerestore
    rm -rf *.tar.xz
    rm -rf *.sh
    rm -rf *.zip
    rm -rf "futurerestore-macOS-v2.0.0-Build_329-RELEASE" 
    cd ..
    xattr -c bin/*
    xattr -c futurerestore/futurerestore
elif [[ $dist == 4 ]]; then
    echo "Binaries do not exist"
    echo "Downloading binaries..."

    mkdir -p bin futurerestore

    curl -L -o bin/img4 https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/img4
    curl -L -o bin/img4tool https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/img4tool
    curl -L -o bin/pzb https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/pzb
    curl -L -o bin/KPlooshFinder https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/KPlooshFinder
    curl -L -o bin/dsc64patcher https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/dsc64patcher
    curl -L -o bin/kerneldiff https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/kerneldiff
    # kerneldiff modified
    curl -L -o kerneldiff.c https://gist.githubusercontent.com/pwnerblu/46021f9d633d579bf9e950f66679e37c/raw/93fc81591cfb4b04b5fab13144f68d877a42769d/kerneldiff.c
    gcc kerneldiff.c -o bin/kerneldiff2
    rm -rf kerneldiff.c
    git clone https://github.com/pwnerblu/ipadmini4-ipados16-patches -b ios18-work
    gcc ipadmini4-ipados16-patches/pmuhax.c -o bin/pmupatcher
    gcc ipadmini4-ipados16-patches/sandboxpatcher.c -o bin/sbxpatcher
    gcc ipadmini4-ipados16-patches/touch-kextfix.c -o bin/mtkextpatcher
    gcc ipadmini4-ipados16-patches/wlanhashfix.c -o bin/wlanhashfix
    gcc ipadmini4-ipados16-patches/agxextractor.c -o bin/agxextractor
    gcc ipadmini4-ipados16-patches/agxextractor17.c -o bin/agxextractor17
    gcc ipadmini4-ipados16-patches/agxextractor18.c -o bin/agxextractor18
    gcc ipadmini4-ipados16-patches/trustcachefix.c -o bin/trustcachefix
    gcc ipadmini4-ipados16-patches/trm.c -o bin/trmdisable
    gcc ipadmini4-ipados16-patches/locationdpatcher.c -o bin/locationdpatcher
    gcc ipadmini4-ipados16-patches/oscardpatcher.c -o bin/oscardpatcher
    cc -O2 -Wall -Wextra -Werror ipadmini4-ipados16-patches/launchdhax.c -framework CoreFoundation -o bin/oscarlaunchd
    gcc ipadmini4-ipados16-patches/kextport/kextport-tvos.c -o bin/kextport-tvos
    gcc ipadmini4-ipados16-patches/metallibpatcher.c -o bin/metallibpatcher
    gcc ipadmini4-ipados16-patches/passcodepatcher.c -o bin/passcodepatcher
    gcc ipadmini4-ipados16-patches/dtmerge.c -o bin/dtmerge
    rm -rf "ipadmini4-ipados16-patches"
    #
    curl -L -o bin/dtree_patcher https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/dtree_patcher
    curl -L -o bin/irecovery https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/irecovery
    curl -L -o bin/iBoot64Patcher https://github.com/edwin170/downr1n/raw/refs/heads/main/binaries/Darwin/iBoot64Patcher
    curl -L -o bin/Kernel64Patcher2 https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/Kernel64Patcher
    # compile sep-bridge by dethr1der
    gcc sep-bridge/sep-bridge.c -o bin/sepbridge
    gcc sep-bridge/ascm-bridge-a12-a13.c -o bin/sepfix
    #
    curl -L -o bin/hfsplus https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/macos/hfsplus
    curl -L -o bin/primepwn https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/macos/primepwn
    mkdir -p bin/lib
    curl -L -o bin/lib/libirecovery-1.0.5.dylib https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/test/bin/macos/lib/libirecovery-1.0.5.dylib
    curl -L -o bin/lib/libimobiledevice-glue-1.0.0.dylib https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/test/bin/macos/lib/libimobiledevice-glue-1.0.0.dylib
    curl -L -o bin/lib/libplist-2.0.12.dylib https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/test/bin/macos/lib/libplist-2.0.12.dylib
    curl -L -o bin/zenity https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/macos/zenity
    # iboot patcher oops
    curl -L -o ibootpatch.c https://gist.githubusercontent.com/pwnerblu/c759c0060b5167a411b3b3adfcd07572/raw/07f60ba89b5fc8ab9a5715ddc9a85f6b114f2bd2/patch.c
    gcc ibootpatch.c -o bin/iBootPatch
    rm -rf ibootpatch.c
    curl -L -o dtpatcher.c https://gist.githubusercontent.com/pwnerblu/a2018a502c5cc3ada96f58122ef8aae4/raw/424ecb07f51b2aabfc8c5c1d5a16d5499dac9760/dtpatcher.c
    gcc dtpatcher.c -o bin/dtpatcher
    rm -rf dtpatcher.c
    # from spironolactone oops
    curl -L -o bin/trustcache https://github.com/Orangera1n/spironolactone/raw/refs/heads/main/Darwin/trustcache
    curl -L -o bin/iBoot64Patcher2 https://github.com/Orangera1n/spironolactone/raw/refs/heads/main/Darwin/iBoot64Patcher_cryptic
    # sshpass
    curl -L -o bin/sshpass https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/macos/sshpass
    curl -L -o bin/iproxy https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/iproxy
    curl -L -o bin/dmg https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/dmg
    curl -L -o bin/ipatcher https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/iPatcher
    # install additional restored_external patcher (iPhone X only)
    curl -L -o bin/ipx_restored_patcher https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/macos/ipx_restored_patcher
    # restored patcher for seprmvr64 A8+ restores, my fork of mineek's restored patcher but repurposed
    curl -L -o main.c https://gist.githubusercontent.com/pwnerblu/d2adc5adee74a679704577ddd64508bf/raw/9c26c0c0edf306c69000c9d38d4a923c33a6a780/main.c
    gcc main.c -o bin/restoredpatcher
    rm -rf main.c
    # new containermanagerd patcher belongs here
    git clone https://github.com/pwnerblu/containermanagerdpatcher
    gcc containermanagerdpatcher/containermanagerdpatcher.c -o bin/containermanagerdpatcher
    gcc containermanagerdpatcher/installdpatcher.c -o bin/installdpatcher
    gcc containermanagerdpatcher/coredatadscpatcher.c -o bin/coredatadscpatcher
    rm -rf "containermanagerdpatcher"
    #
    git clone https://github.com/TheRealClarity/daibutsu
    ( cd daibutsu/dyld/dsc_patch && gcc -DARM64 haxx.c export_stuff/export_stuff.c -Iexport_stuff/ -o ../../../bin/dyld_haxx )
    rm -rf "daibutsu"
    # install asr patcher for tethered restores
    git clone https://github.com/iSuns9/asr64_patcher --recursive
    cd asr64_patcher
    make
    mv asr64_patcher ../bin/asr64_patcher
    cd ..
    rm -rf "asr64_patcher"
    # install restored_external patcher for tethered restores to iOS 14+
    git clone https://github.com/iSuns9/restored_external64patcher --recursive
    cd restored_external64patcher
    make
    mv restored_external64_patcher ../bin/restored_external64_patcher
    cd ..
    rm -rf "restored_external64patcher"
    # install libimg4 patcher for tethered restores to iOS 14/15, primarily convert to localboot
    git clone https://github.com/iSuns9/libimg4_patcher --recursive
    cd libimg4_patcher
    make
    mv libimg4_patcher ../bin/libimg4_patcher
    cd ..
    rm -rf "libimg4_patcher"
    # install Kernel64Patcher for tether booting iOS 13+
    curl -L -o bin/Kernel64Patcher https://github.com/edwin170/downr1n/raw/refs/heads/main/binaries/Darwin/Kernel64Patcher
    # fetch pwnerblu fork of Kernel64Patcher and iBootpatch2 for tether booting iOS 14.x on A12 device.
    if [[ $macos_ver == 12.* || $macos_ver == 13.* || $macos_ver == 14.* || $macos_ver == 15.* || $macos_ver == 26.* || $macos_ver == 27.* ]]; then
        git clone https://github.com/pwnerblu/Kernel64Patcher --recursive -b dev
        cd Kernel64Patcher
        make
        cp Kernel64Patcher ../bin/Kernel64Patcher3
        cd ..
        rm -rf "Kernel64Patcher"
        git clone https://github.com/pwnerblu/iBootpatch2 -b ipad6
        cd iBootpatch2
        make
        cp iBootpatch2 ../bin/iBootpatch2
        cd ..
        rm -rf "iBootpatch2"
        git clone https://github.com/pwnerblu/iBootpatch2 -b funny
        cd iBootpatch2
        make
        cp iBootpatch2 ../bin/iBootpatch3
        cd ..
        rm -rf "iBootpatch2"
        git clone https://github.com/crystall1nedev/ipad6-ipados18 -b ssv-patch
        cd ipad6-ipados18
        make
        cp iBootpatch2 ../bin/iBootpatch4
        cd ..
        rm -rf "ipad6-ipados18"
        # compile libdmg-apfs from source
        git clone https://github.com/LukeZGD/libdmg-apfs
        cd libdmg-apfs
        make
        cp -v build/apfs-tool ../bin/apfs-tool
        cp -v build/dmg ../bin/apfs-dmg
        cd ..
        rm -rf "libdmg-apfs"
        git clone https://github.com/pwnerblu/ipodtouch6-ios13
        gcc ipodtouch6-ios13/pmuhax.c -o bin/pmuipodhax
        gcc ipodtouch6-ios13/kextport.c -o bin/kextport
        gcc ipodtouch6-ios13/mthax.c -o bin/mthaxipod
        gcc ipodtouch6-ios13/bluetoothdhax.c -o bin/bluetoothdpatcher
        gcc ipodtouch6-ios13/wifihax.c -o bin/wifihax
        # ios 14 beta 2
        gcc ipodtouch6-ios13/pmuhax-iOS14.c -o bin/pmuipodhax-14
        gcc ipodtouch6-ios13/kextport-iOS14.c -o bin/kextport-14
        gcc ipodtouch6-ios13/rtbridge-ios14.c -o bin/rtbridge
        gcc ipodtouch6-ios13/mthax-iOS14.c -o bin/mthaxipod-14
        gcc ipodtouch6-ios13/bluetoothdhax-iOS14.c -o bin/bluetoothdpatcher-14
        gcc ipodtouch6-ios13/wifihax-iOS14.c -o bin/wifihax-14
        gcc ipodtouch6-ios13/restoredpatcher-iOS14.c -o bin/skipssv
        rm -rf "ipodtouch6-ios13"
    fi
    # done!
    curl -L -o bin/gaster https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/macos/gaster
    curl -L -o bin/ipwnder https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/macos/ipwnder
    curl -L -o bin/tsschecker https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/macos/tsschecker
    curl -L -o bin/ldid https://github.com/ProcursusTeam/ldid/releases/download/v2.1.5-procursus7/ldid_macosx_x86_64
    curl -L -o bin/kairos https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Darwin/kairos
    # download activate.sh and backup.sh from hiylx's eclipsera1n, for backing up and restoring iOS 16+ activation files on 14.0-15.7(.2)
    curl -L -o activate.sh https://github.com/hiylx/eclipsera1n/raw/refs/heads/main/activate.sh
    curl -L -o backup.sh https://github.com/hiylx/eclipsera1n/raw/refs/heads/main/backup.sh
    curl -L -o futurerestore/futurerestore.zip https://github.com/LukeeGD/futurerestore/releases/download/latest/futurerestore-macOS-RELEASE-main.zip
    # fetch idevicerestore for 7.0-9.3.5 restores 
    curl -L -o bin/idevicerestore https://github.com/NyanSatan/SundanceInH2A/raw/refs/heads/master/executables/Darwin/idevicerestore
    # libs
    chmod +x bin/*
    chmod +x *.sh

    cd futurerestore || exit
    unzip -o futurerestore.zip
    tar -xf futurerestore-macOS-v2.0.0-Build_329-RELEASE.tar.xz
    cp futurerestore-macOS-v2.0.0-Build_329-RELEASE/* . || true
    chmod +x futurerestore
    rm -rf *.tar.xz
    rm -rf *.sh
    rm -rf *.zip
    rm -rf "futurerestore-macOS-v2.0.0-Build_329-RELEASE" 
    cd ..
    xattr -c bin/*
    xattr -c futurerestore/futurerestore
else
    echo "Binaries do not exist"
    echo "Downloading binaries..."

    mkdir -p bin futurerestore

    download_with_retry "https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Linux/img4" "bin/img4" 1024
    download_with_retry "https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Linux/img4tool" "bin/img4tool" 1024
    download_with_retry "https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Linux/KPlooshFinder" "bin/KPlooshFinder" 1024
    download_with_retry "https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Linux/pzb" "bin/pzb" 1024
    download_with_retry "https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Linux/dsc64patcher" "bin/dsc64patcher" 1024
    download_with_retry "https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Linux/kerneldiff" "bin/kerneldiff" 1024
    download_with_retry "https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Linux/dtree_patcher" "bin/dtree_patcher" 1024
    download_with_retry "https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Linux/irecovery" "bin/irecovery" 1024
    download_with_retry "https://github.com/edwin170/downr1n/raw/refs/heads/main/binaries/Linux/iBoot64Patcher" "bin/iBoot64Patcher" 1024
    download_with_retry "https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Linux/Kernel64Patcher" "bin/Kernel64Patcher2" 1024
    # compile sep-bridge by dethr1der
    gcc sep-bridge/sep-bridge.c -o bin/sepbridge
    gcc sep-bridge/ascm-bridge-a12-a13.c -o bin/sepfix
    curl -L -o kerneldiff.c https://gist.githubusercontent.com/pwnerblu/46021f9d633d579bf9e950f66679e37c/raw/93fc81591cfb4b04b5fab13144f68d877a42769d/kerneldiff.c
    gcc kerneldiff.c -o bin/kerneldiff2
    rm -rf kerneldiff.c
    #
    download_with_retry "https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Linux/hfsplus" "bin/hfsplus" 1024
    download_with_retry "https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/test/bin/linux/x86_64/primepwn" "bin/primepwn" 1024
    # sshpass
    # iboot patcher oops
    curl -L -o ibootpatch.c https://gist.githubusercontent.com/pwnerblu/c759c0060b5167a411b3b3adfcd07572/raw/07f60ba89b5fc8ab9a5715ddc9a85f6b114f2bd2/patch.c
    gcc ibootpatch.c -o bin/iBootPatch
    rm -rf ibootpatch.c
    curl -L -o dtpatcher.c https://gist.githubusercontent.com/pwnerblu/a2018a502c5cc3ada96f58122ef8aae4/raw/424ecb07f51b2aabfc8c5c1d5a16d5499dac9760/dtpatcher.c
    gcc dtpatcher.c -o bin/dtpatcher
    rm -rf dtpatcher.c
    download_with_retry "https://github.com/CRKatri/trustcache/releases/download/v2.0/trustcache_linux_x86_64" "bin/trustcache" 1024
    # fetch pwnerblu fork of Kernel64Patcher and iBootpatch2 for tether booting iOS 14.x on A12 device.
    git clone https://github.com/pwnerblu/Kernel64Patcher --recursive -b dev
    cd Kernel64Patcher
    make
    cp Kernel64Patcher ../bin/Kernel64Patcher3
    cd ..
    rm -rf "Kernel64Patcher"
    git clone https://github.com/pwnerblu/iBootpatch2 -b ipad6
    cd iBootpatch2
    make
    cp iBootpatch2 ../bin/iBootpatch2
    cd ..
    rm -rf "iBootpatch2"
    # compile libdmg-apfs from source
    git clone https://github.com/LukeZGD/libdmg-apfs
    cd libdmg-apfs
    make
    cp -v build/apfs-tool ../bin/apfs-tool
    cp -v build/dmg ../bin/apfs-dmg
    cd ..
    rm -rf "libdmg-apfs"
    download_with_retry "https://github.com/appleiPodTouch4/spironolactone/raw/refs/heads/main/Linux/x86_64/iBoot64patcher_cryptic" "bin/iBoot64Patcher2" 1024
    download_with_retry "https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/linux/x86_64/sshpass" "bin/sshpass" 1024
    download_with_retry "https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Linux/iproxy" "bin/iproxy" 1024
    download_with_retry "https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Linux/dmg" "bin/dmg" 1024
    download_with_retry "https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Linux/ipatcher" "bin/ipatcher" 1024
    # install additional restored_external patcher (iPhone X only)
    download_with_retry "https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/linux/x86_64/ipx_restored_patcher" "bin/ipx_restored_patcher" 1024
    # restored patcher for seprmvr64 A8+ restores, my fork of mineek's restored patcher but repurposed
    curl -L -o main.c https://gist.githubusercontent.com/pwnerblu/d2adc5adee74a679704577ddd64508bf/raw/d7b2626fdbf53ef0a2d5bbbbb50c40719315161b/main.c
    gcc main.c -o bin/restoredpatcher
    rm -rf main.c
    # install asr patcher for tethered restores
    git clone https://github.com/iSuns9/asr64_patcher --recursive
    cd asr64_patcher
    make
    mv asr64_patcher ../bin/asr64_patcher
    cd ..
    rm -rf "asr64_patcher"
    # install restored_external patcher for tethered restores to iOS 14+
    git clone https://github.com/iSuns9/restored_external64patcher --recursive
    cd restored_external64patcher
    make
    mv restored_external64_patcher ../bin/restored_external64_patcher
    cd ..
    rm -rf "restored_external64patcher"
    # install libimg4 patcher for tethered restores to iOS 14/15, primarily convert to localboot
    git clone https://github.com/iSuns9/libimg4_patcher --recursive
    cd libimg4_patcher
    make
    mv libimg4_patcher ../bin/libimg4_patcher
    cd ..
    rm -rf "libimg4_patcher"
    # install Kernel64Patcher for tether booting iOS 13+
    download_with_retry "https://github.com/edwin170/downr1n/raw/refs/heads/main/binaries/Linux/Kernel64Patcher" "bin/Kernel64Patcher" 1024
    download_with_retry "https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/linux/x86_64/gaster" "bin/gaster" 1024
    download_with_retry "https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/linux/x86_64/tsschecker" "bin/tsschecker" 1024
    download_with_retry "https://github.com/ProcursusTeam/ldid/releases/download/v2.1.5-procursus7/ldid_linux_x86_64" "bin/ldid" 1024
    download_with_retry "https://github.com/LukeZGD/Semaphorin/raw/refs/heads/main/Linux/kairos" "bin/kairos" 1024
    # download activate.sh and backup.sh from hiylx's eclipsera1n, for backing up and restoring iOS 16+ activation files on 14.0-15.7(.2)
    curl -L -o activate.sh https://github.com/hiylx/eclipsera1n/raw/refs/heads/main/activate.sh
    curl -L -o backup.sh https://github.com/hiylx/eclipsera1n/raw/refs/heads/main/backup.sh
    download_with_retry "https://github.com/LukeeGD/futurerestore/releases/download/latest/futurerestore-Linux-x86_64-RELEASE-main.zip" "futurerestore/futurerestore.zip" 1024
    # fetch idevicerestore for 7.0-9.3.5 restores 
    download_with_retry "https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/linux/x86_64/idevicerestore" "bin/idevicerestore" 1024
    # libs
    rm -rf "lib"
    mkdir lib
    curl -L -o lib/libcrypto.so.35 https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/linux/x86_64/lib/libcrypto.so.35
    curl -L -o lib/libssl.so.35 https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/bin/linux/x86_64/lib/libssl.so.35
    chmod +x bin/*
    chmod +x *.sh

    cd futurerestore || exit
    unzip -o futurerestore.zip
    tar -xf futurerestore-Linux-x86_64-v2.0.0-Build_329-RELEASE.tar.xz
    cp futurerestore-Linux-x86_64-v2.0.0-Build_329-RELEASE/* . || true
    chmod +x linux_fix.sh || true
    sudo ./linux_fix.sh || true
    rm -rf linux_fix.sh || true
    chmod +x futurerestore
    rm -rf *.tar.xz || true
    rm -rf *.sh || true
    rm -rf *.zip || true
    rm -rf "futurerestore-Linux-x86_64-v2.0.0-Build_329-RELEASE" 
    cd ..
fi

#echo "Checking for dependencies that are required for usbliter8ctl, assuming Python3 is on your system"
# Check required packages
#PACKAGES=("pyusb" "usb")
#for pkg in "${PACKAGES[@]}"; do
#    if pip3 show "$pkg" &>/dev/null; then
#        version=$(pip3 show "$pkg" | grep Version | awk '{print $2}')
#        echo "$pkg: $version"
#    else
#        echo "$pkg not installed"
#        echo "Running: pip3 install $pkg"
#        if pip3 install "$pkg" 2>&1 | grep -q "externally-managed"; then
#            echo "Externally managed environment detected, retrying with --break-system-packages"
#            pip3 install "$pkg" --break-system-packages
#        fi
#    fi
#done

IDEVICE_INFO=$(ideviceinfo 2>&1) || true
IDEVICE_STATUS=$?
if [[ $IDEVICE_STATUS -eq 0 && "$IDEVICE_INFO" != *"No device found!"* && "$IDEVICE_INFO" != *"ERROR:"* ]]; then
    IDENTIFIER=$(echo "$IDEVICE_INFO" | grep "^ProductType:" | cut -d ':' -f2 | xargs)
    ECID=$(echo "$IDEVICE_INFO" | grep "^UniqueChipID:" | cut -d ':' -f2 | xargs)
    SERIAL=$(echo "$IDEVICE_INFO" | grep "^SerialNumber:" | cut -d ':' -f2 | xargs)
    DEVICE_VERSION=$(echo "$IDEVICE_INFO" | grep "^ProductVersion:" | cut -d ':' -f2 | xargs)
    MODE="Normal"
elif [[ $IDEVICE_STATUS -ne 0 && "$IDEVICE_INFO" != *"No device found!"* ]] || [[ "$IDEVICE_INFO" == *"ERROR:"* && "$IDEVICE_INFO" != *"No device found!"* ]]; then
    # ideviceinfo ran but failed for another reason, try -s
    IDEVICE_INFO=$(ideviceinfo -s 2>&1) || true
    IDEVICE_STATUS=$?
    if [[ $IDEVICE_STATUS -eq 0 && "$IDEVICE_INFO" != *"No device found!"* ]]; then
        IDENTIFIER=$(echo "$IDEVICE_INFO" | grep "^ProductType:" | cut -d ':' -f2 | xargs)
        ECID=$(echo "$IDEVICE_INFO" | grep "^UniqueChipID:" | cut -d ':' -f2 | xargs)
        DEVICE_VERSION=$(echo "$IDEVICE_INFO" | grep "^ProductVersion:" | cut -d ':' -f2 | xargs)
        SERIAL="none"
        MODE="Normal"
    else
        echo "ideviceinfo failed after two attempts."
        exit 1
    fi
else
    echo "[*] Device is not in normal mode. Trying recovery/DFU mode..."
    # Try irecovery
    IRECOVERY_INFO=$(./bin/irecovery -q 2>/dev/null) || true
    if [[ -n "$IRECOVERY_INFO" ]]; then
        echo "[*] Device is in Recovery or DFU mode."
        IDENTIFIER=$(echo "$IRECOVERY_INFO" | grep "^PRODUCT:" | cut -d ':' -f2 | xargs)
        ECID=$(echo "$IRECOVERY_INFO" | grep "^ECID:" | cut -d ':' -f2 | xargs)
        MODE=$(echo "$IRECOVERY_INFO" | grep "^MODE:" | cut -d ':' -f2 | xargs)
        echo "[+] Device Identifier: $IDENTIFIER"
        echo "[+] ECID: $ECID"
    else
        echo "[!] No device detected in normal or recovery mode."
        IDENTIFIER="NONE"
        MODE="None"
        ECID="None"
        REFER2=""
        BOARDID2=""
        REFER=""
        BOARDID=""
        NAME="No device"
    fi
fi

if [[ -d "seprmvr64boot" ]]; then
    mkdir -p boot
    mv -v seprmvr64boot/* boot/
    rm -rf "seprmvr64boot"
fi

if [[ $IDENTIFIER == iPad4,7 || $IDENTIFIER == iPad4,8 || $IDENTIFIER == iPad4,9 ]]; then
    echo "iPad mini 3 is not supported yet"
    exit 1
fi

KEY_FILE="keys/$IDENTIFIER.txt"

# BB update determine check

if [[ $IDENTIFIER == iPhone* || $IDENTIFIER == iPad4,2 || $IDENTIFIER == iPad4,3 || $IDENTIFIER == iPad4,5 || $IDENTIFIER == iPad4,6 || $IDENTIFIER == iPad4,8 || $IDENTIFIER == iPad4,9 || $IDENTIFIER == iPad5,2 || $IDENTIFIER == iPad5,4 || $IDENTIFIER == iPad11,2 || $IDENTIFIER == iPad11,4 || $IDENTIFIER == iPad11,7 || $IDENTIFIER == iPad12,2 ]]; then
    updatebb_flag="--latest-baseband"
elif [[ $IDENTIFIER == iPod* || $IDENTIFIER == iPad4,1 || $IDENTIFIER == iPad4,4 || $IDENTIFIER == iPad4,7 || $IDENTIFIER == iPad5,1 || $IDENTIFIER == iPad5,3 || $IDENTIFIER == iPad11,1 || $IDENTIFIER == iPad11,3 || $IDENTIFIER == iPad11,6 || $IDENTIFIER == iPad12,1 ]]; then
    updatebb_flag="--no-baseband"
fi

# changes to device detection stuff

if [[ $IDENTIFIER == iPhone12* || $IDENTIFIER == iPad12* ]]; then
    PMP="t8030pmp.im4p"
fi

if [[ $IDENTIFIER == iPhone6* ]]; then
    REFER="iphone6"
    REFER2="iphone6"
elif [[ $IDENTIFIER == NONE ]]; then
    updatebb_flag="lol"
elif [[ $IDENTIFIER == iPhone7* ]]; then
    REFER="iphone7"
elif [[ $IDENTIFIER == iPod7* ]]; then
    REFER="n102"
    REFER2="n102"
    BOARDID="n102ap"
    BOARDID2="n102"
    NAME="iPod touch 6 ($BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPhone11,8 ]]; then
    REFER="iphone11b"
    REFER2="n841"
    BOARDID="n841ap"
    BOARDID2="n841"
    NAME="iPhone XR ($BOARDID)"
    AOP14="aopfw-iphone11baop.im4p"
    AOP="aopfw-iphone11baop.RELEASE.im4p"
    IOFW="SmartIOFirmware_ASCv2.im4p"
    GFX="armfw_g11p.im4p"
    ISP="adc-petra-n84.im4p"
    ANE="h11_ane_fw_quin.im4p"
    AVE="AppleAVE2FW_H11.im4p"
    CALLAN="N841_CallanFirmware.im4p"
    HAPTICASSET="N841_HapticAssets.im4p"
    MTFW="N841_Multitouch.im4p"
    WIRELESS="WirelessPower.iphone11b.im4p"
    KERNEL2="kernelcache.release.iphone11x"
elif [[ $IDENTIFIER == iPad11,1 ]]; then
    REFER="ipad11"
    REFER2="j210"
    BOARDID="j210ap"
    BOARDID2="j210"
    NAME="iPad mini (5th generation, Wi-Fi only) ($BOARDID)"
    AOP14="aopfw-ipad11aop.im4p"
    AOP="aopfw-ipad11aop.RELEASE.im4p"
    IOFW="SmartIOFirmware_ASCv2.im4p"
    GFX="armfw_g11p.im4p"
    ISP="adc-petra-j2x.im4p"
    ANE="h11_ane_fw_quin.im4p"
    AVE="AppleAVE2FW_H11.im4p"
    MTFW="J210_Multitouch.im4p"
    # ipad wifi version doesn't have callan firmware
    # ipad doesn't hav haptic firmware
    # ipad wifi version doesn't have wirelesspower firmware
    KERNEL2="kernelcache.release.ipad11x"
elif [[ $IDENTIFIER == iPad11,2 ]]; then
    REFER="ipad11"
    REFER2="j210"
    BOARDID="j211ap"
    BOARDID2="j210"
    NAME="iPad mini (5th generation, Cellular) ($BOARDID)"
    AOP14="aopfw-ipad11aop.im4p"
    AOP="aopfw-ipad11aop.RELEASE.im4p"
    IOFW="SmartIOFirmware_ASCv2.im4p"
    GFX="armfw_g11p.im4p"
    ISP="adc-petra-j2x.im4p"
    ANE="h11_ane_fw_quin.im4p"
    AVE="AppleAVE2FW_H11.im4p"
    MTFW="J211_Multitouch.im4p"
    # ipad wifi version doesn't have callan firmware
    # ipad doesn't hav haptic firmware
    # ipad wifi version doesn't have wirelesspower firmware
    KERNEL2="kernelcache.release.ipad11x"
elif [[ $IDENTIFIER == iPad11,3 ]]; then
    REFER="ipad11"
    REFER2="j217"
    BOARDID="j217ap"
    BOARDID2="j217"
    NAME="iPad Air (3rd generation, Wi-Fi only) ($BOARDID)"
    AOP14="aopfw-ipad11aop.im4p"
    AOP="aopfw-ipad11aop.RELEASE.im4p"
    IOFW="SmartIOFirmware_ASCv2.im4p"
    GFX="armfw_g11p.im4p"
    ISP="adc-petra-j2x.im4p"
    ANE="h11_ane_fw_quin.im4p"
    AVE="AppleAVE2FW_H11.im4p"
    MTFW="J217_Multitouch.im4p"
    # ipad wifi version doesn't have callan firmware
    # ipad doesn't hav haptic firmware
    # ipad wifi version doesn't have wirelesspower firmware
    KERNEL2="kernelcache.release.ipad11x"
elif [[ $IDENTIFIER == iPad11,4 ]]; then
    REFER="ipad11"
    REFER2="j217"
    BOARDID="j218ap"
    BOARDID2="j217"
    NAME="iPad Air (3rd generation, Cellular) ($BOARDID)"
    AOP14="aopfw-ipad11aop.im4p"
    AOP="aopfw-ipad11aop.RELEASE.im4p"
    IOFW="SmartIOFirmware_ASCv2.im4p"
    GFX="armfw_g11p.im4p"
    ISP="adc-petra-j2x.im4p"
    ANE="h11_ane_fw_quin.im4p"
    AVE="AppleAVE2FW_H11.im4p"
    MTFW="J218_Multitouch.im4p"
    # ipad wifi version doesn't have callan firmware
    # ipad doesn't hav haptic firmware
    # ipad wifi version doesn't have wirelesspower firmware
    KERNEL2="kernelcache.release.ipad11x"
elif [[ $IDENTIFIER == iPad11,6 ]]; then
    REFER="ipad11b"
    REFER2="ipad11b"
    BOARDID="j171aap"
    BOARDID2="j171a"
    NAME="iPad (8th generation, Wi-Fi only) ($BOARDID)"
    AOP14="aopfw-ipad11baop.im4p"
    AOP="aopfw-ipad11baop.RELEASE.im4p"
    IOFW="SmartIOFirmware_ASCv2.im4p"
    GFX="armfw_g11p.im4p"
    ISP="adc-petra-j17x.im4p"
    ANE="h11_ane_fw_quin.im4p"
    AVE="AppleAVE2FW_H11.im4p"
    MTFW="J171a_Multitouch.im4p"
    # ipad wifi version doesn't have callan firmware
    # ipad doesn't hav haptic firmware
    # ipad wifi version doesn't have wirelesspower firmware
    KERNEL2="kernelcache.release.ipad11x"
elif [[ $IDENTIFIER == iPad11,7 ]]; then
    REFER="ipad11b"
    REFER2="ipad11b"
    BOARDID="j172aap"
    BOARDID2="j172a"
    NAME="iPad (8th generation, Cellular) ($BOARDID)"
    AOP14="aopfw-ipad11baop.im4p"
    AOP="aopfw-ipad11baop.RELEASE.im4p"
    IOFW="SmartIOFirmware_ASCv2.im4p"
    GFX="armfw_g11p.im4p"
    ISP="adc-petra-j17x.im4p"
    ANE="h11_ane_fw_quin.im4p"
    AVE="AppleAVE2FW_H11.im4p"
    MTFW="J172a_Multitouch.im4p"
    # ipad wifi version doesn't have callan firmware
    # ipad doesn't hav haptic firmware
    # ipad wifi version doesn't have wirelesspower firmware
    KERNEL2="kernelcache.release.ipad11x"
elif [[ $IDENTIFIER == iPad12,1 ]]; then
    REFER="ipad12p"
    REFER2="ipad12p"
    BOARDID="j181ap"
    BOARDID2="j181"
    NAME="iPad (9th generation, Wi-Fi only) ($BOARDID)"
    AOP14="aopfw-ipad12paop.im4p"
    AOP="aopfw-ipad12paop.RELEASE.im4p"
    IOFW="SmartIOFirmware_ASCv2.im4p"
    GFX="armfw_g12p.im4p"
    ISP="adc-zelus-j18x.im4p"
    ANE="h12_ane_fw_metis.im4p"
    AVE="AppleAVE2FW_H12.im4p"
    MTFW="J181_Multitouch.im4p"
    # ipad wifi version doesn't have callan firmware
    # ipad doesn't hav haptic firmware
    # ipad wifi version doesn't have wirelesspower firmware
    KERNEL2="kernelcache.release.ipad12x"
elif [[ $IDENTIFIER == iPad12,2 ]]; then
    REFER="ipad12p"
    REFER2="ipad12p"
    BOARDID="j182ap"
    BOARDID2="j182"
    NAME="iPad (9th generation, Cellular) ($BOARDID)"
    AOP14="aopfw-ipad12paop.im4p"
    AOP="aopfw-ipad12paop.RELEASE.im4p"
    IOFW="SmartIOFirmware_ASCv2.im4p"
    GFX="armfw_g12p.im4p"
    ISP="adc-zelus-j18x.im4p"
    ANE="h12_ane_fw_metis.im4p"
    AVE="AppleAVE2FW_H12.im4p"
    MTFW="J182_Multitouch.im4p"
    # ipad wifi version doesn't have callan firmware
    # ipad doesn't hav haptic firmware
    # ipad wifi version doesn't have wirelesspower firmware
    KERNEL2="kernelcache.release.ipad12x"
elif [[ $IDENTIFIER == iPhone11,2 ]]; then
    REFER="iphone11"
    REFER2="d321"
    BOARDID="d321ap"
    BOARDID2="d321"
    NAME="iPhone XS ($BOARDID)"
    AOP14="aopfw-iphone11aop.im4p"
    AOP="aopfw-iphone11aop.RELEASE.im4p"
    IOFW="SmartIOFirmware_ASCv2.im4p"
    GFX="armfw_g11p.im4p"
    ISP="adc-petra-d3x.im4p"
    ANE="h11_ane_fw_quin.im4p"
    AVE="AppleAVE2FW_H11.im4p"
    CALLAN="D321_CallanFirmware.im4p"
    HAPTICASSET="D321_HapticAssets.im4p"
    MTFW="D321_Multitouch.im4p"
    WIRELESS="WirelessPower.iphone11.im4p"
    KERNEL2="kernelcache.release.iphone11x"
elif [[ $IDENTIFIER == iPhone11,4 ]]; then
    REFER="iphone11"
    REFER2="d331"
    BOARDID="d331ap"
    BOARDID2="d331"
    NAME="iPhone XS Max ($BOARDID)"
    AOP14="aopfw-iphone11aop.im4p"
    AOP="aopfw-iphone11aop.RELEASE.im4p"
    IOFW="SmartIOFirmware_ASCv2.im4p"
    GFX="armfw_g11p.im4p"
    ISP="adc-petra-d3x.im4p"
    ANE="h11_ane_fw_quin.im4p"
    AVE="AppleAVE2FW_H11.im4p"
    CALLAN="D331_CallanFirmware.im4p"
    HAPTICASSET="D331_HapticAssets.im4p"
    MTFW="D331_Multitouch.im4p"
    WIRELESS="WirelessPower.iphone11.im4p"
    KERNEL2="kernelcache.release.iphone11x"
elif [[ $IDENTIFIER == iPhone11,6 ]]; then
    REFER="iphone11"
    REFER2="d331p"
    BOARDID="d331pap"
    BOARDID2="d331p"
    NAME="iPhone XS Max ($BOARDID)"
    AOP14="aopfw-iphone11aop.im4p"
    AOP="aopfw-iphone11aop.RELEASE.im4p"
    IOFW="SmartIOFirmware_ASCv2.im4p"
    GFX="armfw_g11p.im4p"
    ISP="adc-petra-d3x.im4p"
    ANE="h11_ane_fw_quin.im4p"
    AVE="AppleAVE2FW_H11.im4p"
    CALLAN="D331P_CallanFirmware.im4p"
    HAPTICASSET="D331P_HapticAssets.im4p"
    MTFW="D331P_Multitouch.im4p"
    WIRELESS="WirelessPower.iphone11.im4p"
    KERNEL2="kernelcache.release.iphone11x"
elif [[ $IDENTIFIER == iPhone12,1 ]]; then
    REFER="iphone12b"
    REFER2="n104"
    BOARDID="n104ap"
    BOARDID2="n104"
    NAME="iPhone 11 ($BOARDID)"
    AOP14="aopfw-iphone12baop.im4p"
    AOP="aopfw-iphone12baop.RELEASE.im4p"
    IOFW="SmartIOFirmware_ASCv2.im4p"
    IOFW13="SmartIOFirmwareT8030.im4p"
    AVE13="AppleAVE2FW.im4p"
    GFX="armfw_g12p.im4p"
    ISP="adc-zelus-n104.im4p"
    ANE="h12_ane_fw_metis.im4p"
    AVE="AppleAVE2FW_H12.im4p"
    CALLAN="N104_AudioCodecFirmware.im4p"
    HAPTICASSET="N104_HapticAssets.im4p"
    MTFW="N104_Multitouch.im4p"
    LEAPHAPTIC="N104_LeapHapticsFirmware.im4p"
    WIRELESS="WirelessPower.iphone12b.im4p"
    KERNEL2="kernelcache.release.iphone12x"
elif [[ $IDENTIFIER == iPhone12,3 ]]; then
    REFER="iphone12"
    REFER2="d421"
    BOARDID="d421ap"
    BOARDID2="d421"
    NAME="iPhone 11 Pro ($BOARDID)"
    AOP14="aopfw-iphone12aop.im4p"
    AOP="aopfw-iphone12aop.RELEASE.im4p"
    IOFW="SmartIOFirmware_ASCv2.im4p"
    IOFW13="SmartIOFirmwareT8030.im4p"
    AVE13="AppleAVE2FW.im4p"
    GFX="armfw_g12p.im4p"
    ISP="adc-zelus-d4x.im4p"
    ANE="h12_ane_fw_metis.im4p"
    AVE="AppleAVE2FW_H12.im4p"
    CALLAN="D421_AudioCodecFirmware.im4p"
    HAPTICASSET="D421_HapticAssets.im4p"
    MTFW="D421_Multitouch.im4p"
    LEAPHAPTIC="D421_LeapHapticsFirmware.im4p"
    WIRELESS="WirelessPower.iphone12.im4p"
    KERNEL2="kernelcache.release.iphone12x"
elif [[ $IDENTIFIER == iPhone12,5 ]]; then
    REFER="iphone12"
    REFER2="d431"
    BOARDID="d431ap"
    BOARDID2="d431"
    NAME="iPhone 11 Pro Max ($BOARDID)"
    AOP14="aopfw-iphone12aop.im4p"
    AOP="aopfw-iphone12aop.RELEASE.im4p"
    IOFW="SmartIOFirmware_ASCv2.im4p"
    IOFW13="SmartIOFirmwareT8030.im4p"
    AVE13="AppleAVE2FW.im4p"
    GFX="armfw_g12p.im4p"
    ISP="adc-zelus-d4x.im4p"
    ANE="h12_ane_fw_metis.im4p"
    AVE="AppleAVE2FW_H12.im4p"
    CALLAN="D431_AudioCodecFirmware.im4p"
    HAPTICASSET="D431_HapticAssets.im4p"
    MTFW="D431_Multitouch.im4p"
    LEAPHAPTIC="D431_LeapHapticsFirmware.im4p"
    WIRELESS="WirelessPower.iphone12.im4p"
    KERNEL2="kernelcache.release.iphone12x"
elif [[ $IDENTIFIER == iPhone12,8 ]]; then
    REFER="iphone12c"
    REFER2="d79"
    BOARDID="d79ap"
    BOARDID2="d79"
    NAME="iPhone SE 2nd generation ($BOARDID)"
    AOP14="aopfw-iphone12caop.im4p"
    AOP="aopfw-iphone12caop.RELEASE.im4p"
    IOFW="SmartIOFirmware_ASCv2.im4p"
    IOFW13="SmartIOFirmwareT8030.im4p"
    GFX="armfw_g12p.im4p"
    ISP="adc-zelus-d79.im4p"
    ANE="h12_ane_fw_metis.im4p"
    AVE="AppleAVE2FW_H12.im4p"
    AVE13="AppleAVE2FW.im4p"
    CALLAN="D79_AudioCodecFirmware.im4p"
    MTFW="D79_Multitouch.im4p"
    WIRELESS="WirelessPower.iphone12c.im4p"
    KERNEL2="kernelcache.release.iphone12x"
elif [[ $IDENTIFIER == iPhone10,1 || $IDENTIFIER == iPhone10,4 || $IDENTIFIER == iPhone10,2 || $IDENTIFIER == iPhone10,5 ]]; then
    REFER="iphone10"
elif [[ $IDENTIFIER == iPhone10,3 || $IDENTIFIER == iPhone10,6 ]]; then
    REFER="iphone10b"
elif [[ $IDENTIFIER == iPad4,1 || $IDENTIFIER == iPad4,2 || $IDENTIFIER == iPad4,3 ]]; then
    REFER="ipad4"
    REFER2="ipad4"
elif [[ $IDENTIFIER == iPad4,4 || $IDENTIFIER == iPad4,5 || $IDENTIFIER == iPad4,6 ]]; then
    REFER="ipad4b"
    REFER2="ipad4b"
elif [[ $IDENTIFIER == iPad4,7 || $IDENTIFIER == iPad4,8 || $IDENTIFIER == iPad4,9 ]]; then
    REFER="ipad4bm"
    REFER2="ipad4bm"
elif [[ $IDENTIFIER == iPad5,1 || $IDENTIFIER == iPad5,2 ]]; then
    REFER="ipad5"
    REFER2="ipad5"
elif [[ $IDENTIFIER == iPad5,3 || $IDENTIFIER == iPad5,4 ]]; then
    REFER="ipad5b"
    REFER2="ipad5b"
else
    echo "Unsupported device"
    exit 1
fi

if [[ $IDENTIFIER == iPhone6,1 ]]; then
    BOARDID="n51ap"
    BOARDID2="n51"
    NAME="iPhone 5S (GSM, $BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPhone6,2 ]]; then
    BOARDID="n53ap"
    BOARDID2="n53"
    NAME="iPhone 5S (Global, $BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPhone7,2 ]]; then
    BOARDID="n61ap"
    BOARDID2="n61"
    REFER2="$BOARDID2"
    NAME="iPhone 6 ($BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPhone7,1 ]]; then
    BOARDID="n56ap"
    BOARDID2="n56"
    REFER2="$BOARDID2"
    NAME="iPhone 6 Plus ($BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPhone10,1 ]]; then
    BOARDID="d20ap"
    BOARDID2="d20"
    REFER2="$BOARDID2"
    NAME="iPhone 8 (Global, $BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPhone10,4 ]]; then
    BOARDID="d201ap"
    BOARDID2="d20"
    REFER2="$BOARDID2"
    NAME="iPhone 8 (GSM, $BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPhone10,2 ]]; then
    BOARDID="d21ap"
    BOARDID2="d21"
    REFER2="$BOARDID2"
    NAME="iPhone 8 Plus (Global, $BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPhone10,5 ]]; then
    BOARDID="d211ap"
    BOARDID2="d21"
    REFER2="$BOARDID2"
    NAME="iPhone 8 Plus (GSM, $BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPhone10,3 ]]; then
    BOARDID="d22ap"
    BOARDID2="d22"
    REFER2="$BOARDID2"
    NAME="iPhone X (Global, $BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPhone10,6 ]]; then
    BOARDID="d221ap"
    BOARDID2="d22"
    REFER2="$BOARDID2"
    NAME="iPhone X (GSM, $BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPad4,1 ]]; then
    BOARDID="j71ap"
    BOARDID2="j71"
    NAME="iPad Air (Wi-Fi only, $BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPad4,2 ]]; then
    BOARDID="j72ap"
    BOARDID2="j72"
    NAME="iPad Air (Cellular, $BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPad4,3 ]]; then
    BOARDID="j73ap"
    BOARDID2="j73"
    NAME="iPad Air (China, $BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPad4,4 ]]; then
    BOARDID="j85ap"
    BOARDID2="j85"
    NAME="iPad mini 2 (Wi-Fi only, $BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPad4,5 ]]; then
    BOARDID="j86ap"
    BOARDID2="j86"
    NAME="iPad mini 2 (Cellular, $BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPad4,6 ]]; then
    BOARDID="j87ap"
    BOARDID2="j87"
    NAME="iPad mini 2 (China, $BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPad4,7 ]]; then
    BOARDID="j85map"
    BOARDID2="j85m"
    NAME="iPad mini 3 (Wi-Fi only, $BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPad4,8 ]]; then
    BOARDID="j86map"
    BOARDID2="j86m"
    NAME="iPad mini 3 (Cellular, $BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPad4,9 ]]; then
    BOARDID="j87map"
    BOARDID2="j87m"
    NAME="iPad mini 3 (China, $BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPad5,1 ]]; then
    BOARDID="j96ap"
    BOARDID2="j96"
    NAME="iPad mini 4 (Wi-Fi only, $BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPad5,2 ]]; then
    BOARDID="j97ap"
    BOARDID2="j97"
    NAME="iPad mini 4 (Cellular, $BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPad5,3 ]]; then
    BOARDID="j81ap"
    BOARDID2="j81"
    NAME="iPad Air 2 (Wi-Fi only, $BOARDID) - $IDENTIFIER"
elif [[ $IDENTIFIER == iPad5,4 ]]; then
    BOARDID="j82ap"
    BOARDID2="j82"
    NAME="iPad Air 2 (Cellular, $BOARDID) - $IDENTIFIER"
fi

if [[ $IDENTIFIER == iPad5* ]]; then
    LATEST_VERSION="15.8.8"
elif [[ $IDENTIFIER == iPhone10* ]]; then
    LATEST_VERSION="16.7.16"
elif [[ $IDENTIFIER == iPhone11* ]]; then
    LATEST_VERSION="18.7.13"
elif [[ $IDENTIFIER == iPhone12* || $IDENTIFIER == iPad12* ]]; then
    LATEST_VERSION="27.3.1"
elif [[ $IDENTIFIER == iPad11* ]]; then
    LATEST_VERSION="26.7.5"
else
    LATEST_VERSION="12.5.8"
fi

IBSS="iBSS.$REFER2.RELEASE.im4p"
IBEC="iBEC.$REFER2.RELEASE.im4p"
LLB="LLB.$REFER2.RELEASE.im4p"
IBOOT="iBoot.$REFER2.RELEASE.im4p"
LLB10="LLB.$BOARDID2.RELEASE.im4p"
IBOOT10="iBoot.$BOARDID2.RELEASE.im4p"
DEVICETREE="DeviceTree.$BOARDID.im4p"
ALLFLASH="all_flash.$BOARDID.production"
KERNEL="kernelcache.release.$REFER"
IBSS10="iBSS.$BOARDID2.RELEASE.im4p"
IBEC10="iBEC.$BOARDID2.RELEASE.im4p"
IBSS7="iBSS.$BOARDID.RELEASE.im4p"
IBEC7="iBEC.$BOARDID.RELEASE.im4p"
KERNEL10="kernelcache.release.$BOARDID2"

INFO_TEXT="surrealra1n - $CURRENT_VERSION
Tether Downgrader for some checkm8 64bit devices, iOS 7.0 - 17.6.1

Uses latest SHSH blobs (for tethered downgrades)
iSuns9 fork of asr64_patcher is used for patching ASR
Huge thanks to bodyc1m for iPod touch 6 support, including the Arch Linux/Fedora port they did.
Huge thanks to Mineek for seprmvr64.

Device: $NAME
ECID: $ECID

Device is in $MODE mode."

save_activation_records(){

if [[ $MODE == Normal ]]; then
    echo "Make sure your device is jailbroken, and has openSSH installed!"
    sleep 5
else
    echo "Saving activation records cannot be done when the device is in recovery, or DFU."
    echo "Your device must be in normal mode, and jailbroken to save activation records."
    exit 1
fi

if [[ $DEVICE_VERSION == 15.* ]]; then
    CONNECT_AS="mobile"
else
    CONNECT_AS="root"
fi
echo "SSH will connect as $CONNECT_AS"
echo "Make sure your computer and device is connected to the same Wi-Fi network."
read -p "Insert the IP of your device, go to Settings/Wi-Fi/Wi-Fi network/Information/IP Address: " ip_address
read -p "Enter the SSH Password of your device: " sshpwd
mkdir -p activation_records/$ECID
sudo ./bin/sshpass -p "$sshpwd" scp -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no $CONNECT_AS@"$ip_address":/private/var/containers/Data/System/*/Library/activation_records/activation_record.plist activation_records/$ECID/activation_record.plist
if [[ ! -f "activation_records/$ECID/activation_record.plist" ]]; then
    echo "activation_record.plist did not save correctly. Cannot continue."
    exit 1
fi
sudo ./bin/sshpass -p "$sshpwd" scp -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no $CONNECT_AS@"$ip_address":/private/var/mobile/Library/FairPlay/iTunes_Control/iTunes/IC-Info.sisv activation_records/$ECID/IC-Info.sisv
if [[ ! -f "activation_records/$ECID/IC-Info.sisv" ]]; then
    echo "IC-Info.sisv did not save correctly. Cannot continue."
    exit 1
fi
if [[ $DEVICE_VERSION == 15.* ]]; then
    # re-set permissions for com.apple.commcenter.device_specific_nobackup.plist and move to different dir, so you can download it when connected via mobile
    sudo ./bin/sshpass -p "$sshpwd" ssh -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no $CONNECT_AS@"$ip_address" "echo "$sshpwd" | sudo -S cp /private/var/wireless/Library/Preferences/com.apple.commcenter.device_specific_nobackup.plist /private/var/containers/Data/System/"
    sudo ./bin/sshpass -p "$sshpwd" ssh -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no $CONNECT_AS@"$ip_address" "echo "$sshpwd" | sudo -S chown mobile:mobile /private/var/containers/Data/System/com.apple.commcenter.device_specific_nobackup.plist"
    sudo ./bin/sshpass -p "$sshpwd" scp -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no $CONNECT_AS@"$ip_address":/private/var/containers/Data/System/com.apple.commcenter.device_specific_nobackup.plist activation_records/$ECID/com.apple.commcenter.device_specific_nobackup.plist
else
    sudo ./bin/sshpass -p "$sshpwd" scp -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no $CONNECT_AS@"$ip_address":/private/var/wireless/Library/Preferences/com.apple.commcenter.device_specific_nobackup.plist activation_records/$ECID/com.apple.commcenter.device_specific_nobackup.plist
fi
if [[ ! -f "activation_records/$ECID/com.apple.commcenter.device_specific_nobackup.plist" ]]; then 
    echo "com.apple.commcenter.device_specific_nobackup.plist did not save correctly. Cannot continue."
    sudo rm -rf activation_records/$ECID
    exit 1
fi
echo "Activation records are now saved"
sleep 4

}

activation_records_check(){

if [[ "$ECID" == 0x* || "$ECID" == 0X* ]]; then
    ECID_CLEAN="${ECID#0x}"
    ECID_CLEAN="${ECID_CLEAN#0X}"
    ECID_DEC=$(printf '%d' "0x$ECID_CLEAN")
else
    ECID_CLEAN="$ECID"
    ECID_DEC="$ECID"
fi

if [[ ! -f "activation_records/$ECID_DEC/activation_record.plist" || ! -f "activation_records/$ECID_DEC/IC-Info.sisv" ]]; then
    save_activation_records
fi

}

misc_utils(){

clear
echo "$INFO_TEXT"
echo ""
echo "Options:"
echo ""
echo "1. Reinstall surrealra1n"
echo "2. Clear all created boot files and restore files"
if [[ -d "surrealra1n.old" ]]; then
    echo "3. Go back to previous version of surrealra1n"
    echo "4. Back"
else
    echo "3. Back"
fi
if [[ -d "surrealra1n.old" ]]; then
    read -p "Please input an option (1-4): " misc_utils_options
else
    read -p "Please input an option (1-3): " misc_utils_options
fi
if [[ $misc_utils_options == 1 ]]; then
    echo "WARNING: All of your boot files, and other things will be deleted (if any files are in the surrealra1n directory, they will be erased), and surrealra1n will be fresh installed."
    read -p "Are you sure you want to reinstall surrealra1n? (y/N): " surrealra1n_reinstall
    if [[ $surrealra1n_reinstall == Y || $surrealra1n_reinstall == y ]]; then
        sudo rm -rf ./*
        git clone --branch development https://github.com/pwnerblu/surrealra1n repo --recursive
        if [[ ! -d repo ]]; then
            echo "Failed to clone repository. You will need to fetch surrealra1n from releases on GitHub"
            exit 1
        fi
        echo "Copying new files..."
        cp -av repo/. ./
        chmod +x surrealra1n.sh

        rm -rf "repo"
        echo "surrealra1n has been reinstalled! Please run the script again"
        exit 0
    else
        echo "surrealra1n reinstall has been canceled."
        misc_utils
    fi
elif [[ $misc_utils_options == 2 ]]; then
    echo "WARNING: All of your boot files and restore files will be deleted. You will need to re-create them afterwards if you proceed."
    echo "This may be useful if you want more disk space."
    read -p "Are you sure you want to clear these files? (y/N): " clear_files    
    if [[ $clear_files == y || $clear_files == Y ]]; then
        sudo rm -rf "boot"
        sudo rm -rf "restorefiles"
        sudo rm -rf "noseprestore"
    else
        echo "Clearing boot files/restore files has been canceled"
        misc_utils
    fi
elif [[ $misc_utils_options == 3 ]] && [[ -d "surrealra1n.old" ]]; then
    old_version=$(cat surrealra1n.old/oldversion.txt)
    if [[ "$old_version" == *beta* ]]; then
        echo "Rollback feature is not supported if you update from a beta."
        rm -rf "surrealra1n.old"
        sleep 4
        misc_utils
        return
    fi
    echo "WARNING: This will restore surrealra1n to the previous version backed up in surrealra1n.old."
    echo "Any new features from this surrealra1n release may not exist in the previous version"
    read -p "Are you sure you want to go back to the previous version? (y/N): " rollback_confirm
    if [[ $rollback_confirm == Y || $rollback_confirm == y ]]; then
        rm -rf "bin"
        rm -rf "futurerestore"
        rm -rf "keys"
        rm -rf surrealra1n.sh
        cp -av surrealra1n.old/. ./
        chmod +x surrealra1n.sh
        rm -rf "surrealra1n.old"
        echo "surrealra1n has been restored to the previous version! Please run the script again."
        echo "You can upgrade to the latest version at any time later if you want to be on latest again."
        exit 0
    else
        echo "Rollback has been canceled."
        misc_utils
    fi
elif [[ $misc_utils_options == 3 ]] || [[ $misc_utils_options == 4 ]]; then
    main_menu
else
    echo "Invalid option. Exiting."
    exit 1
fi

}

pwn_device(){

if [[ $IDENTIFIER == iPhone6* || $IDENTIFIER == iPad4* ]] && [[ $dist == 1 || $dist == 2 || $dist == 5 ]]; then
    echo "A7 devices may have issues pwning on Linux"
    echo "If you have a MacBook, use surrealra1n on that instead"
    echo "You may choose to continue attempting to pwn with Linux"
    read -p "Press enter to continue"
fi

echo "Checking if this device is in pwned DFU already"
irecovery_output=$(./bin/irecovery -q 2>/dev/null) || true
if echo "$irecovery_output" | grep -q "PWND"; then
    echo "Device is pwned!"
    if [[ $IDENTIFIER == iPhone11* || $IDENTIFIER == iPhone12* || $IDENTIFIER == iPad11* || $IDENTIFIER == iPad12* ]]; then
        echo "Skipping gaster reset"
    else
        ./bin/gaster reset
    fi
    return
elif [[ $IDENTIFIER == iPhone11* || $IDENTIFIER == iPhone12* || $IDENTIFIER == iPad11* || $IDENTIFIER == iPad12* ]]; then
    echo "Proceed to do the following:"
    echo "A12/A13 tether downgrades are for advanced users only. If you don't know what you're doing, DO not proceed"
    echo "Disconnect your device from the computer, then connect it to your Pi Pico"
    echo "Make sure your Pi Pico has the custom firmware required to pwn the device with usbliter8."
    read -p "Press enter to continue once device is pwned successfully AND reconnected to the computer"
else
    echo "Device is not pwned yet, attempting to pwn"
    if [[ $IDENTIFIER == iPhone6* || $IDENTIFIER == iPad4* ]] && [[ $dist == 3 || $dist == 4 ]]; then
        ./bin/ipwnder -p
    else
        ./bin/gaster pwn 
    fi
    ./bin/gaster reset
    if [[ $IDENTIFIER == iPhone10,3 || $IDENTIFIER == iPhone10,6 ]]; then
        ./bin/irecovery -f surrealra1n.sh
        ./bin/gaster reset
    fi
fi

echo "Checking if this device has pwned successfully"
irecovery_output=$(./bin/irecovery -q 2>/dev/null) || true
if echo "$irecovery_output" | grep -q "PWND"; then
    echo "Device is pwned!"
else
    echo "Device has not pwned successfully"
    exit 1
fi

}

dfu_helper(){

if [[ $MODE == Normal || $MODE == Recovery ]]; then
    echo "You need to put your device into DFU mode."
    read -p "Would you like instructions on how to do this? (y/n): " dfu_instructions
    if [[ $dfu_instructions == y || $dfu_instructions == Y ]]; then
        echo "Instructions will begin in:"
        echo "3" && sleep 1 && echo "2" && sleep 1 && echo "1" && sleep 1
        echo "Hold power + home buttons." 
        echo "10" && sleep 1 && echo "9" && sleep 1 && echo "8" && sleep 1 && echo "7" && sleep 1 && echo "6" && sleep 1 && echo "5" && sleep 1 && echo "4" && sleep 1 && echo "3" && sleep 1 && echo "2" && sleep 1 && echo "1" && sleep 1
        echo "Release the power button now, but keep holding home button."
        echo "5" && sleep 1 && echo "4" && sleep 1 && echo "3" && sleep 1 && echo "2" && sleep 1 && echo "1" && sleep 1
    else
        echo "Put your device into DFU mode now"
    fi
fi

echo "Checking for DFU devices"
if [[ $dfu_instructions == Y || $dfu_instructions == y ]]; then
    MODE=$(./bin/irecovery -q | grep "^MODE:" | cut -d ':' -f2 | xargs) || true
    if [[ $MODE == DFU ]]; then
        echo "The device has entered DFU successfully!"
    else
        echo "Device has not entered DFU mode successfully"
        exit 1
    fi
else
    while true; do
      MODE=$(./bin/irecovery -q 2>/dev/null | grep "^MODE:" | cut -d ':' -f2 | xargs) || true
      if [ "$MODE" = "DFU" ]; then
        echo "Device is now in DFU mode!"
        break
      fi

      sleep 1
    done
fi

}

switch_to_development(){

echo "Fetching latest development version info..."
curl -L -o update/latest_dev.txt https://github.com/pwnerblu/surrealra1n/raw/refs/heads/development/update/latest.txt
DEV_VERSION=$(head -n 1 "update/latest_dev.txt" | tr -d '\r\n')
echo "Current version: $CURRENT_VERSION"
echo "Latest development version: $DEV_VERSION"
echo ""
echo "WARNING: You are about to switch to the development branch."
echo "Development versions are unstable and may contain bugs or breaking changes."
echo ""
read -p "Are you sure you want to switch to development? (y/N): " switch_confirm
if [[ $switch_confirm == Y || $switch_confirm == y ]]; then
    echo "Backing up your current surrealra1n installation..."
    rm -rf "surrealra1n.old"
    mkdir -p surrealra1n.old
    echo "$CURRENT_VERSION" > surrealra1n.old/oldversion.txt
    mv -v bin surrealra1n.old/
    mv -v futurerestore surrealra1n.old/
    mv -v keys surrealra1n.old/
    mv -v surrealra1n.sh surrealra1n.old/
    git clone --branch development https://github.com/pwnerblu/surrealra1n repo --recursive
    if [[ ! -d repo ]]; then
        echo "Failed to clone repository."
        exit 1
    fi
    echo "Copying new files..."
    cp -av repo/. ./
    chmod +x surrealra1n.sh
    rm -rf "repo"
    echo "surrealra1n has been switched to development $DEV_VERSION! Please run the script again."
    exit 0
else
    echo "Switch to development has been canceled."
    main_menu
fi

}

switch_to_main(){

echo "Fetching latest stable version info..."
curl -L -o update/latest_main.txt https://github.com/pwnerblu/surrealra1n/raw/refs/heads/main/update/latest.txt
MAIN_VERSION=$(head -n 1 "update/latest_main.txt" | tr -d '\r\n')

CURRENT_CLEAN=$(echo "$CURRENT_VERSION" | sed 's/ beta//g' | sed 's/ .*//g' | tr -d 'v')
MAIN_CLEAN=$(echo "$MAIN_VERSION" | sed 's/ beta//g' | sed 's/ .*//g' | tr -d 'v')

CURRENT_MAJOR=$(echo "$CURRENT_CLEAN" | cut -d'.' -f1)
CURRENT_MINOR=$(echo "$CURRENT_CLEAN" | cut -d'.' -f2)
CURRENT_PATCH=$(echo "$CURRENT_CLEAN" | cut -d'.' -f3)
CURRENT_PATCH=${CURRENT_PATCH:-0}

MAIN_MAJOR=$(echo "$MAIN_CLEAN" | cut -d'.' -f1)
MAIN_MINOR=$(echo "$MAIN_CLEAN" | cut -d'.' -f2)
MAIN_PATCH=$(echo "$MAIN_CLEAN" | cut -d'.' -f3)
MAIN_PATCH=${MAIN_PATCH:-0}

echo "Current version: $CURRENT_VERSION"
echo "Latest stable version: $MAIN_VERSION"
echo ""

if [[ "$CURRENT_MAJOR" == "$MAIN_MAJOR" && "$CURRENT_MINOR" == "$MAIN_MINOR" && "$CURRENT_PATCH" == "$MAIN_PATCH" ]]; then
    echo "You are already on the stable equivalent of your current version ($MAIN_VERSION)."
    echo "No action needed."
    read -p "Press enter to go back"
    main_menu
    return
fi

if [[ "$CURRENT_MAJOR" -gt "$MAIN_MAJOR" ]] || \
   [[ "$CURRENT_MAJOR" -eq "$MAIN_MAJOR" && "$CURRENT_MINOR" -gt "$MAIN_MINOR" ]]; then
    echo "WARNING: You are currently on $CURRENT_VERSION (development branch)."
    echo "The latest stable version is $MAIN_VERSION (main branch)."
    echo "Since your development version is newer than stable, switching will require a clean reinstall."
    echo "This means ALL boot files, restore files, and binaries will be deleted."
    echo ""
    read -p "Are you sure you want to switch to stable? (y/N): " switch_confirm
    if [[ $switch_confirm == Y || $switch_confirm == y ]]; then
        sudo rm -rf ./*
        git clone --branch main https://github.com/pwnerblu/surrealra1n repo --recursive
        if [[ ! -d repo ]]; then
            echo "Failed to clone repository."
            exit 1
        fi
        echo "Copying new files..."
        cp -av repo/. ./
        chmod +x surrealra1n.sh
        rm -rf "repo"
        echo "surrealra1n has been switched to stable $MAIN_VERSION! Please run the script again."
        exit 0
    else
        echo "Switch to stable has been canceled."
        main_menu
    fi
else
    echo "You are on $CURRENT_VERSION (development branch)."
    echo "Latest stable version is $MAIN_VERSION (main branch)."
    echo "This will upgrade you to stable without wiping your boot/restore files."
    echo ""
    read -p "Would you like to switch to stable? (Y/n): " switch_confirm
    if [[ $switch_confirm == Y || $switch_confirm == y ]]; then
        rm -rf "surrealra1n.old"
        mkdir -p surrealra1n.old
        echo "Backing up your current surrealra1n installation..."
        echo "$CURRENT_VERSION" > surrealra1n.old/oldversion.txt
        mv -v bin surrealra1n.old/
        mv -v futurerestore surrealra1n.old/
        mv -v keys surrealra1n.old/
        mv -v surrealra1n.sh surrealra1n.old/
        git clone --branch main https://github.com/pwnerblu/surrealra1n repo --recursive
        if [[ ! -d repo ]]; then
            echo "Failed to clone repository."
            exit 1
        fi
        echo "Copying new files..."
        cp -av repo/. ./
        chmod +x surrealra1n.sh
        rm -rf "repo"
        echo "surrealra1n has been switched to stable $MAIN_VERSION! Please run the script again."
        exit 0
    else
        echo "Switch to stable has been canceled."
        main_menu
    fi
fi

}

dfu_helper_a11(){

if [[ $MODE == Normal || $MODE == Recovery ]]; then
    echo "You need to put your device into DFU mode."
    read -p "Would you like instructions on how to do this? (y/n): " dfu_instructions
    if [[ $dfu_instructions == y || $dfu_instructions == Y ]] && [[ $MODE == Recovery ]]; then
        echo "Instructions will begin in:"
        echo "3" && sleep 1 && echo "2" && sleep 1 && echo "1" && sleep 1
        echo "Hold volume down + power buttons." 
        echo "4" && sleep 1 && echo "3" && sleep 1 && ./bin/irecovery -n && echo "2" && sleep 1 && echo "1" && sleep 1
        echo "Release the power button now, but keep holding volume down button."
        echo "8" && sleep 1 && echo "7" && sleep 1 && echo "6" && sleep 1 && echo "5" && sleep 1 && echo "4" && sleep 1 && echo "3" && sleep 1 && echo "2" && sleep 1 && echo "1" && sleep 1
    elif [[ $dfu_instructions == y || $dfu_instructions == Y ]] && [[ $MODE == Normal ]]; then
        echo "Put your device into recovery mode, then continue"
        read -p "Press enter to continue once Device is in Recovery"
        echo "Instructions will begin in:"
        echo "3" && sleep 1 && echo "2" && sleep 1 && echo "1" && sleep 1
        echo "Hold volume down + power buttons." 
        echo "4" && sleep 1 && echo "3" && sleep 1 && ./bin/irecovery -n && echo "2" && sleep 1 && echo "1" && sleep 1
        echo "Release the power button now, but keep holding volume down button."
        echo "8" && sleep 1 && echo "7" && sleep 1 && echo "6" && sleep 1 && echo "5" && sleep 1 && echo "4" && sleep 1 && echo "3" && sleep 1 && echo "2" && sleep 1 && echo "1" && sleep 1
    else
        echo "Put your device into DFU mode now"
    fi
fi

echo "Checking for DFU devices"
if [[ $dfu_instructions == Y || $dfu_instructions == y ]]; then
    MODE=$(./bin/irecovery -q | grep "^MODE:" | cut -d ':' -f2 | xargs) || true
    if [[ $MODE == DFU ]]; then
        echo "The device has entered DFU successfully!"
    else
        echo "Device has not entered DFU mode successfully"
        exit 1
    fi
else
    while true; do
      MODE=$(./bin/irecovery -q 2>/dev/null | grep "^MODE:" | cut -d ':' -f2 | xargs) || true
      if [ "$MODE" = "DFU" ]; then
        echo "Device is now in DFU mode!"
        break
      fi

      sleep 1
    done
fi

}

reset_restore_vars() {
    IPSW_PATH=""
    IPSW_PATH_LATEST=""
    SHSH_PATH=""
    VERSION=""
    BUILD=""
    VERSION_LATEST=""
    override_because_mini4_16="0"
}

sep_checker(){

if [[ $IDENTIFIER == iPhone6* ]] && [[ $VERSION == 8.0* || $VERSION == 8.1* || $VERSION == 8.2* ]] && [[ $dist == 3 || $dist == 4 ]]; then
    echo "SEP is incompatible"
    echo "While this part is true, there is now an experimental untether downgrade implemented into this tool."
    echo "Although this is not really for the end-users, and we will not provide full support for this."
    echo "Issues that currently exist:"
    echo "1. Touch ID will not work"
    echo "2. Passcode will not work"
    echo "3. Password protected Wi-Fi networks will not work"
    echo "4. Battery life may be affected"
    echo "5. Potentially other broken features"
    read -p "Press enter to continue"
elif [[ $IDENTIFIER == iPhone6* || $IDENTIFIER == iPhone7* || $IDENTIFIER == iPad5,1 || $IDENTIFIER == iPad5,2 || $IDENTIFIER == iPod7* || $IDENTIFIER == iPad4,1 || $IDENTIFIER == iPad4,2 || $IDENTIFIER == iPad4,3 || $IDENTIFIER == iPad4,4 || $IDENTIFIER == iPad4,5 ]] && [[ $VERSION == 7.* || $VERSION == 8.* || $VERSION == 9.* || $VERSION == 10.0* || $VERSION == 11.0* || $VERSION == 11.1* || $VERSION == 11.2* ]]; then
    echo "SEP is incompatible. Restore cannot continue"
    exit 1
fi
if [[ $IDENTIFIER == iPhone6* ]] && [[ $VERSION == 10.1* ]]; then
    echo "SEP is compatible but Touch ID will break"
    read -p "Press enter to continue"
fi
if [[ $IDENTIFIER == iPhone7* || $IDENTIFIER == iPad5,1 || $IDENTIFIER == iPad5,2 ]] && [[ $VERSION == 10.1* || $VERSION == 10.2* || $VERSION == 10.3* ]]; then
    echo "SEP is compatible but Touch ID will break, device may take 3-5 minutes to boot, and may hang during Setup"
    read -p "Press enter to continue"
fi
if [[ $IDENTIFIER == iPad5* ]] && [[ $VERSION == 13.* ]]; then
    echo "SEP is compatible but Touch ID will break, device may take 3-5 minutes to boot, and may hang for 30 seconds when it reaches the Touch ID part of Setup. Deep sleep issues are also very likely"
fi
if [[ $IDENTIFIER == iPad5,1 || $IDENTIFIER == iPad5,2 ]] && [[ $VERSION == 11.3* || $VERSION == 11.4* || $VERSION == 12.* ]]; then
    echo "SEP is compatible but Touch ID will break"
    read -p "Press enter to continue"
fi
if [[ $IDENTIFIER == iPad5,3 || $IDENTIFIER == iPad5,4 ]] && [[ $VERSION == 8.* || $VERSION == 9.* || $VERSION == 10.* || $VERSION == 11.* || $VERSION == 12.* ]]; then
    echo "SEP is incompatible. Restore cannot continue"
    exit 1
fi
if [[ $IDENTIFIER == iPhone10* ]] && [[ $VERSION == 14.3* || $VERSION == 14.4* || $VERSION == 14.5* || $VERSION == 14.6* || $VERSION == 14.7* || $VERSION == 14.8* || $VERSION == 15.* ]]; then
    echo "SEP is partially incompatible"
    echo "Device will be unable to activate after the restore."
    echo "And potentially other broken features"
    read -p "Press enter to continue"
fi
if [[ $IDENTIFIER == iPhone10* ]] && [[ $VERSION == 11.* || $VERSION == 12.* || $VERSION == 13.* || $VERSION == 14.0* || $VERSION == 14.1* || $VERSION == 14.2* ]]; then
    echo "SEP is incompatible. Restore cannot continue"
    exit 1
fi

}

download_tvos_sep(){

mkdir -p tmp
sep_path="tmp/sep-firmware.j42d.RELEASE.im4p"
manifest_path="tmp/BuildManifest-SEP.plist"
sep_ipsw="https://secure-appldnld.apple.com/tvos10.2.2/091-23452-20170720-5D53229C-6A56-11E7-8577-8B2C4A4DD6D5/AppleTV5,3_10.2.2_14W756_Restore.ipsw"
curl -L -o tmp/BuildManifest-SEP.plist https://github.com/pwnerblu/cursed-sep-resources/raw/refs/heads/main/BuildManifest-$IDENTIFIER.plist
sudo ./bin/pzb -g Firmware/all_flash/sep-firmware.j42d.RELEASE.im4p $sep_ipsw
sudo mv -v sep-firmware.j42d.RELEASE.im4p $sep_path

}

download_tvos13_sep(){

mkdir -p tmp
sep_path="tmp/sep-firmware.j42d.RELEASE.im4p"
manifest_path="tmp/BuildManifest-SEP.plist"
sep_ipsw="https://updates.cdn-apple.com/2026SummerFCS/fullrestores/142-23175/686B5890-EE38-4DFD-9A0D-6848A994D337/AppleTV5,3_26.6.1_23L781_Restore.ipsw"
curl -L -o tmp/BuildManifest-SEP.plist https://github.com/pwnerblu/cursed-sep-resources/raw/refs/heads/main/BuildManifest-$IDENTIFIER.plist
sudo ./bin/pzb -g BuildManifest.plist $sep_ipsw
sudo ./bin/pzb -g Firmware/all_flash/sep-firmware.j42d.RELEASE.im4p $sep_ipsw
sudo mv -v sep-firmware.j42d.RELEASE.im4p $sep_path
sudo mv -v BuildManifest.plist $manifest_path
sudo plutil -replace BuildIdentities.0.Info.DeviceClass -string "$BOARDID" $manifest_path
sudo plutil -replace BuildIdentities.1.Info.DeviceClass -string "$BOARDID" $manifest_path
sudo plutil -replace BuildIdentities.2.Info.DeviceClass -string "$BOARDID" $manifest_path

}

download_iphone6_sep(){

mkdir -p tmp
sep_path="tmp/sep-firmware.n61.RELEASE.im4p"
manifest_path="tmp/BuildManifest-SEP.plist"
sep_ipsw="https://updates.cdn-apple.com/2026WinterFCS/fullrestores/047-28352/B80B4A86-C206-4C4F-8D35-65579694AEE9/iPhone_4.7_12.5.8_16H88_Restore.ipsw"
curl -L -o tmp/BuildManifest-SEP.plist https://github.com/pwnerblu/cursed-sep-resources/raw/refs/heads/main/BuildManifest-$IDENTIFIER-12.5.8.plist
sudo ./bin/pzb -g Firmware/all_flash/sep-firmware.n61.RELEASE.im4p $sep_ipsw
sudo mv -v sep-firmware.n61.RELEASE.im4p $sep_path

}

download_1033_ota_sep(){

mkdir -p tmp
sep_path="tmp/sep-firmware.$BOARDID2.RELEASE.im4p"
sep_name="sep-firmware.$BOARDID2.RELEASE.im4p"
manifest_path="tmp/BuildManifest-SEP.plist"
if [[ $IDENTIFIER == iPhone6* ]]; then
    sep_ipsw="http://appldnld.apple.com/ios10.3.3/091-23133-20170719-CA8E78E6-6977-11E7-968B-2B9100BA0AE3/iPhone_4.0_64bit_10.3.3_14G60_Restore.ipsw"
elif [[ $IDENTIFIER == iPad4* ]]; then
    sep_ipsw="http://appldnld.apple.com/ios10.3.3/091-23378-20170719-CA983C78-6977-11E7-8922-3D9100BA0AE3/iPad_64bit_10.3.3_14G60_Restore.ipsw"
fi
curl -L -o tmp/BuildManifest-SEP.plist https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/resources/manifest/BuildManifest_${IDENTIFIER}_10.3.3.plist
sudo ./bin/pzb -g Firmware/all_flash/$sep_name $sep_ipsw
sudo mv -v $sep_name $sep_path

}

prepatch_ibssibec_fr(){

sudo mkdir -p /tmp/futurerestore
mkdir -p work
./bin/img4tool -s "$SHSH_PATH" -e -m "$IDENTIFIER-im4m"
if [[ $IDENTIFIER == iPod7* && $VERSION == 13.* || $VERSION == 14.* ]]; then
    IPSW_PATH="$restoredir/custom.ipsw"
    BUILD="16H88"   
fi
im4m="$IDENTIFIER-im4m"
IBSS_KEY=$(grep "ibss-$VERSION:" "$KEY_FILE" | cut -d':' -f2 | xargs)
IBEC_KEY=$(grep "ibec-$VERSION:" "$KEY_FILE" | cut -d':' -f2 | xargs)
if [[ $IDENTIFIER == iPhone10,1 || $IDENTIFIER == iPhone10,4 ]]; then
    ipsw_url="https://updates.cdn-apple.com/2020WinterFCS/fullrestores/001-87486/23310DA1-A434-4192-87BC-31429FD2D625/iPhone_4.7_P3_14.3_18C66_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone10,2 || $IDENTIFIER == iPhone10,5 ]]; then
    ipsw_url="https://updates.cdn-apple.com/2020WinterFCS/fullrestores/001-87451/EE6AEB4B-1BF7-4FBF-9D29-A8C7B970B495/iPhone_5.5_P3_14.3_18C66_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone10,3 || $IDENTIFIER == iPhone10,6 ]]; then
    ipsw_url="https://updates.cdn-apple.com/2020WinterFCS/fullrestores/001-87865/458334F5-D8E1-498A-A9FD-08BBD20FE007/iPhone10,3,iPhone10,6_14.3_18C66_Restore.ipsw"
fi
if [[ $VERSION == 10.3* || $VERSION == 11.* || $VERSION == 12.* || $VERSION == 13.* || $VERSION == 14.* || $VERSION == 15.* || $VERSION == 16.* ]]; then
    unzip -j "$IPSW_PATH" "Firmware/dfu/$IBSS" -d work
    unzip -j "$IPSW_PATH" "Firmware/dfu/$IBEC" -d work
    if [[ $IDENTIFIER == iPhone10* ]] && [[ $VERSION == 14.0 ]]; then # just for 14.0 beta 4 restore
        ( cd work && sudo ../bin/pzb -g Firmware/dfu/$IBSS $ipsw_url && sudo ../bin/pzb -g Firmware/dfu/$IBEC $ipsw_url )
    fi
    ./bin/img4 -i work/$IBSS -o work/iBSS.raw -k $IBSS_KEY
    ./bin/img4 -i work/$IBEC -o work/iBEC.raw -k $IBEC_KEY
    ./bin/iBoot64Patcher work/iBSS.raw work/iBSS.patched
    if [[ $IDENTIFIER == iPhone10* ]]; then
        ./bin/iBoot64Patcher work/iBSS.raw work/iBSS.patched -n
    fi
    ./bin/iBoot64Patcher work/iBEC.raw work/iBEC.patched -b "rd=md0 debug=0x2014e -v wdt=-1 nand-enable-reformat=1 -restore amfi=0xff cs_enforcement_disable=1" -n
    sudo ./bin/img4 -i work/iBSS.patched -o /tmp/futurerestore/ibss.$BOARDID.$BUILD.patched.img4 -A -T ibss -M $im4m
    sudo ./bin/img4 -i work/iBEC.patched -o /tmp/futurerestore/ibec.$BOARDID.$BUILD.patched.img4 -A -T ibec -M $im4m
else
    # 10.3 iBSS/iBEC workaround
    IBSS_KEY=$(grep "ibss-10.3:" "$KEY_FILE" | cut -d':' -f2 | xargs)
    IBEC_KEY=$(grep "ibec-10.3:" "$KEY_FILE" | cut -d':' -f2 | xargs)
    if [[ $IDENTIFIER == iPhone6* ]]; then
        ipsw_url="http://appldnld.apple.com/ios10.3/091-02949-20170327-7584B286-0D86-11E7-A4FA-7ECE122AC769/iPhone_4.0_64bit_10.3_14E277_Restore.ipsw"
    elif [[ $IDENTIFIER == iPhone7,2 ]]; then
        ipsw_url="http://appldnld.apple.com/ios10.3/091-02962-20170327-7584E8B4-0D86-11E7-B580-8CCE122AC769/iPhone_4.7_10.3_14E277_Restore.ipsw"
    elif [[ $IDENTIFIER == iPhone7,1 ]]; then
        ipsw_url="http://appldnld.apple.com/ios10.3/091-02950-20170327-75843ACC-0D86-11E7-ACCC-80CE122AC769/iPhone_5.5_10.3_14E277_Restore.ipsw"
    elif [[ $IDENTIFIER == iPad4* ]]; then
        ipsw_url="http://appldnld.apple.com/ios10.3/091-02965-20170327-758BACE4-0D86-11E7-9129-8ECE122AC769/iPad_64bit_10.3_14E277_Restore.ipsw"
    elif [[ $IDENTIFIER == iPad5* ]]; then
        ipsw_url="http://appldnld.apple.com/ios10.3/091-02967-20170327-758827FE-0D86-11E7-9B30-90CE122AC769/iPad_64bit_TouchID_10.3_14E277_Restore.ipsw"
    elif [[ $IDENTIFIER == iPod7* ]]; then
        ipsw_url="http://appldnld.apple.com/ios10.3/091-02958-20170327-75869E66-0D86-11E7-BF4D-88CE122AC769/iPodtouch_10.3_14E277_Restore.ipsw"
    fi
    sudo ./bin/pzb -g Firmware/dfu/$IBSS $ipsw_url
    sudo ./bin/pzb -g Firmware/dfu/$IBEC $ipsw_url
    sudo mv -v $IBSS work/
    sudo mv -v $IBEC work/
    ./bin/img4 -i work/$IBSS -o work/iBSS.raw -k $IBSS_KEY
    ./bin/img4 -i work/$IBEC -o work/iBEC.raw -k $IBEC_KEY
    ./bin/iBoot64Patcher work/iBSS.raw work/iBSS.patched
    ./bin/iBoot64Patcher work/iBEC.raw work/iBEC.patched -b "rd=md0 debug=0x2014e -v wdt=-1 nand-enable-reformat=1 -restore amfi=0xff cs_enforcement_disable=1" -n
    sudo ./bin/img4 -i work/iBSS.patched -o /tmp/futurerestore/ibss.$BOARDID.$BUILD.patched.img4 -A -T ibss -M $im4m
    sudo ./bin/img4 -i work/iBEC.patched -o /tmp/futurerestore/ibec.$BOARDID.$BUILD.patched.img4 -A -T ibec -M $im4m
fi

}

det_rsep_flag(){

if [[ $VERSION == 16.* || $IDENTIFIER == iPhone10,3 || $IDENTIFIER == iPhone10,6 || $IDENTIFIER == iPhone12* ]]; then
    rsep_flag=""
else
    rsep_flag="--no-rsep"
fi

}

restore_with_blobs(){

if [[ -z "$IPSW_PATH" ]]; then
    echo "No IPSW selected. Aborting."
    exit 1
fi
if [[ ! -f "$IPSW_PATH" ]]; then
    echo "IPSW does not exist: $IPSW_PATH"
    exit 1
fi
if [[ -z "$SHSH_PATH" ]]; then
    echo "No SHSH blob selected. Aborting."
    exit 1
fi
if [[ ! -f "$SHSH_PATH" ]]; then
    echo "SHSH blob does not exist: $SHSH_PATH"
    exit 1
fi

if [[ $IDENTIFIER == iPhone10,3 || $IDENTIFIER == iPhone10,6 ]]; then
    echo "iPhone X is not supported yet."
    echo "Legacy iOS Kit *does* support iPhone X restores with blobs though"
    exit 1
fi

if [[ $IDENTIFIER == iPhone10* ]]; then
    dfu_helper_a11
else
    dfu_helper
fi

if [[ $skip_blob_set == 1 ]]; then
    use_skip_blob="--skip-blob"
else
    use_skip_blob=""
fi

pwn_device
det_rsep_flag
restoredir="noseprestore/$IDENTIFIER/$VERSION"
ipsw_custom="custom_untethered.ipsw"
if [[ $VERSION == 8.* ]] && [[ ! -f "$restoredir/$ipsw_custom" ]]; then
    prepare_seprmvr64_ipsw_legacy_untethered
elif [[ $VERSION == 8.* ]] && [[ -f "$restoredir/$ipsw_custom" ]]; then
    read -p "Would you like to re-create the custom IPSW? (y/n): " remake_custom_untethered
    if [[ $remake_custom_untethered == y || $remake_custom_untethered == Y ]]; then
        prepare_seprmvr64_ipsw_legacy_untethered
    fi
fi
if [[ $VERSION == 8.* ]]; then
    dfu_helper
    pwn_device
    if [[ $IDENTIFIER == iPhone6* ]]; then
        download_1033_ota_sep
    else
        download_tvos_sep
    fi
    det_rsep_flag
    prepatch_ibssibec_fr
    while true; do
        set +e
        sudo FUTURERESTORE_I_SOLEMNLY_SWEAR_THAT_I_AM_UP_TO_NO_GOOD=1 \
            ./futurerestore/futurerestore -t $SHSH_PATH \
            --sep $sep_path --sep-manifest $manifest_path \
            --custom-latest $LATEST_VERSION --use-pwndfu \
            --rdsk $restoredir/ramdisk.im4p --rkrn $restoredir/kernel.im4p $use_skip_blob \
            $updatebb_flag $rsep_flag $restoredir/$ipsw_custom
        EXIT_CODE=$?
        set -e
        if [[ $EXIT_CODE -eq 139 ]]; then
            echo "futurerestore segfaulted (exit 139), retrying..."
            sleep 2
        else
            break
        fi
    done
    if [[ $EXIT_CODE -eq 0 ]]; then
        echo "Restore has completed! Read above if there are any errors"
        exit 0
    else
        echo "futurerestore failed with exit code $EXIT_CODE"
        exit 1
    fi
fi

sleep 5

if [[ $IDENTIFIER == iPhone7* || $IDENTIFIER == iPad5* || $IDENTIFIER == iPod7* ]] && [[ $VERSION == 10.* ]]; then
    download_tvos_sep
    if [[ $IDENTIFIER == iPad5* || $IDENTIFIER == iPhone7* ]] && [[ $VERSION == 10.3* ]]; then
        unzip -j "$IPSW_PATH" "$KERNEL" -d work
        ./bin/img4 -i work/$KERNEL -o work/kernel.raw
        ./bin/Kernel64Patcher2 work/kernel.raw work/kernel.patch -u 11 --skip-sks --skip-acm --skip-amfi
        ./bin/kerneldiff work/kernel.raw work/kernel.patch work/kernel.diff
        ./bin/img4 -i work/$KERNEL -o work/kernel.im4p -T rkrn -P work/kernel.diff -J || true
        prepatch_ibssibec_fr
        while true; do
            set +e
            sudo FUTURERESTORE_I_SOLEMNLY_SWEAR_THAT_I_AM_UP_TO_NO_GOOD=1 \
                ./futurerestore/futurerestore -t $SHSH_PATH --use-pwndfu \
                --sep $sep_path --sep-manifest $manifest_path \
                --custom-latest $LATEST_VERSION $use_skip_blob \
                $updatebb_flag $rsep_flag --rkrn work/kernel.im4p $IPSW_PATH
            EXIT_CODE=$?
            set -e
            if [[ $EXIT_CODE -eq 139 ]]; then
                echo "futurerestore segfaulted (exit 139), retrying..."
                sleep 2
            else
                break
            fi
        done
        if [[ $EXIT_CODE -eq 0 ]]; then
            echo "Restore has completed! Read above if there are any errors"
            exit 0
        else
            echo "futurerestore failed with exit code $EXIT_CODE"
            exit 1
        fi
    fi
    prepatch_ibssibec_fr
    while true; do
        set +e
        sudo FUTURERESTORE_I_SOLEMNLY_SWEAR_THAT_I_AM_UP_TO_NO_GOOD=1 \
            ./futurerestore/futurerestore -t $SHSH_PATH --use-pwndfu \
            --sep $sep_path --sep-manifest $manifest_path \
            --custom-latest $LATEST_VERSION $use_skip_blob \
            $updatebb_flag --no-rsep $IPSW_PATH
        EXIT_CODE=$?
        set -e
        if [[ $EXIT_CODE -eq 139 ]]; then
            echo "futurerestore segfaulted (exit 139), retrying..."
            sleep 2
        else
            break
        fi
    done
elif [[ $IDENTIFIER == iPad4* || $IDENTIFIER == iPhone6* ]] && [[ $VERSION == 10.* ]]; then
    download_1033_ota_sep
    prepatch_ibssibec_fr
    while true; do
        set +e
        sudo FUTURERESTORE_I_SOLEMNLY_SWEAR_THAT_I_AM_UP_TO_NO_GOOD=1 \
            ./futurerestore/futurerestore -t $SHSH_PATH --use-pwndfu \
            --sep $sep_path --sep-manifest $manifest_path \
            --custom-latest $LATEST_VERSION $use_skip_blob \
            $updatebb_flag --no-rsep $IPSW_PATH
        EXIT_CODE=$?
        set -e
        if [[ $EXIT_CODE -eq 139 ]]; then
            echo "futurerestore segfaulted (exit 139), retrying..."
            sleep 2
        else
            break
        fi
    done
elif [[ $IDENTIFIER == iPad5,1 || $IDENTIFIER == iPad5,2 ]] && [[ $VERSION == 11.* || $VERSION == 12.* ]]; then
    download_iphone6_sep
    prepatch_ibssibec_fr
    while true; do
        set +e
        sudo FUTURERESTORE_I_SOLEMNLY_SWEAR_THAT_I_AM_UP_TO_NO_GOOD=1 \
            ./futurerestore/futurerestore -t $SHSH_PATH --use-pwndfu \
            --sep $sep_path --sep-manifest $manifest_path \
            --custom-latest $LATEST_VERSION $use_skip_blob \
            $updatebb_flag --no-rsep $IPSW_PATH
        EXIT_CODE=$?
        set -e
        if [[ $EXIT_CODE -eq 139 ]]; then
            echo "futurerestore segfaulted (exit 139), retrying..."
            sleep 2
        else
            break
        fi
    done
else
    prepatch_ibssibec_fr
    while true; do
        set +e
        sudo FUTURERESTORE_I_SOLEMNLY_SWEAR_THAT_I_AM_UP_TO_NO_GOOD=1 \
            ./futurerestore/futurerestore -t $SHSH_PATH --use-pwndfu \
            --latest-sep \
            --custom-latest $LATEST_VERSION $use_skip_blob \
            $updatebb_flag --no-rsep $IPSW_PATH
        EXIT_CODE=$?
        set -e
        if [[ $EXIT_CODE -eq 139 ]]; then
            echo "futurerestore segfaulted (exit 139), retrying..."
            sleep 2
        else
            break
        fi
    done
fi

echo "Restore has completed! Read above if there is any errors"
exit 0

}

restore_untethered_opts(){

clear 
echo "$INFO_TEXT"
echo ""
echo "Options:"
echo ""
echo "1. Select Target IPSW"
echo "2. Select SHSH"
echo "3. Start Restore"
echo "4. Back"
read -p "Please input an option (1-4): " untether_options
if [[ $untether_options == 1 ]]; then
    ipsw_selector target
    restore_untethered_opts
elif [[ $untether_options == 2 ]]; then
    SHSH_PATH=$(pick_file "Select an SHSH2 file")
    if [[ -z "$SHSH_PATH" ]]; then
        echo "No SHSH blob selected. Aborting."
        exit 1
    fi
    echo "An SHSH blob is selected. Please ensure this blob is valid for iOS $VERSION, otherwise the restore will likely fail"
    read -p "Press enter to continue"
    restore_untethered_opts
elif [[ $untether_options == 3 ]]; then
    sep_checker
    read -p "Would you like to enable skip-blob for this restore? (y/n): " skip_blob_det
    if [[ $skip_blob_det == y || $skip_blob_det == Y ]]; then
        echo "Enabling --skip-blob option for this restore."
        echo "WARNING: This skips blob validation, ENSURE your SHSH is valid!"
        sleep 5
        skip_blob_set=1
    else
        skip_blob_set=0
    fi
    restore_with_blobs
elif [[ $untether_options == 4 ]]; then
    reset_restore_vars
    restore_utils
else
    echo "Invalid option. Exiting."
    exit 1
fi

}

make_custom_ipsw_ios16(){

mkdir -p restorefiles/$IDENTIFIER/$VERSION
unzip "$IPSW_PATH" -d tmp1
unzip "$IPSW_PATH_LATEST" -d tmp2
find tmp1/Firmware/all_flash/ -type f ! -name '*DeviceTree*' -exec rm -f {} +
find tmp2/Firmware/all_flash/ -type f ! -name '*DeviceTree*' -exec cp {} tmp1/Firmware/all_flash/ \;
# because no AOP validation patch for iOS 16, fallback to latest AOP
if [[ $IDENTIFIER == iPhone10,3 || $IDENTIFIER == iPhone10,6 ]]; then
    mv tmp2/Firmware/AOP/aopfw-iphone10baop.im4p tmp1/Firmware/AOP/aopfw-iphone10baop.im4p
else
    mv tmp2/Firmware/AOP/aopfw-iphone10aop.im4p tmp1/Firmware/AOP/aopfw-iphone10aop.im4p
fi
./bin/img4 -i tmp1/$KERNEL -o work/kernelboot.raw
./bin/Kernel64Patcher work/kernelboot.raw work/kernelboot.patch -e -o -h
./bin/img4 -i work/kernelboot.patch -o tmp1/$KERNEL -A -T krnl -J || true
cd tmp1
zip -0 -r ../custom.ipsw *
cd ..
rm -rf "tmp2"
mv -v custom.ipsw $restoredir/custom.ipsw
mkdir -p work
if [[ $IDENTIFIER == iPhone10,3 || $IDENTIFIER == iPhone10,6 ]]; then
    url_ios16="https://updates.cdn-apple.com/2022FallFCS/fullrestores/012-65861/0A0400A0-2174-4D49-91B7-43FC9DE24272/iPhone10,3,iPhone10,6_16.0_20A362_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone10,2 || $IDENTIFIER == iPhone10,5 ]]; then
    url_ios16="https://updates.cdn-apple.com/2022FallFCS/fullrestores/012-65568/0851247C-1B06-4CD4-B3C2-5A94026970B7/iPhone_5.5_P3_16.0_20A362_Restore.ipsw"
else
    url_ios16="https://updates.cdn-apple.com/2022FallFCS/fullrestores/012-65931/BD2515B7-7802-4EB4-9377-98E3238EA5A8/iPhone_4.7_P3_16.0_20A362_Restore.ipsw"
fi
( cd work && sudo ../bin/pzb -g 098-08863-001.dmg "$url_ios16" && sudo ../bin/pzb -g $KERNEL "$url_ios16" )
restore_ramdisk_dmg=$(find_dmg work smallest)
./bin/img4 -i work/$KERNEL -o work/kernel.raw
./bin/KPlooshFinder work/kernel.raw work/kernel.patched
./bin/kerneldiff work/kernel.raw work/kernel.patched work/kernel.diff
./bin/img4 -i work/$KERNEL -o $restoredir/kernel.im4p -T rkrn -P work/kernel.diff -J || true
# rdsk prep
./bin/img4 -i $restore_ramdisk_dmg -o work/ramdisk.raw
./bin/hfsplus work/ramdisk.raw extract usr/sbin/asr work/asr
./bin/asr64_patcher work/asr work/asr_patched
./bin/ldid -e work/asr > work/ents.plist
./bin/ldid -Swork/ents.plist work/asr_patched
./bin/hfsplus work/ramdisk.raw rm usr/sbin/asr 
./bin/hfsplus work/ramdisk.raw add work/asr_patched usr/sbin/asr
./bin/hfsplus work/ramdisk.raw chmod 100755 usr/sbin/asr
./bin/hfsplus work/ramdisk.raw extract usr/lib/libimg4.dylib work/libimg4.dylib
./bin/libimg4_patcher work/libimg4.dylib work/libimg4.patch
./bin/ldid -Swork/ents.plist work/libimg4.patch
./bin/hfsplus work/ramdisk.raw rm usr/lib/libimg4.dylib 
./bin/hfsplus work/ramdisk.raw add work/libimg4.patch usr/lib/libimg4.dylib
./bin/hfsplus work/ramdisk.raw chmod 100755 usr/lib/libimg4.dylib
# pack rdsk into im4p
./bin/img4 -i work/ramdisk.raw -o $restoredir/ramdisk.im4p -A -T rdsk
# Wrap up
rm -rf "tmp1"
rm -rf "work"

}

make_custom_ipsw(){

mkdir -p restorefiles/$IDENTIFIER/$VERSION
unzip "$IPSW_PATH" -d tmp1
unzip "$IPSW_PATH_LATEST" -d tmp2
if [[ $VERSION == 10.1* || $VERSION == 10.2* ]]; then
    cp tmp2/Firmware/all_flash/$LLB tmp1/Firmware/all_flash/$ALLFLASH/$LLB10
    cp tmp2/Firmware/all_flash/$IBOOT tmp1/Firmware/all_flash/$ALLFLASH/$IBOOT10
elif [[ $VERSION == 10.3* ]]; then
    cp tmp2/Firmware/all_flash/$LLB tmp1/Firmware/all_flash/$LLB
    cp tmp2/Firmware/all_flash/$IBOOT tmp1/Firmware/all_flash/$IBOOT
else
    find tmp1/Firmware/all_flash/ -type f ! -name '*DeviceTree*' -exec rm -f {} +
    find tmp2/Firmware/all_flash/ -type f ! -name '*DeviceTree*' -exec cp {} tmp1/Firmware/all_flash/ \;
fi
if [[ ( $VERSION == 12.* && ( $IDENTIFIER == iPad5,3 || $IDENTIFIER == iPad5,4 ) ) ||
      $VERSION == 13.1* ||
      $VERSION == 13.2* ||
      $VERSION == 13.3* ]]; then
    mkdir -p work
    ramdisk_ipsw_url="https://updates.cdn-apple.com/2020WinterFCS/fullrestores/041-42831/7341A77D-6526-4C64-8753-D886106F97CD/iPad_64bit_TouchID_13.4_17E255_Restore.ipsw"
    ramdisk_dmg="048-64389-366.dmg"
    ( cd work && sudo ../bin/pzb -g $ramdisk_dmg $ramdisk_ipsw_url )
    ( cd work && sudo ../bin/pzb -g $KERNEL $ramdisk_ipsw_url )
    ( cd work && sudo ../bin/pzb -g Firmware/all_flash/$DEVICETREE $ramdisk_ipsw_url )
    mv -v work/$KERNEL tmp1/$KERNEL
    mv -v work/$DEVICETREE tmp1/Firmware/all_flash/$DEVICETREE
    restore_ramdisk_dmg="work/048-64389-366.dmg"
else
    restore_ramdisk_dmg=$(find_dmg tmp1 smallest)
fi
if [[ $VERSION == 14.* ]] && [[ $IDENTIFIER == iPhone10* ]]; then
    ./bin/img4 -i tmp1/$KERNEL -o work/kernelboot.raw
    ./bin/Kernel64Patcher work/kernelboot.raw work/kernelboot.patch -b
    ./bin/img4 -i work/kernelboot.patch -o tmp1/$KERNEL -A -T krnl -J || true
elif [[ $VERSION == 15.* ]] && [[ $IDENTIFIER == iPhone10* ]]; then
    ./bin/img4 -i tmp1/$KERNEL -o work/kernelboot.raw
    ./bin/Kernel64Patcher work/kernelboot.raw work/kernelboot.patch -e -o -r -b15
    ./bin/img4 -i work/kernelboot.patch -o tmp1/$KERNEL -A -T krnl -J || true
fi
cd tmp1
zip -0 -r ../custom.ipsw *
cd ..
rm -rf "tmp2"
mv -v custom.ipsw $restoredir/custom.ipsw
mkdir -p work
update_ramdisk_dmg=$(find_dmg tmp1 largest 1073741824)
if [[ $VERSION == 10.2* || $VERSION == 10.1* ]]; then
    cp -v tmp1/$KERNEL10 work/kernel.im4p
else
    cp -v tmp1/$KERNEL work/kernel.im4p
fi
./bin/img4 -i work/kernel.im4p -o work/kernel.raw
./bin/KPlooshFinder work/kernel.raw work/kernel.patched
if [[ $IDENTIFIER == iPad5* || $IDENTIFIER == iPhone7* ]] && [[ $VERSION == 10.* ]]; then
    mv -v work/kernel.patched work/kernel.patch
    ./bin/Kernel64Patcher2 work/kernel.patch work/kernel.patched -u 11 --skip-sks --skip-acm --skip-amfi
fi
./bin/kerneldiff work/kernel.raw work/kernel.patched work/kernel.diff
./bin/img4 -i work/kernel.im4p -o $restoredir/kernel.im4p -T rkrn -P work/kernel.diff -J || true
# rdsk prep
./bin/img4 -i $restore_ramdisk_dmg -o work/ramdisk.raw
if [[ $VERSION == 10.* ]]; then
    ./bin/hfsplus work/ramdisk.raw grow 60000000
fi
./bin/hfsplus work/ramdisk.raw extract usr/sbin/asr work/asr
./bin/asr64_patcher work/asr work/asr_patched
./bin/ldid -e work/asr > work/ents.plist
./bin/ldid -Swork/ents.plist work/asr_patched
./bin/hfsplus work/ramdisk.raw rm usr/sbin/asr 
./bin/hfsplus work/ramdisk.raw add work/asr_patched usr/sbin/asr
./bin/hfsplus work/ramdisk.raw chmod 100755 usr/sbin/asr
if [[ $VERSION == 14.* || $VERSION == 15.* ]]; then
    ./bin/hfsplus work/ramdisk.raw extract usr/lib/libimg4.dylib work/libimg4.dylib
    ./bin/libimg4_patcher work/libimg4.dylib work/libimg4.patch
    ./bin/ldid -Swork/ents.plist work/libimg4.patch
    ./bin/hfsplus work/ramdisk.raw rm usr/lib/libimg4.dylib 
    ./bin/hfsplus work/ramdisk.raw add work/libimg4.patch usr/lib/libimg4.dylib
    ./bin/hfsplus work/ramdisk.raw chmod 100755 usr/lib/libimg4.dylib
fi
if [[ $IDENTIFIER == iPhone10,3 || $IDENTIFIER == iPhone10,6 ]]; then # do some ipx patching
    ./bin/hfsplus work/ramdisk.raw extract usr/local/bin/restored_external work/restored_external
    ./bin/ipx_restored_patcher work/restored_external work/restored_patch # use restored patcher by Mineek
    ./bin/ldid -e work/restored_external > work/ents.plist
    ./bin/ldid -Swork/ents.plist work/restored_patch
    ./bin/hfsplus work/ramdisk.raw rm usr/local/bin/restored_external
    ./bin/hfsplus work/ramdisk.raw add work/restored_patch usr/local/bin/restored_external
    ./bin/hfsplus work/ramdisk.raw chmod 100755 usr/local/bin/restored_external
fi
# pack rdsk into im4p
./bin/img4 -i work/ramdisk.raw -o $restoredir/ramdisk.im4p -A -T rdsk
if [[ $IDENTIFIER == iPhone10* ]]; then
    # do update ramdisk stuff so 14.0b4 to 14.3-15.6.1 update install is possible
    ./bin/img4 -i $update_ramdisk_dmg -o work/ramdisk.raw
    ./bin/hfsplus work/ramdisk.raw extract usr/sbin/asr work/asr
    ./bin/asr64_patcher work/asr work/asr_patched
    ./bin/ldid -e work/asr > work/ents.plist
    ./bin/ldid -Swork/ents.plist work/asr_patched
    ./bin/hfsplus work/ramdisk.raw rm usr/sbin/asr 
    ./bin/hfsplus work/ramdisk.raw add work/asr_patched usr/sbin/asr
    ./bin/hfsplus work/ramdisk.raw chmod 100755 usr/sbin/asr
    ./bin/hfsplus work/ramdisk.raw extract usr/lib/libimg4.dylib work/libimg4.dylib
    ./bin/libimg4_patcher work/libimg4.dylib work/libimg4.patch
    ./bin/ldid -Swork/ents.plist work/libimg4.patch
    ./bin/hfsplus work/ramdisk.raw rm usr/lib/libimg4.dylib 
    ./bin/hfsplus work/ramdisk.raw add work/libimg4.patch usr/lib/libimg4.dylib
    ./bin/hfsplus work/ramdisk.raw chmod 100755 usr/lib/libimg4.dylib
    if [[ $IDENTIFIER == iPhone10,3 || $IDENTIFIER == iPhone10,6 ]]; then # do some ipx patching
        ./bin/hfsplus work/ramdisk.raw extract usr/local/bin/restored_update work/restored_external
        ./bin/ipx_restored_patcher work/restored_external work/restored_patch # use restored patcher by Mineek
        ./bin/ldid -e work/restored_external > work/ents.plist
        ./bin/ldid -Swork/ents.plist work/restored_patch
        ./bin/hfsplus work/ramdisk.raw rm usr/local/bin/restored_update
        ./bin/hfsplus work/ramdisk.raw add work/restored_patch usr/local/bin/restored_update
        ./bin/hfsplus work/ramdisk.raw chmod 100755 usr/local/bin/restored_update
    fi
    # pack rdsk into im4p
    ./bin/img4 -i work/ramdisk.raw -o $restoredir/updateramdisk.im4p -A -T rdsk
fi
# Wrap up
rm -rf "tmp1"
rm -rf "work"

}

# THIS IS DEPRECATED IN FAVOR OF LIBDMG-APFS INSTEAD!
# Only reachable when running surrealra1n like this: ./surrealra1n.sh --legacy-apfs-handling
# (which sets do_not_use_libdmg_apfs=1). Every entry point below refuses to run otherwise.
# But it is a LOT better to just not use linux-apfs-rw, it has issues on some setups, and isn't worth the hassle.
# Linux-apfs-rw implementation will no longer get support and is scheduled to be removed eventually.
#
# require_legacy_apfs - abort unless the legacy override flag was given.
require_legacy_apfs() {
    if [[ $do_not_use_libdmg_apfs != 1 ]]; then
        echo "[!] linux-apfs-rw is deprecated and only available with --legacy-apfs-handling."
        exit 1
    fi
}
#
# ---- Linux APFS helpers (DEPRECATED, EXPERIMENTAL) ----
# iOS 16.1+ restore ramdisks are raw APFS containers, which the Linux hfsplus
# CLI cannot open (it only handles the HFS+ ramdisks used up to iOS 16.0.x).
# On Linux these ramdisks are patched by mounting them through the
# linux-apfs-rw kernel module (https://github.com/linux-apfs/linux-apfs-rw),
# mirroring the hdiutil attach flow used on macOS. Everything in this block is
# Linux-only; macOS keeps using hdiutil.

APFS_TRACK_FILE="apfs/active_mounts"

# detect_fs_type <image> - print "HFS", "APFS" or "UNKNOWN" for a raw
# filesystem image (as produced by `img4 -i` from a restore ramdisk).
detect_fs_type() {
    local img="$1" sig
    if [[ ! -f "$img" ]]; then
        echo "UNKNOWN"
        return
    fi
    # HFS+ / HFSX volumes: signature "H+" / "HX" at offset 1024.
    # (tr strips null bytes so bash does not warn on binary input.)
    sig=$(dd if="$img" bs=1 skip=1024 count=2 2>/dev/null | tr -d '\000')
    if [[ $sig == "H+" || $sig == "HX" ]]; then
        echo "HFS"
        return
    fi
    # APFS container superblocks: magic "NXSB" at offset 32
    sig=$(dd if="$img" bs=1 skip=32 count=4 2>/dev/null | tr -d '\000')
    if [[ $sig == "NXSB" ]]; then
        echo "APFS"
        return
    fi
    echo "UNKNOWN"
}

# cleanup_apfs - unmount and detach every APFS loop mount we created, so a
# failed or interrupted run never leaves stale mounts or loop devices behind.
# Only entries recorded by apfs_mount in $APFS_TRACK_FILE are touched, so
# unrelated host loop devices/filesystems are never affected.
cleanup_apfs() {
    if [[ ! -f "$APFS_TRACK_FILE" ]]; then
        return
    fi
    local loopdev mnt
    while read -r loopdev mnt; do
        [[ -z "$loopdev" || -z "$mnt" ]] && continue
        sudo umount "$mnt" 2>/dev/null || true
        sudo losetup -d "$loopdev" 2>/dev/null || true
    done < "$APFS_TRACK_FILE"
    rm -f "$APFS_TRACK_FILE"
}

# setup_apfs_module - make sure the linux-apfs-rw kernel module is built for
# the running kernel and loaded. Building requires the matching kernel headers;
# loading requires root and may be blocked by Secure Boot.
setup_apfs_module() {
    if [[ $dist == 3 || $dist == 4 ]]; then
        return
    fi
    require_legacy_apfs
    mkdir -p apfs
    if [[ -f apfs/apfs.ko && -f apfs/apfs.kernel ]] && [[ "$(cat apfs/apfs.kernel 2>/dev/null)" == "$(uname -r)" ]]; then
        echo "Found APFS kernel module built for kernel $(uname -r)."
    else
        echo "Building the APFS kernel module for kernel $(uname -r)..."
        if [[ ! -d "/lib/modules/$(uname -r)/build" ]]; then
            echo "Kernel headers for $(uname -r) are missing, installing..."
            if [[ $dist == 1 ]]; then
                sudo apt-get install -y "linux-headers-$(uname -r)" || true
            elif [[ $dist == 2 ]]; then
                sudo pacman -S --needed linux-headers || true
            elif [[ $dist == 5 ]]; then
                sudo dnf install -y kernel-devel || true
            fi
        fi
        if [[ ! -d "/lib/modules/$(uname -r)/build" ]]; then
            echo "[!] Could not find or install kernel headers for $(uname -r)."
            echo "    Install them manually (Debian/Ubuntu: linux-headers-$(uname -r), Arch: linux-headers, Fedora: kernel-devel) and re-run."
            exit 1
        fi
        rm -rf apfs/linux-apfs-rw
        if ! git clone --depth 1 https://github.com/linux-apfs/linux-apfs-rw apfs/linux-apfs-rw; then
            echo "[!] Failed to clone linux-apfs-rw (network issue?)."
            echo "    Check your internet connection and re-run."
            exit 1
        fi
        if ! ( cd apfs/linux-apfs-rw && make ); then
            echo "[!] Failed to build the APFS kernel module (linux-apfs-rw)."
            echo "    See the build output above; the module needs kernel headers matching $(uname -r)."
            exit 1
        fi
        cp apfs/linux-apfs-rw/apfs.ko apfs/apfs.ko
        rm -rf apfs/linux-apfs-rw
        echo "$(uname -r)" > apfs/apfs.kernel
    fi
    if ! lsmod 2>/dev/null | grep -q "^apfs "; then
        if command -v mokutil &>/dev/null && [[ "$(mokutil --sb-state 2>/dev/null)" == *enabled* ]]; then
            echo "WARNING: Secure Boot is enabled. Loading an unsigned kernel module may be blocked."
            echo "         If loading fails below, enroll the module signature or disable Secure Boot."
        fi
        echo "Loading the APFS kernel module..."
        sudo modprobe libcrc32c 2>/dev/null || true
        if ! sudo insmod apfs/apfs.ko; then
            echo "[!] Failed to load the APFS kernel module."
            echo "    Check 'dmesg | grep -i apfs'. If Secure Boot is enabled, enroll the module"
            echo "    signature with mokutil or disable Secure Boot, then re-run."
            exit 1
        fi
    fi
    # Clean up any mounts left behind by a previously interrupted run, then
    # make sure they are also cleaned up if this run gets interrupted.
    cleanup_apfs
    trap cleanup_apfs EXIT
}

# apfs_mount <image> <mountpoint> <ro|rw> - mount an APFS raw image through a
# loop device using the apfs kernel module. The loop device and mountpoint are
# recorded in $APFS_TRACK_FILE so cleanup_apfs can undo them.
apfs_mount() {
    require_legacy_apfs
    local img="$1" mnt="$2" mode="${3:-ro}"
    local opts="ro"
    if [[ $mode == "rw" ]]; then
        # The mount is done with sudo (root-owned), but the ramdisk files are
        # patched as the non-root user, mirroring the macOS hdiutil flow. The
        # uid/gid overrides make the mount appear user-owned so plain cp/rm/chmod
        # work, and new files get the same user ownership macOS produces.
        opts="readwrite,uid=$(id -u),gid=$(id -g)"
    fi
    local loopdev
    loopdev=$(sudo losetup -f --show "$img" 2>/dev/null) || loopdev=""
    if [[ -z "$loopdev" ]]; then
        echo "[!] Failed to get a free loop device for $img"
        echo "    Make sure loop devices are available (e.g. 'modprobe loop') and try again."
        exit 1
    fi
    echo "$loopdev $mnt" >> "$APFS_TRACK_FILE"
    if ! sudo mount -t apfs -o "$opts" "$loopdev" "$mnt"; then
        echo "[!] Failed to mount $img ($loopdev) as APFS $mode."
        echo "    Check 'dmesg | grep -i apfs' for details."
        cleanup_apfs
        exit 1
    fi
}

# apfs_umount <mountpoint> - unmount and detach the loop device for a mount
# previously created by apfs_mount.
apfs_umount() {
    local mnt="$1" loopdev
    loopdev=$(awk -v m="$mnt" '$2 == m {print $1; exit}' "$APFS_TRACK_FILE" 2>/dev/null)
    sudo umount "$mnt" 2>/dev/null || true
    if [[ -n "$loopdev" ]]; then
        sudo losetup -d "$loopdev" 2>/dev/null || true
    fi
    if [[ -f "$APFS_TRACK_FILE" ]]; then
        # Only rewrite the track file if awk succeeded, so a failure can never
        # wipe the recorded mounts that cleanup_apfs relies on.
        if awk -v m="$mnt" '$2 != m' "$APFS_TRACK_FILE" > "$APFS_TRACK_FILE.tmp" 2>/dev/null; then
            mv "$APFS_TRACK_FILE.tmp" "$APFS_TRACK_FILE" 2>/dev/null || true
        else
            rm -f "$APFS_TRACK_FILE.tmp"
        fi
    fi
}

make_custom_ipsw_a12_ios16(){

# iOS 16.0.x is supported on both macOS and Linux (the restore ramdisk is HFS+)
# iOS 16.1+ restore ramdisks use APFS, which the Linux hfsplus CLI cannot handle.
# On Linux, libdmg-apfs (bin/apfs-tool) is used for patching restore ramdisk!
# LINUX-APFS-RW functionality is entirely deprecated, and only used when
# do_not_use_libdmg_apfs=1 (--legacy-apfs-handling).

IBSS_KEY=$(grep "ibss-$VERSION:" "$KEY_FILE" | cut -d':' -f2 | xargs)
mkdir -p restorefiles/$IDENTIFIER/$VERSION
mkdir -p boot/$IDENTIFIER/$VERSION
unzip "$IPSW_PATH" -d tmp1
unzip "$IPSW_PATH_LATEST" -d tmp2
mkdir -p work
./bin/img4 -i tmp1/Firmware/dfu/$IBSS -o work/iBSS.raw -k $IBSS_KEY
./bin/iBootPatch work/iBSS.raw boot/$IDENTIFIER/iBSS.patch
./bin/iBootPatch -v -b "-v" work/iBSS.raw work/iBSS.patchboot 
./bin/iBootpatch2 work/iBSS.patchboot boot/$IDENTIFIER/$VERSION/iBSS.boot
./bin/img4 -i boot/$IDENTIFIER/iBSS.patch -o tmp2/Firmware/dfu/$IBEC -A -T ibec
#
if [[ $VERSION == 16.4* || $VERSION == 16.5* ]]; then
    restore_ramdisk_dmg=$(find_dmg tmp1 largest 116000000)
elif [[ $VERSION == 16.6* ]]; then
    restore_ramdisk_dmg=$(find_dmg tmp1 largest 118000000)
elif [[ $VERSION == 17.0* || $VERSION == 17.1* || $VERSION == 17.2* ]]; then
    restore_ramdisk_dmg=$(find_dmg tmp1 largest 131000000)
elif [[ $VERSION == 17.4* ]]; then
    restore_ramdisk_dmg=$(find_dmg tmp1 largest 137000000)
elif [[ $VERSION == 17.5* || $VERSION == 17.6* ]]; then
    restore_ramdisk_dmg=$(find_dmg tmp1 largest 202000000)
elif [[ $VERSION == 17.3.1 ]]; then
    restore_ramdisk_dmg="tmp1/087-41420-059.dmg"
elif [[ $VERSION == 17.3 ]]; then
    restore_ramdisk_dmg="tmp1/087-41420-057.dmg"
elif [[ $VERSION == 16.3* || $VERSION == 16.2* ]]; then
    restore_ramdisk_dmg=$(find_dmg tmp1 largest 114000000)
elif [[ $VERSION == 16.1.2 ]]; then
    restore_ramdisk_dmg="tmp1/078-65071-114.dmg"
elif [[ $VERSION == 16.1.1 ]]; then
    restore_ramdisk_dmg="tmp1/078-65071-113.dmg"
elif [[ $VERSION == 16.1 ]]; then
    restore_ramdisk_dmg="tmp1/078-65071-107.dmg"
else
    restore_ramdisk_dmg=$(find_dmg tmp1 largest 148000000)
fi
cryptex_os=$(find_dmg tmp1 largest 3800000000)
cryptex_os_18=$(find_dmg_arm64e tmp2 largest 2500000000)
cryptex_app=$(find_dmg tmp1 smallest)
cryptex_app_18=$(find_dmg tmp2 smallest)
restored="restored_external"
if [[ $LATEST_VERSION == 18.* ]]; then
    restore_ramdisk_dmg_18=$(find_dmg tmp2 largest 177000000)
elif [[ $LATEST_VERSION == 27.* ]]; then
    restore_ramdisk_dmg_18=$(find_dmg tmp2 largest 242000000)
elif [[ $LATEST_VERSION == 26.* ]]; then
    restore_ramdisk_dmg_18=$(find_dmg tmp2 largest 232784000)
fi
fs_dmg_18=$(find_dmg_arm64e tmp2 largest)
fs_dmg=$(find_dmg tmp1 largest)
fs_dmg_name=${fs_dmg##*/}
fs_dmg_18_name=${fs_dmg_18##*/}
ramdisk_dmg_name_18=${restore_ramdisk_dmg_18##*/}
ramdisk_dmg_name=${restore_ramdisk_dmg##*/}
cryptex_os_name=${cryptex_os##*/}
cryptex_app_name=${cryptex_app##*/}
cryptex_os_name_18=${cryptex_os_18##*/}
cryptex_app_name_18=${cryptex_app_18##*/}
if [[ $IDENTIFIER == iPhone12,8 || $IDENTIFIER == iPhone12,1 || $IDENTIFIER == iPhone11,8 || $IDENTIFIER == iPhone12,3 || $IDENTIFIER == iPhone11,2 || $IDENTIFIER == iPad11,1 || $IDENTIFIER == iPad11,6 || $IDENTIFIER == iPad12,1 ]]; then
    IDENTITY="0"
elif [[ $IDENTIFIER == iPhone11,4 || $IDENTIFIER == iPhone12,5 || $IDENTIFIER == iPad11,2 || $IDENTIFIER == iPad11,7 || $IDENTIFIER == iPad12,2 ]]; then
    IDENTITY="1"
elif [[ $IDENTIFIER == iPhone11,6 || $IDENTIFIER == iPad11,3 ]]; then
    IDENTITY="2"
elif [[ $IDENTIFIER == iPad11,4 ]]; then
    IDENTITY="3"
fi
sudo KERNEL2="$KERNEL2" IDENTITY="$IDENTITY" python3 <<'PY'
import os
import plistlib

with open("tmp2/BuildManifest.plist", "rb") as f:
    plist = plistlib.load(f)

identity = int(os.environ["IDENTITY"])

plist["BuildIdentities"][identity]["Manifest"]["KernelCache"]["Info"]["Path"] = os.environ["KERNEL2"]

with open("tmp2/BuildManifest.plist", "wb") as f:
    plistlib.dump(plist, f)
PY
if [[ $VERSION == 16.* || $VERSION == 17.0* || $VERSION == 17.1* || $VERSION == 17.2* || $VERSION == 17.3* || $VERSION == 17.4* ]]; then
    cp -v tmp1/Firmware/AOP/$AOP14 tmp2/Firmware/AOP/$AOP
else
    cp -v tmp1/Firmware/AOP/$AOP tmp2/Firmware/AOP/$AOP
fi
cp -v tmp1/Firmware/agx/$GFX tmp2/Firmware/agx/$GFX
cp -v tmp1/Firmware/ane/$ANE tmp2/Firmware/ane/$ANE
cp -v tmp1/Firmware/isp_bni/$ISP tmp2/Firmware/isp_bni/$ISP
if [[ $IDENTIFIER == iPhone* ]]; then
    cp -v tmp1/Firmware/$CALLAN tmp2/Firmware/$CALLAN
    cp -v tmp1/Firmware/WirelessPower/$WIRELESS tmp2/Firmware/WirelessPower/$WIRELESS
fi
if [[ ($IDENTIFIER == iPhone11* || $IDENTIFIER == iPhone12*) &&
      $IDENTIFIER != iPhone12,8 ]]; then
    cp -v tmp1/Firmware/$HAPTICASSET tmp2/Firmware/$HAPTICASSET
fi
cp -v tmp1/Firmware/all_flash/$DEVICETREE tmp2/Firmware/all_flash/$DEVICETREE
cp -v tmp1/Firmware/$IOFW tmp2/Firmware/$IOFW
cp -v tmp1/Firmware/ave/$AVE tmp2/Firmware/ave/$AVE
cp -v tmp1/Firmware/$fs_dmg_name.root_hash tmp2/Firmware/$fs_dmg_18_name.root_hash 
cp -v tmp1/Firmware/$fs_dmg_name.mtree tmp2/Firmware/$fs_dmg_18_name.mtree 
if [[ $VERSION == 13.* ]] && [[ $IDENTIFIER == iPhone12* ]]; then
    echo "Using latest MTFW"
elif [[ $IDENTIFIER == iPhone11,2 || $IDENTIFIER == iPhone11,4 || $IDENTIFIER == iPhone11,6 ]]; then
    echo "Using latest MTFW"
else
    cp -v tmp1/Firmware/$MTFW tmp2/Firmware/$MTFW # copy MTFW for target iOS
fi
if [[ ($IDENTIFIER == iPhone12*) &&
      $IDENTIFIER != iPhone12,8 ]]; then
    cp -v tmp1/Firmware/$LEAPHAPTIC tmp2/Firmware/$LEAPHAPTIC
    cp -v tmp1/Firmware/pmp/$PMP tmp2/Firmware/pmp/$PMP
fi
if [[ $IDENTIFIER == iPhone12* || $IDENTIFIER == iPad12* ]]; then
    cp -v tmp1/Firmware/pmp/$PMP tmp2/Firmware/pmp/$PMP
fi
cp -v $fs_dmg $fs_dmg_18 # replace rootfs in the IPSW
cp -v tmp1/Firmware/$fs_dmg_name.trustcache tmp2/Firmware/$fs_dmg_18_name.trustcache 
cp -v tmp1/Firmware/$ramdisk_dmg_name.trustcache tmp2/Firmware/$ramdisk_dmg_name_18.trustcache
# replace cryptex1 components with target cryptex (latest cryptex will not work on iOS 16)
cp -v $cryptex_os $cryptex_os_18
cp -v $cryptex_app $cryptex_app_18
cp -v tmp1/Firmware/$cryptex_os_name.trustcache tmp2/Firmware/$cryptex_os_name_18.trustcache
cp -v tmp1/Firmware/$cryptex_os_name.root_hash tmp2/Firmware/$cryptex_os_name_18.root_hash
cp -v tmp1/Firmware/$cryptex_app_name.trustcache tmp2/Firmware/$cryptex_app_name_18.trustcache
cp -v tmp1/Firmware/$cryptex_app_name.root_hash tmp2/Firmware/$cryptex_app_name_18.root_hash
#
./bin/img4tool -e tmp1/$KERNEL -o work/kernel.raw
./bin/Kernel64Patcher3 work/kernel.raw work/kernelboot.patch -we -d # patch cryptex1 validations
rm -rf tmp2/$KERNEL
./bin/img4 -i work/kernelboot.patch -o tmp2/$KERNEL2 -A -T krnl -J || true
cp -v tmp1/$KERNEL tmp2/$KERNEL
if [[ $VERSION != 16.* ]]; then
    # 17.0+ changed how APFS and bags are done to use enhanced APFS always when the DeviceTree advertises eAPFS capability.
    # Which in short means means bags now get loaded by a persona assigned by usermanagerd, and because this requires AES seed bits, 
    # immediately when it tries to unwrap or wrap the keys that need the AES seed bits, it causes:
    # SEP Panic: skg/skgs because AES seed bits were disabled on DFU boots. Even without any passcode set ever.
    # What this does is disable enhanced APFS capability in DeviceTree, so volumes + bags always take known good legacy path.
    # Legacy path works if the device has never had a passcode set when booted from DFU, so a good fix.
    # Preserves:
    # Native keychain
    # Pairing, Wallpaper, native activation.
    # Native SEP besides the known issues. Of course do not set a passcode, as passcode sets will still cause SEP panic skg/skgs.
    ./bin/img4 -i tmp1/Firmware/all_flash/$DEVICETREE -o work/DeviceTree.raw
    ./bin/dtpatcher work/DeviceTree.raw work/DeviceTree.patch
    ./bin/img4 -i work/DeviceTree.patch -o tmp2/Firmware/all_flash/$DEVICETREE -A -T dtre
fi
# ramdisk patching: use hdiutil on macOS, hfsplus on Linux
if [[ $dist == 3 || $dist == 4 ]]; then
    # macOS: use hdiutil to mount/modify the ramdisk DMG
    ./bin/img4 -i $restore_ramdisk_dmg -o work/ramdisk.dmg
    hdiutil attach work/ramdisk.dmg -mountpoint rdwork
    cp -v rdwork/usr/sbin/asr work/asr
    ./bin/asr64_patcher work/asr work/asr_patched
    ./bin/ldid -e work/asr > work/ents.plist
    ./bin/ldid -Swork/ents.plist work/asr_patched
    rm -rf rdwork/usr/sbin/asr 
    cp -v work/asr_patched rdwork/usr/sbin/asr
    chmod 755 rdwork/usr/sbin/asr
    #
    cp -v rdwork/usr/lib/libimg4.dylib work/libimg4.dylib
    if [[ $VERSION == 16.* || $VERSION == 17.0* || $VERSION == 17.1* || $VERSION == 17.2* || $VERSION == 17.3* ]]; then
        ./bin/libimg4_patcher work/libimg4.dylib work/libimg4.patch
    else
        ./bin/Kernel64Patcher3 work/libimg4.dylib work/libimg4.patch -li
    fi
    ./bin/ldid -Swork/ents.plist work/libimg4.patch
    if [[ $VERSION == 16.* || $VERSION == 17.0* || $VERSION == 17.1* || $VERSION == 17.2* || $VERSION == 17.3* ]]; then
        rm -rf rdwork/usr/lib/libimg4.dylib 
        cp -v work/libimg4.patch rdwork/usr/lib/libimg4.dylib
        chmod 755 rdwork/usr/lib/libimg4.dylib
    else
        rm -rf rdwork/usr/lib/libimage4.dylib 
        cp -v work/libimg4.patch rdwork/usr/lib/libimage4.dylib
        chmod 755 rdwork/usr/lib/libimage4.dylib
    fi
    # restored patch start
    if [[ $VERSION == 16.4* || $VERSION == 16.5* || $VERSION == 16.6* ]]; then
        ramdisk_ipsw_url="https://updates.cdn-apple.com/2023SpringFCS/fullrestores/032-68311/B777E36E-32B8-4DEF-91CE-9909B04FD22D/iPhone10,3,iPhone10,6_16.4_20E247_Restore.ipsw"
        ramdisk_dmg="078-23800-379.dmg"
    elif [[ $VERSION == 17.0* ]]; then
        ramdisk_ipsw_url="https://updates.cdn-apple.com/2023FallFCS/fullrestores/042-49474/5DF24914-F32D-4940-830F-3D8C8860A75B/iPad_64bit_TouchID_ASTC_17.0_21A329_Restore.ipsw"
        ramdisk_dmg="097-83622-002.dmg"
    elif [[ $VERSION == 17.1* || $VERSION == 17.2* || $VERSION == 17.3* ]]; then
        ramdisk_ipsw_url="https://updates.cdn-apple.com/2023FallFCS/fullrestores/042-07636/DBDB5860-91CF-4757-B7BD-6402D4445AF2/iPad_64bit_TouchID_ASTC_17.1_21B74_Restore.ipsw"
        ramdisk_dmg="097-22998-092.dmg"
    elif [[ $VERSION == 17.4* || $VERSION == 17.5* || $VERSION == 17.6* ]]; then
        ramdisk_ipsw_url="https://updates.cdn-apple.com/2024WinterFCS/fullrestores/052-61449/211A56A4-2B9B-4054-A190-73227405F1C7/iPad_64bit_TouchID_ASTC_17.4_21E219_Restore.ipsw"
        ramdisk_dmg="096-18092-354.dmg"
    elif [[ $VERSION == 16.1* || $VERSION == 16.2* || $VERSION == 16.3* ]]; then
        ramdisk_ipsw_url="https://updates.cdn-apple.com/2022FallFCS/fullrestores/012-92982/6DF106AB-8868-433F-8C3F-05D50785E81E/iPhone10,3,iPhone10,6_16.1_20B82_Restore.ipsw"
        ramdisk_dmg="078-64668-109.dmg"
    else
        ramdisk_ipsw_url="https://updates.cdn-apple.com/2022FallFCS/fullrestores/012-65861/0A0400A0-2174-4D49-91B7-43FC9DE24272/iPhone10,3,iPhone10,6_16.0_20A362_Restore.ipsw"
        ramdisk_dmg="098-08863-001.dmg"
    fi
    ( cd work && sudo ../bin/pzb -g $ramdisk_dmg $ramdisk_ipsw_url )
    ./bin/img4 -i work/$ramdisk_dmg -o work/ramdisk2.dmg
    hdiutil attach work/ramdisk2.dmg -mountpoint rdwork2
    cp -v rdwork2/usr/local/bin/restored_external work/restored_external
    hdiutil detach rdwork2
    ./bin/restoredpatcher work/restored_external work/restored_patch -c # patch cryptex1 install validation
    if [[ $IDENTIFIER == iPhone12,1 || $IDENTIFIER == iPhone12,3 || $IDENTIFIER == iPhone12,5 ]]; then
        # iOS 27 SEP/savage broke restores to iOS 16 on A13 faceID devices, so this patch is needed
        mv -v work/restored_patch work/restored_patc
        ./bin/ipx_restored_patcher work/restored_patc work/restored_patch
    fi
    ./bin/ldid -e work/restored_external > work/ents.plist
    ./bin/ldid -Swork/ents.plist work/restored_patch
    rm -rf rdwork/usr/local/bin/restored_external
    cp -v work/restored_patch rdwork/usr/local/bin/restored_external
    chmod 755 rdwork/usr/local/bin/restored_external
    hdiutil detach rdwork
    # restored end
    ./bin/img4 -i tmp1/Firmware/$ramdisk_dmg_name.trustcache -o work/trustcache.raw
    ./bin/trustcache append work/trustcache.raw work/restored_patch
    ./bin/trustcache append work/trustcache.raw work/asr_patched
    ./bin/trustcache append work/trustcache.raw work/libimg4.patch
    ./bin/img4 -i work/trustcache.raw -o tmp2/Firmware/$ramdisk_dmg_name_18.trustcache -A -T rtsc
    # pack rdsk into im4p
    ./bin/img4 -i work/ramdisk.dmg -o $restore_ramdisk_dmg_18 -A -T rdsk
else
    # Linux: use the hfsplus CLI for HFS+ ramdisks (iOS 16.0.x), and libdmg-apfs
    # (bin/apfs-tool, same command set as hfsplus) for APFS ramdisks (iOS 16.1+).
    # The DEPRECATED linux-apfs-rw kernel module path is only used when
    # do_not_use_libdmg_apfs=1 (--legacy-apfs-handling). The filesystem type is
    # detected automatically from the ramdisk contents.
    ./bin/img4 -i $restore_ramdisk_dmg -o work/ramdisk.raw
    ramdisk_fs=$(detect_fs_type work/ramdisk.raw)
    # rd_tool: userspace tool used for this ramdisk ("" = legacy linux-apfs-rw mount)
    # rd_mode: chmod mode syntax (hfsplus wants the full st_mode, apfs-tool wants permission bits)
    rd_tool=""
    rd_mode=""
    if [[ $ramdisk_fs == "HFS" ]]; then
        rd_tool="./bin/hfsplus"
        rd_mode="100755"
    elif [[ $ramdisk_fs == "APFS" ]] && [[ $do_not_use_libdmg_apfs != 1 ]]; then
        if [[ ! -x ./bin/apfs-tool ]]; then
            echo "[!] bin/apfs-tool (libdmg-apfs) is missing. Re-run surrealra1n so dependencies are rebuilt."
            exit 1
        fi
        echo "Patching APFS restore ramdisk with libdmg-apfs (apfs-tool)..."
        rd_tool="./bin/apfs-tool"
        rd_mode="755"
    fi
    if [[ $VERSION == 16.* || $VERSION == 17.0* || $VERSION == 17.1* || $VERSION == 17.2* || $VERSION == 17.3* ]]; then
        libname="libimg4"
    else
        libname="libimage4"
    fi
    if [[ -n $rd_tool ]]; then
        $rd_tool work/ramdisk.raw extract usr/sbin/asr work/asr
        ./bin/asr64_patcher work/asr work/asr_patched
        ./bin/ldid -e work/asr > work/ents.plist
        ./bin/ldid -Swork/ents.plist work/asr_patched
        $rd_tool work/ramdisk.raw rm usr/sbin/asr
        $rd_tool work/ramdisk.raw add work/asr_patched usr/sbin/asr
        $rd_tool work/ramdisk.raw chmod $rd_mode usr/sbin/asr
        #
        $rd_tool work/ramdisk.raw extract usr/lib/$libname.dylib work/libimg4.dylib
        if [[ $VERSION == 16.* || $VERSION == 17.0* || $VERSION == 17.1* || $VERSION == 17.2* || $VERSION == 17.3* ]]; then
            ./bin/libimg4_patcher work/libimg4.dylib work/libimg4.patch
        else
            ./bin/Kernel64Patcher3 work/libimg4.dylib work/libimg4.patch -we
        fi
        ./bin/ldid -Swork/ents.plist work/libimg4.patch
        $rd_tool work/ramdisk.raw rm usr/lib/$libname.dylib
        $rd_tool work/ramdisk.raw add work/libimg4.patch usr/lib/$libname.dylib
        $rd_tool work/ramdisk.raw chmod $rd_mode usr/lib/$libname.dylib
    elif [[ $ramdisk_fs == "APFS" ]]; then
        # DEPRECATED: linux-apfs-rw (only with --legacy-apfs-handling)
        echo "WARNING: Using DEPRECATED linux-apfs-rw to patch the restore ramdisk."
        setup_apfs_module
        mkdir -p work/rdmnt
        apfs_mount work/ramdisk.raw work/rdmnt rw
        cp -v work/rdmnt/usr/sbin/asr work/asr
        ./bin/asr64_patcher work/asr work/asr_patched
        ./bin/ldid -e work/asr > work/ents.plist
        ./bin/ldid -Swork/ents.plist work/asr_patched
        rm -rf work/rdmnt/usr/sbin/asr
        cp -v work/asr_patched work/rdmnt/usr/sbin/asr
        chmod 755 work/rdmnt/usr/sbin/asr
        #
        cp -v work/rdmnt/usr/lib/$libname.dylib work/libimg4.dylib
        if [[ $VERSION == 16.* || $VERSION == 17.0* || $VERSION == 17.1* || $VERSION == 17.2* || $VERSION == 17.3* ]]; then
            ./bin/libimg4_patcher work/libimg4.dylib work/libimg4.patch
        else
            ./bin/Kernel64Patcher3 work/libimg4.dylib work/libimg4.patch -we
        fi
        ./bin/ldid -Swork/ents.plist work/libimg4.patch
        rm -rf work/rdmnt/usr/lib/$libname.dylib
        cp -v work/libimg4.patch work/rdmnt/usr/lib/$libname.dylib
        chmod 755 work/rdmnt/usr/lib/$libname.dylib
    else
        echo "[!] Unrecognized filesystem in restore ramdisk ($restore_ramdisk_dmg)."
        echo "    Expected an HFS+ (iOS 16.0.x) or APFS (iOS 16.1+) filesystem. Aborting for safety."
        exit 1
    fi
    # restored patch start: the restored_external binary must come from a ramdisk
    # of the matching iOS version (like macOS); the 16.0 ramdisk only works for 16.0.x
    if [[ $VERSION == 16.4* || $VERSION == 16.5* || $VERSION == 16.6* ]]; then
        ramdisk_ipsw_url="https://updates.cdn-apple.com/2023SpringFCS/fullrestores/032-68311/B777E36E-32B8-4DEF-91CE-9909B04FD22D/iPhone10,3,iPhone10,6_16.4_20E247_Restore.ipsw"
        ramdisk_dmg="078-23800-379.dmg"
    elif [[ $VERSION == 16.1* || $VERSION == 16.2* || $VERSION == 16.3* ]]; then
        ramdisk_ipsw_url="https://updates.cdn-apple.com/2022FallFCS/fullrestores/012-92982/6DF106AB-8868-433F-8C3F-05D50785E81E/iPhone10,3,iPhone10,6_16.1_20B82_Restore.ipsw"
        ramdisk_dmg="078-64668-109.dmg"
    elif [[ $VERSION == 17.0* ]]; then
        ramdisk_ipsw_url="https://updates.cdn-apple.com/2023FallFCS/fullrestores/042-49474/5DF24914-F32D-4940-830F-3D8C8860A75B/iPad_64bit_TouchID_ASTC_17.0_21A329_Restore.ipsw"
        ramdisk_dmg="097-83622-002.dmg"
    elif [[ $VERSION == 17.1* || $VERSION == 17.2* || $VERSION == 17.3* ]]; then
        ramdisk_ipsw_url="https://updates.cdn-apple.com/2023FallFCS/fullrestores/042-07636/DBDB5860-91CF-4757-B7BD-6402D4445AF2/iPad_64bit_TouchID_ASTC_17.1_21B74_Restore.ipsw"
        ramdisk_dmg="097-22998-092.dmg"
    elif [[ $VERSION == 17.4* || $VERSION == 17.5* || $VERSION == 17.6* ]]; then
        ramdisk_ipsw_url="https://updates.cdn-apple.com/2024WinterFCS/fullrestores/052-61449/211A56A4-2B9B-4054-A190-73227405F1C7/iPad_64bit_TouchID_ASTC_17.4_21E219_Restore.ipsw"
        ramdisk_dmg="096-18092-354.dmg"
    else
        ramdisk_ipsw_url="https://updates.cdn-apple.com/2022FallFCS/fullrestores/012-65861/0A0400A0-2174-4D49-91B7-43FC9DE24272/iPhone10,3,iPhone10,6_16.0_20A362_Restore.ipsw"
        ramdisk_dmg="098-08863-001.dmg"
    fi
    ( cd work && sudo ../bin/pzb -g $ramdisk_dmg $ramdisk_ipsw_url )
    ./bin/img4 -i work/$ramdisk_dmg -o work/ramdisk2.raw
    ramdisk2_fs=$(detect_fs_type work/ramdisk2.raw)
    if [[ $ramdisk2_fs == "APFS" ]] && [[ $do_not_use_libdmg_apfs != 1 ]]; then
        ./bin/apfs-tool work/ramdisk2.raw extract usr/local/bin/restored_external work/restored_external
    elif [[ $ramdisk2_fs == "APFS" ]]; then
        # DEPRECATED: linux-apfs-rw (only with --legacy-apfs-handling)
        mkdir -p work/rdmnt2
        apfs_mount work/ramdisk2.raw work/rdmnt2 ro
        cp -v work/rdmnt2/usr/local/bin/restored_external work/restored_external
        apfs_umount work/rdmnt2
    elif [[ $ramdisk2_fs == "HFS" ]]; then
        ./bin/hfsplus work/ramdisk2.raw extract usr/local/bin/restored_external work/restored_external
    else
        echo "[!] Unrecognized filesystem in restored_external ramdisk (work/$ramdisk_dmg)."
        echo "    Expected an HFS+ or APFS filesystem. Aborting for safety."
        exit 1
    fi
    ./bin/restoredpatcher work/restored_external work/restored_patch -c # patch cryptex1 install validation
    if [[ $IDENTIFIER == iPhone12,1 || $IDENTIFIER == iPhone12,3 || $IDENTIFIER == iPhone12,5 ]]; then
        # iOS 27 SEP/savage broke restores to iOS 16 on A13 faceID devices, so this patch is needed
        mv -v work/restored_patch work/restored_patc
        ./bin/ipx_restored_patcher work/restored_patc work/restored_patch
    fi
    ./bin/ldid -e work/restored_external > work/ents.plist
    ./bin/ldid -Swork/ents.plist work/restored_patch
    if [[ -n $rd_tool ]]; then
        $rd_tool work/ramdisk.raw rm usr/local/bin/restored_external
        $rd_tool work/ramdisk.raw add work/restored_patch usr/local/bin/restored_external
        $rd_tool work/ramdisk.raw chmod $rd_mode usr/local/bin/restored_external
        if [[ $ramdisk_fs == "APFS" ]]; then
            # read the patched files back out of the image and make sure they
            # match before packing the ramdisk
            $rd_tool work/ramdisk.raw extract usr/sbin/asr work/asr_verify
            $rd_tool work/ramdisk.raw extract usr/lib/libimg4.dylib work/libimg4_verify
            $rd_tool work/ramdisk.raw extract usr/local/bin/restored_external work/restored_verify
            if ! cmp -s work/asr_verify work/asr_patched || \
               ! cmp -s work/libimg4_verify work/libimg4.patch || \
               ! cmp -s work/restored_verify work/restored_patch; then
                echo "[!] APFS ramdisk verification failed after write (libdmg-apfs)."
                echo "    The ramdisk was NOT packed. Please report this with a full log."
                exit 1
            fi
            echo "APFS ramdisk write verified OK."
        fi
    elif [[ $ramdisk_fs == "APFS" ]]; then
        # DEPRECATED: linux-apfs-rw (only with --legacy-apfs-handling)
        rm -rf work/rdmnt/usr/local/bin/restored_external
        cp -v work/restored_patch work/rdmnt/usr/local/bin/restored_external
        chmod 755 work/rdmnt/usr/local/bin/restored_external
        apfs_umount work/rdmnt
        # linux-apfs-rw write support is experimental and can silently corrupt a
        # container, so verify the patched files are readable and byte-identical
        # before packing the ramdisk; abort with an actionable error if not.
        mkdir -p work/rdmnt3
        apfs_mount work/ramdisk.raw work/rdmnt3 ro
        cp -v work/rdmnt3/usr/sbin/asr work/asr_verify
        cp -v work/rdmnt3/usr/lib/libimg4.dylib work/libimg4_verify
        cp -v work/rdmnt3/usr/local/bin/restored_external work/restored_verify
        apfs_umount work/rdmnt3
        if ! cmp -s work/asr_verify work/asr_patched || \
           ! cmp -s work/libimg4_verify work/libimg4.patch || \
           ! cmp -s work/restored_verify work/restored_patch; then
            echo "[!] APFS ramdisk verification failed after write."
            echo "    The linux-apfs-rw write may have corrupted the container."
            echo "    The ramdisk was NOT packed; check 'dmesg | grep -i apfs' and re-run."
            exit 1
        fi
        echo "APFS ramdisk write verified OK."
    fi
    # restored end
    ./bin/img4 -i tmp1/Firmware/$ramdisk_dmg_name.trustcache -o work/trustcache.raw
    ./bin/trustcache append work/trustcache.raw work/restored_patch
    ./bin/trustcache append work/trustcache.raw work/asr_patched
    ./bin/trustcache append work/trustcache.raw work/libimg4.patch
    ./bin/img4 -i work/trustcache.raw -o tmp2/Firmware/$ramdisk_dmg_name_18.trustcache -A -T rtsc
    # pack rdsk into im4p
    ./bin/img4 -i work/ramdisk.raw -o $restore_ramdisk_dmg_18 -A -T rdsk
fi
cd tmp2
zip -0 -r ../custom.ipsw *
cd ..
rm -rf "tmp1"
rm -rf "tmp2"
mv -v custom.ipsw $restoredir/custom.ipsw
rm -rf "work"
if [[ $dist == 1 || $dist == 2 || $dist == 5 ]] && [[ $do_not_use_libdmg_apfs == 1 ]] && lsmod 2>/dev/null | grep -q "^apfs "; then
    # only needed on linux when the DEPRECATED linux-apfs-rw module was loaded
    sudo rmmod apfs || true
fi

}

make_custom_ipsw_a12_ios14(){

IBSS_KEY=$(grep "ibss-$VERSION:" "$KEY_FILE" | cut -d':' -f2 | xargs)
mkdir -p restorefiles/$IDENTIFIER/$VERSION
mkdir -p boot/$IDENTIFIER/$VERSION
unzip "$IPSW_PATH" -d tmp1
unzip "$IPSW_PATH_LATEST" -d tmp2
mkdir -p work
# iBSS patching of course because yes
if [[ $VERSION == 14.5* || $VERSION == 14.6* || $VERSION == 14.7* || $VERSION == 14.8* ]] && [[ $IDENTIFIER == iPhone11* || $IDENTIFIER == iPad11* ]]; then
    if [[ $IDENTIFIER == iPhone11,8 ]]; then
        ipsw_url="https://updates.cdn-apple.com/2021WinterFCS/fullrestores/071-22451/5C8BBEE0-8471-4801-8D85-54D33DEDA50D/iPhone11,8,iPhone12,1_14.4.2_18D70_Restore.ipsw"
    elif [[ $IDENTIFIER == iPhone11,2 || $IDENTIFIER == iPhone11,4 || $IDENTIFIER == iPhone11,6 ]]; then
        ipsw_url="https://updates.cdn-apple.com/2021WinterFCS/fullrestores/071-22729/77571761-8A7F-4F67-BB19-12D9BC82405B/iPhone11,2,iPhone11,4,iPhone11,6,iPhone12,3,iPhone12,5_14.4.2_18D70_Restore.ipsw"
    elif [[ $IDENTIFIER == iPad11,1 || $IDENTIFIER == iPad11,2 || $IDENTIFIER == iPad11,3 || $IDENTIFIER == iPad11,4 ]]; then
        ipsw_url="https://updates.cdn-apple.com/2021WinterFCS/fullrestores/071-22329/CF450435-1EDC-4212-A768-D666A1677EC5/iPad_Spring_2019_14.4.2_18D70_Restore.ipsw"
    elif [[ $IDENTIFIER == iPad11,6 || $IDENTIFIER == iPad11,7 ]]; then
        ipsw_url="https://updates.cdn-apple.com/2021WinterFCS/fullrestores/071-22927/FAADDFCC-5211-4389-86CD-0D67BD832EF2/iPad_Educational_2020_14.4.2_18D70_Restore.ipsw"
    fi
    ( cd work && sudo ../bin/pzb -g Firmware/dfu/$IBSS $ipsw_url )
    ./bin/img4 -i work/$IBSS -o work/iBSS.raw -k $IBSS_KEY
else
    ./bin/img4 -i tmp1/Firmware/dfu/$IBSS -o work/iBSS.raw -k $IBSS_KEY
fi
./bin/iBootPatch work/iBSS.raw boot/$IDENTIFIER/iBSS.patch
./bin/iBootPatch -v -b "-v" work/iBSS.raw work/iBSS.patchboot
./bin/iBootpatch2 work/iBSS.patchboot boot/$IDENTIFIER/$VERSION/iBSS.boot
./bin/img4 -i boot/$IDENTIFIER/iBSS.patch -o tmp2/Firmware/dfu/$IBEC -A -T ibec
#
restore_ramdisk_dmg=$(find_dmg tmp1 smallest)
restored="restored_external"
if [[ $LATEST_VERSION == 18.* ]]; then
    restore_ramdisk_dmg_18=$(find_dmg tmp2 largest 177000000)
elif [[ $LATEST_VERSION == 27.* ]]; then
    restore_ramdisk_dmg_18=$(find_dmg tmp2 largest 242000000)
elif [[ $LATEST_VERSION == 26.* ]]; then
    restore_ramdisk_dmg_18=$(find_dmg tmp2 largest 232784000)
fi
fs_dmg_18=$(find_dmg_arm64e tmp2 largest)
fs_dmg=$(find_dmg tmp1 largest)
fs_dmg_name=${fs_dmg##*/}
fs_dmg_18_name=${fs_dmg_18##*/}
ramdisk_dmg_name_18=${restore_ramdisk_dmg_18##*/}
ramdisk_dmg_name=${restore_ramdisk_dmg##*/}
if [[ $IDENTIFIER == iPhone12,8 || $IDENTIFIER == iPhone12,1 || $IDENTIFIER == iPhone11,8 || $IDENTIFIER == iPhone12,3 || $IDENTIFIER == iPhone11,2 || $IDENTIFIER == iPad11,1 ]]; then
    IDENTITY="0"
elif [[ $IDENTIFIER == iPhone11,4 || $IDENTIFIER == iPhone12,5 || $IDENTIFIER == iPad11,2 ]]; then
    IDENTITY="1"
elif [[ $IDENTIFIER == iPhone11,6 || $IDENTIFIER == iPad11,3 ]]; then
    IDENTITY="2"
elif [[ $IDENTIFIER == iPad11,4 ]]; then
    IDENTITY="3"
fi
cp -v tmp1/Firmware/AOP/$AOP14 tmp2/Firmware/AOP/$AOP
cp -v tmp1/Firmware/agx/$GFX tmp2/Firmware/agx/$GFX
cp -v tmp1/Firmware/ane/$ANE tmp2/Firmware/ane/$ANE
cp -v tmp1/Firmware/isp_bni/$ISP tmp2/Firmware/isp_bni/$ISP
if [[ $IDENTIFIER == iPhone* ]]; then
    cp -v tmp1/Firmware/$CALLAN tmp2/Firmware/$CALLAN
    cp -v tmp1/Firmware/WirelessPower/$WIRELESS tmp2/Firmware/WirelessPower/$WIRELESS
fi
if [[ ($IDENTIFIER == iPhone11* || $IDENTIFIER == iPhone12*) &&
      $IDENTIFIER != iPhone12,8 ]]; then
    cp -v tmp1/Firmware/$HAPTICASSET tmp2/Firmware/$HAPTICASSET
fi
cp -v tmp1/Firmware/all_flash/$DEVICETREE tmp2/Firmware/all_flash/$DEVICETREE
if [[ $VERSION == 13.* ]]; then
    cp -v tmp1/Firmware/$IOFW13 tmp2/Firmware/$IOFW
    cp -v tmp1/Firmware/ave/$AVE13 tmp2/Firmware/ave/$AVE
else
    cp -v tmp1/Firmware/$IOFW tmp2/Firmware/$IOFW
    cp -v tmp1/Firmware/ave/$AVE tmp2/Firmware/ave/$AVE
    cp -v tmp1/Firmware/$fs_dmg_name.root_hash tmp2/Firmware/$fs_dmg_18_name.root_hash 
    cp -v tmp1/Firmware/$fs_dmg_name.mtree tmp2/Firmware/$fs_dmg_18_name.mtree 
fi
cp -v tmp1/Firmware/$MTFW tmp2/Firmware/$MTFW # copy MTFW for target iOS
if [[ ($IDENTIFIER == iPhone12*) &&
      $IDENTIFIER != iPhone12,8 ]]; then
    cp -v tmp1/Firmware/$LEAPHAPTIC tmp2/Firmware/$LEAPHAPTIC
    cp -v tmp1/Firmware/pmp/$PMP tmp2/Firmware/pmp/$PMP
fi
if [[ $IDENTIFIER == iPhone12* || $IDENTIFIER == iPad12* ]]; then
    cp -v tmp1/Firmware/pmp/$PMP tmp2/Firmware/pmp/$PMP
fi
cp -v $fs_dmg $fs_dmg_18 # replace rootfs in the IPSW
cp -v tmp1/Firmware/$fs_dmg_name.trustcache tmp2/Firmware/$fs_dmg_18_name.trustcache 
cp -v tmp1/Firmware/$ramdisk_dmg_name.trustcache tmp2/Firmware/$ramdisk_dmg_name_18.trustcache
./bin/img4 -i tmp1/$KERNEL -o work/kernel.raw
if [[ $VERSION == 14.* ]]; then
    ./bin/Kernel64Patcher3 work/kernel.raw work/kernelboot.patch -b # use kernel64patcher3, properly patch trust evaluation check on ios 14 arm64e
    mv -v work/kernelboot.patch work/kernelboot.patc
    ./bin/sepfix work/kernelboot.patc work/kernelboot.patch # Required. This is to fix native activation, as latest SEP breaks CredentialManager requests that are not within iOS 16+ format.
elif [[ $VERSION == 13.* ]]; then
    ./bin/Kernel64Patcher3 work/kernel.raw work/kernelboot.patch -b13 -n # make booting take less time (added -b13 to hopefully fix haptics issue)
else
    ./bin/Kernel64Patcher3 work/kernel.raw work/kernelboot.patch -we
    mv -v work/kernelboot.patch work/kernelboot.patc
    ./bin/sepfix work/kernelboot.patc work/kernelboot.patch # Required. This is to fix native activation, as latest SEP breaks CredentialManager requests that are not within iOS 16+ format.
fi
./bin/kerneldiff work/kernel.raw work/kernelboot.patch work/kernelboot.diff
rm -rf tmp2/$KERNEL
./bin/img4 -i tmp1/$KERNEL -o tmp2/$KERNEL -T krnl -J -P work/kernelboot.diff || true
./bin/img4 -i $restore_ramdisk_dmg -o work/ramdisk.raw
./bin/hfsplus work/ramdisk.raw extract usr/sbin/asr work/asr
./bin/asr64_patcher work/asr work/asr_patched
./bin/ldid -e work/asr > work/ents.plist
./bin/ldid -Swork/ents.plist work/asr_patched
./bin/hfsplus work/ramdisk.raw rm usr/sbin/asr 
./bin/hfsplus work/ramdisk.raw add work/asr_patched usr/sbin/asr
./bin/hfsplus work/ramdisk.raw chmod 100755 usr/sbin/asr
if [[ $VERSION == 14.* || $VERSION == 15.* ]]; then
    ./bin/hfsplus work/ramdisk.raw extract usr/lib/libimg4.dylib work/libimg4.dylib
    ./bin/libimg4_patcher work/libimg4.dylib work/libimg4.patch
    ./bin/ldid -Swork/ents.plist work/libimg4.patch
    ./bin/hfsplus work/ramdisk.raw rm usr/lib/libimg4.dylib 
    ./bin/hfsplus work/ramdisk.raw add work/libimg4.patch usr/lib/libimg4.dylib
    ./bin/hfsplus work/ramdisk.raw chmod 100755 usr/lib/libimg4.dylib
fi
if [[ $VERSION == 15.* ]]; then
    if [[ $restored == "restored_update" ]]; then
        ramdisk_download_name="018-80166-001.dmg"
    else
        ramdisk_download_name="018-79907-001.dmg"
    fi
    ramdisk_url="https://updates.cdn-apple.com/2021FallFCS/fullrestores/002-02910/AF984499-D03A-43E7-9472-6D16BA756E5E/iPhone10,3,iPhone10,6_15.0_19A346_Restore.ipsw"
elif [[ $VERSION == 13.* ]]; then
    if [[ $restored == "restored_update" ]]; then
        ramdisk_download_name="048-96454-001.dmg"
    else
        ramdisk_download_name="048-96245-001.dmg"
    fi
    ramdisk_url="https://updates.cdn-apple.com/2019FallFCS/fullrestores/061-08721/B905C96C-C875-11E9-8C18-F4CC329DFA63/iPhone10,3,iPhone10,6_13.0_17A577_Restore.ipsw"
else
    if [[ $restored == "restored_update" ]]; then
        ramdisk_download_name="048-58813-634.dmg"
    else
        ramdisk_download_name="048-58904-639.dmg"
    fi
    ramdisk_url="https://updates.cdn-apple.com/2020SummerFCS/fullrestores/001-46617/B62CA88B-EB85-4A5A-9440-7E0B90B02006/iPhone10,3,iPhone10,6_14.0_18A373_Restore.ipsw"
fi
if [[ $IDENTIFIER == iPhone11* || $IDENTIFIER == iPhone12* ]] && [[ $IDENTIFIER != iPhone12,8 ]]; then
    sudo ./bin/pzb -g $ramdisk_download_name $ramdisk_url
    ./bin/img4 -i $ramdisk_download_name -o work/ramdisk2.raw
    sudo rm -rf $ramdisk_download_name
    ./bin/hfsplus work/ramdisk2.raw extract usr/local/bin/$restored work/restored_external
    ./bin/ipx_restored_patcher work/restored_external work/restored_patch
    ./bin/ldid -e work/restored_external > work/ents.plist
    ./bin/ldid -Swork/ents.plist work/restored_patch
    ./bin/hfsplus work/ramdisk.raw rm usr/local/bin/$restored
    ./bin/hfsplus work/ramdisk.raw add work/restored_patch usr/local/bin/$restored
    ./bin/hfsplus work/ramdisk.raw chmod 100755 usr/local/bin/$restored
fi
if [[ $VERSION == 13.* || $VERSION == 14.* || $VERSION == 15.* ]]; then
    ./bin/img4 -i tmp1/Firmware/$ramdisk_dmg_name.trustcache -o work/trustcache.raw
    if [[ $IDENTIFIER != iPhone12,8 ]]; then
        ./bin/trustcache append work/trustcache.raw work/restored_patch
    fi
    ./bin/trustcache append work/trustcache.raw work/asr_patched
    if [[ $VERSION == 14.* || $VERSION == 15.* ]]; then
        ./bin/trustcache append work/trustcache.raw work/libimg4.patch
    fi
    ./bin/img4 -i work/trustcache.raw -o tmp2/Firmware/$ramdisk_dmg_name_18.trustcache -A -T rtsc
fi
# pack rdsk into im4p
./bin/img4 -i work/ramdisk.raw -o $restore_ramdisk_dmg_18 -A -T rdsk
cd tmp2
zip -0 -r ../custom.ipsw *
cd ..
rm -rf "tmp1"
rm -rf "tmp2"
mv -v custom.ipsw $restoredir/custom.ipsw
rm -rf "work"

}

just_boot(){

if [[ ! -f boot/$ECID.txt ]]; then
    read -p "Input the version you'd like to boot: " VERSION
else
    VERSION=$(cat boot/$ECID.txt) 
fi
bootdir="boot/$IDENTIFIER/$VERSION"
if [[ ! -d $bootdir ]]; then
    echo "Please do a tethered restore to iOS $VERSION, then try tether boot again."
    exit 1
fi

if [[ $IDENTIFIER == iPhone10* || $IDENTIFIER == iPhone11* || $IDENTIFIER == iPhone12* ]]; then
    dfu_helper_a11
else
    dfu_helper
fi
pwn_device

sleep 5

echo "Sending iBSS"
if [[ $IDENTIFIER == iPhone11* || $IDENTIFIER == iPhone12* || $IDENTIFIER == iPad11* || $IDENTIFIER == iPad12* ]]; then
    LD_LIBRARY_PATH="lib" ./bin/primepwn $bootdir/iBSS.boot
    echo "Device should now boot"
    exit 0
fi
./bin/irecovery -f $bootdir/iBSS.img4
if [[ $IDENTIFIER == iPhone10* ]]; then
    echo "Device should now boot"
    exit 0
fi
sleep 5
echo "Sending iBEC"
./bin/irecovery -f $bootdir/iBEC.img4
if [[ $IDENTIFIER == iPad5* && $VERSION == 16.* || $VERSION == 17.* || $VERSION == 18.* ]]; then
    echo "Device should now boot"
    exit 0
fi
sleep 5
echo "Sending DeviceTree"
./bin/irecovery -f $bootdir/DeviceTree.img4
./bin/irecovery -c devicetree
if [[ $VERSION == 12.* || $VERSION == 13.* || $VERSION == 14.* || $VERSION == 15.* ]]; then
    echo "Sending trustcache"
    ./bin/irecovery -f $bootdir/Trustcache.img4
    ./bin/irecovery -c firmware
fi
echo "Sending Kernelcache"
./bin/irecovery -f $bootdir/Kernelcache.img4
./bin/irecovery -c bootx
echo "Device should now boot"
exit 0

}

prepare_boot_files(){

rm -rf "work"
if [[ $IDENTIFIER == iPhone10,1 || $IDENTIFIER == iPhone10,4 ]]; then
    ipsw_url="https://updates.cdn-apple.com/2020WinterFCS/fullrestores/001-87486/23310DA1-A434-4192-87BC-31429FD2D625/iPhone_4.7_P3_14.3_18C66_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone10,2 || $IDENTIFIER == iPhone10,5 ]]; then
    ipsw_url="https://updates.cdn-apple.com/2020WinterFCS/fullrestores/001-87451/EE6AEB4B-1BF7-4FBF-9D29-A8C7B970B495/iPhone_5.5_P3_14.3_18C66_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone10,3 || $IDENTIFIER == iPhone10,6 ]]; then
    ipsw_url="https://updates.cdn-apple.com/2020WinterFCS/fullrestores/001-87865/458334F5-D8E1-498A-A9FD-08BBD20FE007/iPhone10,3,iPhone10,6_14.3_18C66_Restore.ipsw"
fi
IBSS_KEY=$(grep "ibss-$VERSION:" "$KEY_FILE" | cut -d':' -f2 | xargs)
IBEC_KEY=$(grep "ibec-$VERSION:" "$KEY_FILE" | cut -d':' -f2 | xargs)
bootdir="boot/$IDENTIFIER/$VERSION"
if [[ $VERSION == 10.2* || $VERSION == 10.1* ]]; then
    krnl="$KERNEL10"
    unzip -j "$IPSW_PATH" "Firmware/dfu/$IBSS10" -d work
    unzip -j "$IPSW_PATH" "Firmware/dfu/$IBEC10" -d work
    unzip -j "$IPSW_PATH" "Firmware/all_flash/$ALLFLASH/$DEVICETREE" -d work
    ./bin/img4 -i work/$IBSS10 -o work/iBSS.raw -k $IBSS_KEY
    ./bin/img4 -i work/$IBEC10 -o work/iBEC.raw -k $IBEC_KEY
else
    krnl="$KERNEL"
    unzip -j "$IPSW_PATH" "Firmware/dfu/$IBSS" -d work
    unzip -j "$IPSW_PATH" "Firmware/dfu/$IBEC" -d work
    unzip -j "$IPSW_PATH" "Firmware/all_flash/$DEVICETREE" -d work
    if [[ $IDENTIFIER == iPhone10* ]] && [[ $VERSION == 14.0 ]]; then # just for 14.0 beta 4 restore
        ( cd work && sudo ../bin/pzb -g Firmware/dfu/$IBSS $ipsw_url && sudo ../bin/pzb -g Firmware/dfu/$IBEC $ipsw_url )
    fi
    ./bin/img4 -i work/$IBSS -o work/iBSS.raw -k $IBSS_KEY
    ./bin/img4 -i work/$IBEC -o work/iBEC.raw -k $IBEC_KEY
fi
if [[ $VERSION == 10.* || $VERSION == 11.* || $VERSION == 12.* ]]; then
    ibootpatcher="kairos"
else
    ibootpatcher="iBoot64Patcher"
fi
rm -rf "$bootdir"
mkdir -p boot/$IDENTIFIER/$VERSION
if [[ $VERSION == 12.* || $VERSION == 13.* || $VERSION == 14.* || $VERSION == 15.* ]]; then
    unzip -j "$IPSW_PATH" "Firmware/*.dmg.trustcache" -d work
    trustcache_use=$(ls -S work/*.trustcache 2>/dev/null | head -n 1)
    ./bin/img4 -i $trustcache_use -o $bootdir/Trustcache.img4 -T rtsc -M $im4m
fi
unzip -j "$IPSW_PATH" "$krnl" -d work
./bin/$ibootpatcher work/iBSS.raw work/iBSS.patch
./bin/$ibootpatcher work/iBEC.raw work/iBEC.patch -b "-v" 
if [[ $IDENTIFIER == iPhone10* ]]; then
    ./bin/iBoot64Patcher work/iBSS.raw work/iBSS.patch -l -b "-v"
fi
#if [[ $IDENTIFIER == iPod7* && $VERSION == 13.* ]]; then
#    mv -v work/iBEC.patch work/iBEC.patc
#    ./bin/iBootpatch2 work/iBEC.patc work/iBEC.patch
#fi
./bin/img4 -i work/iBSS.patch -o $bootdir/iBSS.img4 -A -T ibss -M $im4m
./bin/img4 -i work/iBEC.patch -o $bootdir/iBEC.img4 -A -T ibec -M $im4m
./bin/img4 -i work/$DEVICETREE -o $bootdir/DeviceTree.img4 -T rdtr -M $im4m
./bin/img4 -i work/$krnl -o $bootdir/Kernelcache.img4 -T rkrn -M $im4m
if [[ $VERSION == 14.* ]] && [[ $IDENTIFIER == iPad5* ]]; then
    ./bin/img4 -i work/$krnl -o work/kernel.raw
    ./bin/Kernel64Patcher work/kernel.raw work/kernel.patch -b
    ./bin/kerneldiff work/kernel.raw work/kernel.patch work/kernel.diff
    ./bin/img4 -i work/$krnl -o $bootdir/Kernelcache.img4 -T rkrn -M $im4m -P work/kernel.diff -J || true
elif [[ $VERSION == 15.* ]] && [[ $IDENTIFIER == iPad5* ]]; then
    ./bin/img4 -i work/$krnl -o work/kernel.raw
    ./bin/Kernel64Patcher work/kernel.raw work/kernel.patch -e -o -r -b15
    ./bin/kerneldiff work/kernel.raw work/kernel.patch work/kernel.diff
    ./bin/img4 -i work/$krnl -o $bootdir/Kernelcache.img4 -T rkrn -M $im4m -P work/kernel.diff -J || true
elif [[ $VERSION == 13.* ]] && [[ $IDENTIFIER == iPad5* ]]; then
    ./bin/img4 -i work/$krnl -o work/kernel.raw
    ./bin/Kernel64Patcher work/kernel.raw work/kernel.patch -b13 -n
    ./bin/kerneldiff work/kernel.raw work/kernel.patch work/kernel.diff
    ./bin/img4 -i work/$krnl -o $bootdir/Kernelcache.img4 -T rkrn -M $im4m -P work/kernel.diff -J || true
fi
if [[ $IDENTIFIER == iPad5,3 || $IDENTIFIER == iPad5,4 ]] && [[ $VERSION == 11.* || $VERSION == 12.* ]]; then
    ./bin/img4 -i work/$krnl -o work/kernel.raw
    if [[ $VERSION == 12.* ]]; then
        ./bin/Kernel64Patcher2 work/kernel.raw work/kernel.patch -u 12 --skip-sks --skip-acm --skip-amfi
    else
        ./bin/Kernel64Patcher2 work/kernel.raw work/kernel.patch -u 11 --skip-sks --skip-acm --skip-amfi
    fi
    ./bin/kerneldiff work/kernel.raw work/kernel.patch work/kernel.diff
    ./bin/img4 -i work/$krnl -o $bootdir/Kernelcache.img4 -T rkrn -M $im4m -P work/kernel.diff -J || true
fi
if [[ $IDENTIFIER == iPad5,1 || $IDENTIFIER == iPad5,2 || $IDENTIFIER == iPhone7* ]] && [[ $VERSION == 10.* ]]; then
    ./bin/img4 -i work/$krnl -o work/kernel.raw
    ./bin/Kernel64Patcher2 work/kernel.raw work/kernel.patch -u 11 --skip-sks --skip-acm --skip-amfi
    ./bin/kerneldiff work/kernel.raw work/kernel.patch work/kernel.diff
    ./bin/img4 -i work/$krnl -o $bootdir/Kernelcache.img4 -T rkrn -M $im4m -P work/kernel.diff -J || true
fi
echo "Boot files have been created successfully! You may now boot, assuming the restore has succeeded."

}

do_tethered_restore(){

if [[ -z "$IPSW_PATH" ]]; then
    echo "No IPSW selected. Aborting."
    exit 1
fi
if [[ ! -f "$IPSW_PATH" ]]; then
    echo "IPSW does not exist: $IPSW_PATH"
    exit 1
fi
if [[ -z "$IPSW_PATH_LATEST" ]]; then
    echo "Latest IPSW is not selected. Aborting."
    exit 1
fi
if [[ ! -f "$IPSW_PATH_LATEST" ]]; then
    echo "Latest IPSW does not exist: $IPSW_PATH_LATEST"
    exit 1
fi

if [[ $IDENTIFIER == iPhone10* ]] && [[ $VERSION == 14.3* || $VERSION == 14.4* || $VERSION == 14.5* || $VERSION == 14.6* || $VERSION == 14.7* || $VERSION == 14.8* || $VERSION == 15.* ]]; then
    echo "SEP is partially incompatible, read the following:"
    echo "The device will be unable to activate after the restore."
    echo "You will need to tether restore to 14.0 beta 4 first, activate the device, then tether restore to the desired version."
    echo "Sideloading outside of TrollStore may or may not work, your mileage may vary."
    echo "And potentially other broken features"
    echo "You cannot set a Passcode or use Touch ID because of BPR being enforced"
    read -p "Press enter to continue"
elif [[ $IDENTIFIER == iPad5* ]] && [[ $VERSION == 14.* || $VERSION == 15.* ]]; then
    echo "Your device may have deep sleep issues after this restore"
    read -p "Press enter to continue"
elif [[ $IDENTIFIER == iPad5* ]] && [[ $VERSION == 13.* ]]; then
    echo "Your device may have deep sleep issues after this restore"
    echo "Touch ID will not work"
    read -p "Press enter to continue"
elif [[ $IDENTIFIER == iPad5* ]] && [[ $VERSION == 12.* || $VERSION == 11.4* || $VERSION == 11.3* ]]; then
    echo "Touch ID will not work"
    if [[ $IDENTIFIER == iPad5,3 || $IDENTIFIER == iPad5,4 ]] && [[ $VERSION == 12.* ]]; then
        echo "USB accessories will not work"
        echo "Your device may have deep sleep issues after this restore"
    fi
    read -p "Press enter to continue"
elif [[ $IDENTIFIER == iPad5,1 || $IDENTIFIER == iPad5,2 || $IDENTIFIER == iPhone7* ]] && [[ $VERSION == 10.* ]]; then
    echo "Touch ID will not work"
    read -p "Press enter to continue"
fi

if [[ $IDENTIFIER == iPhone10* ]] && [[ $VERSION == 14.0* || $VERSION == 14.1* || $VERSION == 14.2* ]] && [[ $BUILD != 18A5342e ]]; then
    echo "14.2 and lower downgrades are unsupported, except for 14.0 beta 4"
    if [[ $VERSION == 13.* || $VERSION == 12.* || $VERSION == 11.* ]]; then
        echo "Also, 14.3 iBoot workaround does not work on 13.x and lower. SEP is totally incompatible"
    fi
    exit 1
fi
if [[ $IDENTIFIER == iPhone6* || $IDENTIFIER == iPad4* ]] && [[ $VERSION == 10.3.3 ]] && [[ $BUILD == 14G60 ]]; then
    echo "10.3.3 tether downgrades are not supported on this device."
    if [[ $IDENTIFIER == iPad4,6 ]]; then
        echo "10.3.3 is also not OTA signed for this device, so you cannot restore to 10.3.3 without saved blobs"
    fi
    exit 1
fi
if [[ $IDENTIFIER == iPad4,6 || $IDENTIFIER == iPad4,7 || $IDENTIFIER == iPad4,8 || $IDENTIFIER == iPad4,9 || $IDENTIFIER == iPad5,3 || $IDENTIFIER == iPad5,4 ]] && [[ $VERSION == 7.* || $VERSION == 8.* || $VERSION == 9.* || $VERSION == 10.* || $VERSION == 11.0* || $VERSION == 11.1* || $VERSION == 11.2* ]]; then
    echo "SEP is incompatible"
    exit 1
elif [[ $IDENTIFIER == iPad5,1 || $IDENTIFIER == iPad5,2 || $IDENTIFIER == iPod7* || $IDENTIFIER == iPhone7* || $IDENTIFIER == iPhone6* || $IDENTIFIER == iPad4,1 || $IDENTIFIER == iPad4,2 || $IDENTIFIER == iPad4,3 || $IDENTIFIER == iPad4,4 || $IDENTIFIER == iPad4,5 ]] && [[ $VERSION == 7.* || $VERSION == 8.* || $VERSION == 9.* || $VERSION == 10.0* || $VERSION == 11.0* || $VERSION == 11.1* || $VERSION == 11.2* ]]; then
    echo "SEP is incompatible"
    exit 1
fi

if [[ $IDENTIFIER == iPad5* ]] && [[ $VERSION == 13.1* || $VERSION == 13.2* || $VERSION == 13.3* ]]; then
    echo "13.x restores below 13.4 are not supported"
    exit 1
fi

if [[ $IDENTIFIER == iPhone10* ]] && [[ $VERSION != 16.6* ]] && [[ $BUILD == 20* ]]; then
    echo "iOS 16.0-16.5.1 restores are unsupported"
    echo "And iOS 16.7.x restores are unsupported"
    exit 1
elif [[ $IDENTIFIER == iPhone10* ]] && [[ $VERSION == 16.6* ]]; then
    echo "You will have some issues with the restore:"
    echo "iMessage/SMS may not work"
    echo "VPNs may not work, and potentially other issues."
    read -p "Press enter to continue"
fi

if [[ $VERSION == 11.* ]] && [[ $IDENTIFIER == iPad5,3 || $IDENTIFIER == iPad5,4 ]]; then
    echo "A8X iOS 11 downgrades are NOT supported yet in surrealra1n $CURRENT_VERSION"
    exit 1
fi

if [[ $IDENTIFIER == iPhone10* ]]; then
    dfu_helper_a11
else
    dfu_helper
fi
pwn_device
det_rsep_flag
echo "Fetching shsh blobs for iOS $LATEST_VERSION"
rm -rf "shsh"
mkdir -p shsh
mkdir -p boot
ECID=$(./bin/irecovery -q 2>/dev/null | grep "^ECID:" | cut -d ':' -f2 | xargs) || true
echo "$VERSION" > boot/$ECID.txt
sudo ./bin/tsschecker -d $IDENTIFIER -s -e $ECID -i $LATEST_VERSION --save-path shsh -b

# Find the .shsh2 file in the shsh directory
SHSH_PATH=$(find shsh -type f -name "*.shsh2" | head -n 1)
if [[ -z "$SHSH_PATH" ]]; then
    echo "No SHSH file found in the shsh folder. Aborting"
    exit 1
fi

restoredir="restorefiles/$IDENTIFIER/$VERSION"

if [[ ! -f "$restoredir/custom.ipsw" ]] && [[ ! -f "$restoredir/ramdisk.im4p" ]] && [[ ! -f "$restoredir/kernel.im4p" ]]; then
    echo "Restore files does not exist, making new ones"
    if [[ $IDENTIFIER == iPhone10* ]] && [[ $VERSION == 16.* ]]; then
        make_custom_ipsw_ios16
    else
        make_custom_ipsw
    fi
else
    echo "Restore files already exist"
    read -p "Would you like to make new ones? (y/n): " restorefiles_remake
    if [[ $restorefiles_remake == Y || $restorefiles_remake == y ]]; then
        rm -rf "$restoredir"
        if [[ $IDENTIFIER == iPhone10* ]] && [[ $VERSION == 16.* ]]; then
            make_custom_ipsw_ios16
        else
            make_custom_ipsw
        fi
    fi
fi

if [[ $IDENTIFIER == iPhone7* || $IDENTIFIER == iPad5* || $IDENTIFIER == iPod7* ]] && [[ $VERSION == 10.* ]]; then
    download_tvos_sep
    prepatch_ibssibec_fr
    while true; do
        set +e
        sudo FUTURERESTORE_I_SOLEMNLY_SWEAR_THAT_I_AM_UP_TO_NO_GOOD=1 \
            ./futurerestore/futurerestore -t $SHSH_PATH --use-pwndfu \
            --sep $sep_path --sep-manifest $manifest_path --skip-blob --rdsk $restoredir/ramdisk.im4p \
            --custom-latest $LATEST_VERSION \
            --rkrn $restoredir/kernel.im4p $updatebb_flag $rsep_flag $restoredir/custom.ipsw
        EXIT_CODE=$?
        set -e
        if [[ $EXIT_CODE -eq 139 ]]; then
            echo "futurerestore segfaulted (exit 139), retrying..."
            sleep 2
        else
            break
        fi
    done
elif [[ $IDENTIFIER == iPad4* || $IDENTIFIER == iPhone6* ]] && [[ $VERSION == 10.* ]]; then
    download_1033_ota_sep
    prepatch_ibssibec_fr
    while true; do
        set +e
        sudo FUTURERESTORE_I_SOLEMNLY_SWEAR_THAT_I_AM_UP_TO_NO_GOOD=1 \
            ./futurerestore/futurerestore -t $SHSH_PATH --use-pwndfu \
            --sep $sep_path --sep-manifest $manifest_path --skip-blob --rdsk $restoredir/ramdisk.im4p \
            --custom-latest $LATEST_VERSION \
            --rkrn $restoredir/kernel.im4p $updatebb_flag $rsep_flag $restoredir/custom.ipsw
        EXIT_CODE=$?
        set -e
        if [[ $EXIT_CODE -eq 139 ]]; then
            echo "futurerestore segfaulted (exit 139), retrying..."
            sleep 2
        else
            break
        fi
    done
elif [[ $IDENTIFIER == iPad5,1 || $IDENTIFIER == iPad5,2 ]] && [[ $VERSION == 11.* || $VERSION == 12.* ]]; then
    download_iphone6_sep
    prepatch_ibssibec_fr
    while true; do
        set +e
        sudo FUTURERESTORE_I_SOLEMNLY_SWEAR_THAT_I_AM_UP_TO_NO_GOOD=1 \
            ./futurerestore/futurerestore -t $SHSH_PATH --use-pwndfu \
            --sep $sep_path --sep-manifest $manifest_path --skip-blob --rdsk $restoredir/ramdisk.im4p \
            --custom-latest $LATEST_VERSION \
            --rkrn $restoredir/kernel.im4p $updatebb_flag $rsep_flag $restoredir/custom.ipsw
        EXIT_CODE=$?
        set -e
        if [[ $EXIT_CODE -eq 139 ]]; then
            echo "futurerestore segfaulted (exit 139), retrying..."
            sleep 2
        else
            break
        fi
    done
else
    prepatch_ibssibec_fr
    if [[ $IDENTIFIER == iPhone10* ]] && [[ $VERSION == 14.* || $VERSION == 15.* ]] && [[ $BUILD != 18A5342e ]]; then
        ramdisk_det="updateramdisk"
    else
        ramdisk_det="ramdisk"
    fi
    while true; do
        set +e
        sudo FUTURERESTORE_I_SOLEMNLY_SWEAR_THAT_I_AM_UP_TO_NO_GOOD=1 \
            ./futurerestore/futurerestore -t $SHSH_PATH --use-pwndfu --skip-blob --rdsk $restoredir/$ramdisk_det.im4p \
            --custom-latest $LATEST_VERSION \
            --rkrn $restoredir/kernel.im4p --latest-sep \
            $updatebb_flag $rsep_flag $restoredir/custom.ipsw
        EXIT_CODE=$?
        set -e
        if [[ $EXIT_CODE -eq 139 ]]; then
            echo "futurerestore segfaulted (exit 139), retrying..."
            sleep 2
        else
            break
        fi
    done
fi

echo "Restore has completed! Read above if there is any errors"
sleep 2
prepare_boot_files
exit 0

}

fetch_blobs_a12_a13_prep(){
# this function isn't needed but ill keep it
mkdir -p work
if [[ $IDENTIFIER == iPhone12,8 ]]; then
    latest_url="https://updates.cdn-apple.com/2026SummerFCS/fullrestores/140-93803/1454C0E0-B7A3-4863-BE7A-6A4E8FF166F0/iPhone12,8_26.6.1_23G83_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone12,3 || $IDENTIFIER == iPhone12,5 ]]; then
    latest_url="https://updates.cdn-apple.com/2026SummerFCS/fullrestores/140-93806/8CC6D313-C474-41E5-973C-E4DCF7E127FF/iPhone12,3,iPhone12,5_26.6.1_23G83_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone12,1 ]]; then
    latest_url="https://updates.cdn-apple.com/2026SummerFCS/fullrestores/140-75024/5CBDD6F3-E1AB-41C5-8DC1-8FB137A75E9E/iPhone12,1_26.6.1_23G83_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone11,8 ]]; then
    latest_url="https://updates.cdn-apple.com/2026WinterFCS/fullrestores/140-97953/5F3051CD-5405-4FEF-889E-C3B78E0F376F/iPhone11,8_18.7.10_22H374_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone11,2 || $IDENTIFIER == iPhone11,4 || $IDENTIFIER == iPhone11,6 ]]; then
    latest_url="https://updates.cdn-apple.com/2026WinterFCS/fullrestores/140-97977/CB8B320D-008B-4FC2-8256-56A1DB86C586/iPhone11,2,iPhone11,4,iPhone11,6_18.7.10_22H374_Restore.ipsw"
elif [[ $IDENTIFIER == iPad11* ]]; then
    latest_url="https://updates.cdn-apple.com/2026SummerFCS/fullrestores/140-75126/51E6CF98-E76E-45CC-A0BF-978D0D210406/iPad_Spring_2019_26.6.1_23G83_Restore.ipsw"
fi
( cd work && sudo ../bin/pzb -g BuildManifest.plist $latest_url )

}

do_tethered_restore_a12_a13(){

# fix issue on Linux
if [[ $dist == 3 || $dist == 4 ]]; then
    if [[ $macos_ver == 12.* || $macos_ver == 13.* || $macos_ver == 14.* || $macos_ver == 15.* || $macos_ver == 26.* || $macos_ver == 27.* ]]; then
        echo ""
    else
        echo "A12/A13 downgrades are only supported on macOS 12 and later."
        exit 1
    fi
fi

if [[ -z "$IPSW_PATH" ]]; then
    echo "No IPSW selected. Aborting."
    exit 1
fi
if [[ ! -f "$IPSW_PATH" ]]; then
    echo "IPSW does not exist: $IPSW_PATH"
    exit 1
fi
if [[ -z "$IPSW_PATH_LATEST" ]]; then
    echo "Latest IPSW is not selected. Aborting."
    exit 1
fi
if [[ ! -f "$IPSW_PATH_LATEST" ]]; then
    echo "Latest IPSW does not exist: $IPSW_PATH_LATEST"
    exit 1
fi

if [[ $IDENTIFIER == iPhone11,4 ]] && [[ $VERSION == 14.1* ]]; then
    echo "14.1 downgrades are not supported on this device"
    exit 1
fi

if [[ $VERSION == 14.* || $VERSION == 15.* ]]; then
    echo "SEP is partially incompatible, read the following:"
    echo "Sideloading outside of TrollStore may or may not work, your mileage may vary."
    echo "And potentially other broken features"
    echo "You cannot set a Passcode or use Touch ID because of BPR being enforced"
    echo "Haptic home button will not work if device is an SE 2."
    read -p "Press enter to continue"
elif [[ $VERSION == 16.* ]]; then
    echo "Haptic home button will not work."
    echo "You cannot set a Passcode or use Touch ID because of BPR being enforced"
    echo "Since iOS 16 should activate normally, there is so need to head to iOS 13.x or iOS 14.0 beta 4."
    echo "Developer mode will also be enabled with this restore automatically, you do not need to manually enable it."
    if [[ $dist != 3 && $dist != 4 ]] && [[ $VERSION != 16.0* ]] && [[ $do_not_use_libdmg_apfs == 1 ]]; then
        echo ""
        echo "WARNING: iOS 16.1+ restores on Linux are experimental. Proceed with caution."
        echo "You launched with --legacy-apfs-handling, so this build patches the APFS restore ramdisk"
        echo "with the DEPRECATED linux-apfs-rw kernel module instead of libdmg-apfs."
        echo "Linux-apfs-rw implementation is DEPRECATED and will no longer get support. It is scheduled to be removed eventually."
        echo "A failed or interrupted restore may leave the device requiring recovery or restore."
        echo ""
        read -p "Type YES to continue, anything else to abort: " apfs_consent
        if [[ $apfs_consent != YES ]]; then
            echo "Aborting."
            exit 1
        fi
    fi
    read -p "Press enter to continue"
elif [[ $VERSION == 17.* ]]; then
    if [[ $IDENTIFIER == iPad11,6 || $IDENTIFIER == iPad11,7 || $IDENTIFIER == iPad12* ]]; then
        echo "Unsupported downgrade target, 17.x downgrades are not implemented fully for iPad 8 and 9 yet."
        exit 1
    fi
    echo "Haptic home button will not work."
    echo "You cannot set a Passcode or use Touch ID because of BPR being enforced"
    echo "Developer mode will also be enabled with this restore automatically, you do not need to manually enable it."
    read -p "Press enter to continue"
elif [[ $VERSION == 18.* || $VERSION == 26.* || $VERSION == 27.* ]]; then
    echo "iOS 18-27 A12/A13 downgrades are not supported at the moment"
    exit 1
elif [[ $VERSION == 13.* || $VERSION == 12.* ]] && [[ $IDENTIFIER == iPhone11* || $IDENTIFIER == iPad11* ]]; then
    echo "SEP is incompatible"
    exit 1
elif [[ $VERSION == 13.4* || $VERSION == 13.5* || $VERSION == 13.6* || $VERSION == 13.7* ]] && [[ $IDENTIFIER == iPhone12* ]]; then
    echo "SEP is partially incompatible"
    echo "You cannot set a Passcode or use Touch ID because of BPR being enforced"
    echo "Haptic home button will not work, and AssistiveTouch home button will also not appear"
    echo "On iPhone 11 models, it will be basically fully functional except for UWB, Face ID, and Passcode"
    read -p "Press enter to continue"
elif [[ $VERSION == 13.0* || $VERSION == 13.1* || $VERSION == 13.2* || $VERSION == 13.3* ]] && [[ $IDENTIFIER == iPhone12* ]]; then
    echo "SEP is incompatible"
    exit 1
fi

if [[ $IDENTIFIER == iPhone12,1 || $IDENTIFIER == iPhone12,3 || $IDENTIFIER == iPhone12,5 ]]; then
    echo "UWB may or may not work."
    echo "This means: Precise findings for AirTags and such."
    sleep 6
fi

restoredir="restorefiles/$IDENTIFIER/$VERSION"

if [[ ! -f "$restoredir/custom.ipsw" ]]; then
    echo "Restore files does not exist, making new ones"
    if [[ $VERSION == 16.* || $VERSION == 17.* ]]; then
        make_custom_ipsw_a12_ios16
    else
        make_custom_ipsw_a12_ios14
    fi
else
    echo "Restore files already exist"
    read -p "Would you like to make new ones? (y/n): " restorefiles_remake
    if [[ $restorefiles_remake == Y || $restorefiles_remake == y ]]; then
        rm -rf "$restoredir"
        if [[ $VERSION == 16.* || $VERSION == 17.* ]]; then
            make_custom_ipsw_a12_ios16
        else
            make_custom_ipsw_a12_ios14
        fi
    fi
fi
if [[ $IDENTIFIER == iPhone11* || $IDENTIFIER == iPhone12* ]]; then
    dfu_helper_a11
else
    dfu_helper
fi
pwn_device
det_rsep_flag
LD_LIBRARY_PATH="lib" ./bin/primepwn boot/$IDENTIFIER/iBSS.patch 
sleep 6
echo "Checking if device is in Recovery mode"
MODE=$(./bin/irecovery -q 2>/dev/null | grep "^MODE:" | cut -d ':' -f2 | xargs) || true
if [[ $MODE == Recovery ]]; then
    echo "Device has been detected in Recovery mode."
else
    echo "Device not detected in Recovery. Exiting"
    exit 1
fi
APNONCE=$(./bin/irecovery -q 2>/dev/null | grep "^NONC:" | cut -d ':' -f2 | xargs) || true
ECID=$(./bin/irecovery -q 2>/dev/null | grep "^ECID:" | cut -d ':' -f2 | xargs) || true
mkdir -p boot
echo "$VERSION" > boot/$ECID.txt
if [[ $IDENTIFIER == iPhone12,8 ]]; then
    sudo LD_LIBRARY_PATH="lib" ./bin/idevicerestore -ey $restoredir/custom.ipsw
    echo "Restore has finished! Read above if there are any errors"
    exit 0
elif [[ $VERSION == 16.* || $VERSION == 17.* ]] && [[ $IDENTIFIER != iPhone12,8 ]]; then
    sudo LD_LIBRARY_PATH="lib" ./bin/idevicerestore -ey $restoredir/custom.ipsw
    echo "Restore has finished! Read above if there are any errors"
    exit 0
fi
echo "Fetching shsh blobs for iOS $LATEST_VERSION"
rm -rf "shsh"
mkdir -p shsh
sudo ./bin/tsschecker -d $IDENTIFIER -s -e $ECID -i $LATEST_VERSION --save-path shsh --apnonce $APNONCE -b
# Find the .shsh2 file in the shsh directory
SHSH_PATH=$(find shsh -type f -name "*.shsh2" | head -n 1)
if [[ -z "$SHSH_PATH" ]]; then
    echo "No SHSH file found in the shsh folder. Aborting"
    exit 1
fi
while true; do
    set +e
    sudo ./futurerestore/futurerestore -t $SHSH_PATH $rsep_flag --latest-sep $updatebb_flag $restoredir/custom.ipsw
    EXIT_CODE=$?
    set -e
    if [[ $EXIT_CODE -eq 139 ]]; then
        echo "futurerestore segfaulted (exit 139), retrying..."
        sleep 2
    else
        break
    fi
done
if [[ $EXIT_CODE -eq 0 ]]; then
    echo "Restore has completed! Read above if there are any errors"
    exit 0
else
    echo "futurerestore failed with exit code $EXIT_CODE"
    exit 1
fi

}

prepare_seprmvr64_ipsw_legacy_untethered(){

# this kind is not with seprmvr64 kernel patch, this is primarily userspace patches
if [[ $IDENTIFIER == iPhone6* ]] && [[ $VERSION == 8.0* || $VERSION == 8.1* || $VERSION == 8.2* ]]; then
    echo ""
else
    echo "Unsupported"
    exit 1
fi
ipsw_custom="custom_untethered.ipsw"
if [[ $VERSION == 7.* ]]; then
    IBSS_2="$IBSS7"
    IBEC_2="$IBEC7"
else
    IBSS_2="$IBSS10"
    IBEC_2="$IBEC10"
fi
if [[ $VERSION == 9.* ]]; then
    ibootpatcher="kairos"
else
    ibootpatcher="ipatcher"
fi
if [[ $VERSION == 7.* ]]; then
    grow_to="2500000000"
elif [[ $VERSION == 8.* ]]; then
    grow_to="3200000000"
fi
mkdir -p noseprestore/$IDENTIFIER/$VERSION
IBSS_KEY=$(grep "ibss-$VERSION:" "$KEY_FILE" | cut -d':' -f2 | xargs)
IBEC_KEY=$(grep "ibec-$VERSION:" "$KEY_FILE" | cut -d':' -f2 | xargs)
RDSK_KEY=$(grep "rdsk-$VERSION:" "$KEY_FILE" | cut -d':' -f2 | xargs)
ROOT_KEY=$(grep "fstm-$VERSION:" "$KEY_FILE" | cut -d':' -f2 | xargs)
unzip "$IPSW_PATH" -d tmp1
mkdir -p work
sudo plutil -replace BuildIdentities.0.Manifest.RestoreDeviceTree.Info.Path -string "Firmware/all_flash/DeviceTree.im4p" tmp1/BuildManifest.plist
# ramdisk handling
rootfs_dmg=$(find_dmg tmp1 largest)
# ramdisk and restore hax First.
if [[ $IDENTIFIER == iPhone7,2 ]]; then
    ipsw_url="http://appldnld.apple.com/ios10.2.1/031-96803-20170112-6151BFBE-D81D-11E6-8553-F701D55B5B9D/iPhone_4.7_10.2.1_14D27_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone7,1 ]]; then
    ipsw_url="http://appldnld.apple.com/ios10.2.1/031-96800-20170112-6151CD56-D81D-11E6-A447-F501D55B5B9D/iPhone_5.5_10.2.1_14D27_Restore.ipsw"
elif [[ $IDENTIFIER == iPad5,2 ]]; then
    ipsw_url="http://appldnld.apple.com/ios10.2.1/031-96827-20170112-6158A946-D81D-11E6-AE88-FD01D55B5B9D/iPad_64bit_TouchID_10.2.1_14D27_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone6* ]]; then
    ipsw_url="http://appldnld.apple.com/ios10.0/031-76074-20160907-17028284-71FE-11E6-938C-0CB934D2D062/iPhone_4.0_64bit_10.0.1_14A403_Restore.ipsw"
fi
smallest_dmg="058-50463-070.dmg"
mkdir -p work
( cd work && sudo ../bin/pzb -g $smallest_dmg $ipsw_url )
( cd work && sudo ../bin/pzb -g Firmware/all_flash/$ALLFLASH/$DEVICETREE $ipsw_url )
( cd work && sudo ../bin/pzb -g $KERNEL10 $ipsw_url )
cp -v work/$DEVICETREE tmp1/Firmware/all_flash/DeviceTree.im4p
./bin/img4 -i work/$smallest_dmg -o work/ramdisk.raw
./bin/hfsplus work/ramdisk.raw grow 60000000
#./bin/hfsplus work/ramdisk.raw extract usr/sbin/asr work/asr
./bin/asr64_patcher hax/asr work/asr_patched
if [[ $VERSION == 8.* || $VERSION == 9.* ]]; then
    ./bin/ldid -e hax/asr > work/ents.plist
    ./bin/ldid -Swork/ents.plist work/asr_patched
fi
./bin/hfsplus work/ramdisk.raw rm usr/sbin/asr
./bin/hfsplus work/ramdisk.raw add work/asr_patched usr/sbin/asr
./bin/hfsplus work/ramdisk.raw chmod 100755 usr/sbin/asr
# restored_external patch
./bin/hfsplus work/ramdisk.raw extract usr/local/bin/restored_external work/restored_external
./bin/restoredpatcher work/restored_external work/restored_patch -kb
./bin/ldid -e work/restored_external > work/ents.plist
./bin/ldid -Swork/ents.plist work/restored_patch
./bin/hfsplus work/ramdisk.raw rm usr/local/bin/restored_external
./bin/hfsplus work/ramdisk.raw add work/restored_patch usr/local/bin/restored_external
./bin/hfsplus work/ramdisk.raw chmod 100755 usr/local/bin/restored_external
./bin/img4 -i work/ramdisk.raw -o $restoredir/ramdisk.im4p -A -T rdsk
./bin/img4 -i work/$KERNEL10 -o work/kernel.raw
./bin/KPlooshFinder work/kernel.raw work/kernel.patch
./bin/kerneldiff work/kernel.raw work/kernel.patch work/kernel.diff
./bin/img4 -i work/$KERNEL10 -o $restoredir/kernel.im4p -T rkrn -P work/kernel.diff -J || true
#
./bin/dmg extract $rootfs_dmg work/rootfs.raw -k $ROOT_KEY
rm -rf $rootfs_dmg
# dyld patches
if [[ $VERSION == 7.* || $VERSION == 8.* ]]; then
    ./bin/hfsplus work/rootfs.raw grow $grow_to
fi
if [[ $VERSION == 7.* || $VERSION == 8.* ]]; then
    if [[ $VERSION == 7.* ]]; then
        dsc_patch_version="-7"
    else
        dsc_patch_version="-8"
    fi
    ./bin/hfsplus work/rootfs.raw extract System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64 dyld.raw
    ./bin/dsc64patcher dyld.raw dyld.patch "$dsc_patch_version"
    if [[ $VERSION == 8.* ]]; then
        # additional patches is time.
        rm -rf dyld.raw && mv -v dyld.patch dyld.raw
        ./bin/dyld_haxx dyld.raw dyld.patch # patch codesigning
        rm -rf dyld.raw && mv -v dyld.patch dyld.raw
        ./bin/coredatadscpatcher dyld.raw dyld.patch # patch CoreData.framework, should fix keyboard freezes
    fi
    ./bin/hfsplus work/rootfs.raw rm System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64
    ./bin/hfsplus work/rootfs.raw add dyld.patch System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64
    rm -rf dyld.*
    ./bin/hfsplus work/rootfs.raw chmod 755 System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64
    ./bin/hfsplus work/rootfs.raw chown 0:0 System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64
fi
if [[ $VERSION == 8.* ]]; then
    # root filesystem patches + untethered jailbreak. containermanagerd patch is especially relevant, as it actually makes it so that iOS will boot even with incompatible SEP without seprmvr64 kernel patches.
    # Proof of concept. This is not a sane method at all, it is mostly a hack with several issues.
    echo "Removing keybagd"
    ./bin/hfsplus work/rootfs.raw rm usr/libexec/keybagd 
    ./bin/hfsplus work/rootfs.raw rm System/Library/LaunchDaemons/com.apple.mobile.keybagd.plist
    echo "Patching containermanagerd"
    ./bin/hfsplus work/rootfs.raw extract System/Library/PrivateFrameworks/MobileContainerManager.framework/Support/containermanagerd work/containermanagerd
    ./bin/containermanagerdpatcher work/containermanagerd work/containermanagerd.patch
    ./bin/hfsplus work/rootfs.raw rm System/Library/PrivateFrameworks/MobileContainerManager.framework/Support/containermanagerd
    ./bin/hfsplus work/rootfs.raw add work/containermanagerd.patch System/Library/PrivateFrameworks/MobileContainerManager.framework/Support/containermanagerd
    ./bin/hfsplus work/rootfs.raw chmod 755 System/Library/PrivateFrameworks/MobileContainerManager.framework/Support/containermanagerd
    echo "Patching installd"
    ./bin/hfsplus work/rootfs.raw extract usr/libexec/installd work/installd
    ./bin/installdpatcher work/installd work/installd.patch
    ./bin/ldid -e work/installd > work/ents.plist
    ./bin/ldid -Swork/ents.plist work/installd.patch
    ./bin/hfsplus work/rootfs.raw rm usr/libexec/installd
    ./bin/hfsplus work/rootfs.raw add work/installd.patch usr/libexec/installd
    ./bin/hfsplus work/rootfs.raw chmod 755 usr/libexec/installd
    echo "Removing DataClassMigrators"
    ./bin/hfsplus work/rootfs.raw rmall System/Library/DataClassMigrators
    echo "Removing coreduetd"
    ./bin/hfsplus work/rootfs.raw rm usr/libexec/coreduetd
    ./bin/hfsplus work/rootfs.raw rm System/Library/LaunchDaemons/com.apple.coreduetd.plist
    echo "Adding jailbreak stuff"
    curl -L -o work/freeze.tar.gz https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/resources/jailbreak/freeze.tar.gz
    curl -L -o work/wtfis.ipa https://github.com/TheRealClarity/wtfis/releases/download/1.0-b2/wtfis-1.0-b2.ipa
    unzip work/wtfis.ipa -d work/wtfis
    mv -v work/wtfis/Payload/wtfis.app/untether.tar work/untether.tar
    gzip -d work/freeze.tar.gz
    ./bin/hfsplus work/rootfs.raw untar work/freeze.tar
    ./bin/hfsplus work/rootfs.raw untar work/untether.tar
    touch .cydia_no_stash
    ./bin/hfsplus work/rootfs.raw add .cydia_no_stash .cydia_no_stash
    rm -rf .cydia_no_stash
    ./bin/hfsplus work/rootfs.raw mv wtfis/loadruncmd usr/lib/loadruncmd
    ./bin/hfsplus work/rootfs.raw mv usr/libexec/CrashHousekeeping usr/libexec/CrashHousekeeping_o
    ./bin/hfsplus work/rootfs.raw mv wtfis/untether usr/libexec/CrashHousekeeping
    # move some daemons
    mv -v work/rootfs.raw work/rootfs.dmg
    hdiutil attach work/rootfs.dmg -mountpoint rootfs
    mv -v rootfs/System/Library/LaunchDaemons/* rootfs/Library/LaunchDaemons
    mv -v rootfs/Library/LaunchDaemons/bootps.plist rootfs/System/Library/LaunchDaemons
    mv -v rootfs/Library/LaunchDaemons/com.apple.CrashHousekeeping.plist rootfs/System/Library/LaunchDaemons
    mv -v rootfs/Library/LaunchDaemons/com.apple.MobileFileIntegrity.plist rootfs/System/Library/LaunchDaemons
    mv -v rootfs/Library/LaunchDaemons/com.apple.jetsamproperties.*.plist rootfs/System/Library/LaunchDaemons
    mv -v rootfs/Library/LaunchDaemons/com.apple.mDNSResponder.plist rootfs/System/Library/LaunchDaemons/com.apple.mDNSResponder.plist_
    mv -v rootfs/Library/LaunchDaemons/com.apple.mobile.softwareupdated.plist rootfs/System/Library/LaunchDaemons/com.apple.mobile.softwareupdated.plist_
    mv -v rootfs/Library/LaunchDaemons/com.apple.softwareupdateservicesd.plist rootfs/System/Library/LaunchDaemons/com.apple.softwareupdateservicesd.plist_
    hdiutil detach rootfs
    mv -v work/rootfs.dmg work/rootfs.raw
fi
./bin/dmg build work/rootfs.raw $rootfs_dmg
cd tmp1
zip -0 -r ../$restoredir/$ipsw_custom *
cd ..
rm -rf "tmp1"
rm -rf "work"

}

det_sep_bridge(){

if [[ ( $VERSION == 7.0 && ( $IDENTIFIER == iPhone6,1 || $IDENTIFIER == iPhone6,2 ) ) ||
   ( $VERSION == 7.0.6 && ( $IDENTIFIER == iPhone6,1 || $IDENTIFIER == iPhone6,2 || $IDENTIFIER == iPad4,1 || $IDENTIFIER == iPad4,2 || $IDENTIFIER == iPad4,4 || $IDENTIFIER == iPad4,5 ) ) ]]; then
    sep_bridge_use=1
else
    sep_bridge_use=0
fi

}

prepare_seprmvr64_ipsw_legacy(){

if [[ $VERSION == 7.* ]]; then
    IBSS_2="$IBSS7"
    IBEC_2="$IBEC7"
else
    IBSS_2="$IBSS10"
    IBEC_2="$IBEC10"
fi
if [[ $VERSION == 9.* ]]; then
    ibootpatcher="kairos"
else
    ibootpatcher="ipatcher"
fi
if [[ $VERSION == 7.* ]]; then
    grow_to="2500000000"
elif [[ $VERSION == 8.* ]]; then
    grow_to="3200000000"
fi

if [[ $IDENTIFIER == iPad5* || $IDENTIFIER == iPhone7* || $IDENTIFIER == iPod7* || $VERSION == 7.0* ]]; then
    actrec_restore=1
else
    actrec_restore=0
fi

if [[ "$ECID" == 0x* || "$ECID" == 0X* ]]; then
    ECID_CLEAN="${ECID#0x}"
    ECID_CLEAN="${ECID_CLEAN#0X}"
    ECID_DEC=$(printf '%d' "0x$ECID_CLEAN")
else
    ECID_CLEAN="$ECID"
    ECID_DEC="$ECID"
fi

det_sep_bridge

mkdir -p noseprestore/$IDENTIFIER/$VERSION
IBSS_KEY=$(grep "ibss-$VERSION:" "$KEY_FILE" | cut -d':' -f2 | xargs)
IBEC_KEY=$(grep "ibec-$VERSION:" "$KEY_FILE" | cut -d':' -f2 | xargs)
DTRE_KEY=$(grep "dtre-$VERSION:" "$KEY_FILE" | cut -d':' -f2 | xargs)
RDSK_KEY=$(grep "rdsk-$VERSION:" "$KEY_FILE" | cut -d':' -f2 | xargs)
KRNL_KEY=$(grep "krnl-$VERSION:" "$KEY_FILE" | cut -d':' -f2 | xargs)
ROOT_KEY=$(grep "fstm-$VERSION:" "$KEY_FILE" | cut -d':' -f2 | xargs)
unzip "$IPSW_PATH" -d tmp1
unzip "$IPSW_PATH_LATEST" -d tmp2
# ramdisk handling
smallestlatest_dmg=$(find_dmg tmp2 smallest)
rootfs_dmg=$(find_dmg tmp1 largest)
rootfslatest_dmg=$(find_dmg tmp2 largest)
if [[ $VERSION == 7.0* ]]; then
    smallest_dmg=$(find_dmg tmp1 largest 10370000)
else
    smallest_dmg=$(find_dmg tmp1 smallest)
fi
if [[ $IDENTIFIER == iPhone7* || $IDENTIFIER == iPad5,2 ]]; then
    a8_baseband_device
else
    other_device
fi
rm -rf $rootfslatest_dmg
./bin/dmg extract $rootfs_dmg tmp1/rootfs.raw -k $ROOT_KEY
if [[ $VERSION == 7.* || $VERSION == 8.* ]]; then
    ./bin/hfsplus tmp1/rootfs.raw grow $grow_to
fi
# dyld patches
if [[ $VERSION == 7.* || $VERSION == 8.* ]]; then
    ./bin/hfsplus tmp1/rootfs.raw grow $grow_to
fi
if [[ $VERSION == 7.* || $VERSION == 8.* ]] && [[ $sep_bridge_use == 0 ]]; then
    if [[ $VERSION == 7.* ]]; then
        dsc_patch_version="-7"
    else
        dsc_patch_version="-8"
    fi
    ./bin/hfsplus tmp1/rootfs.raw extract System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64 dyld.raw
    ./bin/dsc64patcher dyld.raw dyld.patch "$dsc_patch_version"
    if [[ $VERSION == 8.* ]] && [[ $JAILBREAK == 1 ]]; then
        # additional patches is time.
        rm -rf dyld.raw && mv -v dyld.patch dyld.raw
        ./bin/dyld_haxx dyld.raw dyld.patch # patch codesigning
    fi
    ./bin/hfsplus tmp1/rootfs.raw rm System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64
    ./bin/hfsplus tmp1/rootfs.raw add dyld.patch System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64
    rm -rf dyld.*
    ./bin/hfsplus tmp1/rootfs.raw chmod 755 System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64
    ./bin/hfsplus tmp1/rootfs.raw chown 0:0 System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64
fi
if [[ $VERSION == 9.* ]]; then
    echo "Skipping removal of powerd"
else
    # Try and work around deep sleep issues without jailbreak
    echo "Removing powerd"
    ./bin/hfsplus tmp1/rootfs.raw rm System/Library/CoreServices/powerd.bundle/powerd
    ./bin/hfsplus tmp1/rootfs.raw rm System/Library/LaunchDaemons/com.apple.powerd.plist
    if [[ $VERSION == 7.0* ]] && [[ $IDENTIFIER == iPhone6* ]] && [[ $sep_bridge_use == 0 ]]; then
        # fixes
        ./bin/hfsplus tmp1/rootfs.raw rm usr/libexec/biometrickitd
        ./bin/hfsplus tmp1/rootfs.raw rm System/Library/LaunchDaemons/com.apple.biometrickitd.plist
    fi
fi
if [[ $actrec_restore == 1 ]]; then
    actsave_dir="activation_records/$ECID_DEC"
    if [[ $VERSION == 8.3* || $VERSION == 8.4* || $VERSION == 9.* ]]; then
        make_actdir="./bin/hfsplus "tmp1/rootfs.raw" mkdir private/var/mobile/Library/mad/activation_records"
        placetodir="./bin/hfsplus "tmp1/rootfs.raw" add $actsave_dir/activation_record.plist private/var/mobile/Library/mad/activation_records/activation_record.plist"
        chmodfile="./bin/hfsplus "tmp1/rootfs.raw" chmod 666 private/var/mobile/Library/mad/activation_records/activation_record.plist"
    else
        make_actdir="./bin/hfsplus "tmp1/rootfs.raw" mkdir private/var/root/Library/Lockdown/activation_records"
        placetodir="./bin/hfsplus "tmp1/rootfs.raw" add $actsave_dir/activation_record.plist private/var/root/Library/Lockdown/activation_records/activation_record.plist"
        chmodfile="./bin/hfsplus "tmp1/rootfs.raw" chmod 666 private/var/root/Library/Lockdown/activation_records/activation_record.plist"
    fi
    echo "Making dirs..."
    $make_actdir
    ./bin/hfsplus "tmp1/rootfs.raw" mkdir private/var/mobile/Library/FairPlay/iTunes_Control/iTunes
    ./bin/hfsplus "tmp1/rootfs.raw" mkdir private/var/wireless
    ./bin/hfsplus "tmp1/rootfs.raw" mkdir private/var/wireless/Library
    ./bin/hfsplus "tmp1/rootfs.raw" mkdir private/var/wireless/Library/Preferences
    echo "Injecting activation files into rootfs..."
    $placetodir
    ./bin/hfsplus "tmp1/rootfs.raw" add $actsave_dir/IC-Info.sisv private/var/mobile/Library/FairPlay/iTunes_Control/iTunes/IC-Info.sisv
    sudo ./bin/hfsplus "tmp1/rootfs.raw" add $actsave_dir/com.apple.commcenter.device_specific_nobackup.plist private/var/wireless/Library/Preferences/com.apple.commcenter.device_specific_nobackup.plist
    echo "Setting permissions..."
    $chmodfile
    ./bin/hfsplus "tmp1/rootfs.raw" chmod 664 private/var/mobile/Library/FairPlay/iTunes_Control/iTunes/IC-Info.sisv
    ./bin/hfsplus "tmp1/rootfs.raw" chmod 600 private/var/wireless/Library/Preferences/com.apple.commcenter.device_specific_nobackup.plist

fi
if [[ $JAILBREAK == 1 ]] && [[ $VERSION == 7.* ]]; then
    if [[ $VERSION == 7.1* ]]; then
        untether="https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/resources/jailbreak/panguaxe.tar"
    elif [[ $VERSION == 7.0.* ]]; then
        untether="https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/resources/jailbreak/evasi0n7-untether.tar"
    elif [[ $VERSION == 7.0 ]]; then
        untether="https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/resources/jailbreak/evasi0n7-untether-70.tar"
    fi
    curl -L -o tmp1/freeze.tar.gz https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/resources/jailbreak/freeze.tar.gz
    curl -L -o tmp1/untether.tar $untether
    gzip -d tmp1/freeze.tar.gz
    ./bin/hfsplus tmp1/rootfs.raw untar tmp1/freeze.tar
    ./bin/hfsplus tmp1/rootfs.raw untar tmp1/untether.tar
    # stop stashing
    touch .cydia_no_stash
    ./bin/hfsplus tmp1/rootfs.raw add .cydia_no_stash .cydia_no_stash
    rm -rf .cydia_no_stash
elif [[ $VERSION == 8.* ]] && [[ $JAILBREAK == 1 ]]; then
    echo "Adding jailbreak stuff"
    curl -L -o tmp1/freeze.tar.gz https://github.com/LukeZGD/Legacy-iOS-Kit/raw/refs/heads/main/resources/jailbreak/freeze.tar.gz
    curl -L -o tmp1/wtfis.ipa https://github.com/TheRealClarity/wtfis/releases/download/1.0-b2/wtfis-1.0-b2.ipa
    unzip tmp1/wtfis.ipa -d tmp1/wtfis
    mv -v tmp1/wtfis/Payload/wtfis.app/untether.tar tmp1/untether.tar
    gzip -d tmp1/freeze.tar.gz
    ./bin/hfsplus tmp1/rootfs.raw untar tmp1/freeze.tar
    ./bin/hfsplus tmp1/rootfs.raw untar tmp1/untether.tar
    touch .cydia_no_stash
    ./bin/hfsplus tmp1/rootfs.raw add .cydia_no_stash .cydia_no_stash
    rm -rf .cydia_no_stash
    ./bin/hfsplus tmp1/rootfs.raw mv wtfis/loadruncmd usr/lib/loadruncmd
    ./bin/hfsplus tmp1/rootfs.raw mv usr/libexec/CrashHousekeeping usr/libexec/CrashHousekeeping_o
    ./bin/hfsplus tmp1/rootfs.raw mv wtfis/untether usr/libexec/CrashHousekeeping
    # move some daemons
    mv -v tmp1/rootfs.raw tmp1/rootfs.dmg
    hdiutil attach tmp1/rootfs.dmg -mountpoint rootfs
    mv -v rootfs/System/Library/LaunchDaemons/* rootfs/Library/LaunchDaemons
    mv -v rootfs/Library/LaunchDaemons/bootps.plist rootfs/System/Library/LaunchDaemons
    mv -v rootfs/Library/LaunchDaemons/com.apple.CrashHousekeeping.plist rootfs/System/Library/LaunchDaemons
    mv -v rootfs/Library/LaunchDaemons/com.apple.MobileFileIntegrity.plist rootfs/System/Library/LaunchDaemons
    mv -v rootfs/Library/LaunchDaemons/com.apple.jetsamproperties.*.plist rootfs/System/Library/LaunchDaemons
    mv -v rootfs/Library/LaunchDaemons/com.apple.mDNSResponder.plist rootfs/System/Library/LaunchDaemons/com.apple.mDNSResponder.plist_
    mv -v rootfs/Library/LaunchDaemons/com.apple.mobile.softwareupdated.plist rootfs/System/Library/LaunchDaemons/com.apple.mobile.softwareupdated.plist_
    mv -v rootfs/Library/LaunchDaemons/com.apple.softwareupdateservicesd.plist rootfs/System/Library/LaunchDaemons/com.apple.softwareupdateservicesd.plist_
    hdiutil detach rootfs
    mv -v tmp1/rootfs.dmg tmp1/rootfs.raw
fi
./bin/dmg build tmp1/rootfs.raw $rootfslatest_dmg
cd tmp2
zip -0 -r ../$restoredir/$ipsw_custom *
cd ..
rm -rf "tmp1"
rm -rf "tmp2"

}

# irecovery cannot finish an upload whose size is a multiple of 512 (iBoot then reports
# "filesize variable invalid"). The iPad Air DeviceTree is exactly 93184 bytes, so lengthen
# the IM4P description by one byte in that case.
patch_img4_upload_size(){

if [[ $(( $(stat -f %z "$1" 2>/dev/null || stat -c %s "$1") % 512 )) == 0 ]]; then
    perl -0777 -pi -e 'my $j=index($_,"\x16\x07Unknown"); if ($j>=0) { my $p=index($_,"IMG4")+4; my $o=unpack("N","\0".substr($_,2,3)); my $l=unpack("N","\0".substr($_,$p+2,3)); substr($_,2,3)=substr(pack("N",$o+1),1,3); substr($_,$p+2,3)=substr(pack("N",$l+1),1,3); substr($_,$j,9)="\x16\x08Unknown1"; }' "$1"
fi

}

# The iPad mini 2 / Air DeviceTree reserves 2 MB for the SEP, which is too small for the
# 12.5.8 SEP firmware (iPhone 5s reserves 6 MB). Without this the SEP never boots.
patch_dt_sep_size(){

if [[ $sep_bridge_use == 1 && $IDENTIFIER == iPad4* ]]; then
    perl -0777 -pi -e 's/(sep-size\0{24}\x04\0\0\0)\x00\x00\x20\x00/$1\x00\x00\x60\x00/' "$1"
fi

}

prepare_boot_files_seprmvr64(){

det_sep_bridge

if [[ $VERSION == 7.* ]]; then
    IBSS_2="$IBSS7"
    IBEC_2="$IBEC7"
else
    IBSS_2="$IBSS10"
    IBEC_2="$IBEC10"
fi
if [[ $VERSION == 9.* ]]; then
    ibootpatcher="kairos"
else
    ibootpatcher="ipatcher"
fi
IBSS_KEY=$(grep "ibss-$VERSION:" "$KEY_FILE" | cut -d':' -f2 | xargs)
IBEC_KEY=$(grep "ibec-$VERSION:" "$KEY_FILE" | cut -d':' -f2 | xargs)
DTRE_KEY=$(grep "dtre-$VERSION:" "$KEY_FILE" | cut -d':' -f2 | xargs)
KRNL_KEY=$(grep "krnl-$VERSION:" "$KEY_FILE" | cut -d':' -f2 | xargs)
bootdir="boot/$IDENTIFIER/$VERSION"
mkdir -p boot/$IDENTIFIER/$VERSION
rm -rf "work"
unzip -j "$IPSW_PATH" "Firmware/dfu/$IBSS_2" -d work
unzip -j "$IPSW_PATH" "Firmware/dfu/$IBEC_2" -d work
unzip -j "$IPSW_PATH" "Firmware/all_flash/$ALLFLASH/$DEVICETREE" -d work
unzip -j "$IPSW_PATH" "$KERNEL10" -d work
./bin/img4 -i work/$IBSS_2 -o work/iBSS.raw -k $IBSS_KEY
./bin/img4 -i work/$IBEC_2 -o work/iBEC.raw -k $IBEC_KEY
./bin/img4 -i work/$DEVICETREE -o work/DeviceTree.im4p -k $DTRE_KEY -D
if [[ $sep_bridge_use == 1 && $IDENTIFIER == iPad4* ]]; then
    ./bin/img4 -i work/$DEVICETREE -o work/DeviceTree.raw -k $DTRE_KEY
    patch_dt_sep_size work/DeviceTree.raw
    ./bin/img4 -i work/DeviceTree.raw -o work/DeviceTree.im4p -A -T rdtr
fi
./bin/img4 -i work/$KERNEL10 -o work/kernel.raw -k $KRNL_KEY
./bin/img4 -i work/$KERNEL10 -o work/kernel.im4p -k $KRNL_KEY -D
./bin/$ibootpatcher work/iBSS.raw work/iBSS.patch
./bin/$ibootpatcher work/iBEC.raw work/iBEC.patch -b "-v"
./bin/img4 -i work/iBSS.patch -o $bootdir/iBSS.img4 -A -T ibss -M $im4m
./bin/img4 -i work/iBEC.patch -o $bootdir/iBEC.img4 -A -T ibec -M $im4m
./bin/img4 -i work/DeviceTree.im4p -o $bootdir/DeviceTree.img4 -T rdtr -M $im4m
patch_img4_upload_size $bootdir/DeviceTree.img4
if [[ $sep_bridge_use == 1 ]]; then
    ./bin/sepbridge patch kernel work/kernel.raw work/kernel.patch
elif [[ $VERSION == 7.* ]]; then
    ./bin/Kernel64Patcher2 work/kernel.raw work/kernel.patch -u 7 -m 7 -e 7 -f 7 -k
elif [[ $VERSION == 8.* ]]; then
    ./bin/Kernel64Patcher2 work/kernel.raw work/kernel.patch -u 8 -e 8 -f 8 -m 8 -g
else
    ./bin/Kernel64Patcher2 work/kernel.raw work/kernel.patch -u 9 -f 9 -k -v
fi
if [[ $sep_bridge_use == 1 ]]; then
    ./bin/kerneldiff2 work/kernel.raw work/kernel.patch work/kernel.diff
else
    ./bin/kerneldiff work/kernel.raw work/kernel.patch work/kernel.diff
fi
if [[ $VERSION == 7.0.6 && $sep_bridge_use == 1 ]]; then
    ./bin/img4 -i work/kernel.im4p -o $bootdir/Kernelcache.img4 -T rkrn -P work/kernel.diff -M $im4m || exit 1
else
    ./bin/img4 -i work/kernel.im4p -o $bootdir/Kernelcache.img4 -T rkrn -P work/kernel.diff -J -M $im4m || true
fi
rm -rf "work"
echo "Boot files have been created successfully! You may now boot, assuming the restore has succeeded."

}

do_regular_restore_seprmvr64(){

rm -rf "shsh"
mkdir -p shsh
sudo ./bin/tsschecker -d $IDENTIFIER -s -e $ECID -i $LATEST_VERSION --save-path shsh -b
# Find the .shsh2 file in the shsh directory
SHSH_PATH=$(find shsh -type f -name "*.shsh2" | head -n 1)
if [[ -z "$SHSH_PATH" ]]; then
    echo "No SHSH file found in the shsh folder. Aborting"
    exit 1
fi
./bin/img4tool -s "$SHSH_PATH" -e -m "$IDENTIFIER-im4m"
im4m="$IDENTIFIER-im4m"
IBSS_KEY=$(grep "ibss-10.3:" "$KEY_FILE" | cut -d':' -f2 | xargs)
IBEC_KEY=$(grep "ibec-10.3:" "$KEY_FILE" | cut -d':' -f2 | xargs)
if [[ $IDENTIFIER == iPhone7,2 ]]; then
    ipsw_url="http://appldnld.apple.com/ios10.3/091-02962-20170327-7584E8B4-0D86-11E7-B580-8CCE122AC769/iPhone_4.7_10.3_14E277_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone7,1 ]]; then
    ipsw_url="http://appldnld.apple.com/ios10.3/091-02950-20170327-75843ACC-0D86-11E7-ACCC-80CE122AC769/iPhone_5.5_10.3_14E277_Restore.ipsw"
elif [[ $IDENTIFIER == iPad5* ]]; then
    ipsw_url="http://appldnld.apple.com/ios10.3/091-02967-20170327-758827FE-0D86-11E7-9B30-90CE122AC769/iPad_64bit_TouchID_10.3_14E277_Restore.ipsw"
elif [[ $IDENTIFIER == iPad4* ]]; then
    ipsw_url="http://appldnld.apple.com/ios10.3/091-02965-20170327-758BACE4-0D86-11E7-9129-8ECE122AC769/iPad_64bit_10.3_14E277_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone6* ]]; then
    ipsw_url="http://appldnld.apple.com/ios10.3/091-02949-20170327-7584B286-0D86-11E7-A4FA-7ECE122AC769/iPhone_4.0_64bit_10.3_14E277_Restore.ipsw"
fi
mkdir -p work
( cd work && sudo ../bin/pzb -g Firmware/dfu/$IBSS $ipsw_url )
( cd work && sudo ../bin/pzb -g Firmware/dfu/$IBEC $ipsw_url )
./bin/img4 -i work/$IBSS -o work/iBSS.dec -k $IBSS_KEY
./bin/img4 -i work/$IBEC -o work/iBEC.dec -k $IBEC_KEY
./bin/iBoot64Patcher work/iBSS.dec work/iBSS.patch
./bin/iBoot64Patcher work/iBEC.dec work/iBEC.patch
./bin/img4 -i work/iBSS.patch -o work/iBSS.img4 -A -T ibss -M $im4m
./bin/img4 -i work/iBEC.patch -o work/iBEC.img4 -A -T ibec -M $im4m
dfu_helper
pwn_device
sleep 5
ECID=$(./bin/irecovery -q 2>/dev/null | grep "^ECID:" | cut -d ':' -f2 | xargs) || true
mkdir -p boot
echo "$VERSION" > boot/$ECID.txt
./bin/irecovery -f work/iBSS.img4
sleep 5
./bin/irecovery -f work/iBEC.img4
sleep 5
echo "Checking if device is in Recovery mode"
MODE=$(./bin/irecovery -q 2>/dev/null | grep "^MODE:" | cut -d ':' -f2 | xargs) || true
if [[ $MODE == Recovery ]]; then
    echo "Device has been detected in Recovery mode."
else
    echo "Device not detected in Recovery. Exiting"
    exit 1
fi
sleep 5
ECID=$(./bin/irecovery -q 2>/dev/null | grep "^ECID:" | cut -d ':' -f2 | xargs) || true
mkdir -p boot
echo "$VERSION" > boot/$ECID.txt
sudo LD_LIBRARY_PATH="lib" ./bin/idevicerestore -ey $restoredir/$ipsw_custom

}

a8_baseband_device(){

smallest_dmg="058-67088-028.dmg"
#
IBSS_KEY2=$(grep "ibss-10.2.1:" "$KEY_FILE" | cut -d':' -f2 | xargs)
IBEC_KEY2=$(grep "ibec-10.2.1:" "$KEY_FILE" | cut -d':' -f2 | xargs)
if [[ $IDENTIFIER == iPhone7,2 ]]; then
    ipsw_url="http://appldnld.apple.com/ios10.2.1/031-96803-20170112-6151BFBE-D81D-11E6-8553-F701D55B5B9D/iPhone_4.7_10.2.1_14D27_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone7,1 ]]; then
    ipsw_url="http://appldnld.apple.com/ios10.2.1/031-96800-20170112-6151CD56-D81D-11E6-A447-F501D55B5B9D/iPhone_5.5_10.2.1_14D27_Restore.ipsw"
elif [[ $IDENTIFIER == iPad5,2 ]]; then
    ipsw_url="http://appldnld.apple.com/ios10.2.1/031-96827-20170112-6158A946-D81D-11E6-AE88-FD01D55B5B9D/iPad_64bit_TouchID_10.2.1_14D27_Restore.ipsw"
fi
if [[ $IDENTIFIER == iPad5,2 || $IDENTIFIER == iPhone7* ]]; then
    mkdir -p work
    ( cd work && sudo ../bin/pzb -g Firmware/dfu/$IBSS10 $ipsw_url )
    ( cd work && sudo ../bin/pzb -g Firmware/dfu/$IBEC10 $ipsw_url )
    ( cd work && sudo ../bin/pzb -g $smallest_dmg $ipsw_url )
    ( cd work && sudo ../bin/pzb -g Firmware/all_flash/$ALLFLASH/$DEVICETREE $ipsw_url )
    ( cd work && sudo ../bin/pzb -g $KERNEL10 $ipsw_url )
fi
./bin/img4 -i work/$IBSS10 -o tmp1/iBSS.raw -k $IBSS_KEY2
./bin/img4 -i work/$IBEC10  -o tmp1/iBEC.raw -k $IBEC_KEY2
./bin/kairos tmp1/iBSS.raw tmp1/iBSS.patch
./bin/kairos tmp1/iBEC.raw tmp1/iBEC.patch -b "rd=md0 debug=0x2014e -v wdt=-1 nand-enable-reformat=1 -restore amfi=0xff cs_enforcement_disable=1"
./bin/img4 -i tmp1/iBSS.patch -o tmp2/Firmware/dfu/$IBSS -A -T ibss
./bin/img4 -i tmp1/iBEC.patch -o tmp2/Firmware/dfu/$IBEC -A -T ibec
./bin/img4 -i work/$DEVICETREE -o tmp1/DeviceTree.raw 
perl -pi -e 's/content-protect/content-protecV/g' tmp1/DeviceTree.raw
./bin/img4 -i tmp1/DeviceTree.raw -o tmp2/Firmware/all_flash/$DEVICETREE -A -T rdtr
./bin/img4 -i work/$smallest_dmg -o tmp1/ramdisk.raw
./bin/hfsplus tmp1/ramdisk.raw grow 60000000
./bin/hfsplus tmp1/ramdisk.raw extract usr/sbin/asr tmp1/asr
./bin/asr64_patcher tmp1/asr tmp1/asr_patched
./bin/ldid -e tmp1/asr > tmp1/ents.plist
./bin/ldid -Stmp1/ents.plist tmp1/asr_patched
./bin/hfsplus tmp1/ramdisk.raw rm usr/sbin/asr
./bin/hfsplus tmp1/ramdisk.raw add tmp1/asr_patched usr/sbin/asr
./bin/hfsplus tmp1/ramdisk.raw chmod 100755 usr/sbin/asr
./bin/img4 -i tmp1/ramdisk.raw -o $smallestlatest_dmg -A -T rdsk
./bin/img4 -i work/$KERNEL10 -o tmp1/kernel.raw
./bin/KPlooshFinder tmp1/kernel.raw tmp1/kernel.patch
./bin/Kernel64Patcher2 tmp1/kernel.patch tmp1/kernel.patch2 -u 11 --skip-sks --skip-amfi --skip-acm
./bin/kerneldiff tmp1/kernel.raw tmp1/kernel.patch2 tmp1/kernel.diff
./bin/img4 -i work/$KERNEL10 -o tmp2/$KERNEL -T rkrn -P tmp1/kernel.diff -J || true
#

}

other_device(){

./bin/img4 -i tmp1/Firmware/dfu/$IBSS_2 -o tmp1/iBSS.raw -k $IBSS_KEY
./bin/img4 -i tmp1/Firmware/dfu/$IBEC_2 -o tmp1/iBEC.raw -k $IBEC_KEY
./bin/$ibootpatcher tmp1/iBSS.raw tmp1/iBSS.patch
./bin/$ibootpatcher tmp1/iBEC.raw tmp1/iBEC.patch -b "rd=md0 debug=0x2014e -v wdt=-1 nand-enable-reformat=1 -restore amfi=0xff cs_enforcement_disable=1"
./bin/img4 -i tmp1/iBSS.patch -o tmp2/Firmware/dfu/$IBSS -A -T ibss
./bin/img4 -i tmp1/iBEC.patch -o tmp2/Firmware/dfu/$IBEC -A -T ibec
./bin/img4 -i tmp1/Firmware/all_flash/$ALLFLASH/$DEVICETREE -o tmp1/DeviceTree.raw -k $DTRE_KEY
patch_dt_sep_size tmp1/DeviceTree.raw
if [[ $sep_bridge_use == 1 ]]; then
    # No thank you.
    echo "Content-protection patch? Not needed!"
else
    perl -pi -e 's/content-protect/content-protecV/g' tmp1/DeviceTree.raw
fi
./bin/img4 -i tmp1/DeviceTree.raw -o tmp2/Firmware/all_flash/$DEVICETREE -A -T rdtr
./bin/img4 -i tmp1/$KERNEL10 -o tmp1/kernel.raw -k $KRNL_KEY
./bin/img4 -i tmp1/$KERNEL10 -o tmp1/kernel.im4p -k $KRNL_KEY -D
if [[ $sep_bridge_use == 1 ]]; then
    ./bin/sepbridge patch restore-kernel tmp1/kernel.raw tmp1/kernel.patch
elif [[ $VERSION == 7.* ]]; then
    ./bin/Kernel64Patcher2 tmp1/kernel.raw tmp1/kernel.patch -u 7 -m 7 -e 7 -f 7 -k
elif [[ $VERSION == 8.* ]]; then
    ./bin/Kernel64Patcher2 tmp1/kernel.raw tmp1/kernel.patch -u 8 -t -p -e 8 -f 8 -a -m 8 -g -s -d
else
    ./bin/Kernel64Patcher2 tmp1/kernel.raw tmp1/kernel.patch -u 9 -f 9 -k -v
fi
if [[ $VERSION == 7.0.6 && $sep_bridge_use == 1 ]]; then
    ./bin/kerneldiff2 tmp1/kernel.raw tmp1/kernel.patch tmp1/kernel.diff || exit 1
    ./bin/img4 -i tmp1/kernel.im4p -o tmp2/$KERNEL -T rkrn -P tmp1/kernel.diff || exit 1
else
    ./bin/kerneldiff tmp1/kernel.raw tmp1/kernel.patch tmp1/kernel.diff
    ./bin/img4 -i tmp1/kernel.im4p -o tmp2/$KERNEL -T rkrn -P tmp1/kernel.diff -J || true
fi
./bin/img4 -i $smallest_dmg -o tmp1/ramdisk.raw -k $RDSK_KEY
./bin/hfsplus tmp1/ramdisk.raw grow 40000000
./bin/hfsplus tmp1/ramdisk.raw extract usr/sbin/asr tmp1/asr
./bin/asr64_patcher tmp1/asr tmp1/asr_patched
if [[ $VERSION == 8.* || $VERSION == 9.* ]]; then
    ./bin/ldid -e tmp1/asr > tmp1/ents.plist
    ./bin/ldid -Stmp1/ents.plist tmp1/asr_patched
fi
./bin/hfsplus tmp1/ramdisk.raw rm usr/sbin/asr
./bin/hfsplus tmp1/ramdisk.raw add tmp1/asr_patched usr/sbin/asr
./bin/hfsplus tmp1/ramdisk.raw chmod 100755 usr/sbin/asr
if [[ $IDENTIFIER == iPhone7* || $IDENTIFIER == iPad5* || $IDENTIFIER == iPod7* ]]; then
    ./bin/hfsplus tmp1/ramdisk.raw extract usr/local/bin/restored_external tmp1/restored_external
    ./bin/restoredpatcher tmp1/restored_external tmp1/restored_patch -b
    ./bin/ldid -e tmp1/restored_external > tmp1/ents.plist
    ./bin/ldid -Stmp1/ents.plist tmp1/restored_patch
    ./bin/hfsplus tmp1/ramdisk.raw rm usr/local/bin/restored_external
    ./bin/hfsplus tmp1/ramdisk.raw add tmp1/restored_patch usr/local/bin/restored_external
    ./bin/hfsplus tmp1/ramdisk.raw chmod 100755 usr/local/bin/restored_external
fi
./bin/img4 -i tmp1/ramdisk.raw -o $smallestlatest_dmg -A -T rdsk

}

do_special_restore_seprmvr64(){

rm -rf "shsh"
mkdir -p shsh
sudo ./bin/tsschecker -d $IDENTIFIER -s -e $ECID -i $LATEST_VERSION --save-path shsh -b
# Find the .shsh2 file in the shsh directory
SHSH_PATH=$(find shsh -type f -name "*.shsh2" | head -n 1)
if [[ -z "$SHSH_PATH" ]]; then
    echo "No SHSH file found in the shsh folder. Aborting"
    exit 1
fi
IBSS_KEY=$(grep "ibss-10.3:" "$KEY_FILE" | cut -d':' -f2 | xargs)
IBEC_KEY=$(grep "ibec-10.3:" "$KEY_FILE" | cut -d':' -f2 | xargs)
if [[ $IDENTIFIER == iPhone7,2 ]]; then
    ipsw_url="http://appldnld.apple.com/ios10.3/091-02962-20170327-7584E8B4-0D86-11E7-B580-8CCE122AC769/iPhone_4.7_10.3_14E277_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone7,1 ]]; then
    ipsw_url="http://appldnld.apple.com/ios10.3/091-02950-20170327-75843ACC-0D86-11E7-ACCC-80CE122AC769/iPhone_5.5_10.3_14E277_Restore.ipsw"
elif [[ $IDENTIFIER == iPad5* ]]; then
    ipsw_url="http://appldnld.apple.com/ios10.3/091-02967-20170327-758827FE-0D86-11E7-9B30-90CE122AC769/iPad_64bit_TouchID_10.3_14E277_Restore.ipsw"
fi
mkdir -p work
( cd work && sudo ../bin/pzb -g Firmware/dfu/$IBSS $ipsw_url )
( cd work && sudo ../bin/pzb -g Firmware/dfu/$IBEC $ipsw_url )
./bin/img4tool -s "$SHSH_PATH" -e -m "$IDENTIFIER-im4m"
im4m="$IDENTIFIER-im4m"
./bin/img4 -i work/$IBSS -o work/iBSS.dec -k $IBSS_KEY
./bin/img4 -i work/$IBEC -o work/iBEC.dec -k $IBEC_KEY
./bin/iBoot64Patcher work/iBSS.dec work/iBSS.patch
./bin/iBoot64Patcher work/iBEC.dec work/iBEC.patch
./bin/img4 -i work/iBSS.patch -o work/iBSS.img4 -A -T ibss -M $im4m
./bin/img4 -i work/iBEC.patch -o work/iBEC.img4 -A -T ibec -M $im4m
dfu_helper
pwn_device
download_tvos_sep
det_rsep_flag
sleep 5
ECID=$(./bin/irecovery -q 2>/dev/null | grep "^ECID:" | cut -d ':' -f2 | xargs) || true
mkdir -p boot
echo "$VERSION" > boot/$ECID.txt
./bin/irecovery -f work/iBSS.img4
sleep 5
./bin/irecovery -f work/iBEC.img4
sleep 5
echo "Checking if device is in Recovery mode"
MODE=$(./bin/irecovery -q 2>/dev/null | grep "^MODE:" | cut -d ':' -f2 | xargs) || true
if [[ $MODE == Recovery ]]; then
    echo "Device has been detected in Recovery mode."
else
    echo "Device not detected in Recovery. Exiting"
    exit 1
fi
APNONCE=$(./bin/irecovery -q 2>/dev/null | grep "^NONC:" | cut -d ':' -f2 | xargs)
rm -rf "shsh"
mkdir -p shsh
sudo ./bin/tsschecker -d $IDENTIFIER -s -e $ECID -i $LATEST_VERSION --save-path shsh --apnonce $APNONCE -b
# Find the .shsh2 file in the shsh directory
SHSH_PATH=$(find shsh -type f -name "*.shsh2" | head -n 1)
if [[ -z "$SHSH_PATH" ]]; then
    echo "No SHSH file found in the shsh folder. Aborting"
    exit 1
fi
while true; do
    set +e
    sudo FUTURERESTORE_I_SOLEMNLY_SWEAR_THAT_I_AM_UP_TO_NO_GOOD=1 \
        ./futurerestore/futurerestore -t $SHSH_PATH \
        --sep $sep_path --sep-manifest $manifest_path \
        --custom-latest $LATEST_VERSION \
        $updatebb_flag $rsep_flag $restoredir/$ipsw_custom
    EXIT_CODE=$?
    set -e
    if [[ $EXIT_CODE -eq 139 ]]; then
        echo "futurerestore segfaulted (exit 139), retrying..."
        sleep 2
    else
        break
    fi
done
if [[ $EXIT_CODE -eq 0 ]]; then
    echo "Restore has completed! Read above if there are any errors"
    sleep 2
    prepare_boot_files_seprmvr64
    exit 0
else
    echo "futurerestore failed with exit code $EXIT_CODE"
    exit 1
fi

}

do_tethered_seprmvr64_restore(){

if [[ $VERSION == 8.* ]]; then
    if [[ $IDENTIFIER != iPhone6,1 && $IDENTIFIER != iPhone6,2 &&
          $IDENTIFIER != iPhone7,1 && $IDENTIFIER != iPhone7,2 &&
          $IDENTIFIER != iPod7,1 && $IDENTIFIER != iPad5,3 ]]; then
        echo "iOS 8 tethered restore is not supported on $IDENTIFIER."
        exit 1
    fi
fi

if [[ $VERSION == 8.3* || $VERSION == 8.4* ]]; then
    echo "iOS 8.3-8.4.1 restores are not supported"
    echo "It may be added in the future though."
    exit 1
fi

if [[ -z "$IPSW_PATH" ]]; then
    echo "No IPSW selected. Aborting."
    exit 1
fi
if [[ ! -f "$IPSW_PATH" ]]; then
    echo "IPSW does not exist: $IPSW_PATH"
    exit 1
fi
if [[ -z "$IPSW_PATH_LATEST" ]]; then
    echo "Latest IPSW is not selected. Aborting."
    exit 1
fi
if [[ ! -f "$IPSW_PATH_LATEST" ]]; then
    echo "Latest IPSW does not exist: $IPSW_PATH_LATEST"
    exit 1
fi

if [[ ( $VERSION == 7.0 && ( $IDENTIFIER == iPhone6,1 || $IDENTIFIER == iPhone6,2 ) ) ||
      ( $VERSION == 7.0.6 && ( $IDENTIFIER == iPhone6,1 || $IDENTIFIER == iPhone6,2 || $IDENTIFIER == iPad4,1 || $IDENTIFIER == iPad4,2 || $IDENTIFIER == iPad4,4 || $IDENTIFIER == iPad4,5 ) ) ]]; then
    echo "Using SEP bridge for $IDENTIFIER on iOS $VERSION."
    echo "Battery life may be affected on iOS 7/8, because we use a workaround there to make deep sleep panics not occur"
else
    echo "Here is the following things that may happen on seprmvr64 restore:"
    echo "1. Touch ID will not work"
    echo "2. Passcode will not work"
    echo "3. Password protected Wi-Fi networks will not work"
    echo "4. Battery life may be affected on iOS 7/8, because we use a workaround there to make deep sleep panics not occur"
    echo "5. Potentially other broken features"
    if [[ $IDENTIFIER == iPad5,2 || $IDENTIFIER == iPad5,4 || $IDENTIFIER == iPhone7* ]]; then
        echo "6. Baseband will not work."
    fi
    read -p "Press enter to continue"
fi

restoredir="noseprestore/$IDENTIFIER/$VERSION"
stitch_activation=0
if [[ "$ECID" == 0x* || "$ECID" == 0X* ]]; then
    ECID_CLEAN="${ECID#0x}"
    ECID_CLEAN="${ECID_CLEAN#0X}"
    ECID_DEC=$(printf '%d' "0x$ECID_CLEAN")
else
    ECID_CLEAN="$ECID"
    ECID_DEC="$ECID"
fi
if [[ $VERSION == 7.0* || $VERSION == 9.* ]]; then
    stitch_activation=1
fi
if [[ $JAILBREAK == 1 ]] && [[ $stitch_activation != 1 ]]; then
    ipsw_custom="customJB.ipsw"
elif [[ $JAILBREAK == 1 ]] && [[ $stitch_activation == 1 ]]; then
    ipsw_custom="customJB_$ECID_DEC.ipsw"
elif [[ $JAILBREAK != 1 ]] && [[ $stitch_activation == 1 ]]; then
    ipsw_custom="custom_$ECID_DEC.ipsw"
else
    ipsw_custom="custom.ipsw"
fi

if [[ $VERSION == 9.3* ]]; then
    echo "9.3.x restores are unsupported"
    exit 1
fi

if [[ ! -f "$restoredir/$ipsw_custom" ]]; then
    echo "Restore files does not exist, making new ones"
    if [[ $VERSION == 7.0* || $VERSION == 9.* ]]; then
        activation_records_check
        actrec_restore=1
    elif [[ $IDENTIFIER == iPad5* || $IDENTIFIER == iPhone7* || $IDENTIFIER == iPod7* ]]; then
        activation_records_check
        actrec_restore=1
    else
        actrec_restore=0
    fi
    prepare_seprmvr64_ipsw_legacy
else
    echo "Restore files already exist"
    read -p "Would you like to make new ones? (y/n): " restorefiles_remake
    if [[ $restorefiles_remake == Y || $restorefiles_remake == y ]]; then
        rm -rf "$restoredir"
        prepare_seprmvr64_ipsw_legacy
    fi
fi

det_sep_bridge
if [[ $IDENTIFIER == iPad5,2 || $IDENTIFIER == iPhone7* ]]; then
    do_special_restore_seprmvr64
else
    do_regular_restore_seprmvr64
fi
echo "Restore has finished! Read above if there's any errors"
sleep 2
prepare_boot_files_seprmvr64
exit 0

}

make_boot_files_ipados16_mini4(){

im4m="$IDENTIFIER-im4m"
IBSS_KEY=$(grep "ibss-15.8:" "$KEY_FILE" | cut -d':' -f2 | xargs)
IBEC_KEY=$(grep "ibec-15.8:" "$KEY_FILE" | cut -d':' -f2 | xargs)
bootdir="boot/$IDENTIFIER/$VERSION"
mkdir -p $bootdir
echo "$VERSION" > boot/$ECID.txt
rm -rf "work"
mkdir -p "work"
ipsw_url="https://updates.cdn-apple.com/2023FallFCS/fullrestores/042-76437/E826C2CC-D34C-405F-B582-3F877988C052/iPad_64bit_TouchID_15.8_19H370_Restore.ipsw"
sudo ./bin/pzb -g Firmware/dfu/$IBSS $ipsw_url
sudo ./bin/pzb -g Firmware/dfu/$IBEC $ipsw_url
sudo mv -v $IBSS work/
sudo mv -v $IBEC work/
./bin/img4 -i work/$IBSS -o work/iBSS.raw -k $IBSS_KEY
./bin/img4 -i work/$IBEC -o work/iBEC.raw -k $IBEC_KEY
./bin/iBoot64Patcher work/iBSS.raw work/iBSS.patched
./bin/iBoot64Patcher work/iBEC.raw work/iBEC.patch -b "wdt=-1 serial=3"
./bin/iBootpatch4 -R -i work/iBEC.patch -o work/iBEC.patched
./bin/img4 -i work/iBSS.patched -o $bootdir/iBSS.img4 -A -T ibss -M $im4m
./bin/img4 -i work/iBEC.patched -o $bootdir/iBEC.img4 -A -T ibec -M $im4m
rm -rf "work"
echo "Boot Files are now created! You can use Just Boot option to boot iPadOS 16."

}

build_mini4_custom_restore(){

mkdir -p work
mkdir -p restorefiles/$IDENTIFIER/$VERSION
restoredir="restorefiles/$IDENTIFIER/$VERSION"
IBSS_KEY=$(grep "ibss-15.8:" "$KEY_FILE" | cut -d':' -f2 | xargs)
IBEC_KEY=$(grep "ibec-15.8:" "$KEY_FILE" | cut -d':' -f2 | xargs)
unzip "$IPSW_PATH" -d tmp2
unzip "$IPSW_PATH_LATEST" -d tmp1
unzip "$IPSW_PATH_DONOR" -d tmp3
restore_ramdisk_dmg_15=$(find_dmg tmp1 smallest)
if [[ $VERSION == 16.3.1 ]]; then
    restore_ramdisk_dmg="tmp2/096-07503-008.dmg"
elif [[ $VERSION == 16.4* || $VERSION == 16.5* || $VERSION == 16.6* ]]; then
    restore_ramdisk_dmg=$(find_dmg tmp2 largest 108000000)
elif [[ $VERSION == 17.0* || $VERSION == 17.1* || $VERSION == 17.2* || $VERSION == 17.3* ]]; then
    restore_ramdisk_dmg=$(find_dmg tmp2 largest 124000000)
elif [[ $VERSION == 17.4 ]]; then
    restore_ramdisk_dmg="tmp2/096-18092-354.dmg"
elif [[ $VERSION == 17.4.1 ]]; then
    restore_ramdisk_dmg="tmp2/096-18092-362.dmg"
elif [[ $VERSION == 17.5* || $VERSION == 17.6* || $VERSION == 17.7* ]]; then
    restore_ramdisk_dmg=$(find_dmg tmp2 largest 185000000)
elif [[ $VERSION == 18.0 ]]; then
    restore_ramdisk_dmg=$(find_dmg tmp2 largest 133000000)
else
    restore_ramdisk_dmg=$(find_dmg tmp2 largest 103000000)
fi
# DeviceTree patching
if [[ $VERSION != 16.* ]]; then
    echo "iPadOS 17 and 18: DeviceTree patch"
    if [[ $VERSION == 17.* ]]; then
        dt_use="tmp2/Firmware/all_flash/DeviceTree.j71bap.im4p"
    else
        dt_use="tmp2/Firmware/all_flash/DeviceTree.j171ap.im4p"
    fi
    ./bin/img4 -i $dt_use -o work/DeviceTree2.raw
    ./bin/img4 -i tmp1/Firmware/all_flash/$DEVICETREE -o work/DeviceTree.raw
    ./bin/dtmerge work/DeviceTree.raw work/DeviceTree2.raw work/DeviceTree.patch
    ./bin/img4 -i work/DeviceTree.patch -o tmp1/Firmware/all_flash/$DEVICETREE -A -T dtre
fi
if [[ $VERSION == 16.* || $VERSION == 17.* ]]; then
    cryptex_os_dmg=$(find_dmg tmp2 largest 3500000000)
    rootfs_16_dmg=$(find_dmg tmp2 largest)
    rootfs_16_tv_dmg=$(find_dmg tmp3 largest)
    resize_size="14000m"
else
    # 18.x uses AEA encryption for the filesystems, so adapt here.
    cryptex_os_dmg=$(find_dmg_arm64e tmp2 largest 3500000000)
    rootfs_16_dmg=$(find_dmg_arm64e tmp2 largest)
    rootfs_16_tv_dmg=$(find_dmg_arm64e tmp3 largest)
    resize_size="15000m"
fi
cryptex_app_dmg=$(find_dmg tmp2 smallest)
rootfs_15_dmg=$(find_dmg tmp1 largest)
# Rootfs hax. Cryptex
if [[ $VERSION == 18.* ]]; then
    # before the hax starts, get started extracting AEA archives
    ./bin/apfs-tool $rootfs_16_dmg -k 'UUUSWqgLMiM/gPZsX38MWtcD4mmldRrjyhUTj46xDXU=' raw work/rootfs2.dmg -c
    rm -rf $rootfs_16_dmg
    ./bin/apfs-tool $rootfs_16_tv_dmg -k 'dMTtVe+DvGOUajE2KxZV/0UUbiD7eoCkNzpUzCJjv8A=' raw work/rootfstv.dmg -c
    rm -rf $rootfs_16_tv_dmg
    ./bin/apfs-tool $cryptex_os_dmg -k 'D8N/lkS0mFSplenw5CwWEKxTLs750E1Tg0RxxWSG768=' raw work/cryptexos.dmg -c
    rm -rf $cryptex_os_dmg
    rootfs_16_dmg="work/rootfs2.dmg"
    rootfs_16_tv_dmg="work/rootfstv.dmg"
    cryptex_os_dmg="work/cryptexos.dmg"
fi
curl -L -o work/rootfs.dmg https://github.com/pwnerblu/extra-resources-ipad1/releases/download/1.0/template.dmg
hdiutil resize -size $resize_size work/rootfs.dmg
hdiutil attach $cryptex_os_dmg -mountpoint cryptexOS
hdiutil attach $cryptex_app_dmg -mountpoint cryptexApp
hdiutil attach $rootfs_16_dmg -mountpoint rootfs16base
hdiutil attach $rootfs_15_dmg -mountpoint rootfs15
hdiutil attach $rootfs_16_tv_dmg -mountpoint rootfs16tv
sudo hdiutil attach work/rootfs.dmg -mountpoint rootfs16
sudo diskutil enableOwnership rootfs16
sudo mount -urw rootfs16
sudo rsync -a rootfs16base/ rootfs16
hdiutil detach rootfs16base
rm -rf $rootfs_16_dmg
sudo rm -rf rootfs16/System/Cryptexes/OS
sudo rm -rf rootfs16/System/Cryptexes/App
sudo mkdir rootfs16/System/Cryptexes/OS
sudo mkdir rootfs16/System/Cryptexes/App
sudo rsync -av cryptexOS/ rootfs16/System/Cryptexes/OS
sudo rsync -av cryptexApp/ rootfs16/System/Cryptexes/App
sudo mv -v rootfs16/System/Cryptexes/OS/System/Library/Caches/com.apple.dyld rootfs16/System/Library/Caches/com.apple.dyld
# More hax. mini 4 specific files, remove dext.
if [[ $IDENTIFIER == iPad5,1 ]]; then
    sudo find rootfs15 -iregex '.*j9[6-7].*' -type f -exec /bin/sh -c 'dirname="$(echo "{}" | sed -E '\''s|^rootfs15(/.+)/.+$|\1|'\'')"; filename="$(echo "{}" | sed -E '\''s|rootfs15/.+/(.+)$|\1|'\'')"; mkdir -p "rootfs16/${dirname}"; cp -anv "{}" "rootfs16/${dirname}/${filename}";' \;
else
    sudo find rootfs15 -iregex '.*j8[1-2].*' -type f -exec /bin/sh -c 'dirname="$(echo "{}" | sed -E '\''s|^rootfs15(/.+)/.+$|\1|'\'')"; filename="$(echo "{}" | sed -E '\''s|rootfs15/.+/(.+)$|\1|'\'')"; mkdir -p "rootfs16/${dirname}"; cp -anv "{}" "rootfs16/${dirname}/${filename}";' \;
fi
sudo rm -rf rootfs16/System/Library/DriverExtensions/com.apple.DriverKit-AppleBCMWLAN.dext
sudo cp -av rootfs15/usr/share/firmware/wifi rootfs16/usr/share/firmware
# GPU accel fix.
if [[ $IDENTIFIER == iPad5,1 ]]; then
    agx=AGXMetalA8
    agx_src=rootfs16tv
else
    # Air 2 (A8X): no 16.x build of this driver exists, take it from iPadOS 15.8
    agx=AGXMetalA8X
    agx_src=rootfs15
    if [[ $VERSION != 16.* ]]; then
        echo "iPad Air 2 GPU acceleration is only supported on iPadOS 16 for now."
        exit 1
    fi
fi
agx_path=System/Library/Extensions/$agx.bundle
if [[ $VERSION == 16.* ]]; then
    agx_tool=agxextractor
elif [[ $VERSION == 18.* ]]; then
    agx_tool=agxextractor18
else
    agx_tool=agxextractor17
fi
sudo cp -av $agx_src/$agx_path rootfs16/System/Library/Extensions
sudo ./bin/$agx_tool -i /$agx_path/$agx $agx_src/System/Library/Caches/com.apple.dyld rootfs16/$agx_path/$agx || exit 1
sudo ./bin/ldid -S rootfs16/$agx_path/$agx
sudo chmod 755 rootfs16/$agx_path/$agx
sudo chown 0:0 rootfs16/$agx_path/$agx
if [[ $VERSION == 17.* || $VERSION == 18.* ]]; then
    # 17.x text shader reads before its glyph buffer, which restarts the GPU on A8
    qc=rootfs16/System/Library/Frameworks/QuartzCore.framework/default.metallib
    if ./bin/metallibpatcher $qc work/default.metallib; then
        sudo cp -v work/default.metallib $qc
        sudo chmod 644 $qc
        sudo chown 0:0 $qc
    fi
fi
sudo cp -av rootfs15/Library/Audio/Plug-Ins rootfs16/Library/Audio
sudo cp -av rootfs15/System/Library/PrivateFrameworks/H6ISPServices.framework rootfs16/System/Library/PrivateFrameworks
# needed for 16.2 and later
if [[ $VERSION != 16.1* ]]; then
    echo "Version is iPadOS 16.2 or later, locationd hax is needed"
    ./bin/locationdpatcher rootfs16/usr/libexec/locationd work/locationd.patch
    ./bin/ldid -e rootfs16/usr/libexec/locationd > work/ents.plist
    ./bin/ldid -Icom.apple.locationd -Swork/ents.plist work/locationd.patch
    sudo cp -v work/locationd.patch rootfs16/usr/libexec/locationd
    sudo chmod 755 rootfs16/usr/libexec/locationd
    sudo chown 0:0 rootfs16/usr/libexec/locationd
fi
if [[ $VERSION == 18.* ]]; then
    # 18.x has EventTimingProfiles, use J171 ones
    sudo ln -s J171.Default.plist rootfs16/System/Library/EventTimingProfiles/J96.Default.plist
    sudo ln -s J171.Touch.plist rootfs16/System/Library/EventTimingProfiles/J96.Touch.plist
    sudo ln -s J171.Pencil.plist rootfs16/System/Library/EventTimingProfiles/J96.Pencil.plist
fi
# rotation
echo "oscar"
sudo cp -v rootfs15/usr/libexec/oscard rootfs16/usr/libexec/oscard
./bin/oscardpatcher rootfs16/usr/libexec/oscard work/oscard.patch
./bin/ldid -e rootfs16/usr/libexec/oscard > work/ents.plist
./bin/ldid -Swork/ents.plist work/oscard.patch
sudo cp -v work/oscard.patch rootfs16/usr/libexec/oscard
sudo cp -v rootfs15/System/Library/LaunchDaemons/com.apple.oscard.plist rootfs16/System/Library/LaunchDaemons/com.apple.oscard.plist
sudo cp -av rootfs15/usr/standalone/firmware/oscar rootfs16/usr/standalone/firmware
sudo ./bin/oscarlaunchd rootfs16/System/Library/xpc/launchd.plist rootfs15/System/Library/xpc/launchd.plist
sudo rm -rf rootfs16/System/Library/xpc/launchd.plist.sig
sudo codesign -s - -f --timestamp=none --identifier com.apple.xpc.launchd-composed --digest-algorithm=sha1,sha256 --pagesize 4096 --detached rootfs16/System/Library/xpc/launchd.plist.sig rootfs16/System/Library/xpc/launchd.plist && sudo codesign --verify --strict --detached rootfs16/System/Library/xpc/launchd.plist.sig rootfs16/System/Library/xpc/launchd.plist && codesign -d --verbose=6 -r- --detached rootfs16/System/Library/xpc/launchd.plist.sig rootfs16/System/Library/xpc/launchd.plist
# LSD
./bin/ldid -e rootfs16/usr/libexec/lsd > work/ents.plist
plutil -insert 'com\.apple\.security\.iokit-user-client-class' -xml '<array><string>AppleMobileFileIntegrityUserClient</string></array>' work/ents.plist
sudo ./bin/ldid -Icom.apple.lsd -Swork/ents.plist rootfs16/usr/libexec/lsd
# I guess rootfs Hax done.
if [[ $VERSION != 16.* ]]; then
    # the 15.8 mini 4 jetsam limits block and starve services new in 17.x/18.x. keep them as the base and add what 17.x needs from J71b (for 18.x, J171).
    cat > work/jetsammerge.py <<'PY'
import plistlib, sys
from collections import Counter
old_path, new_path, out_path = sys.argv[1:4]
with open(old_path, 'rb') as f: doc = plistlib.load(f)
with open(new_path, 'rb') as f: new = plistlib.load(f)['Version4']
old = doc['Version4']
LIMITS = [a + b + 'MemoryLimit' for a in ('Active', 'Inactive') for b in ('Soft', 'Hard')]
big = lambda v: float('inf') if v == -1 else v
tables = lambda d: [(c, s, d[c][s]) for c in d for s in ('Default', 'Override') if s in d[c]]
stats = Counter()

# 17.x multiplied the priority numbers (4 became 40). read the factor from services both files know.
ratios = Counter()
for c, s, t in tables(old):
    for n, e in t.items():
        a, b = e.get('JetsamPriority'), new.get(c, {}).get(s, {}).get(n, {}).get('JetsamPriority')
        if a and b: ratios[b / a] += 1
scale, hits = ratios.most_common(1)[0]
if scale != int(scale) or hits < sum(ratios.values()) * 0.9: sys.exit('jetsam: priority scale is unclear')
for c, s, t in tables(old):
    for n, e in t.items():
        if scale > 1 and 0 < e.get('JetsamPriority', 0) <= 21:
            e['JetsamPriority'] *= int(scale)
            stats['priorities rescaled'] += 1
        # 15.x refuses system XPC services it has no entry for, which blocks the new ones.
        if n == 'Global' and e.get('ExecuteAllowed') is False: del e['ExecuteAllowed']

for c, s, t in tables(new):
    mine = old.setdefault(c, {}).setdefault(s, {})
    for n, want in t.items():
        if n not in mine:
            mine[n] = want
            stats['entries added'] += 1
            continue
        have = mine[n]
        # a hard limit kills the process. where 17.x went without one, use its limits for that service.
        if any(k in have and k not in want for k in LIMITS if 'Hard' in k):
            for k in LIMITS: have.pop(k, None)
            stats['services moved to 17.x limits'] += 1
        for k, v in want.items():
            if k not in have:
                have[k] = v
                stats['settings added'] += 1
            elif (k in LIMITS or k == 'JetsamPriority') and big(v) > big(have[k]):
                have[k] = v
                stats['limits or priorities raised'] += 1
with open(out_path, 'wb') as f: plistlib.dump(doc, f)
print('jetsam: priorities x%d, ' % scale + ', '.join('%d %s' % (v, k) for k, v in stats.items()))
PY
    jetsam=System/Library/LaunchDaemons/com.apple.jetsamproperties
    for board in J96 J97; do
        if [[ $VERSION == 17.* ]]; then
            python3 work/jetsammerge.py rootfs15/$jetsam.$board.plist rootfs16/$jetsam.J71b.plist work/jetsam.$board.plist
        else
            python3 work/jetsammerge.py rootfs15/$jetsam.$board.plist rootfs16/$jetsam.J171.plist work/jetsam.$board.plist
        fi
        sudo cp -v work/jetsam.$board.plist rootfs16/$jetsam.$board.plist
        sudo chmod 644 rootfs16/$jetsam.$board.plist
        sudo chown 0:0 rootfs16/$jetsam.$board.plist
    done
    # Some 17.x wallpapers will not load on mini 4 without this patch. Use mini 5 wallpapers when possible, as mini 5 has same screen size as the mini 4.
    if [[ $VERSION == 17.* ]]; then
        sudo plutil -insert productTypes -string "$IDENTIFIER" -append rootfs16/Library/Wallpaper/Collections/iPadOS_17~ipad.wallpaperCollection/Wallpapers/7570.iPadOS_17-768w-1024h@2x~ipad.wallpaper/Wallpaper.plist
        sudo plutil -insert productTypes -string "$IDENTIFIER" -append rootfs16/Library/Wallpaper/Collections/Lake~ipad.wallpaperCollection/Wallpapers/7560.Lake-768w-1024h@2x~ipad.wallpaper/Wallpaper.plist
    fi
    # 17.7/18.0 passcode setup asks the SEP for Stolen Device Protection state, which the 15.x SEP lacks. use the older passcode sheet.
    laflags=rootfs16/System/Library/FeatureFlags/Domain/LocalAuthentication.plist
    # 17.7 uses PasscodeChangeService, 18.x uses DimpleKey_PassChange.
    for flag in PasscodeChangeService DimpleKey_PassChange; do
        if plutil -extract $flag.Enabled raw $laflags >/dev/null 2>&1; then
            sudo plutil -replace $flag.Enabled -bool false $laflags
        fi
    done
    # 18.x makes post-quantum iMessage keys in the SEP, which the 15.x SEP can't do. use software keys.
    mpflags=rootfs16/System/Library/FeatureFlags/Domain/MessageProtection.plist
    for flag in KyberInTheSEPRegisteredKeys KyberInTheSEPRatchetingKeys; do
        if plutil -extract $flag xml1 -o /dev/null $mpflags >/dev/null 2>&1; then
            sudo plutil -replace $flag -json '{"Enabled":false}' $mpflags
        fi
    done
    # 18.x passcode removal also needs Stolen Device Protection in the SEP, and has no flag. use the older passcode sheet.
    if [[ $VERSION == 18.* ]]; then
        sudo ./bin/passcodepatcher rootfs16/System/Library/Caches/com.apple.dyld || exit 1
    fi
fi
hdiutil detach rootfs16
hdiutil detach rootfs15
hdiutil detach rootfs16tv
hdiutil detach cryptexOS
hdiutil detach cryptexApp
# Thought it was over? No. We have to patch kernels side now.
./bin/img4 -i $restore_ramdisk_dmg -o work/ramdisk.raw
./bin/apfs-tool work/ramdisk.raw extract usr/sbin/asr work/asr
./bin/asr64_patcher work/asr work/asr_patched
./bin/ldid -e work/asr > work/ents.plist
./bin/ldid -Swork/ents.plist work/asr_patched
./bin/apfs-tool work/ramdisk.raw rm usr/sbin/asr
./bin/apfs-tool work/ramdisk.raw add work/asr_patched usr/sbin/asr
./bin/apfs-tool work/ramdisk.raw chmod 755 usr/sbin/asr
#
./bin/apfs-tool work/ramdisk.raw extract usr/local/bin/restored_external work/restored_external
./bin/restored_external64_patcher work/restored_external work/restored_patch
./bin/ldid -e work/restored_external > work/ents.plist
./bin/ldid -Swork/ents.plist work/restored_patch
./bin/apfs-tool work/ramdisk.raw rm usr/local/bin/restored_external
./bin/apfs-tool work/ramdisk.raw add work/restored_patch usr/local/bin/restored_external
./bin/apfs-tool work/ramdisk.raw chmod 755 usr/local/bin/restored_external
if [[ $VERSION == 18.* ]]; then
    # the T7000 kernel panics if driverkitd runs while -restore is set
    ./bin/apfs-tool work/ramdisk.raw rm System/Library/LaunchDaemons/com.apple.driverkitd.plist
fi
./bin/img4 -i work/ramdisk.raw -o $restore_ramdisk_dmg_15 -A -T rdsk
if [[ $VERSION == 16.* ]]; then
    ./bin/img4 -i tmp2/kernelcache.release.ipad6f -o work/kernel-ipad5.raw
elif [[ $VERSION == 17.* ]]; then
    ./bin/img4 -i tmp2/kernelcache.release.ipad7b -o work/kernel-ipad5.raw
else
    ./bin/img4 -i tmp2/kernelcache.release.ipad7c -o work/kernel-ipad5.raw
fi
rm -rf tmp2
rm -rf work/cryptexos.dmg
rm -rf $rootfs_16_tv_dmg
rm -rf $rootfs_15_dmg
./bin/img4 -i tmp3/kernelcache.release.j42d -o work/kernel.raw -e work/extra.bin
./bin/img4 -i tmp1/$KERNEL -o work/kernel-ipad.raw
if [[ $IDENTIFIER == iPad5,1 ]]; then
    ./bin/kextport-tvos work/kernel.raw work/kernel-ipad.raw work/kernel-ipad5.raw work/kernel-fun.raw --biometric
else
    ./bin/kextport-tvos work/kernel.raw work/kernel-ipad.raw work/kernel-ipad5.raw work/kernel-fun.raw --biometric --t7001
fi
./bin/trmdisable work/kernel-fun.raw work/kernel-fun2.raw
if [[ $IDENTIFIER != iPad5,1 && $VERSION == 16.* ]]; then
    ./bin/pmupatcher --air2 work/kernel-fun2.raw work/kernel.patch || exit 1
else
    ./bin/pmupatcher work/kernel-fun2.raw work/kernel.patch
fi
./bin/sbxpatcher work/kernel.patch work/kernel-ipad5.raw work/kernel.patch1a
if [[ $IDENTIFIER == iPad5,1 ]]; then
    ./bin/mtkextpatcher work/kernel.patch1a work/kernel.patch2
else
    ./bin/mtkextpatcher --air2 work/kernel.patch1a work/kernel.patch2
fi
./bin/wlanhashfix work/kernel.patch2 work/kernel-ipad.raw work/kernel.patch3
if [[ $VERSION == 16.* ]]; then
    ./bin/KPlooshFinder work/kernel.patch3 work/kernel.patch4
else
    ./bin/trustcachefix work/kernel.patch3 work/kernel.patch3a
    ./bin/KPlooshFinder work/kernel.patch3a work/kernel.patch4
fi
./bin/img4tool -c work/kernel.im4p -t krnl --compression complzss work/kernel.patch4
./bin/img4 -i work/kernel.im4p -z -o work/kernel.final.compress
cat work/kernel.final.compress work/extra.bin > work/kernel.final
./bin/img4 -i work/kernel.final -o tmp1/$KERNEL -A -T krnl
rm -rf tmp3
hdiutil convert -format ULFO -o $rootfs_15_dmg work/rootfs.dmg
asr imagescan --source $rootfs_15_dmg
ipsw_url="https://updates.cdn-apple.com/2023FallFCS/fullrestores/042-76437/E826C2CC-D34C-405F-B582-3F877988C052/iPad_64bit_TouchID_15.8_19H370_Restore.ipsw"
( cd work && ../bin/pzb -g Firmware/dfu/$IBSS $ipsw_url )
( cd work && ../bin/pzb -g Firmware/dfu/$IBEC $ipsw_url )
./bin/img4 -i work/$IBSS -o work/iBSS.raw -k $IBSS_KEY
./bin/img4 -i work/$IBEC -o work/iBEC.raw -k $IBEC_KEY
./bin/iBoot64Patcher work/iBSS.raw work/iBSS.patch
./bin/iBoot64Patcher work/iBEC.raw work/iBEC.patch #-b "rd=md0 debug=0x2014e wdt=-1 nand-enable-reformat=1 -restore amfi=0xff cs_enforcement_disable=1 serial=3"
./bin/img4 -i work/iBSS.patch -o tmp1/Firmware/dfu/$IBSS -A -T ibss
./bin/img4 -i work/iBEC.patch -o tmp1/Firmware/dfu/$IBEC -A -T ibec
rm -rf work
cd tmp1
zip -0 -r ../$restoredir/custom.ipsw *
cd ..
rm -rf tmp1

}

ipados16_mini4_restore_special(){

if [[ -z "$IPSW_PATH" ]]; then
    echo "No IPSW selected. Aborting."
    exit 1
fi
if [[ ! -f "$IPSW_PATH" ]]; then
    echo "IPSW does not exist: $IPSW_PATH"
    exit 1
fi
if [[ -z "$IPSW_PATH_LATEST" ]]; then
    echo "No IPSW selected. Aborting."
    exit 1
fi
if [[ ! -f "$IPSW_PATH_LATEST" ]]; then
    echo "IPSW does not exist: $IPSW_PATH_LATEST"
    exit 1
fi
if [[ -z "$IPSW_PATH_DONOR" ]]; then
    echo "No IPSW selected. Aborting."
    exit 1
fi
if [[ ! -f "$IPSW_PATH_DONOR" ]]; then
    echo "IPSW does not exist: $IPSW_PATH_DONOR"
    exit 1
fi


echo "Here is the following known issues:"
echo "1. There may be some general issues."
echo "2. Potentially other issues. Jailbreaking will not work either"
echo "3. Camera is not fully working. On iPadOS 17 the camera does not work at all."
read -p "Press enter to continue"
restoredir="restorefiles/$IDENTIFIER/$VERSION"
if [[ ! -f "$restoredir/custom.ipsw" ]] && [[ ! -f "$restoredir/ramdisk.im4p" ]] && [[ ! -f "$restoredir/kernel.im4p" ]]; then
    echo "Restore files does not exist, making new ones"
    build_mini4_custom_restore
else
    echo "Restore files already exist"
    read -p "Would you like to make new ones? (y/n): " restorefiles_remake
    if [[ $restorefiles_remake == Y || $restorefiles_remake == y ]]; then
        rm -rf "$restoredir"
        build_mini4_custom_restore
    fi
fi
dfu_helper
pwn_device
det_rsep_flag
#
unzip -j $restoredir/custom.ipsw Firmware/dfu/$IBSS -d work
unzip -j $restoredir/custom.ipsw Firmware/dfu/$IBEC -d work
ECID=$(./bin/irecovery -q 2>/dev/null | grep "^ECID:" | cut -d ':' -f2 | xargs) || true
rm -rf "shsh"
mkdir -p shsh
sudo ./bin/tsschecker -d $IDENTIFIER -s -e $ECID -i $LATEST_VERSION --save-path shsh -b 
# Find the .shsh2 file in the shsh directory
SHSH_PATH=$(find shsh -type f -name "*.shsh2" | head -n 1)
if [[ -z "$SHSH_PATH" ]]; then
    echo "No SHSH file found in the shsh folder. Aborting"
    exit 1
fi
im4m="work/im4m"
./bin/img4tool -e -s $SHSH_PATH -m work/im4m
./bin/img4 -i work/$IBSS -o work/iBSS.img4 -M $im4m -T ibss
./bin/img4 -i work/$IBEC -o work/iBEC.img4 -M $im4m -T ibec
./bin/irecovery -f work/iBSS.img4
sleep 5
./bin/irecovery -f work/iBEC.img4
sleep 9
echo "Checking if device is in Recovery mode"
MODE=$(./bin/irecovery -q 2>/dev/null | grep "^MODE:" | cut -d ':' -f2 | xargs) || true
if [[ $MODE == Recovery ]]; then
    echo "Device has been detected in Recovery mode."
else
    echo "Device not detected in Recovery. Exiting"
    exit 1
fi
APNONCE=$(./bin/irecovery -q 2>/dev/null | grep "^NONC:" | cut -d ':' -f2 | xargs)
SEPNONCE=$(./bin/irecovery -q 2>/dev/null | grep "^SNON:" | cut -d ':' -f2 | xargs) || true
if [[ -z $SEPNONCE ]]; then
    echo "Could not read the SEP nonce. Exiting"
    exit 1
fi
rm -rf "shsh"
mkdir -p shsh
sudo ./bin/tsschecker -d $IDENTIFIER -s -e $ECID -i $LATEST_VERSION --save-path shsh --apnonce $APNONCE --sepnonce $SEPNONCE -b
# Find the .shsh2 file in the shsh directory
SHSH_PATH=$(find shsh -type f -name "*.shsh2" | head -n 1)
if [[ -z "$SHSH_PATH" ]]; then
    echo "No SHSH file found in the shsh folder. Aborting"
    exit 1
fi
./bin/img4tool -s "$SHSH_PATH" -e -m "$IDENTIFIER-im4m"
if [[ $VERSION == 18.* ]]; then
    im4m="$IDENTIFIER-im4m"
    # unpack first: restored only waits 120 seconds for the host
    sudo rm -rf "$restoredir/custom" work/rd
    mkdir -p work/rd
    unzip -q "$restoredir/custom.ipsw" -d "$restoredir/custom"
    for c in RestoreRamDisk:rdsk RestoreTrustCache:rtsc RestoreDeviceTree:rdtr RestoreKernelCache:rkrn; do
        path=$(/usr/bin/python3 - "$restoredir/custom/BuildManifest.plist" "$IDENTIFIER" ${c%%:*} <<'PY'
import plistlib, sys
board = {'iPad5,1': 'j96ap', 'iPad5,2': 'j97ap'}[sys.argv[2]]
for i in plistlib.load(open(sys.argv[1], 'rb'))['BuildIdentities']:
    if i['Info']['DeviceClass'] == board and i['Info']['RestoreBehavior'] == 'Erase':
        print(i['Manifest'][sys.argv[3]]['Info']['Path'])
        break
PY
)
        ./bin/img4 -i "$restoredir/custom/$path" -o work/rd/${c%%:*}.img4 -M $im4m -T ${c##*:}
    done
    # iBEC only accepts images with the ticket it was booted with,
    # so boot it again with the saved ticket
    ./bin/img4 -i work/$IBEC -o work/rd/iBEC.img4 -M $im4m -T ibec
    ./bin/irecovery -f work/rd/iBEC.img4
    sleep 2
    ./bin/irecovery -c go
    sleep 10
    MODE=$(./bin/irecovery -q 2>/dev/null | grep "^MODE:" | cut -d ':' -f2 | xargs) || true
    if [[ $MODE != Recovery ]]; then
        echo "Device did not come back in Recovery after the second iBEC. Exiting"
        exit 1
    fi
    NEWNONCE=$(./bin/irecovery -q 2>/dev/null | grep "^NONC:" | cut -d ':' -f2 | xargs) || true
    if [[ $NEWNONCE != $APNONCE ]]; then
        echo "Warning: nonce changed from $APNONCE to $NEWNONCE"
    fi
    NEWSEP=$(./bin/irecovery -q 2>/dev/null | grep "^SNON:" | cut -d ':' -f2 | xargs) || true
    if [[ $NEWSEP != $SEPNONCE ]]; then
        echo "SEP nonce changed from $SEPNONCE to $NEWSEP. Exiting before the ramdisk"
        exit 1
    fi
    ./bin/irecovery -c "setenv auto-boot false"
    ./bin/irecovery -c "saveenv"
    ./bin/irecovery -f work/rd/RestoreRamDisk.img4
    ./bin/irecovery -c ramdisk
    sleep 2
    ./bin/irecovery -f work/rd/RestoreTrustCache.img4
    ./bin/irecovery -c firmware
    ./bin/irecovery -f work/rd/RestoreDeviceTree.img4
    ./bin/irecovery -c devicetree
    ./bin/irecovery -f work/rd/RestoreKernelCache.img4
    ./bin/irecovery -c bootx
    echo "Waiting for restore mode"
    sleep 15
    if sudo LD_LIBRARY_PATH="lib" ./bin/idevicerestore -ey -R -i $ECID -T $im4m "$restoredir/custom"; then
        echo "Restore has completed! Read above if there are any errors"
        make_boot_files_ipados16_mini4
        exit 0
    else
        echo "idevicerestore failed"
        exit 1
    fi
fi
while true; do
    set +e
    sudo FUTURERESTORE_I_SOLEMNLY_SWEAR_THAT_I_AM_UP_TO_NO_GOOD=1 \
        ./futurerestore/futurerestore -t $SHSH_PATH \
        --latest-sep \
        --custom-latest $LATEST_VERSION \
        $updatebb_flag $rsep_flag $restoredir/custom.ipsw
    EXIT_CODE=$?
    set -e
    if [[ $EXIT_CODE -eq 139 ]]; then
        echo "futurerestore segfaulted (exit 139), retrying..."
        sleep 2
    else
        break
    fi
done
if [[ $EXIT_CODE -eq 0 ]]; then
    echo "Restore has completed! Read above if there are any errors"
    sleep 2
    make_boot_files_ipados16_mini4
    exit 0
else
    echo "futurerestore failed with exit code $EXIT_CODE"
    exit 1
fi

}

create_custom_ios13_ipsw(){

mkdir -p work
mkdir -p restorefiles/$IDENTIFIER/$VERSION
restoredir="restorefiles/$IDENTIFIER/$VERSION"
unzip "$IPSW_PATH" -d tmp2
unzip "$IPSW_PATH_LATEST" -d tmp1
unzip "$IPSW_PATH_DONOR" -d tmp3
if [[ $VERSION != 13.* ]]; then
    restore_ramdisk_dmg=$(find_dmg tmp2 largest 1073741824)
else
    restore_ramdisk_dmg=$(find_dmg tmp2 smallest)
fi
rootfs_12_dmg=$(find_dmg tmp1 largest)
rootfs_13_dmg=$(find_dmg tmp2 largest)
rootfs_13_ipad_dmg=$(find_dmg tmp3 largest)
rootfs_13_dmg_name=${rootfs_13_dmg##*/}
rootfs_12_dmg_name=${rootfs_12_dmg##*/}
if [[ $VERSION == 13.1 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2019FallFCS/fullrestores/091-99496/DCDE77CC-D986-11E9-AC76-A120DCDBD6A3/iPhone_4.7_13.1_17A844_Restore.ipsw"
elif [[ $VERSION == 13.1.1 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2019FallFCS/fullrestores/061-18421/E8F8D60E-DED8-11E9-A685-B200DC34986D/iPhone_4.7_13.1.1_17A854_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.13.1.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 13.1.2 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2019FallFCS/fullrestores/061-22597/37272F4C-E18B-11E9-9F72-B96496A9EC6E/iPhone_4.7_13.1.2_17A860_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.13.1.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 13.1.3 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2019FallFCS/fullrestores/061-30582/2A093596-EB7A-11E9-9505-C810329334FA/iPhone_4.7_13.1.3_17A878_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.13.1.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 13.2 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2019FallFCS/fullrestores/041-81237/FC3D299A-F4E5-11E9-8B5E-B8C134390AC5/iPhone_4.7_13.2_17B84_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.13.1.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 13.2.2 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2019FallFCS/fullrestores/061-44764/8C70B8EE-FEB7-11E9-A907-8BA5C8948948/iPhone_4.7_13.2.2_17B102_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.13.1.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 13.2.3 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2019FallFCS/fullrestores/061-49226/779BBAEC-0699-11EA-90BD-E7814E39EDC0/iPhone_4.7_13.2.3_17B111_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.13.1.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 13.3 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2019FallFCS/fullrestores/061-61296/1EFCEDB4-179E-11EA-B3B3-D73E73E9483A/iPhone_4.7_13.3_17C54_Restore.ipsw"
elif [[ $VERSION == 13.3.1 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2020WinterFCS/fullrestores/061-40755/14CBA7B2-A991-4576-A35D-DC6FD20AD078/iPhone_4.7_13.3.1_17D50_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.13.3.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 13.4 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2020WinterFCS/fullrestores/041-42891/8A1E8275-50BE-4BE4-B6F0-B66E3B2DD32A/iPhone_4.7_13.4_17E255_Restore.ipsw"
elif [[ $VERSION == 13.4.1 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2020WinterFCS/fullrestores/061-91200/C441212E-ED23-4C29-8154-7CA399789F04/iPhone_4.7_13.4.1_17E262_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.13.4.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 13.5 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2020SpringFCS/fullrestores/061-72111/8BEB34D4-5B1E-4965-A6F2-D379C0F06807/iPhone_4.7_13.5_17F75_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.13.4.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 13.5.1 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2020SpringFCS/fullrestores/001-09206/5B63483A-A082-11EA-884D-8CEDF1CFE6E8/iPhone_4.7_13.5.1_17F80_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.13.4.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 13.6 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2020SummerSeed/fullrestores/061-93030/3DCE8FA6-CA00-4B08-958D-5F60944CB8AE/iPhone_4.7_13.6_17G68_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.13.4.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 13.6.1 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2020SummerFCS/fullrestores/001-29260/77973A75-1135-447E-A73C-87DE328279C2/iPhone_4.7_13.6.1_17G80_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.13.4.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 13.7 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2020SummerFCS/fullrestores/001-42024/73041E63-F21C-4688-8BF2-3F8FD1C4A34E/iPhone_4.7_13.7_17H35_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.13.4.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 14.0 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2020SummerFCS/fullrestores/001-46797/78C179D9-3E17-4ABA-A186-DAE85E30246C/iPhone_4.7_14.0_18A373_Restore.ipsw"
elif [[ $VERSION == 14.0.1 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2020SummerFCS/fullrestores/001-50286/824AF39B-1ED4-415B-91E3-7665E0EA6E0B/iPhone_4.7_14.0.1_18A393_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.14.0.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 14.1 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2020SummerFCS/fullrestores/001-56586/521FAB16-3A89-41BD-8CFB-260D00496DC5/iPhone_4.7_14.1_18A8395_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.14.0.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 14.2 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2020FallFCS/fullrestores/001-74349/0C621890-0FAD-44D1-892E-642285808D95/iPhone_4.7_14.2_18B92_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.14.0.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 14.3 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2020WinterFCS/fullrestores/001-87647/45E44665-BF0B-4096-BE86-B6C9DAAD0767/iPhone_4.7_14.3_18C66_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.14.0.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 14.4 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2021WinterFCS/fullrestores/001-97948/4723C303-5083-425F-AA7B-66485F4D6625/iPhone_4.7_14.4_18D52_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.14.0.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 14.4.1 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2021WinterFCS/fullrestores/071-11226/FFEB55F1-EF79-427D-AA63-7F8729F999D3/iPhone_4.7_14.4.1_18D61_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.14.0.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 14.4.2 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2021WinterFCS/fullrestores/071-23273/7EED4113-805E-455A-B7F9-645AB56887BA/iPhone_4.7_14.4.2_18D70_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.14.0.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 14.5 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2021SpringFCS/fullrestores/071-17710/4B2CE1AA-DBBF-47E6-B541-F4E4F745C604/iPhone_4.7_14.5_18E199_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.14.0.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 14.5.1 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2021SpringFCS/fullrestores/071-33887/9AEEF259-E050-4468-841C-492624B7AB6D/iPhone_4.7_14.5.1_18E212_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.14.0.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 14.6 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2021SpringFCS/fullrestores/071-45224/8DA86D5E-6588-4E37-BCA0-C3B1570D5C92/iPhone_4.7_14.6_18F72_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.14.0.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 14.7 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2021SummerFCS/fullrestores/071-71150/A8959FA6-026B-4BDA-9D42-F93616CEB79D/iPhone_4.7_14.7_18G69_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.14.0.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 14.7.1 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2021SummerFCS/fullrestores/071-74025/195A0D90-3FE2-4D4D-AE83-842CBD69C046/iPhone_4.7_14.7.1_18G82_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.14.0.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
elif [[ $VERSION == 14.8 ]]; then
    url_13kdonor="https://updates.cdn-apple.com/2021FallFCS/fullrestores/071-97932/2C2C8127-289D-44D6-93D6-2BA03D0D6E0D/iPhone_4.7_14.8_18H17_Restore.ipsw"
    cp -v hax/DeviceTree.$BOARDID.14.0.im4p hax/DeviceTree.$BOARDID.$VERSION.im4p
fi
( cd work && sudo ../bin/pzb -g kernelcache.release.n71 $url_13kdonor )
# DeviceTree
if [[ $VERSION == 13.1* || $VERSION == 13.2* || $VERSION == 13.3* ]]; then
    ./bin/img4 -i hax/DeviceTree.$BOARDID.$VERSION.im4p -o work/DeviceTree.raw
    perl -pi -e 's/content-protect/content-protecV/g' work/DeviceTree.raw # disable data volume encryption temporarily as we are using iOS 12 SEP
    ./bin/img4 -i work/DeviceTree.raw -o tmp1/Firmware/all_flash/$DEVICETREE -A -T dtre
else
    cp -v hax/DeviceTree.$BOARDID.$VERSION.im4p tmp1/Firmware/all_flash/$DEVICETREE
fi
#
./bin/apfs-dmg extract $rootfs_13_dmg work/rootfs13.dmg
if [[ $VERSION == 14.* ]]; then
    grow_to="6950000000"
    #cp -v tmp2/Firmware/$rootfs_13_dmg_name.trustcache tmp1/Firmware/$rootfs_12_dmg_name.trustcache
else
    grow_to="6400000000"
fi
./bin/apfs-tool work/rootfs13.dmg grow $grow_to
hdiutil attach $rootfs_12_dmg -mountpoint rootfs12
hdiutil attach work/rootfs13.dmg -mountpoint rootfs13
hdiutil attach $rootfs_13_ipad_dmg -mountpoint rootfs13ipad
# Copy touch 6 specific files. Also work on trustcache fix.
find rootfs12 -iregex '.*n102.*' -type f > work/list.txt
find rootfs12/System/Library/Extensions/AGXMetalA8.bundle > work/list2.txt
find rootfs12/usr/share/firmware/wifi > work/list3.txt
find rootfs12 -iregex '.*n102.*' -type f -exec /bin/sh -c 'dirname="$(echo "{}" | sed -E '\''s|^rootfs12(/.+)/.+$|\1|'\'')"; filename="$(echo "{}" | sed -E '\''s|rootfs12/.+/(.+)$|\1|'\'')"; mkdir -p "rootfs13/${dirname}"; cp -anv "{}" "rootfs13/${dirname}/${filename}";' \;
cp -av rootfs12/usr/share/firmware/wifi rootfs13/usr/share/firmware
if [[ $VERSION == 14.* ]]; then
    # PlatformConfig stuff.
    cp -v rootfs13/usr/share/firmware/wifi/baccus-2-PlatformConfig.plist rootfs13/usr/share/firmware/wifi/bacchus-PlatformConfig.plist
    addition="-14"
else
    addition=""
fi
# bluetoothd fixup
cp -v rootfs12/usr/sbin/BlueTool rootfs13/usr/sbin
./bin/bluetoothdpatcher$addition rootfs13/usr/sbin/bluetoothd work/bluetoothd.patch
./bin/ldid -e rootfs13/usr/sbin/bluetoothd > work/ents.plist
./bin/ldid -Swork/ents.plist work/bluetoothd.patch
cp -v work/bluetoothd.patch rootfs13/usr/sbin/bluetoothd
chmod 755 rootfs13/usr/sbin/bluetoothd
# Partial camera fix. Fixes flashlight fully
cp -av rootfs13ipad/System/Library/PrivateFrameworks/H6ISPServices.framework rootfs13/System/Library/PrivateFrameworks
# Proper graphics acceleration fixup
cp -av rootfs13ipad/System/Library/Extensions/AGXMetalA8.bundle rootfs13/System/Library/Extensions
cp -v rootfs13ipad/System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64 rootfs13/System/Library/Caches/com.apple.dyld
# trustcache (doesnt work 100% yet)
#./bin/img4 -i tmp2/Firmware/$rootfs_13_dmg_name.trustcache -o work/trustcache.raw
#./bin/trustcache append work/trustcache.raw $(cat work/list.txt)
#./bin/trustcache append work/trustcache.raw $(cat work/list2.txt)
#./bin/trustcache append work/trustcache.raw $(cat work/list3.txt)
#./bin/trustcache append work/trustcache.raw rootfs12/usr/sbin/BlueTool
#./bin/trustcache append work/trustcache.raw rootfs13/usr/sbin/bluetoothd
#./bin/trustcache append work/trustcache.raw rootfs13/System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64
#./bin/img4 -i work/trustcache.raw -o tmp1/Firmware/$rootfs_12_dmg_name.trustcache -A -T trst
hdiutil detach rootfs13
hdiutil detach rootfs13ipad
# Patch kernels!
./bin/img4 -i tmp3/kernelcache.release.ipad5 -o work/kernel.raw
./bin/img4 -i work/kernelcache.release.n71 -o work/kernel-6s.raw
./bin/kextport$addition work/kernel.raw work/kernel-6s.raw work/kernel-chestnut.raw
./bin/pmuipodhax$addition work/kernel-chestnut.raw work/kernel.patch
./bin/mthaxipod$addition work/kernel.patch work/kernel.patch2
./bin/wifihax$addition work/kernel.patch2 work/kernel.patch3 rootfs12/usr/share/firmware/wifi
if [[ $VERSION != 13.* ]]; then
    ./bin/rtbridge work/kernel.patch3 work/kernel.patch3a
    ./bin/KPlooshFinder work/kernel.patch3a work/kernel.patch4
else
    ./bin/KPlooshFinder work/kernel.patch3 work/kernel.patch4
fi
./bin/kerneldiff2 work/kernel.raw work/kernel.patch4 work/kernel.diff
#./bin/kerneldiff2 work/kernel.raw work/kernel.patch3 work/kernel-boot.diff
./bin/img4 -i tmp3/kernelcache.release.ipad5 -o tmp1/$KERNEL -T krnl -P work/kernel.diff
./bin/img4 -i tmp3/kernelcache.release.ipad5 -o $restoredir/kernel.im4p -T rkrn -P work/kernel.diff
# Done!
hdiutil detach rootfs12
rm -rf "tmp3"
rm -rf $rootfs_13_dmg
rm -rf $rootfs_12_dmg
#./bin/apfs-dmg build work/rootfs13.dmg $rootfs_12_dmg
hdiutil convert -format ULFO -o $rootfs_12_dmg work/rootfs13.dmg
asr imagescan --source $rootfs_12_dmg
cd tmp1
zip -0 -r ../custom.ipsw *
cd ..
rm -rf "tmp1"
mv -v custom.ipsw $restoredir/custom.ipsw
# rdsk prep
./bin/img4 -i $restore_ramdisk_dmg -o work/ramdisk.raw
./bin/hfsplus work/ramdisk.raw extract usr/sbin/asr work/asr
./bin/asr64_patcher work/asr work/asr_patched
./bin/ldid -e work/asr > work/ents.plist
./bin/ldid -Swork/ents.plist work/asr_patched
./bin/hfsplus work/ramdisk.raw rm usr/sbin/asr 
./bin/hfsplus work/ramdisk.raw add work/asr_patched usr/sbin/asr
./bin/hfsplus work/ramdisk.raw chmod 100755 usr/sbin/asr
if [[ $VERSION == 14.* ]]; then 
    ./bin/hfsplus work/ramdisk.raw extract usr/local/bin/restored_update work/restored_external
    ./bin/skipssv work/restored_external work/restored_patch
    ./bin/ldid -e work/restored_external > work/ents.plist
    ./bin/ldid -Swork/ents.plist work/restored_patch
    ./bin/hfsplus work/ramdisk.raw rm usr/local/bin/restored_update
    ./bin/hfsplus work/ramdisk.raw add work/restored_patch usr/local/bin/restored_update
    ./bin/hfsplus work/ramdisk.raw chmod 100755 usr/local/bin/restored_update
fi
# pack rdsk into im4p
./bin/img4 -i work/ramdisk.raw -o $restoredir/ramdisk.im4p -A -T rdsk
# Wrap up
rm -rf "tmp2"
rm -rf "work"

}

install_ios13(){

if [[ -z "$IPSW_PATH" ]]; then
    echo "No IPSW selected. Aborting."
    exit 1
fi
if [[ ! -f "$IPSW_PATH" ]]; then
    echo "IPSW does not exist: $IPSW_PATH"
    exit 1
fi
if [[ -z "$IPSW_PATH_LATEST" ]]; then
    echo "No IPSW selected. Aborting."
    exit 1
fi
if [[ ! -f "$IPSW_PATH_LATEST" ]]; then
    echo "IPSW does not exist: $IPSW_PATH_LATEST"
    exit 1
fi
if [[ -z "$IPSW_PATH_DONOR" ]]; then
    echo "No IPSW selected. Aborting."
    exit 1
fi
if [[ ! -f "$IPSW_PATH_DONOR" ]]; then
    echo "IPSW does not exist: $IPSW_PATH_DONOR"
    exit 1
fi

echo "What does not work:"
echo "1. Rotation"
echo "2. Some other issues that may not be mentioned"
echo "3. Jailbreaking"
if [[ $VERSION == 14.* ]]; then
    echo "4. Camera"
fi
echo "What works:"
echo "1. Native device activation via Apple's Servers"
if [[ $VERSION == 14.* ]]; then
    echo "2. Flashlight"
else
    echo "2. Flashlight, and partial camera functionality (rear camera capturing is broken, front capturing 100% works)"
fi
echo "3. Wi-Fi"
echo "4. Audio"
echo "5. Bluetooth (partially, but not confirmed to 100% work)"
echo "6. Wallpaper, battery charge level status, maybe other things"
echo "7. SEP functionality (not all of SEP is confirmed yet though)"
read -p "Press enter to continue"

restoredir="restorefiles/$IDENTIFIER/$VERSION"

if [[ ! -f "$restoredir/custom.ipsw" ]] && [[ ! -f "$restoredir/ramdisk.im4p" ]] && [[ ! -f "$restoredir/kernel.im4p" ]]; then
    echo "Restore files does not exist, making new ones"
    create_custom_ios13_ipsw
else
    echo "Restore files already exist"
    read -p "Would you like to make new ones? (y/n): " restorefiles_remake
    if [[ $restorefiles_remake == Y || $restorefiles_remake == y ]]; then
        rm -rf "$restoredir"
        create_custom_ios13_ipsw
    fi
fi

dfu_helper
pwn_device
echo "Fetching shsh blobs for iOS $LATEST_VERSION"
rm -rf "shsh"
mkdir -p shsh
mkdir -p boot
ECID=$(./bin/irecovery -q 2>/dev/null | grep "^ECID:" | cut -d ':' -f2 | xargs) || true
echo "$VERSION" > boot/$ECID.txt
sudo ./bin/tsschecker -d $IDENTIFIER -s -e $ECID -i $LATEST_VERSION --save-path shsh -b

# Find the .shsh2 file in the shsh directory
SHSH_PATH=$(find shsh -type f -name "*.shsh2" | head -n 1)
if [[ -z "$SHSH_PATH" ]]; then
    echo "No SHSH file found in the shsh folder. Aborting"
    exit 1
fi

det_rsep_flag
prepatch_ibssibec_fr
if [[ $VERSION == 13.1* || $VERSION == 13.2* || $VERSION == 13.3* ]]; then
    sepflag="--latest-sep"
else
    download_tvos13_sep
    sepflag="--sep $sep_path --sep-manifest $manifest_path"
fi
while true; do
    set +e
    sudo FUTURERESTORE_I_SOLEMNLY_SWEAR_THAT_I_AM_UP_TO_NO_GOOD=1 \
        ./futurerestore/futurerestore -t $SHSH_PATH --use-pwndfu --skip-blob --rdsk $restoredir/ramdisk.im4p \
        --custom-latest $LATEST_VERSION \
        --rkrn $restoredir/kernel.im4p $sepflag \
        $updatebb_flag $rsep_flag $restoredir/custom.ipsw
    EXIT_CODE=$?
    set -e
    if [[ $EXIT_CODE -eq 139 ]]; then
        echo "futurerestore segfaulted (exit 139), retrying..."
        sleep 2
    else
        break
    fi
done
sleep 2
prepare_boot_files

}

opts_menu_ipodtouch6_ios13(){

if [[ $dist != 3 && $dist != 4 ]]; then
    echo "Hax requires macOS!"
    sleep 5
    restore_utils
    return
fi
clear
echo "$INFO_TEXT"
echo ""
echo "iPod touch 6 iOS 13/14 is a tethered upgrade."
echo "This will WIPE YOUR DEVICE and do a fresh iOS 13 install (iOS 14 will update install)"
echo "If you are looking to boot the device only, use Just Boot option."
echo "After installing iOS 13/14, you must do a clean restore to head back to iOS 12 if you want to use iOS 12 again."
echo ""
echo "Options:"
echo ""
echo "1. Select Target IPSW (iPod touch 7, 13.x/14.x)"
echo "2. Select Base IPSW (iPod touch 6, $LATEST_VERSION)"
echo "3. Select Donor IPSW (iPad mini 4, 13.x/14.x)"
echo "4. Install iOS 13 / 14"
echo "5. Back"
read -p "Please input an option (1-4): " touch6_opts_select
if [[ $touch6_opts_select == 1 ]]; then
    ipsw_selector target
    if [[ $VERSION != 13.* && $VERSION != 14.* ]]; then
        echo "Only iOS 13 or 14 IPSW is allowed!"
        exit 1
    fi
    opts_menu_ipodtouch6_ios13
elif [[ $touch6_opts_select == 2 ]]; then
    ipsw_selector base
    opts_menu_ipodtouch6_ios13
elif [[ $touch6_opts_select == 3 ]]; then
    ipsw_selector donor
    if [[ $VERSION_DONOR != $VERSION ]]; then
        echo "Donor version must match your target version!"
        exit 1
    fi
    opts_menu_ipodtouch6_ios13
elif [[ $touch6_opts_select == 4 ]]; then
    if [[ $VERSION != 13.* ]]; then
        echo "iOS 14+ currently has an issue to where it won't activate normally, this is a SEP issue."
        echo "Before proceeding, ensure your device is already activated on iOS 12 or 13."
        echo "This will be an update install meaning you do not lose data."
        read -p "Press enter to continue"
    fi
    install_ios13
elif [[ $touch6_opts_select == 5 ]]; then
    reset_restore_vars
    restore_utils
fi

}

opts_menu_mini4_ipados16(){

if [[ $dist != 3 && $dist != 4 ]]; then
    echo "Hax requires macOS!"
    sleep 5
    restore_utils
    return
fi
clear
echo "$INFO_TEXT"
echo ""
echo "iPad mini 4/iPad Air 2 iPadOS 16/17/18 is a tethered upgrade and has many broken device features."
echo "iPad Air 2 support is really experimental and only supports iPadOS 16.1.x right now."
echo "Not recommended to do unless you know what you are doing! Not for end-users!"
echo "If you are just looking to boot the device, use the Just Boot option instead."
echo "After installing iPadOS 16/17/18, you need to do a full restore back to iPadOS 15 if you want to use iPadOS 15 again."
echo "iPadOS 17 and 18 support is really experimental, it has a lot of issues."
echo ""
echo "Options:"
echo ""
echo "1. Select Target IPSW (iPad 6 16.x/17.x, iPad 7 18.0)"
echo "2. Select Base IPSW (iPad mini 4/Air 2 $LATEST_VERSION)"
echo "3. Select Donor IPSW (Apple TV 4 16.x/17.x/18.0)"
echo "4. Install iPadOS 16 / 17 / 18.0"
echo "5. Back"
read -p "Please input an option (1-4): " mini4_opts_16
if [[ $mini4_opts_16 == 1 ]]; then
    override_because_mini4_16="1" # set this to 1.
    ipsw_selector target
    if [[ $VERSION != 16.* && $VERSION != 17.* && $VERSION != 18.0 ]]; then
        echo "iPadOS 16, 17 or 18.0 IPSW is required"
        exit 1
    fi
    if [[ $VERSION == 16.7* ]]; then
        echo "iPadOS 16.7.x support has not been tested, so it is disabled."
        exit 1
    fi
    if [[ $VERSION != 16.1* && $IDENTIFIER == iPad5,3 ]]; then
        echo "iPad Air 2 iPadOS 16.2+ support is not added yet!"
        exit 1
    fi
    opts_menu_mini4_ipados16
elif [[ $mini4_opts_16 == 2 ]]; then
    ipsw_selector base
    opts_menu_mini4_ipados16
elif [[ $mini4_opts_16 == 3 ]]; then
    ipsw_selector donor
    if [[ $VERSION_DONOR != "$VERSION" &&
        ! ( $VERSION_DONOR == 16.1 && $VERSION == 16.1* ) &&
        ! ( $VERSION_DONOR == 16.3 && $VERSION == 16.3* ) &&
        ! ( $VERSION_DONOR == 16.4 && $VERSION == 16.4* ) &&
        ! ( $VERSION_DONOR == 16.5 && $VERSION == 16.5* ) &&
        ! ( $VERSION_DONOR == 16.6 && $VERSION == 16.6* ) &&
        ! ( $VERSION_DONOR == 16.6 && $VERSION == 16.7* ) &&
        ! ( $VERSION_DONOR == 17.0 && $VERSION == 17.0* ) &&
        ! ( $VERSION_DONOR == 17.1 && $VERSION == 17.1* ) &&
        ! ( $VERSION_DONOR == 17.3 && $VERSION == 17.3* ) &&
        ! ( $VERSION_DONOR == 17.4 && $VERSION == 17.4* ) &&
        ! ( $VERSION_DONOR == 17.5 && $VERSION == 17.5* ) &&
        ! ( $VERSION_DONOR == 17.6 && $VERSION == 17.6* ) &&
        ! ( $VERSION_DONOR == 17.6 && $VERSION == 17.7* ) ]]; then
        echo "Donor version must match your target version!"
        exit 1
    fi
    opts_menu_mini4_ipados16
elif [[ $mini4_opts_16 == 4 ]]; then
    ipados16_mini4_restore_special
elif [[ $mini4_opts_16 == 5 ]]; then
    reset_restore_vars
    restore_utils
fi

}

restore_tethered_opts(){

clear 
echo "$INFO_TEXT"
echo ""
echo "Options:"
echo ""
echo "1. Select Target IPSW"
echo "2. Select Base IPSW"
echo "3. Start Restore"
echo "4. Back"
read -p "Please input an option (1-4): " tether_options
if [[ $tether_options == 1 ]]; then
    ipsw_selector target
    if [[ $VERSION == 13.* || $VERSION == 14.* || $VERSION == 15.* ]] && [[ $IDENTIFIER == iPhone12* || $IDENTIFIER == iPad12* ]]; then
        echo "For some reason, iOS 15 and lower downgrades are broken at the moment (failing to enter restore mode, iBoot panic)"
        echo "Unrelated to the manifest overflow problem."
        echo "Please downgrade to iOS 16 instead."
        exit 1
    fi
    restore_tethered_opts
elif [[ $tether_options == 2 ]]; then
    ipsw_selector base
    restore_tethered_opts
elif [[ $tether_options == 3 ]]; then
    if [[ $IDENTIFIER == iPhone11* || $IDENTIFIER == iPhone12* || $IDENTIFIER == iPad11* || $IDENTIFIER == iPad12* ]]; then
        do_tethered_restore_a12_a13
    elif [[ $VERSION == 7.* || $VERSION == 8.* || $VERSION == 9.* ]]; then
        if [[ $VERSION == 8.* ]]; then
            if [[ $IDENTIFIER != iPhone6,1 && $IDENTIFIER != iPhone6,2 &&
                  $IDENTIFIER != iPhone7,1 && $IDENTIFIER != iPhone7,2 &&
                  $IDENTIFIER != iPod7,1 && $IDENTIFIER != iPad5,3 ]]; then
                echo "iOS 8 tethered restore is not supported on $IDENTIFIER."
                exit 1
            fi
            echo "iOS 8 restore enabled for $NAME."
            if [[ $dist == 3 || $dist == 4 ]]; then
                read -p "Would you like to jailbreak as part of this restore? (y/N): " jailbreak_opts
                if [[ $jailbreak_opts == y || $jailbreak_opts == Y ]]; then
                    JAILBREAK=1
                    echo "Jailbreak option is enabled"
                    sleep 3
                else
                    JAILBREAK=0
                    echo "Jailbreak option is disabled"
                    sleep 3
                fi
            else
                echo "Jailbreak option for iOS 8 is NOT SUPPORTED on Linux!"
                sleep 4
                JAILBREAK=0
            fi
        elif [[ $VERSION == 7.* && $VERSION != 7.0 ]]; then
            read -p "Would you like to jailbreak as part of this restore? (y/N): " jailbreak_opts
            if [[ $jailbreak_opts == y || $jailbreak_opts == Y ]]; then
                JAILBREAK=1
                echo "Jailbreak option is enabled"
                sleep 3
            else
                JAILBREAK=0
                echo "Jailbreak option is disabled"
                sleep 3
            fi
        fi
        do_tethered_seprmvr64_restore
    else
        do_tethered_restore
    fi
elif [[ $tether_options == 4 ]]; then
    reset_restore_vars
    restore_utils
else
    echo "Invalid option. Exiting."
    exit 0
fi

}

restore_a7_to_1033(){

if [[ -z "$IPSW_PATH" ]]; then
    echo "No IPSW selected. Aborting."
    exit 1
fi
if [[ ! -f "$IPSW_PATH" ]]; then
    echo "IPSW does not exist: $IPSW_PATH"
    exit 1
fi
dfu_helper
pwn_device
download_1033_ota_sep
rm -rf "shsh"
mkdir -p shsh
sudo ./bin/tsschecker -d $IDENTIFIER -i 10.3.3 -e $ECID -o -m tmp/BuildManifest-SEP.plist -s --save-path shsh -b
# Find the .shsh2 file in the shsh directory
SHSH_PATH=$(find shsh -type f -name "*.shsh2" | head -n 1)
if [[ -z "$SHSH_PATH" ]]; then
    echo "No SHSH file found in the shsh folder. Aborting"
    exit 1
fi
det_rsep_flag
prepatch_ibssibec_fr
while true; do
    set +e
    sudo FUTURERESTORE_I_SOLEMNLY_SWEAR_THAT_I_AM_UP_TO_NO_GOOD=1 \
        ./futurerestore/futurerestore -t $SHSH_PATH --use-pwndfu \
        --sep $sep_path --sep-manifest $manifest_path \
        --custom-latest $LATEST_VERSION \
        $updatebb_flag $rsep_flag $IPSW_PATH
    EXIT_CODE=$?
    set -e
    if [[ $EXIT_CODE -eq 139 ]]; then
        echo "futurerestore segfaulted (exit 139), retrying..."
        sleep 2
    else
        break
    fi
done
if [[ $EXIT_CODE -eq 0 ]]; then
    echo "Restore has completed! Read above if there are any errors"
    exit 0
else
    echo "futurerestore failed with exit code $EXIT_CODE"
    exit 1
fi


}

restore_a7_options(){

if [[ $IDENTIFIER == iPhone6* || $IDENTIFIER == iPad4,1 || $IDENTIFIER == iPad4,2 || $IDENTIFIER == iPad4,3 || $IDENTIFIER == iPad4,4 || $IDENTIFIER == iPad4,5 ]]; then
    clear
else
    restore_utils
    return
fi
 
echo "$INFO_TEXT"
echo "This OTA restore will use $LATEST_VERSION baseband"
echo ""
echo "Options:"
echo ""
echo "1. Select 10.3.3 IPSW"
echo "2. Start Restore"
echo "3. Back"
read -p "Please input an option (1-3): " restore_a7_options_choice
if [[ $restore_a7_options_choice == 1 ]]; then
    ipsw_selector target
    if [[ $VERSION == 10.3.3 ]] && [[ $BUILD == 14G60 ]]; then
        restore_a7_options
    else
        echo "IPSW is invalid"
        sleep 2
        reset_restore_vars
        restore_a7_options
    fi
elif [[ $restore_a7_options_choice == 2 ]]; then
    restore_a7_to_1033
elif [[ $restore_a7_options_choice == 3 ]]; then
    reset_restore_vars
    restore_utils
fi

}

restore_utils(){

if [[ $outdated == 1 ]]; then
    echo "This surrealra1n beta has expired"
    echo "A newer beta is available. Please update to continue."
    echo "You will need to exit, re-run surrealra1n.sh, and when it prompts for an update, update surrealra1n."
    sleep 10
    main_menu
    return
fi

if [[ $IDENTIFIER == NONE ]]; then
    main_menu
    return
fi

clear 
echo "$INFO_TEXT"
echo ""
echo "Options:"
echo ""
echo "1. Restore (with SHSH blobs)"
echo "2. Restore (Tethered)"
echo "3. Restore to 10.3.3 untethered (some A7 devices only)"
echo "4. Just Boot"
if [[ $IDENTIFIER == iPad5,1 || $IDENTIFIER == iPad5,3 ]]; then
    # add special option
    echo "5. Install iPadOS 16 / 17 / 18.0"
    echo "6. Back"
    read -p "Please input an option (1-6): " restore_options
elif [[ $IDENTIFIER == iPod7,1 ]]; then
    # add special option
    echo "5. Install iOS 13 / 14"
    echo "6. Back"
    read -p "Please input an option (1-6): " restore_options
else
    echo "5. Back"
    read -p "Please input an option (1-5): " restore_options
fi
if [[ $restore_options == 1 ]]; then
    restore_untethered_opts
elif [[ $restore_options == 2 ]]; then
    restore_tethered_opts
elif [[ $restore_options == 3 ]]; then
    restore_a7_options
elif [[ $restore_options == 4 ]]; then
    just_boot
elif [[ $restore_options == 5 ]] && [[ $IDENTIFIER != iPad5,1 && $IDENTIFIER != iPod7,1 && $IDENTIFIER != iPad5,3 ]]; then
    main_menu
elif [[ $restore_options == 5 ]] && [[ $IDENTIFIER == iPad5,1 || $IDENTIFIER == iPad5,3 ]]; then
    opts_menu_mini4_ipados16
elif [[ $restore_options == 5 ]] && [[ $IDENTIFIER == iPod7,1 ]]; then
    opts_menu_ipodtouch6_ios13
elif [[ $restore_options == 6 ]] && [[ $IDENTIFIER == iPad5,1 || $IDENTIFIER == iPod7,1 || $IDENTIFIER == iPad5,3 ]]; then
    main_menu
else
    echo "Invalid option. Exiting."
    exit 1
fi

}

ios27(){

if [[ $IDENTIFIER == iPhone12,1 ]]; then
    ipsw_url="https://updates.cdn-apple.com/2026FallFCS/d47bac10-cddf-4f79-a014-411e2fea1fdb/iPhone12,1_27.0_24A437_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone12,3 || $IDENTIFIER == iPhone12,5 ]]; then
    ipsw_url="https://updates.cdn-apple.com/2026FallFCS/77ece52f-412a-4bc2-92aa-6f65edfa59d6/iPhone12,3,iPhone12,5_27.0_24A437_Restore.ipsw"
else
    ipsw_url="https://updates.cdn-apple.com/2026FallFCS/5418594c-44db-4dd7-b084-669adba4fc4e/iPhone12,8_27.0_24A437_Restore.ipsw"
fi

}

ios184(){

ramdisk_dmg="090-43874-358.dmg"
if [[ $IDENTIFIER == iPhone12,8 ]]; then
    ipsw_url="https://updates.cdn-apple.com/2025SpringFCS/fullrestores/082-15768/008C2862-195B-48EE-B790-997431B752FD/iPhone12,8_18.4_22E240_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone12,3 || $IDENTIFIER == iPhone12,5 ]]; then
    ipsw_url="https://updates.cdn-apple.com/2025SpringFCS/fullrestores/082-15843/BDD88763-DC3F-4DB6-B82D-133EAB3E5F49/iPhone12,3,iPhone12,5_18.4_22E240_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone12,1 ]]; then
    ipsw_url="https://updates.cdn-apple.com/2025SpringFCS/fullrestores/082-14797/272F08A9-B8B7-4649-9954-D83781B69280/iPhone12,1_18.4_22E240_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone11,8 ]]; then
    ipsw_url="https://updates.cdn-apple.com/2025SpringFCS/fullrestores/082-14374/4BFDFFD2-985B-46A1-9444-D7EFB985F545/iPhone11,8_18.4_22E240_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone11,2 || $IDENTIFIER == iPhone11,4 || $IDENTIFIER == iPhone11,6 ]]; then
    ipsw_url="https://updates.cdn-apple.com/2025SpringFCS/fullrestores/082-13816/F8D156A2-DBE7-49A4-8C2C-6EF6F6776F06/iPhone11,2,iPhone11,4,iPhone11,6_18.4_22E240_Restore.ipsw"
elif [[ $IDENTIFIER == iPad11* ]]; then
    ipsw_url="https://updates.cdn-apple.com/2025SpringFCS/fullrestores/082-14949/21FC3275-F323-4DF7-B410-3C2703F200CB/iPad_Spring_2019_18.4_22E240_Restore.ipsw"
fi

}

ios175(){

ramdisk_dmg="090-24459-112.dmg"
if [[ $IDENTIFIER == iPhone12,8 ]]; then
    ipsw_url="https://updates.cdn-apple.com/2024SpringFCS/fullrestores/052-39310/C4EC1938-411B-4999-91AF-31AD24FDCE63/iPhone12,8_17.5_21F79_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone12,3 || $IDENTIFIER == iPhone12,5 ]]; then
    ipsw_url="https://updates.cdn-apple.com/2024SpringFCS/fullrestores/052-39300/4FE26628-C36C-4AC4-A941-8846700C5F39/iPhone12,3,iPhone12,5_17.5_21F79_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone12,1 ]]; then
    ipsw_url="https://updates.cdn-apple.com/2024SpringFCS/fullrestores/052-39253/2CBCD25D-6FE6-41AE-BA15-A5ECCABE2DAB/iPhone12,1_17.5_21F79_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone11,8 ]]; then
    ipsw_url="https://updates.cdn-apple.com/2024SpringFCS/fullrestores/052-39331/01B884E9-B6BA-493B-B9C2-A877A9F29360/iPhone11,8_17.5_21F79_Restore.ipsw"
elif [[ $IDENTIFIER == iPhone11,2 || $IDENTIFIER == iPhone11,4 || $IDENTIFIER == iPhone11,6 ]]; then
    ipsw_url="https://updates.cdn-apple.com/2024SpringFCS/fullrestores/052-39325/8BB623C4-E600-4BC0-A5F3-2416D0FF2369/iPhone11,2,iPhone11,4,iPhone11,6_17.5_21F79_Restore.ipsw"
elif [[ $IDENTIFIER == iPad11* ]]; then
    ipsw_url="https://updates.cdn-apple.com/2024SpringFCS/fullrestores/052-39324/51A41966-4F0F-4BFD-AD3E-F007C678327E/iPad_Spring_2019_17.5_21F79_Restore.ipsw"
fi

}

sshrd_build_a12(){

echo "Which iOS version for SSHRD would you like to make?"
echo "1. iOS 18.4"
echo "2. iOS 17.5"
#echo "3. iOS 16.4"
#echo "4. iOS 16.0 (do not use this ramdisk if device is on 16.4 or later)"
#echo "5. iOS 15.4 (do not use this ramdisk if device is on 16.4 or later)"
#echo "6. iOS 14.5 (do not use this ramdisk if device is on 16.4 or later)"
#echo "7. iOS 14.0 (do not use this ramdisk if device is on 16.4 or later)"
read -p "Please select an option (1-2): " version_option

sshrd_path="SSHRD/$IDENTIFIER"
mkdir -p $sshrd_path
echo "Fetching shsh blobs for iOS $LATEST_VERSION"
rm -rf "shsh"
mkdir -p shsh
mkdir -p tarwork
mkdir -p work
sudo ./bin/tsschecker -d $IDENTIFIER -s -e $ECID -i $LATEST_VERSION --save-path shsh -b

# Find the .shsh2 file in the shsh directory
SHSH_PATH=$(find shsh -type f -name "*.shsh2" | head -n 1)
if [[ -z "$SHSH_PATH" ]]; then
    echo "No SHSH file found in the shsh folder. Aborting"
    exit 1
fi
im4m="work/im4m"
./bin/img4tool -e -s $SHSH_PATH -m work/im4m
if [[ $version_option == 1 ]]; then
    VERSION="18.4"
    ios184
    key=""
elif [[ $version_option == 2 ]]; then
    VERSION="17.5"
    IBSS_KEY=$(grep "ibss-$VERSION:" "$KEY_FILE" | cut -d':' -f2 | xargs)
    key="-k $IBSS_KEY"
    ios175
else
    echo "Invalid option"
    exit 1
fi
curl -L -o work/ssh.tar.gz https://github.com/verygenericname/sshtars/raw/refs/heads/main/ssh.tar.gz
gzip -d work/ssh.tar.gz
( cd work && sudo ../bin/pzb -g $ramdisk_dmg $ipsw_url && sudo ../bin/pzb -g Firmware/$ramdisk_dmg.trustcache $ipsw_url && sudo ../bin/pzb -g Firmware/agx/$GFX $ipsw_url && sudo ../bin/pzb -g Firmware/ane/$ANE $ipsw_url && sudo ../bin/pzb -g Firmware/$IOFW $ipsw_url && sudo ../bin/pzb -g Firmware/all_flash/$DEVICETREE $ipsw_url && sudo ../bin/pzb -g Firmware/dfu/$IBSS $ipsw_url && sudo ../bin/pzb -g $KERNEL $ipsw_url )
./bin/img4 -i work/$IBSS -o work/iBSS.raw $key
./bin/iBootPatch -v -b "-v rd=md0 wdt=-1" work/iBSS.raw $sshrd_path/iBSS.patch
# kernel
./bin/img4tool -e work/$KERNEL -o work/kernel.raw
if [[ $version_option == 1 || $version_option == 2 ]]; then
    ./bin/Kernel64Patcher3 work/kernel.raw work/kernel.patch -ue
    ./bin/img4 -i work/kernel.patch -o $sshrd_path/kernel.img4 -M $im4m -A -T rkrn
else
    ./bin/img4 -i work/kernel.raw -o $sshrd_path/kernel.img4 -M $im4m -A -T rkrn
fi
# before ramdisk
./bin/img4 -i work/$GFX -o $sshrd_path/GFX.img4 -M $im4m
./bin/img4 -i work/$ANE -o $sshrd_path/ANE.img4 -M $im4m
./bin/img4 -i work/$IOFW -o $sshrd_path/SIO.img4 -M $im4m
./bin/img4 -i work/$DEVICETREE -o $sshrd_path/DeviceTree.img4 -M $im4m -T rdtr
# now it's real ramdisk prep
./bin/img4 -i work/$ramdisk_dmg -o work/ramdisk.dmg
hdiutil attach work/ramdisk.dmg -mountpoint rdwork
hdiutil create -size 210m -imagekey diskimage-class=CRawDiskImage -format UDZO -fs HFS+ -layout NONE -srcfolder rdwork -copyuid root work/ramdisk1.dmg
hdiutil detach -force rdwork
hdiutil attach work/ramdisk1.dmg -mountpoint rdwork
cd rdwork
tar -xvf ../work/ssh.tar
cd ..
hdiutil detach -force rdwork
./bin/img4 -i work/ramdisk1.dmg -o $sshrd_path/ramdisk.img4 -M $im4m -A -T rdsk
cd tarwork
tar -xvf ../work/ssh.tar
cd ..
find tarwork > work/list.txt
./bin/img4 -i work/$ramdisk_dmg.trustcache -o work/trustcache.raw
./bin/trustcache append work/trustcache.raw $(cat work/list.txt)
./bin/img4 -i work/trustcache.raw -o $sshrd_path/trustcache.img4 -M $im4m -A -T rtsc
# Done!
rm -rf work
rm -rf tarwork
echo "$VERSION" > SSHRD/$IDENTIFIER/version.txt
sleep 4
echo "SSH ramdisk is created successfully!"

}

connect_to_ssh(){

./bin/iproxy 2222 22 &>/dev/null &
./bin/sshpass -p 'alpine' ssh -o HostKeyAlgorithms=+ssh-rsa -o StrictHostKeyChecking=no -p2222 root@localhost "${1:-}"

}

create_fakevar_a12(){

echo "FakeVar will not activate normally. This functionality is not for an end-user."
echo "And we will not provide bypassing activation with this."
sleep 4
boot_dir="boot/$IDENTIFIER/fakevar"
mkdir -p $boot_dir
echo "fakevar" > boot/$ECID.txt 
./bin/iproxy 2222 22 &>/dev/null &
mkdir -p work
curl -L -o work/var.tar.xz https://github.com/khanhduytran0/khanhduytran0.github.io/raw/master/var.tar.xz
xz -d work/var.tar.xz
./bin/sshpass -p "alpine" ssh root@127.0.0.1 -p2222 -o StrictHostKeyChecking=no "/sbin/mount_apfs /dev/disk1s1 /mnt1 || true"
current_ios=$(./bin/sshpass -p "alpine" ssh root@127.0.0.1 -p2222 -o StrictHostKeyChecking=no "cat /mnt1/System/Library/CoreServices/SystemVersion.plist || true")
if [[ $current_ios == *27.* ]]; then
    echo "Unsupported!"
    exit 1
else
    ios184
fi
if [[ $IDENTIFIER == iPhone11* || $IDENTIFIER == iPhone12* || $IDENTIFIER == iPad11,2 || $IDENTIFIER == iPad11,4 ]]; then
    preboot="/dev/disk1s6"
    data="/dev/disk1s9"
else
    preboot="/dev/disk1s5"
    data="/dev/disk1s8"
fi
./bin/sshpass -p "alpine" ssh root@127.0.0.1 -p2222 -o StrictHostKeyChecking=no "/sbin/apfs_deletefs $data || true"
./bin/sshpass -p "alpine" ssh root@127.0.0.1 -p2222 -o StrictHostKeyChecking=no "/sbin/newfs_apfs -A -D -o role=r -v DataX /dev/disk0s1 || true"
( cd work && sudo ../bin/pzb -g Firmware/dfu/$IBSS $ipsw_url )
./bin/img4 -i work/$IBSS -o work/iBSS.raw
./bin/iBootPatch -v -b "-v" work/iBSS.raw work/iBSS.patch
./bin/iBootpatch3 work/iBSS.patch $boot_dir/iBSS.boot
./bin/sshpass -p "alpine" ssh root@127.0.0.1 -p2222 -o StrictHostKeyChecking=no "/sbin/mount_apfs $data /mnt2 || true"
./bin/sshpass -p "alpine" scp -P2222 work/var.tar root@localhost:/mnt2/var.tar
./bin/sshpass -p "alpine" ssh root@127.0.0.1 -p2222 -o StrictHostKeyChecking=no "tar -xvf /mnt2/var.tar -C /mnt2 || true"
./bin/sshpass -p "alpine" ssh root@127.0.0.1 -p2222 -o StrictHostKeyChecking=no "rm -rf /mnt2/var.tar || true"
./bin/sshpass -p "alpine" scp -P2222 hax/disabled.plist root@localhost:/mnt2/db/com.apple.xpc.launchd/disabled.plist
./bin/sshpass -p "alpine" ssh root@127.0.0.1 -p2222 -o StrictHostKeyChecking=no "/sbin/mount_apfs $preboot /mnt6 || true"
active=$(./bin/sshpass -p "alpine" ssh root@127.0.0.1 -p2222 -o StrictHostKeyChecking=no "cat /mnt6/active || true")
./bin/sshpass -p "alpine" scp -P2222 root@localhost:/mnt6/$active/usr/standalone/firmware/devicetree.img4 work/devicetree.img4
./bin/sshpass -p "alpine" scp -P2222 root@localhost:/mnt6/$active/System/Library/Caches/com.apple.kernelcaches/kernelcache work/kernelcache
./bin/img4tool -e work/devicetree.img4 -m work/im4m
./bin/img4tool -e work/devicetree.img4 -p work/devicetree.im4p
./bin/img4tool -e work/kernelcache -p work/kernelcache.im4p
./bin/img4tool -e work/kernelcache.im4p -o work/kernel.raw
./bin/img4tool -e work/devicetree.im4p -o work/devicetree.raw
curl -L -o bin/dtpatch.py https://github.com/pwnerblu/usbliter8-fun/raw/refs/heads/funny/work-27.0b4-n104/patch_dt2.py
python3 bin/dtpatch.py work/DeviceTree.raw -o work/DeviceTree.patch
./bin/dtree_patcher work/DeviceTree.patch work/DeviceTree.patch2 -d r
./bin/Kernel64Patcher3 work/kernel.raw work/kernel.patch -i
./bin/img4 -i work/DeviceTree.patch2 -o work/devicetred.img4 -M work/im4m -A -T dtre
./bin/img4 -i work/kernel.patch -o work/kernelcachd -M work/im4m -A -T krnl
./bin/sshpass -p "alpine" scp -P2222 work/devicetred.img4 root@localhost:/mnt6/$active/usr/standalone/firmware/devicetred.img4
./bin/sshpass -p "alpine" scp -P2222 work/kernelcachd root@localhost:/mnt6/$active/System/Library/Caches/com.apple.kernelcaches/kernelcachd
./bin/sshpass -p "alpine" ssh root@127.0.0.1 -p2222 -o StrictHostKeyChecking=no "/sbin/reboot || true" || true
echo "FakeVar is created! You can boot into FakeVar with Just Boot."
exit 0

}

sshrd_a12(){

if [[ $IDENTIFIER == NONE ]]; then
    main_menu
    return
elif [[ $IDENTIFIER == iPhone11* || $IDENTIFIER == iPhone12* || $IDENTIFIER == iPad11* ]]; then
    echo ""
else
    echo "Unsupported device"
    sleep 4
    main_menu
    return
fi

if [[ $dist == 3 || $dist == 4 ]]; then
    echo ""
else
    echo "surrealSSHRD requires macOS."
    exit 1
fi

echo "Welcome to surrealsshrd v1.0 beta"
echo "SSHtars are from SSHRD_Script: https://github.com/verygenericname/SSHRD_Script"
sshrd_path="SSHRD/$IDENTIFIER"
if [[ ! -d $sshrd_path ]] || [[ ! -f $sshrd_path/iBSS.patch ]] || [[ ! -f $sshrd_path/ramdisk.img4 ]] || [[ ! -f $sshrd_path/trustcache.img4 ]] || [[ ! -f $sshrd_path/GFX.img4 ]] || [[ ! -f $sshrd_path/ANE.img4 ]] || [[ ! -f $sshrd_path/SIO.img4 ]] || [[ ! -f $sshrd_path/DeviceTree.img4 ]] || [[ ! -f $sshrd_path/kernel.img4 ]]; then
    sshrd_build_a12
    sshrd_just_made=1
    make_ramdisk_again=0
else
    sshrd_just_made=0
fi
sshrdversion=$(cat $sshrd_path/version.txt)
if [[ $sshrdversion == 16.0* || $sshrdversion == 15.* || $sshrdversion == 14.* ]] && [[ $sshrd_just_made == 0 ]]; then
    echo "The ramdisk that currently exists for $IDENTIFIER is for $sshrdversion"
    echo "If your device is running 16.3.1 or lower, it may be okay to use this one."
    echo "If your device is on iOS 16.4 or later, do not boot this ramdisk. Create a ramdisk with at least iOS 16.4 as ramdisk version."
    read -p "Would you like to remake the ramdisk? (y/n): " remake_ramdisk_opt
    if [[ $remake_ramdisk_opt == Y || $remake_ramdisk_opt == y ]]; then
        make_ramdisk_again=1
    else
        make_ramdisk_again=0
    fi
elif [[ $sshrdversion == 17.* || $sshrdversion == 18.* ]] && [[ $sshrd_just_made == 0 ]]; then
    echo "The ramdisk that currently exists for $IDENTIFIER is for $sshrdversion"
    echo "If your device is running 16.4 or later, it may be okay to use this one."
    echo "If your device is on 16.3.1 and lower, it might be best to create a ramdisk for below iOS 16.4."
    read -p "Would you like to remake the ramdisk? (y/n): " remake_ramdisk_opt
    if [[ $remake_ramdisk_opt == Y || $remake_ramdisk_opt == y ]]; then
        make_ramdisk_again=1
    else
        make_ramdisk_again=0
    fi
fi
if [[ $make_ramdisk_again == 1 ]]; then
    sshrd_build_a12
fi
if [[ $IDENTIFIER == iPhone* ]]; then
    dfu_helper_a11
else
    dfu_helper
fi
pwn_device
LD_LIBRARY_PATH="lib" ./bin/primepwn $sshrd_path/iBSS.patch
sleep 6
echo "Checking if device is in Recovery mode"
MODE=$(./bin/irecovery -q 2>/dev/null | grep "^MODE:" | cut -d ':' -f2 | xargs) || true
if [[ $MODE == Recovery ]]; then
    echo "Device has been detected in Recovery mode."
else
    echo "Device not detected in Recovery. Exiting"
    exit 1
fi
ECID=$(./bin/irecovery -q | grep "^ECID:" | cut -d ':' -f2 | xargs)
irecovery -f $sshrd_path/ramdisk.img4
irecovery -c ramdisk
irecovery -f $sshrd_path/trustcache.img4
irecovery -c firmware
irecovery -f $sshrd_path/GFX.img4
irecovery -c firmware
irecovery -f $sshrd_path/ANE.img4
irecovery -c firmware
irecovery -f $sshrd_path/SIO.img4
irecovery -c firmware
irecovery -f $sshrd_path/DeviceTree.img4
irecovery -c devicetree
irecovery -f $sshrd_path/kernel.img4
irecovery -c bootx
echo "SSH ramdisk should now be booting! In a moment, you will connect to SSH session"
echo "Port: 2222 | Host: sftp://127.0.0.1 | User: root | Password: alpine"
echo "Keep in mind, mounting data partition may not work at the moment!"
sleep 12
echo "Options:"
echo "1. Create FakeVar (iOS 18+)"
echo "2. Connect to SSH"
echo "3. Exit"
read -p "Select an option (1-3): " option_ssh
if [[ $option_ssh == 1 ]]; then
    create_fakevar_a12
elif [[ $option_ssh == 2 ]]; then
    connect_to_ssh
fi


}

main_menu(){

clear
echo "$INFO_TEXT"
echo ""
echo "Options:"
echo ""
echo "1. Downgrade Options"
echo "2. Misc Utilities"
echo "3. surrealSSHRD (A12/A13)"
echo "4. Switch to main branch"
echo "5. Exit"
read -p "Please input an option (1-5): " option
if [[ $option == 1 ]]; then
    restore_utils
elif [[ $option == 2 ]]; then
    misc_utils
elif [[ $option == 3 ]]; then
    sshrd_a12
elif [[ $option == 4 ]]; then
    switch_to_main
elif [[ $option == 5 ]]; then
    echo "surrealra1n is exiting"
    exit 0
else
    echo "Invalid option. Exiting."
    exit 1
fi

}

main_menu

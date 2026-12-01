#!/bin/bash
set -euo pipefail

if [ "$EUID" -ne 0 ]; then
    echo "Please run with sudo:"
    echo "  sudo bash $0"
    exit 1
fi

RAW_BASE="https://raw.githubusercontent.com/SanketRohilla/ThinkPad-X1C6-Hackintosh/main"
REPO_ZIP="https://github.com/SanketRohilla/ThinkPad-X1C6-Hackintosh/archive/refs/heads/main.zip"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
WORK_DIR="$(mktemp -d /tmp/x1c6-postinstall.XXXXXX)"
DMG_MNT="$WORK_DIR/yogasmc_dmg"
EFI_MNT=""
EFI_WAS_MOUNTED=0
CONSOLE_USER="${SUDO_USER:-$(stat -f %Su /dev/console)}"

cleanup() {
    set +e
    if [ -d "$DMG_MNT" ]; then
        hdiutil detach "$DMG_MNT" -quiet 2>/dev/null || hdiutil detach "$DMG_MNT" -force -quiet 2>/dev/null || true
    fi
    if [ -n "$EFI_MNT" ] && [ "$EFI_WAS_MOUNTED" -eq 0 ]; then
        diskutil unmount "$EFI_MNT" >/dev/null 2>&1 || true
    fi
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

plist_mount_point() {
    diskutil info -plist "$1" 2>/dev/null | plutil -extract MountPoint raw -o - - 2>/dev/null || true
}

find_efi_mount() {
    local scope="$1"
    local mode="$2"
    local dev was_mnt mnt
    for dev in $(diskutil list "$scope" | awk '/EFI/ {print "/dev/" $NF}'); do
        mnt="$(plist_mount_point "$dev")"
        if [ "$mode" = "mounted" ]; then
            [ -n "$mnt" ] || continue
            was_mnt=1
        else
            [ -z "$mnt" ] || continue
            was_mnt=0
            diskutil mount "$dev" >/dev/null 2>&1 || continue
            mnt="$(plist_mount_point "$dev")"
        fi
        if [ -n "$mnt" ] && [ -f "$mnt/EFI/OC/config.plist" ]; then
            EFI_DEV="$dev"
            EFI_MNT="$mnt"
            EFI_WAS_MOUNTED="$was_mnt"
            return 0
        fi
        if [ "$was_mnt" -eq 0 ] && [ -n "$mnt" ]; then
            diskutil unmount "$mnt" >/dev/null 2>&1 || true
        fi
    done
    return 1
}

echo "=========================================================="
echo " ThinkPad X1C6 (Tahoe) Automated Post-Install"
echo "=========================================================="

# ----------------------------------------------------------
# 1. Check YogaSMC.kext in macOS + on active OpenCore EFI
#    (Never overwrites your existing config.plist SMBIOS)
# ----------------------------------------------------------
echo ""
echo "[1/3] Checking YogaSMC.kext..."
YOGA_LOADED=0
if kextstat 2>/dev/null | grep -i "YogaSMC" >/dev/null || \
   kmutil showloaded --list-only 2>/dev/null | grep -i "YogaSMC" >/dev/null; then
    YOGA_LOADED=1
    echo "[OK] YogaSMC.kext is already loaded in macOS."
else
    echo "[*] YogaSMC.kext is not loaded yet; checking your OpenCore EFI partition..."
fi

EFI_DEV=""
if ! find_efi_mount "internal" "mounted"; then
    if ! find_efi_mount "internal" "unmounted"; then
        find_efi_mount "all" "mounted" || find_efi_mount "all" "unmounted" || true
    fi
fi

NEED_REBOOT=0
if [ -n "$EFI_MNT" ]; then
    echo "[+] Found OpenCore EFI on $EFI_DEV ($EFI_MNT)"
    PLIST="$EFI_MNT/EFI/OC/config.plist"
    KEXT_DST="$EFI_MNT/EFI/OC/Kexts/YogaSMC.kext"

    if [ ! -d "$KEXT_DST" ]; then
        SRC_KEXT="$SCRIPT_DIR/EFI-Tahoe/OC/Kexts/YogaSMC.kext"
        if [ ! -d "$SRC_KEXT" ]; then
            echo "[*] Downloading YogaSMC.kext from GitHub..."
            curl -fsSL "$REPO_ZIP" -o "$WORK_DIR/repo.zip"
            ditto -xk "$WORK_DIR/repo.zip" "$WORK_DIR/repo"
            SRC_KEXT="$(find "$WORK_DIR/repo" -maxdepth 4 -type d -name "YogaSMC.kext" | grep "EFI-Tahoe" | head -n 1)"
        fi
        if [ -n "$SRC_KEXT" ] && [ -d "$SRC_KEXT" ]; then
            mkdir -p "$EFI_MNT/EFI/OC/Kexts"
            cp -R "$SRC_KEXT" "$KEXT_DST"
            echo "[OK] Installed YogaSMC.kext into $KEXT_DST (your SMBIOS was kept)."
            NEED_REBOOT=1
        else
            echo "[!] Could not locate YogaSMC.kext."
        fi
    else
        echo "[OK] YogaSMC.kext is already present in EFI/OC/Kexts."
    fi

    if grep -q "YogaSMC.kext" "$PLIST"; then
        IDX=0
        while /usr/libexec/PlistBuddy -c "Print :Kernel:Add:$IDX:BundlePath" "$PLIST" >/dev/null 2>&1; do
            BP="$(/usr/libexec/PlistBuddy -c "Print :Kernel:Add:$IDX:BundlePath" "$PLIST" 2>/dev/null || true)"
            if [ "$BP" = "YogaSMC.kext" ]; then
                EN="$(/usr/libexec/PlistBuddy -c "Print :Kernel:Add:$IDX:Enabled" "$PLIST" 2>/dev/null || true)"
                if [ "$EN" != "true" ]; then
                    cp "$PLIST" "$PLIST.bak_$(date +%Y%m%d_%H%M%S)"
                    /usr/libexec/PlistBuddy -c "Set :Kernel:Add:$IDX:Enabled true" "$PLIST"
                    echo "[OK] Enabled YogaSMC.kext in config.plist."
                    NEED_REBOOT=1
                else
                    echo "[OK] YogaSMC.kext is already enabled in config.plist."
                fi
                break
            fi
            IDX=$((IDX + 1))
        done
    else
        cp "$PLIST" "$PLIST.bak_$(date +%Y%m%d_%H%M%S)"
        IDX=0
        while /usr/libexec/PlistBuddy -c "Print :Kernel:Add:$IDX" "$PLIST" >/dev/null 2>&1; do
            IDX=$((IDX + 1))
        done
        /usr/libexec/PlistBuddy -c "Add :Kernel:Add:$IDX dict" "$PLIST"
        /usr/libexec/PlistBuddy -c "Add :Kernel:Add:$IDX:Arch string Any" "$PLIST"
        /usr/libexec/PlistBuddy -c "Add :Kernel:Add:$IDX:BundlePath string YogaSMC.kext" "$PLIST"
        /usr/libexec/PlistBuddy -c "Add :Kernel:Add:$IDX:Comment string YogaSMC.kext" "$PLIST"
        /usr/libexec/PlistBuddy -c "Add :Kernel:Add:$IDX:Enabled bool true" "$PLIST"
        /usr/libexec/PlistBuddy -c "Add :Kernel:Add:$IDX:ExecutablePath string Contents/MacOS/YogaSMC" "$PLIST"
        /usr/libexec/PlistBuddy -c "Add :Kernel:Add:$IDX:MaxKernel string" "$PLIST"
        /usr/libexec/PlistBuddy -c "Add :Kernel:Add:$IDX:MinKernel string" "$PLIST"
        /usr/libexec/PlistBuddy -c "Add :Kernel:Add:$IDX:PlistPath string Contents/Info.plist" "$PLIST"
        echo "[OK] Added YogaSMC.kext to config.plist."
        NEED_REBOOT=1
    fi
else
    echo "[!] Could not auto-detect an OpenCore EFI partition (skipping EFI check)."
fi

# ----------------------------------------------------------
# 2. Download & install YogaSMCNC.app + YogaSMCPane.prefPane
# ----------------------------------------------------------
echo ""
echo "[2/3] Installing YogaSMC app & System Settings pane..."
DMG_PATH="$SCRIPT_DIR/Post-Install/Apps/YogaSMC-App-Release.dmg"
if [ ! -f "$DMG_PATH" ]; then
    DMG_PATH="$WORK_DIR/YogaSMC-App-Release.dmg"
    curl -fsSL "$RAW_BASE/Post-Install/Apps/YogaSMC-App-Release.dmg" -o "$DMG_PATH"
fi
mkdir -p "$DMG_MNT"
hdiutil attach "$DMG_PATH" -nobrowse -readonly -mountpoint "$DMG_MNT" -quiet

APP_SRC="$(find "$DMG_MNT" -maxdepth 2 -name "*.app" -type d | head -n 1)"
if [ -n "$APP_SRC" ] && [ -d "$APP_SRC" ]; then
    APP_NAME="$(basename "$APP_SRC")"
    APP_DST="/Applications/$APP_NAME"
    killall "${APP_NAME%.app}" 2>/dev/null || true
    rm -rf "$APP_DST"
    cp -R "$APP_SRC" "$APP_DST"
    xattr -dr com.apple.quarantine "$APP_DST" 2>/dev/null || true
    echo "[OK] Installed $APP_DST"
    if [ -n "$CONSOLE_USER" ] && [ "$CONSOLE_USER" != "root" ]; then
        su -l "$CONSOLE_USER" -c "open '$APP_DST'" 2>/dev/null || true
    fi
else
    echo "[!] Warning: No .app bundle found inside YogaSMC-App-Release.dmg"
fi

PANE_SRC="$(find "$DMG_MNT" -maxdepth 2 -name "*.prefPane" -type d | head -n 1)"
if [ -n "$PANE_SRC" ] && [ -d "$PANE_SRC" ]; then
    PANE_NAME="$(basename "$PANE_SRC")"
    PANE_DST="/Library/PreferencePanes/$PANE_NAME"
    mkdir -p "/Library/PreferencePanes"
    rm -rf "$PANE_DST"
    cp -R "$PANE_SRC" "$PANE_DST"
    xattr -dr com.apple.quarantine "$PANE_DST" 2>/dev/null || true
    echo "[OK] Installed $PANE_DST"
fi

# ----------------------------------------------------------
# 3. Fix blank Apps.app on Tahoe (Apps-only Spotlight, no python3/CLT needed)
# ----------------------------------------------------------
echo ""
echo "[3/3] Fixing blank Apps.app launcher (Apps-only Spotlight)..."
for vol in "/Volumes/Untitled" "/Volumes/Macintosh HD" "/Volumes/Macintosh HD - Data"; do
    if [ -d "$vol" ]; then
        mdutil -i off "$vol" >/dev/null 2>&1 || true
    fi
done

mdutil -i on / /System/Volumes/Data

VOL_CFG="/System/Volumes/Data/.Spotlight-V100/VolumeConfiguration.plist"
for _ in $(seq 1 15); do
    [ -f "$VOL_CFG" ] && break
    sleep 1
done

if [ -f "$VOL_CFG" ]; then
    /usr/libexec/PlistBuddy -c "Print :Exclusions" "$VOL_CFG" >/dev/null 2>&1 || \
        /usr/libexec/PlistBuddy -c "Add :Exclusions array" "$VOL_CFG"

    EXISTING_EXCLUSIONS="$(/usr/libexec/PlistBuddy -c "Print :Exclusions" "$VOL_CFG" 2>/dev/null || true)"
    for target in \
        "/Users" "/Library" "/private" "/usr" "/opt" "/cores" \
        "/System/Volumes/Data/Users" "/System/Volumes/Data/Library" \
        "/System/Volumes/Data/private" "/System/Volumes/Data/Previous Content" \
        "/System/Volumes/Data/MobileSoftwareUpdate" "/System/Volumes/Data/usr" \
        "/System/Volumes/Data/opt" "/System/Volumes/Data/cores" \
        "/System/Volumes/Data/sw" "/System/Volumes/Data/pkg" \
        "/System/Volumes/Data/Volumes"; do
        if ! printf '%s\n' "$EXISTING_EXCLUSIONS" | grep -Fqx "    $target"; then
            /usr/libexec/PlistBuddy -c "Add :Exclusions: string '$target'" "$VOL_CFG" >/dev/null
        fi
    done
    echo "[OK] Spotlight exclusions saved to $VOL_CFG"
else
    echo "[!] Warning: $VOL_CFG not ready yet. Re-run in 30s if Apps.app is still blank."
fi

killall mds mds_stores 2>/dev/null || true
sleep 2
mdimport /Applications /System/Applications 2>/dev/null || true
mdutil -s / /System/Volumes/Data || true

echo ""
echo "=========================================================="
echo " All Done!"
if [ "$NEED_REBOOT" -eq 1 ] || [ "$YOGA_LOADED" -eq 0 ]; then
    echo " Reboot your ThinkPad once so YogaSMC.kext loads cleanly."
fi
echo "=========================================================="

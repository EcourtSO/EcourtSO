#!/bin/bash
set -o pipefail
umask 022

if [ "$EUID" -ne 0 ]; then
    echo -e "\e[31mPlease run this script as root (sudo bash Newinstall-fixed.sh)\e[0m"
    exit 1
fi

# === Global Setup ===
curdt=$(date +%d-%m-%Y)
bold_red="\e[1m\e[31m"
bold_green="\e[1m\e[32m"
reset="\e[0m"
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P) || exit 1
cd -- "$script_dir" || exit 1
log_file=$(mktemp "/var/log/newinstall-${curdt}-XXXXXX.log") || exit 1

log() {
    local message="$1"
    local print_to_shell="$2"
    local log_entry
    log_entry="$(date '+%Y-%m-%d %H:%M:%S') - $message"
    echo "$log_entry" >> "$log_file"
    if [ "$print_to_shell" == "true" ]; then
        echo "$log_entry"
    fi
}


# === Dependency Check ===
check_dependency() {
    local cmd
    for cmd in "$@"; do
        if ! command -v "$cmd" &> /dev/null; then
            echo -e "${bold_red}${cmd}${reset} could not be found, please install it."
            return 1
        fi
    done
}

# === Confirmation ===
confirm() {
    [[ "${quick_batch:-}" == yes ]] && return 0
    local response
    read -r -p "Are you sure you want to proceed? [y/N]: " response || return 1
    case "$response" in
        [yY][eE][sS]|[yY]) true ;;
        *) false ;;
    esac
}

# === Unzip Support Files ===
zip_files() {
    local required="${1:-}" staging archive
    local url=https://raw.githubusercontent.com/EcourtSO/EcourtSO/main/files.zip
    local expected_sha=dd2c9c6894db86eb881ce1e638b86a7898ad487fe724f88d34fb33d2560006b7
    if [[ -d ./files && ( -z "$required" || -r "./files/$required" ) ]]; then
        return 0
    fi

    check_dependency unzip || return 1
    staging=$(mktemp -d -- "$script_dir/.support.XXXXXX") || return 1
    archive="$script_dir/files.zip"

    if [[ ! -f "$archive" ]] || { [[ -n "$required" ]] &&
        ! unzip -Z1 "$archive" "files/$required" >/dev/null 2>&1; }; then
        archive="$staging/files.zip"
        log "Downloading support files from GitHub..." true
        if ! check_dependency wget sha256sum ||
            ! timeout 300s wget --no-config --https-only --no-verbose --tries=3 \
                --timeout=15 --output-document="$archive" -- "$url" ||
            ! printf '%s  %s\n' "$expected_sha" "$archive" | sha256sum --check --status; then
            rm -rf -- "$staging"
            log "Support download failed or its checksum did not match." true
            return 1
        fi
    fi

    if ! unzip -q "$archive" -d "$staging/extracted" ||
        [[ ! -d "$staging/extracted/files" ]]; then
        rm -rf -- "$staging"
        log "Could not extract the support files directory." true
        return 1
    fi

    if [[ -d ./files ]]; then
        # Fill in the requested file without replacing the existing support directory.
        if [[ ! -f "$staging/extracted/files/$required" ]] ||
            ! cp -n -- "$staging/extracted/files/$required" "./files/$required" ||
            [[ ! -r "./files/$required" ]]; then
            rm -rf -- "$staging"
            log "Could not recover $required from the support archive." true
            return 1
        fi
    elif ! mv -T -- "$staging/extracted/files" ./files; then
        rm -rf -- "$staging"
        log "Could not place the extracted support files." true
        return 1
    fi

    if [[ "$archive" == "$staging/files.zip" && ! -e ./files.zip ]]; then
        mv -n -- "$archive" ./files.zip || log "Could not cache files.zip." true
    fi
    rm -rf -- "$staging"
    log "Support files ready." true
}

install_local_debs() {
    local package
    for package in "$@"; do
        if [[ ! -f "$package" ]]; then
            log "Driver package missing: $package" true
            return 1
        fi
    done
    apt-get install -y "$@"
}

install_repository_key() {
    local url="$1" destination="$2" temporary
    [[ -s "$destination" ]] && return 0
    check_dependency wget gpg || return 1
    install -d -m 0755 /etc/apt/keyrings || return 1
    temporary=$(mktemp) || return 1
    if ! timeout 45s wget --no-config --https-only --no-verbose --tries=2 --timeout=15 --output-document=- -- "$url" | gpg --batch --dearmor > "$temporary" ||
        ! install -m 0644 "$temporary" "$destination"; then
        rm -f -- "$temporary"
        return 1
    fi
    rm -f -- "$temporary"
}

# === Task Functions ===
install_naps() {
    echo "Installing NAPS2..."
    confirm || return 0
    local keyring=/etc/apt/keyrings/naps2.gpg
    install_repository_key https://www.naps2.com/naps2-public.pgp "$keyring" || return 1
    printf 'deb [signed-by=%s] https://downloads.naps2.com ./\n' "$keyring" |
        install -m 0644 /dev/stdin /etc/apt/sources.list.d/naps2.list || return 1
    apt-get update && apt-get install -y naps2 || return 1
    log "NAPS2 installed successfully." true
}

install_epson() {
    echo "Installing Epson printer and scanner drivers..."
    confirm || return 0
    zip_files || return 1

    local bundle
    local -a printer=(./files/epson-inkjet-printer-escpr2_*.deb)
    local -a scanner=(./files/epsonscan2-bundle-*/install.sh)
    if (( ${#printer[@]} != 1 || ${#scanner[@]} != 1 )) ||
        [[ ! -f "${printer[0]}" || ! -f "${scanner[0]}" ]]; then
        log "Expected one Epson printer package and one extracted scanner bundle." true
        return 1
    fi

    bundle=${scanner[0]%/*}
    local printer_ready=no scanner_ready=no
    if [[ "${quick_batch:-}" == yes ]]; then
        if driver_packages_installed "${printer[0]}"; then
            printer_ready=yes
        fi
        if driver_packages_installed "$bundle"/core/*.deb "$bundle"/plugins/*.deb; then
            scanner_ready=yes
        fi
        if [[ "$printer_ready" == yes && "$scanner_ready" == yes ]]; then
            return 10
        fi
    fi
    apt-get update && apt-get install -y lsb lsb-core || return 1
    if [[ "$printer_ready" == no ]]; then
        install_local_debs "${printer[0]}" || return 1
    fi
    if [[ "$scanner_ready" == no ]]; then
        (cd -- "$bundle" && bash ./install.sh) || return 1
    fi
    log "Epson drivers installed. Existing ipp-usb package was preserved." true
}

install_fujitsu() {
    echo "Installing Fujitsu driver..."
    confirm || return 0
    zip_files || return 1
    local -a drivers=(./files/pfufs-ubuntu_*.deb)
    if [[ "${quick_batch:-}" == yes ]] && driver_packages_installed "${drivers[@]}"; then
        return 10
    fi
    install_local_debs "${drivers[@]}" || return 1
    log "Fujitsu driver installed." true
}

install_apps() {
    echo "📦 Installing basic required applications..."

    if ! confirm; then
        log "User cancelled basic app installation" true
        return 0
    fi

    local -a apps=(
        # System & networking
        openssh-server
        net-tools
        wget
        gnupg
        ca-certificates
        software-properties-common

        # Archive tools
        zip
        unzip
        p7zip-full
        rar
        unrar

        # Editors & utilities
        nano
        vim
        htop
        tree
        neofetch

        # Desktop essentials
        dolphin
        diodon
        goldendict
        goldendict-wordnet
        gparted
        vlc

        # Printing
        cups
        cups-client
        printer-driver-all
    )

    if [[ "${quick_batch:-}" == yes ]] && packages_installed "${apps[@]}"; then
        return 10
    fi

    log "Starting basic app installation" true

    if ! apt-get update; then
        log "apt update failed" true
        echo "❌ Failed to update package list"
        return 1
    fi

    if apt-get install -y "${apps[@]}"; then
        log "Basic applications installed successfully" true
        echo "✅ Basic system applications installed successfully"
    else
        log "Basic application installation failed" true
        echo "❌ Some applications failed to install"
        return 1
    fi
}

install_proxykey() {
    echo "Installing or updating ProxKey..."
    confirm || return 0
    zip_files && install_local_debs ./files/proxkey_ubantu.deb || return 1
    log "ProxKey installed." true
}

repair_anydesk() {
    echo "This will install AnyDesk if needed and restart its service."
    confirm || return 0
    if ! command -v anydesk >/dev/null 2>&1; then
        local keyring=/etc/apt/keyrings/anydesk.gpg
        install_repository_key https://keys.anydesk.com/repos/DEB-GPG-KEY "$keyring" || return 1
        if [[ ! -e /etc/apt/sources.list.d/anydesk.list ]]; then
            printf 'deb [signed-by=%s] https://deb.anydesk.com/ all main\n' "$keyring" |
                install -m 0644 /dev/stdin /etc/apt/sources.list.d/anydesk.list || return 1
        fi
        apt-get update && apt-get install -y anydesk || return 1
    fi

    systemctl restart anydesk && systemctl is-active --quiet anydesk || return 1
    log "AnyDesk service is running." true
}

setup_hotspot() {
    check_dependency nmcli || return 1
    echo "This enables auto-start for the Court hotspot and can disconnect Wi-Fi."
    confirm || return 0
    local interface password uuid profile='Court Hotspot'
    local devices
    devices=$(nmcli -t -f DEVICE,TYPE device status) || return 1
    interface=$(awk -F: '$2=="wifi" {print $1; exit}' <<< "$devices")
    if [[ -z "$interface" ]]; then
        log "No Wi-Fi interface found." true
        return 1
    fi

    read -rs -p "Enter hotspot password (8–63 characters): " password || return 1
    printf '\n'
    if (( ${#password} < 8 || ${#password} > 63 )); then
        log "Invalid hotspot password length." true
        return 1
    fi

    if ! uuid=$(nmcli -g connection.uuid connection show id "$profile" 2>/dev/null); then
        nmcli connection add type wifi ifname "$interface" con-name "$profile" \
            autoconnect no ssid Court || return 1
        uuid=$(nmcli -g connection.uuid connection show id "$profile") || return 1
    fi
    [[ "$uuid" =~ ^[[:xdigit:]-]{36}$ ]] || return 1

    nmcli connection modify uuid "$uuid" 802-11-wireless.mode ap \
        ipv4.method shared wifi-sec.key-mgmt wpa-psk wifi-sec.psk "$password" || return 1
    nmcli radio wifi on && nmcli connection up uuid "$uuid" &&
        nmcli connection modify uuid "$uuid" connection.autoconnect yes || return 1
    log "Court hotspot is active and configured to start automatically." true
}

brightness_menu() {
    local option
    printf '1. Brightness Controller (GUI)\n2. DDC/CI (CLI)\n3. Back\n'
    while read -r -p "Choose brightness option: " option; do
        case "$option" in
            1) brightness_controller_gui; return $? ;;
            2) brightness_control_ddc; return $? ;;
            3) return 0 ;;
            *) echo "Invalid option." ;;
        esac
    done
}

configure_brightness_ppa() (
    local codename fingerprint keyring source_file staging actual
    local repository=https://ppa.launchpadcontent.net/apandada1/brightness-controller/ubuntu
    fingerprint=4BDCA6FAF8BE2B807944B40C9E776C57AA2476B8
    keyring=/etc/apt/keyrings/newinstall-brightness.gpg
    source_file=/etc/apt/sources.list.d/newinstall-brightness.list

    codename=$(. /etc/os-release && [[ "$ID" == ubuntu ]] && printf '%s' "${VERSION_CODENAME:-}")
    case "$codename" in
        jammy) ;;
        *) log "This GUI installer supports Ubuntu 22.04. Use the DDC/CI option for other releases." true; return 1 ;;
    esac

    # Reuse an existing entry to avoid conflicting Signed-By settings.
    local file
    for file in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
        [[ -f "$file" && "$file" != "$source_file" ]] || continue
        if grep -Eq '^[[:space:]]*(deb[[:space:]]|URIs:[[:space:]]).*https?://ppa\.launchpad(content)?\.net/apandada1/brightness-controller/ubuntu' "$file"; then
            log "Using existing Brightness Controller APT source: $file" true
            return 0
        fi
    done

    check_dependency wget gpg || return 1
    staging=$(mktemp -d) || return 1
    trap 'rm -rf -- "$staging"' EXIT
    printf 'Checking Brightness Controller signing key...\n'
    if ! timeout 20s wget --no-config --https-only --no-verbose --tries=1 \
        --timeout=8 --output-document="$staging/key.asc" -- \
        "https://keyserver.ubuntu.com/pks/lookup?op=get&search=0x${fingerprint}"; then
        log "Could not reach the Ubuntu keyserver. Check Internet access or use DDC/CI." true
        return 1
    fi
    actual=$(gpg --homedir "$staging" --batch --with-colons --show-keys "$staging/key.asc" |
        awk -F: '$1 == "pub" {primary=1; next} $1 == "fpr" && primary {print $10; primary=0}') || return 1
    if [[ "$actual" != "$fingerprint" ]]; then
        log "Brightness Controller signing key fingerprint mismatch." true
        return 1
    fi
    gpg --homedir "$staging" --batch --dearmor -o "$staging/key.gpg" "$staging/key.asc" &&
        install -d -m 0755 /etc/apt/keyrings &&
        install -m 0644 "$staging/key.gpg" "$keyring" || return 1
    printf 'deb [signed-by=%s] %s %s main\n' "$keyring" "$repository" "$codename" > "$staging/source.list" &&
        install -m 0644 "$staging/source.list" "$source_file"
)

brightness_controller_gui() {
    local desktop_user="${SUDO_USER:-}"
    if ! command -v brightness-controller >/dev/null 2>&1; then
        echo "Install Brightness Controller from ppa:apandada1/brightness-controller?"
        confirm || return 0
        configure_brightness_ppa || return 1
        local -a apt_network=(-o Acquire::Retries=0 -o Acquire::http::Timeout=15 -o Acquire::https::Timeout=15)
        if ! apt-get "${apt_network[@]}" -o APT::Update::Error-Mode=any update ||
            ! apt-get "${apt_network[@]}" install -y brightness-controller; then
            log "APT could not install Brightness Controller. Check the repository error above or use DDC/CI." true
            return 1
        fi
        log "Brightness Controller GUI installed." true
    fi

    if [[ -z "$desktop_user" || "$desktop_user" == root || -z "${DISPLAY:-}" ]]; then
        echo "Open a terminal in your desktop session and run: brightness-controller"
        return 0
    fi

    check_dependency runuser brightness-controller || return 1
    local -a display_environment=("DISPLAY=$DISPLAY")
    if [[ -n "${XAUTHORITY:-}" ]]; then
        display_environment+=("XAUTHORITY=$XAUTHORITY")
    fi
    runuser -u "$desktop_user" -- env "${display_environment[@]}" brightness-controller
}

# --- Brightness Control via DDC/CI ---
brightness_control_ddc() {
    if ! command -v ddcutil &>/dev/null; then
        echo "DDC/CI brightness control requires ddcutil."
        confirm || return 0
        apt-get update && apt-get install -y ddcutil || return 1
    fi

    local reading current maximum option value
    while true; do
        reading=$(LC_ALL=C ddcutil getvcp 10) || return 1
        if [[ ! "$reading" =~ current[[:space:]]value[[:space:]]*=[[:space:]]*([0-9]+),[[:space:]]*max[[:space:]]value[[:space:]]*=[[:space:]]*([0-9]+) ]]; then
            log "Unable to read the display brightness." true
            return 1
        fi
        current=$((10#${BASH_REMATCH[1]}))
        maximum=$((10#${BASH_REMATCH[2]}))
        printf 'Brightness: %s/%s\n1. Increase (+10)\n2. Decrease (-10)\n3. Set custom\n4. Back\n' "$current" "$maximum"
        read -r -p "Choose option: " option || return 0

        case "$option" in
            1) value=$((current + 10)) ;;
            2) value=$((current - 10)) ;;
            3)
                read -r -p "Enter value (0–$maximum): " value || return 0
                if [[ ! "$value" =~ ^[0-9]{1,5}$ ]] || (( 10#$value > maximum )); then
                    echo "Invalid brightness value."
                    continue
                fi
                value=$((10#$value))
                ;;
            4) return 0 ;;
            *) echo "Invalid option."; continue ;;
        esac

        (( value < 0 )) && value=0
        (( value > maximum )) && value=$maximum
        ddcutil setvcp 10 "$value" || return 1
    done
}

install_canon() {
    local model="$1"
    echo "Installing Canon $model driver from the local bundle..."
    confirm || return 0
    local driver="./files/Canon_${model}.deb"
    zip_files || return 1
    if [[ "${quick_batch:-}" == yes ]] && driver_packages_installed "$driver"; then
        return 10
    fi
    install_local_debs "$driver" || return 1
    log "Canon $model driver installed." true
}

canon_model_from_usb() {
    local devices product_id model found=''
    devices=$(cat) || return 1
    while read -r product_id; do
        case "$product_id" in
            27b6|27b7|27b8) model=246 ;;
            2821|2822|2823) model=465 ;;
            *) continue ;;
        esac
        [[ -z "$found" || "$found" == "$model" ]] || return 1
        found=$model
    done < <(sed -nE 's/.*id 04a9:([[:xdigit:]]{4}).*/\1/p' <<< "${devices,,}")
    [[ -n "$found" ]] || return 1
    printf '%s\n' "$found"
}

install_canon_auto() {
    check_dependency lsusb || return 1
    local devices model
    devices=$(lsusb -d 04a9:) || {
        log "No Canon USB device detected." true
        return 1
    }
    echo "$devices"
    if ! model=$(canon_model_from_usb <<< "$devices"); then
        log "Unable to select one supported Canon driver. Choose the verified model manually." true
        return 1
    fi
    install_canon "$model"
}

reset_cups() {
    local config=/etc/cups/cupsd.conf default=/usr/share/cups/cupsd.conf.default backup
    echo "This replaces the current CUPS configuration and restarts printing."
    confirm || return 0
    check_dependency cupsd || return 1
    [[ -f "$config" && -f "$default" ]] || return 1
    cupsd -t -c "$default" || return 1

    backup=$(mktemp /etc/cups/cupsd.conf.backup.XXXXXX) || return 1
    cp -a -- "$config" "$backup" || return 1
    log "CUPS configuration backed up to $backup." true

    if ! cp -- "$default" "$config" || ! systemctl restart cups; then
        if cp -a -- "$backup" "$config" && systemctl restart cups; then
            log "CUPS reset failed. The prior configuration was restored." true
        else
            log "CUPS rollback failed. Backup: $backup" true
        fi
        return 1
    fi
    log "CUPS configuration reset and service restarted." true
}

health_summary() {
    [[ -t 1 && -n "${TERM:-}" ]] && clear
    echo "================== 🩺 SYSTEM HEALTH SUMMARY =================="
    echo "Date        : $(date)"
    echo "Hostname    : $(hostname)"
    echo "OS          : $(lsb_release -ds 2>/dev/null || cat /etc/os-release | grep PRETTY_NAME | cut -d= -f2)"
    echo "Kernel      : $(uname -r)"
    echo "---------------------------------------------------------------"

    # CPU Load
    echo "🧠 CPU Load : $(uptime | awk -F'load average:' '{ print $2 }')"

    # Memory Usage
    local free_mem
    free_mem=$(free -h | awk '/Mem:/ {print $3 "/" $2}')
    echo "💾 RAM Usage: $free_mem"

    # Disk Usage
    echo "📦 Disk Usage:"
    df -h / | awk 'NR==2 {print "   Used:", $3, "Free:", $4, "Usage:", $5}'

    # Network
    if ! command -v nmcli >/dev/null; then
        echo "🌐 Network  : State unavailable"
    elif LC_ALL=C nmcli -t -f STATE general status | grep -Ex 'connected( \(.*\))?' >/dev/null; then
        echo "🌐 Network  : Connected"
    else
        echo "🌐 Network  : Disconnected"
    fi

    # CUPS Service
    if systemctl is-active --quiet cups; then
        echo "🖨️ CUPS     : Running"
    else
        echo "🖨️ CUPS     : NOT running ⚠️"
    fi

    # USB Printer Detection
    if ! command -v lsusb >/dev/null; then
        echo "🔌 USB Dev  : State unavailable"
    elif lsusb | grep -iE "printer|canon|epson" >/dev/null; then
        echo "🔌 USB Dev  : Printer detected"
    else
        echo "🔌 USB Dev  : No printer detected"
    fi

    # Failed Services
    local failed_services
    if ! failed_services=$(systemctl --failed --no-legend --no-pager); then
        echo "🔥 Services : State unavailable"
    elif [[ -z "$failed_services" ]]; then
        echo "🔥 Services : No failed services"
    else
        printf "🔥 Failed services:\n%s\n" "$failed_services"
    fi

    echo "---------------------------------------------------------------"
    echo "📄 Log File : $log_file"
    echo "==============================================================="

    log "Health summary viewed" true
}


# ----------------------------
# Install LibreWriter Roznama Extension (.oxt)
# ----------------------------
install_librewriter_roznama_extension() {
    echo "Installing LibreWriter Roznama extension..."
    confirm || return 0

    local account="${SUDO_USER:-}" user_record user_id user_home extension_dir
    local extension filename=librewriter_roznama_extension.oxt
    if [[ -z "$account" || "$account" == root ]]; then
        read -r -p "Desktop username: " account || return 1
    fi
    user_record=$(getent passwd "$account") || return 1
    IFS=: read -r account _ user_id _ _ user_home _ <<< "$user_record"
    if [[ "$user_id" == 0 || ! -d "$user_home" ]]; then
        log "Select a non-root desktop user with an existing home directory." true
        return 1
    fi

    if [[ -r "$script_dir/$filename" ]]; then
        extension="$script_dir/$filename"
    else
        extension="$script_dir/files/$filename"
        if [[ ! -r "$extension" ]]; then
            zip_files "$filename" || log "Support archive unavailable. You can enter an extension path." true
        fi
    fi

    while [[ ! -f "$extension" || ! -r "$extension" || "${extension,,}" != *.oxt ]]; do
        printf 'Extension not found or unreadable: %s\n' "$extension"
        if ! read -r -p "Enter the full path to your trusted .oxt file (Enter to cancel): " extension ||
            [[ -z "$extension" ]]; then
            [[ "${quick_batch:-}" == yes ]] && return 11
            return 0
        fi
        if [[ "$extension" != /* ]]; then
            echo "Enter an absolute path starting with /."
            extension=''
        fi
    done
    if ! command -v unopkg >/dev/null 2>&1; then
        apt-get update && apt-get install -y libreoffice-writer || return 1
    fi
    check_dependency unopkg runuser || return 1

    if [[ "${quick_batch:-}" == yes ]] && roznama_registration "$extension" "$account" "$user_home"; then
        return 10
    fi

    extension_dir=$(mktemp -d) || return 1
    if ! install -m 0644 -- "$extension" "$extension_dir/${extension##*/}" ||
        ! chown -- "$account" "$extension_dir" ||
        ! (cd "$extension_dir" && runuser -u "$account" -- env HOME="$user_home" \
            unopkg add --force "./${extension##*/}"); then
        rm -rf -- "$extension_dir"
        return 1
    fi
    rm -rf -- "$extension_dir"
    if [[ "${quick_batch:-}" == yes ]] && ! roznama_registration "$extension" "$account" "$user_home"; then
        log "Could not verify Roznama registration for $account." true
        return 1
    fi
    log "Roznama extension installed for $account." true
}

# === Task Menu ===
tasks=(
    "Install Naps Scanner"
    "Install Only Epson Driver and Epson Scanner"
    "Install Fujitsu Scanner Driver"
    "Install other Ubuntu Apps (e.g.-Dictionary)"
    "Install/Update Proxykey for ubuntu"
    "Install or restart AnyDesk"
    "Setup Wi-Fi Hotspot (Auto-start)"
    "Brightness Control (GUI / CLI)"
    "Install Canon 246 Printer Driver (Local Package)"
    "Install Canon 465 Printer Driver (Local Package)"
    "Auto-detect Canon Printer (USB)"
    "Reset CUPS (Fix printing service)"
    "System Health Summary Report"
    "Install LibreWriter Roznama Extension"
)



execute_task() {
    case $1 in
        1) install_naps ;;
        2) install_epson ;;
        3) install_fujitsu ;;
        4) install_apps ;;
        5) install_proxykey ;;
        6) repair_anydesk ;;
        7) setup_hotspot ;;
        8) brightness_menu ;;
        9) install_canon 246 ;;
        10) install_canon 465 ;;
        11) install_canon_auto ;;
        12) reset_cups ;;
        13) health_summary ;;
        14) install_librewriter_roznama_extension ;;
        *) return 1 ;;
    esac
}

# === Quick Court PC Setup ===
quick_tasks=('Basic apps (includes OpenSSH server)' 'Roznama extension' 'Canon 246 driver' 'Canon 465 driver' 'Epson printer and scanner drivers' 'Fujitsu scanner driver')
failed_tasks=()
report_file=''

packages_installed() {
    local package status
    for package in "$@"; do
        status=$(dpkg-query -W -f='${Status}' "$package" 2>/dev/null) || return 1
        [[ "$status" == 'install ok installed' ]] || return 1
    done
}

driver_packages_installed() {
    local deb package
    for deb in "$@"; do
        [[ -f "$deb" ]] || return 1
        package=$(dpkg-deb -f "$deb" Package) || return 1
        packages_installed "$package" || return 1
    done
}

roznama_registration() {
    local extension="$1" account="$2" user_home="$3" identifier listing
    identifier=$(python3 - "$extension" <<'PY'
import sys
import xml.etree.ElementTree as ET
from zipfile import ZipFile

try:
    with ZipFile(sys.argv[1]) as extension:
        if "description.xml" not in extension.namelist():
            sys.exit(0)
        root = ET.fromstring(extension.read("description.xml"))
    for node in root:
        if node.tag.rsplit("}", 1)[-1] == "identifier" and node.get("value"):
            print(node.get("value"))
            break
except (OSError, ValueError, KeyError, ET.ParseError):
    sys.exit(2)
PY
    ) || return 2
    listing=$(runuser -u "$account" -- env LC_ALL=C HOME="$user_home" unopkg list 2>/dev/null) || return 2
    awk -v id="$identifier" -v file="${extension##*/}" '
        function check() { if (matched && registered) found=1 }
        $1 == "Identifier:" {check(); matched=(id != "" && $2 == id); registered=0}
        $1 == "URL:" && id == "" {
            url=$0
            sub(/^[[:space:]]*URL:[[:space:]]*/, "", url)
            gsub(/%20/, " ", url)
            count=split(url, parts, "/")
            matched=(parts[count] == file)
        }
        $1 == "is" && $2 == "registered:" && $3 == "yes" {registered=1}
        END {check(); exit !found}
    ' <<< "$listing"
}

run_quick_task() {
    local task="$1"
    local quick_batch=yes
    case "$task" in
        1) install_apps ;;
        2) install_librewriter_roznama_extension ;;
        3) install_canon 246 ;;
        4) install_canon 465 ;;
        5) install_epson ;;
        6) install_fujitsu ;;
        *) return 1 ;;
    esac
}

hardware_status() {
    local task="$1" printers scanners
    local -a checks=()
    if [[ "$task" == 3 || "$task" == 4 || "$task" == 5 ]]; then
        if command -v lpstat >/dev/null && printers=$(LC_ALL=C lpstat -p 2>/dev/null) &&
            [[ -n "$printers" ]]; then
            checks+=("CUPS queue(s) present; test print pending")
            printf '%s\n' "$printers" >&2
        else
            checks+=("No CUPS queue found; add the printer in Settings")
        fi
    fi
    if [[ "$task" == 5 || "$task" == 6 ]]; then
        if command -v scanimage >/dev/null &&
            scanners=$(timeout 20s scanimage -f '%d\n' 2>/dev/null) && [[ -n "$scanners" ]]; then
            checks+=("Scanner device(s) detected")
            printf '%s\n' "$scanners" >&2
        else
            checks+=("Scanner detection unavailable or no device found")
        fi
    fi
    local IFS='|'
    printf '%s' "${checks[*]}"
}

run_quick_tasks() {
    local task result status detail machine pending
    local -a batch=("$@")
    machine=$(hostname) || return 1
    if [[ -z "$report_file" ]]; then
        report_file=$(mktemp /var/log/court-pc-setup-XXXXXX.csv) || return 1
        printf 'timestamp,hostname,task,status,details\n' > "$report_file" || return 1
    fi

    for task in "${batch[@]}"; do
        local -a remaining=()
        for pending in "${failed_tasks[@]}"; do
            [[ "$pending" == "$task" ]] || remaining+=("$pending")
        done
        failed_tasks=("${remaining[@]}")
        result=0
        run_quick_task "$task" 2> >(tee -a "$log_file" >&2) || result=$?
        detail=''
        case "$result" in
            0) status='Installed' ;;
            10) status='Already installed' ;;
            11) status='Skipped'; detail='Required input was not supplied' ;;
            *) status='Failed'; detail="See $log_file"; failed_tasks+=("$task") ;;
        esac
        if [[ "$result" == 0 || "$result" == 10 ]]; then
            detail=$(hardware_status "$task")
        fi
        log "${quick_tasks[task-1]}: $status${detail:+ ($detail)}" true
        printf '%s,"%s","%s","%s","%s"\n' "$(date -Is)" "$machine" \
            "${quick_tasks[task-1]}" "$status" "$detail" >> "$report_file" || return 1
    done
    printf 'CSV report: %s\n' "$report_file"
}

quick_setup() {
    local os architecture devices canon_model selection task
    local -a suggested=(1 2) selected=()
    os=$(awk -F= '$1 == "PRETTY_NAME" {gsub(/^"|"$/, "", $2); print $2}' /etc/os-release)
    architecture=$(dpkg --print-architecture) || return 1
    printf 'System: %s (%s)\n' "$os" "$architecture"
    df -h "$script_dir" | tail -n 1
    if [[ -d ./files ]]; then
        echo 'Support files: extracted'
    elif [[ -f ./files.zip ]]; then
        echo 'Support files: local ZIP'
    else
        echo 'Support files: GitHub download required for local drivers and Roznama'
    fi

    if command -v lsusb >/dev/null && devices=$(lsusb); then
        printf 'USB devices:\n%s\n' "$devices"
        if [[ "$architecture" == amd64 ]]; then
            if canon_model=$(canon_model_from_usb <<< "$devices"); then
                case "$canon_model" in
                    246) suggested+=(3) ;;
                    465) suggested+=(4) ;;
                esac
            fi
            if [[ "${devices,,}" == *"04b8:"* ]]; then
                echo 'Epson USB device detected. Select 5 if it uses the bundled Epson drivers.'
            fi
            if [[ "${devices,,}" == *"04c5:"* ]]; then
                echo 'Fujitsu USB device detected. Select 6 if it uses the bundled scanner driver.'
            fi
        fi
    else
        echo 'USB detection unavailable. Select drivers manually.'
    fi

    for task in "${!quick_tasks[@]}"; do
        printf '%s. %s\n' "$((task + 1))" "${quick_tasks[task]}"
    done
    local IFS=$' \t\n'
    printf 'Suggested tasks: %s\n' "${suggested[*]}"
    read -r -p 'Press Enter for suggested tasks, enter numbers separated by spaces, or type q: ' selection || return 0
    [[ "$selection" == q ]] && return 0
    if [[ -z "$selection" ]]; then
        selected=("${suggested[@]}")
    else
        local -a requested
        read -r -a requested <<< "$selection"
        for task in "${requested[@]}"; do
            if [[ ! "$task" =~ ^[1-6]$ ]]; then
                echo 'Choose task numbers from 1 to 6.'
                return 1
            fi
            if [[ " ${selected[*]} " != *" $task "* ]]; then
                selected+=("$task")
            fi
        done
    fi
    (( ${#selected[@]} )) || return 0
    echo 'Selected tasks:'
    for task in "${selected[@]}"; do
        printf '  %s\n' "${quick_tasks[task-1]}"
    done
    confirm || return 0
    run_quick_tasks "${selected[@]}"
}

retry_failed() {
    if (( ${#failed_tasks[@]} == 0 )); then
        echo 'No failed Quick Setup tasks in this session.'
        return 0
    fi
    local task
    echo 'Retry these failed tasks:'
    for task in "${failed_tasks[@]}"; do
        printf '  %s\n' "${quick_tasks[task-1]}"
    done
    confirm || return 0
    run_quick_tasks "${failed_tasks[@]}"
}

view_report() {
    if [[ -n "$report_file" ]]; then
        cat -- "$report_file"
        printf '\nCSV report: %s\n' "$report_file"
    else
        echo 'Run Quick Setup to create a report for this session.'
    fi
}

individual_tasks() {
    local PS3="Select an individual task: " option index
    select option in "${tasks[@]}" "Back"; do
        case "$option" in
            Back) return 0 ;;
            '') echo "Invalid entry."; continue ;;
        esac
        for index in "${!tasks[@]}"; do
            [[ "${tasks[index]}" == "$option" ]] && break
        done
        if ! execute_task "$((index + 1))"; then
            log "Failed: $option" true
        fi
        read -r -p "Press Enter to return to the individual tasks..." || return 0
    done
}

# === Main ===
echo "Target system: Ubuntu 22.04 Desktop"
echo "Log: $log_file"
if ! zip_files; then
    log "Support files unavailable. Driver and extension options will retry when selected." true
fi

PS3="Select an option: "
select option in "Quick Court PC Setup" "Individual Tasks" "Retry Failed" "View Report" "Exit"; do
    case "$option" in
        "Quick Court PC Setup") quick_setup || log "Quick Setup could not complete." true ;;
        "Individual Tasks") individual_tasks ;;
        "Retry Failed") retry_failed || log "Retry could not complete." true ;;
        "View Report") view_report ;;
        Exit) break ;;
        *) echo "Invalid entry." ;;
    esac
done
exit 0

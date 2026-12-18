#!/usr/bin/env bash
# Credit: System Officer's, District Court, Pune
# Ubuntu 22.04 desktop maintenance menu
# Run: sudo bash Newinstall-Fixed.sh
set -o pipefail
umask 022

if (( EUID != 0 )); then
    echo "Run as root: sudo bash Newinstall-Fixed.sh" >&2
    exit 1
fi
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd) || exit 1
FILES_DIR="$SCRIPT_DIR/files"
LOG_DIR=/var/log/court-install
mkdir -p -- "$LOG_DIR" || exit 1
LOG_FILE="$LOG_DIR/install_$(date +%Y-%m-%d).log"
touch -- "$LOG_FILE" || exit 1
chmod 600 "$LOG_FILE"

# Show progress only on a terminal. Non-interactive output remains suitable for logs.
progress_line() {
    local percent="$1" label="$2" width=24 filled empty
    [[ -t 2 && ${TERM:-dumb} != dumb ]] || return 0
    [[ $percent =~ ^[0-9]+$ ]] || return 0
    percent=$((10#$percent))
    (( percent > 100 )) && percent=100
    filled=$(printf '%*s' "$((percent * width / 100))" '')
    empty=$(printf '%*s' "$((width - percent * width / 100))" '')
    filled=${filled// /#}
    empty=${empty// /-}
    printf '\r\033[2K\033[1;32m[%s%s] %3d%%\033[0m %.38s' \
        "$filled" "$empty" "$percent" "$label" >&2
}
progress_newline() {
    if [[ -t 2 && ${TERM:-dumb} != dumb ]]; then printf '\n' >&2; fi
}
apt_progress_reader() {
    local kind percent message whole last=""
    while IFS=: read -r kind _ percent message; do
        [[ $kind == dlstatus || $kind == pmstatus ]] || continue
        [[ $percent =~ ^[0-9]+([.][0-9]+)?$ ]] || continue
        whole=${percent%%.*}
        if [[ $kind == dlstatus ]]; then
            [[ $last == "download:$whole" ]] && continue
            progress_line "$whole" "APT download: $message"
            last="download:$whole"
        else
            [[ $last == "install:$whole" ]] && continue
            progress_line "$whole" "APT install: $message"
            last="install:$whole"
        fi
    done
}
run_apt_with_progress() (
    local reader status
    progress_line 0 "Starting APT"
    exec 3> >(apt_progress_reader)
    reader=$!
    apt-get -o APT::Status-Fd=3 "$@" >>"$LOG_FILE" 2>&1
    status=$?
    exec 3>&-
    wait "$reader" || true
    if (( status == 0 )); then
        progress_line 100 "APT command completed"
    else
        printf '\r\033[2KAPT command failed. See %s\n' "$LOG_FILE" >&2
        return "$status"
    fi
    progress_newline
)
print_credit() {
    if [[ -t 1 && ${TERM:-dumb} != dumb ]]; then
        printf '\n\033[1;30;102m  Credit: System Officer, District Court, Pune  \033[0m\n'
    else
        printf '\nCredit: System Officer, District Court, Pune\n'
    fi
}

log_message() {
    local line
    line="$(date '+%F %T') - $*"
    printf '%s\n' "$line" >> "$LOG_FILE"
    printf '%s\n' "$line"
}
confirm_action() {
    local reply
    read -r -p "Proceed? [y/N]: " reply || return 1
    [[ $reply == y || $reply == Y || $reply == yes || $reply == YES ]]
}
require_command() {
    local cmd
    for cmd in "$@"; do
        command -v "$cmd" >/dev/null 2>&1 || { log_message "Missing command: $cmd"; return 1; }
    done
}
run_logged() {
    local status command_name="$1"
    if [[ $1 == apt-get && -t 2 && ${TERM:-dumb} != dumb ]]; then
        shift
        run_apt_with_progress "$@"
        status=$?
    elif [[ $1 == curl && -t 2 && ${TERM:-dumb} != dumb ]]; then
        # Curl reports the real transfer percentage on stderr.
        "$@" --progress-bar --no-silent >>"$LOG_FILE"
        status=$?
    else
        "$@" >>"$LOG_FILE" 2>&1
        status=$?
    fi
    if (( status != 0 )); then
        log_message "Command failed ($status): $command_name. See $LOG_FILE"
    fi
    return "$status"
}
refresh_packages() {
    run_logged apt-get -o APT::Update::Error-Mode=any update
}
install_packages() {
    run_logged apt-get install -y "$@"
}
desktop_user() {
    local user="${SUDO_USER:-}"
    if [[ -z $user || $user == root ]]; then
        read -r -p "Desktop username: " user || return 1
    fi
    [[ $user != root && $user != *[!a-zA-Z0-9_-]* ]] && id "$user" >/dev/null 2>&1 || return 1
    printf '%s\n' "$user"
}
ensure_files() {
    [[ -d $FILES_DIR ]] && return 0
    local archive="$SCRIPT_DIR/files.zip" tmp
    if [[ ! -f $archive ]]; then
        log_message "Place the trusted files directory or files.zip beside this script."
        return 1
    fi
    log_message "Extracting local files.zip. Use only trusted driver archives."
    if ! command -v unzip >/dev/null 2>&1; then
        refresh_packages && install_packages unzip || return 1
    fi
    tmp=$(mktemp -d "$SCRIPT_DIR/.extract.XXXXXX") || return 1
    if ! run_logged unzip -q "$archive" -d "$tmp"; then
        rm -rf -- "$tmp"
        return 1
    fi
    if [[ ! -d $tmp/files ]]; then
        log_message "Archive must contain a top-level files directory."
        rm -rf -- "$tmp"
        return 1
    fi
    if ! mv -T -- "$tmp/files" "$FILES_DIR"; then
        rm -rf -- "$tmp"
        return 1
    fi
    rm -rf -- "$tmp"
}
install_deb() {
    local deb="$1"
    [[ -f $deb ]] || { log_message "Missing driver: $deb"; return 1; }
    run_logged apt-get install -y "$deb"
}
prepare_local_files() {
    if [[ ! -d $FILES_DIR && -f $SCRIPT_DIR/files.zip ]]; then
        ensure_files || log_message "Local archive unavailable; trying GitHub"
    fi
}

# Download a pinned Git blob from the project repository into a temporary directory.
download_project_file() {
    local name="$1" expected="$2" output="$3" actual
    if ! command -v curl >/dev/null 2>&1; then
        refresh_packages && install_packages curl ca-certificates || return 1
    fi
    run_logged curl -fsSL --retry 2 --proto '=https' --proto-redir '=https' \
        "https://raw.githubusercontent.com/EcourtSO/EcourtSO/main/files/$name" -o "$output" || return 1
    actual=$( { printf 'blob %s\0' "$(stat -c %s -- "$output")"; cat -- "$output"; } | sha1sum )
    actual=${actual%% *}
    [[ $actual == "$expected" ]] || { log_message "Git blob checksum mismatch: $name"; return 1; }
    chmod 644 "$output"
}

install_project_deb() (
    local name="$1" hash="$2" tmp
    prepare_local_files
    if [[ -f $FILES_DIR/$name ]]; then
        install_deb "$FILES_DIR/$name"
        return
    fi
    tmp=$(mktemp -d) || return 1
    trap 'rm -rf -- "$tmp"' EXIT
    chmod 755 "$tmp" || return 1
    log_message "Downloading $name from GitHub"
    download_project_file "$name" "$hash" "$tmp/$name" || return 1
    refresh_packages && install_deb "$tmp/$name"
)

install_naps() {
    confirm_action || return 125
    refresh_packages && install_packages ca-certificates curl gnupg || return 1
    local key=/etc/apt/keyrings/naps2.gpg tmp
    mkdir -p /etc/apt/keyrings || return 1
    tmp=$(mktemp) || return 1
    if ! run_logged curl -fsSL https://www.naps2.com/naps2-public.pgp -o "$tmp" ||
       ! gpg --batch --yes --dearmor -o "$key.new" "$tmp"; then
        rm -f -- "$tmp" "$key.new"
        log_message "NAPS2 key download failed"
        return 1
    fi
    rm -f -- "$tmp"
    mv -f -- "$key.new" "$key" || return 1
    chmod 644 "$key"
    printf 'deb [signed-by=%s] https://downloads.naps2.com ./\n' "$key" > /etc/apt/sources.list.d/naps2.list
    refresh_packages && install_packages naps2 && log_message "NAPS2 installed"
}
install_epson_local() {
    local -a drivers bundles
    shopt -s nullglob
    drivers=("$FILES_DIR"/epson-inkjet-printer-escpr2_*.deb)
    bundles=("$FILES_DIR"/epsonscan2-bundle-*)
    shopt -u nullglob
    local driver bundle
    if (( ${#drivers[@]} == 0 && ${#bundles[@]} == 0 )); then
        log_message "No Epson driver or scanner bundle found"
        return 1
    fi
    for driver in "${drivers[@]}"; do install_deb "$driver" || return 1; done
    for bundle in "${bundles[@]}"; do
        if [[ -f $bundle && $bundle == *.deb ]]; then
            install_deb "$bundle" || return 1
        elif [[ -d $bundle && -f $bundle/install.sh ]]; then
            (cd -- "$bundle" && run_logged bash ./install.sh) || return 1
        else
            log_message "Extract scanner bundle first and place its directory under files: $bundle"
            return 1
        fi
    done
    log_message "Epson installation completed"
}
install_epson() (
    confirm_action || return 125
    prepare_local_files
    if compgen -G "$FILES_DIR/epson-inkjet-printer-escpr2_*.deb" >/dev/null ||
       compgen -G "$FILES_DIR/epsonscan2-bundle-*" >/dev/null; then
        install_epson_local
        return
    fi
    if ! command -v curl >/dev/null 2>&1; then
        refresh_packages && install_packages curl ca-certificates || return 1
    fi
    local tmp base name path expected actual i
    local -a paths=(
        "epson-inkjet-printer-escpr2_1.2.3-1_amd64.deb"
        "epsonscan2-bundle-6.7.61.0.x86_64.deb/core/epsonscan2_6.7.61.0-1_amd64.deb"
        "epsonscan2-bundle-6.7.61.0.x86_64.deb/plugins/epsonscan2-non-free-plugin_1.0.0.6-1_amd64.deb"
    )
    local -a hashes=(00b9fde11bd42356f0453bd9d27af56da1291fd9
        4d1465fa8b4620228e27541c62432731db4e465d
        96f3a070b634ae2d35cebfc72bf34521c9f0d7ad)
    [[ $(dpkg --print-architecture) == amd64 ]] || {
        log_message "Epson packages require amd64"; return 1;
    }
    tmp=$(mktemp -d) || return 1
    trap 'rm -rf -- "$tmp"' EXIT
    chmod 755 "$tmp" || return 1
    base=https://raw.githubusercontent.com/EcourtSO/EcourtSO/main/files
    for i in "${!paths[@]}"; do
        path="${paths[i]}"
        name=${path##*/}
        expected="${hashes[i]}"
        log_message "Downloading Epson package: $name"
        run_logged curl -fsSL --retry 2 --proto '=https' --proto-redir '=https' \
            "$base/$path" -o "$tmp/$name" || return 1
        actual=$( { printf 'blob %s\0' "$(stat -c %s -- "$tmp/$name")"; cat -- "$tmp/$name"; } | sha1sum )
        actual=${actual%% *}
        [[ $actual == "$expected" ]] || { log_message "Epson checksum mismatch: $name"; return 1; }
        chmod 644 "$tmp/$name" || return 1
    done
    refresh_packages && install_packages \
        "$tmp/epson-inkjet-printer-escpr2_1.2.3-1_amd64.deb" \
        "$tmp/epsonscan2_6.7.61.0-1_amd64.deb" \
        "$tmp/epsonscan2-non-free-plugin_1.0.0.6-1_amd64.deb" &&
        log_message "Epson printer and scanner packages installed"
)

install_fujitsu() (
    confirm_action || return 125
    prepare_local_files
    local -a drivers
    shopt -s nullglob
    drivers=("$FILES_DIR"/pfufs-ubuntu_*.deb)
    shopt -u nullglob
    if (( ${#drivers[@]} == 1 )); then
        install_deb "${drivers[0]}"
        return
    elif (( ${#drivers[@]} > 1 )); then
        log_message "Multiple local Fujitsu drivers found. Keep one pfufs-ubuntu_*.deb."
        return 1
    fi
    [[ $(dpkg --print-architecture) == amd64 ]] || {
        log_message "Fujitsu driver requires amd64"; return 1;
    }
    if ! command -v curl >/dev/null 2>&1; then
        refresh_packages && install_packages curl ca-certificates || return 1
    fi
    local tmp deb actual
    tmp=$(mktemp -d) || return 1
    trap 'rm -rf -- "$tmp"' EXIT
    chmod 755 "$tmp" || return 1
    deb="$tmp/pfufs-ubuntu_2.8.0_amd64.deb"
    log_message "Downloading Fujitsu scanner driver from GitHub"
    run_logged curl -fsSL --retry 2 --proto '=https' --proto-redir '=https' \
        https://raw.githubusercontent.com/EcourtSO/EcourtSO/main/files/pfufs-ubuntu_2.8.0_amd64.deb \
        -o "$deb" || return 1
    actual=$( { printf 'blob %s\0' "$(stat -c %s -- "$deb")"; cat -- "$deb"; } | sha1sum )
    actual=${actual%% *}
    [[ $actual == 73d087e48a54fde6eae7a29aaca52e2cc563a928 ]] || {
        log_message "Fujitsu driver checksum mismatch"; return 1;
    }
    chmod 644 "$deb" || return 1
    refresh_packages && install_deb "$deb" && log_message "Fujitsu driver installed"
)

install_apps() {
    confirm_action || return 125
    refresh_packages || return 1
    local -a apps=(openssh-server net-tools curl wget gnupg ca-certificates software-properties-common
        zip unzip p7zip-full unrar nano vim htop tree neofetch dolphin diodon goldendict
        goldendict-wordnet gparted vlc cups cups-client printer-driver-all usbutils)
    install_packages "${apps[@]}" || {
        log_message "Bulk install failed. Trying packages individually."
        local pkg failed=0
        for pkg in "${apps[@]}"; do
            install_packages "$pkg" || ((failed+=1))
        done
        (( failed == 0 )) || { log_message "Some packages failed ($failed)."; return 1; }
    }
    log_message "Basic applications installed"
}
install_proxykey() {
    confirm_action || return 125
    install_project_deb proxkey_ubantu.deb 1b23971bde8312ad721d7e8e327dc339f052e257 &&
        log_message "Proxykey installed"
}
repair_anydesk() {
    confirm_action || return 125
    if ! command -v anydesk >/dev/null 2>&1; then
        require_command curl gpg || return 1
        local key=/etc/apt/keyrings/anydesk.gpg tmp
        mkdir -p /etc/apt/keyrings || return 1
        tmp=$(mktemp) || return 1
        if ! curl -fsSL https://keys.anydesk.com/repos/DEB-GPG-KEY -o "$tmp" ||
           ! gpg --batch --yes --dearmor -o "$key.new" "$tmp"; then
            rm -f -- "$tmp" "$key.new"
            log_message "AnyDesk key download failed"
            return 1
        fi
        rm -f -- "$tmp"
        mv -f -- "$key.new" "$key" || return 1
        chmod 644 "$key"
        printf 'deb [signed-by=%s] https://deb.anydesk.com/ all main\n' "$key" > /etc/apt/sources.list.d/anydesk.list
        refresh_packages && install_packages anydesk || return 1
    fi
    run_logged systemctl enable --now anydesk && run_logged systemctl restart anydesk || return 1
    log_message "AnyDesk service restarted; existing identity and settings preserved"
}
setup_hotspot() {
    require_command nmcli || return 1
    log_message "Hotspot may disconnect the selected Wi-Fi adapter from its current network."
    confirm_action || return 125
    local iface password
    iface=$(nmcli -t -f DEVICE,TYPE device status | awk -F: '$2=="wifi" {print $1; exit}')
    [[ -n $iface ]] || { log_message "No Wi-Fi adapter found"; return 1; }
    if nmcli connection show id Court-Hotspot >/dev/null 2>&1; then
        log_message "Court-Hotspot already exists. Activating existing profile."
        run_logged nmcli connection up id Court-Hotspot
        return
    fi
    local LC_ALL=C
    read -r -s -p "Hotspot password (8-63 printable ASCII characters): " password || return 1
    printf '\n'
    [[ $password =~ ^[[:print:]]{8,63}$ ]] || { log_message "Invalid password"; return 1; }
    run_logged nmcli connection add type wifi ifname "$iface" con-name Court-Hotspot ssid Court || return 1
    # Do not log the password.
    if ! nmcli connection modify id Court-Hotspot 802-11-wireless.mode ap \
        ipv4.method shared wifi-sec.key-mgmt wpa-psk wifi-sec.psk "$password" \
        connection.autoconnect yes >>"$LOG_FILE" 2>&1; then
        nmcli connection delete id Court-Hotspot >>"$LOG_FILE" 2>&1
        log_message "Hotspot configuration failed"
        return 1
    fi
    unset password
    run_logged nmcli connection up id Court-Hotspot && log_message "Hotspot enabled"
}
install_brightness_gui() {
    confirm_action || return 125
    refresh_packages && install_packages software-properties-common python3-gi || return 1
    run_logged add-apt-repository -y ppa:apandada1/brightness-controller || return 1
    refresh_packages && install_packages brightness-controller || return 1
    local user uid home desktop
    user=$(desktop_user) || return 1
    uid=$(id -u "$user") || return 1
    home=$(getent passwd "$user" | cut -d: -f6)
    desktop=$(dpkg -L brightness-controller | grep -E '^/usr/share/applications/[^/]+[.]desktop$' | head -n1)
    [[ -n $desktop && -S /run/user/$uid/bus ]] || {
        log_message "Installed. Add to favourites from an active GNOME desktop."
        return 0
    }
    if run_logged sudo -u "$user" env HOME="$home" XDG_RUNTIME_DIR="/run/user/$uid" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
        /usr/bin/python3 - "${desktop##*/}" <<'PYTHON'
import sys
from gi.repository import Gio
settings = Gio.Settings.new("org.gnome.shell")
apps = settings.get_strv("favorite-apps")
if sys.argv[1] not in apps:
    apps.append(sys.argv[1])
    if not settings.set_strv("favorite-apps", apps):
        sys.exit(1)
    Gio.Settings.sync()
PYTHON
    then
        log_message "Brightness Controller installed and added to favourites"
    else
        log_message "Installed, but could not update GNOME favourites"
        return 1
    fi
}
ddc_brightness() {
    if ! command -v ddcutil >/dev/null 2>&1; then
        confirm_action || return 125
        refresh_packages && install_packages ddcutil || return 1
    fi
    local choice current value
    while true; do
        printf '\nDDC/CI brightness\n1. Increase\n2. Decrease\n3. Custom\n4. Back\n'
        read -r -p "Select: " choice || return 0
        case "$choice" in
            1|2)
                current=$(ddcutil getvcp 10 --terse 2>>"$LOG_FILE" | awk '/^VCP 10 C/ {print $4; exit}')
                [[ $current =~ ^[0-9]+$ ]] || { log_message "Cannot read brightness"; continue; }
                if [[ $choice == 1 ]]; then value=$((10#$current + 10)); else value=$((10#$current - 10)); fi
                (( value < 0 )) && value=0
                (( value > 100 )) && value=100
                ;;
            3)
                read -r -p "Brightness 0-100: " value || return 0
                if [[ ! $value =~ ^[0-9]{1,3}$ ]]; then echo "Invalid value"; continue; fi
                if (( 10#$value > 100 )); then echo "Invalid value"; continue; fi
                value=$((10#$value))
                ;;
            4) return 0 ;;
            *) echo "Invalid selection"; continue ;;
        esac
        run_logged ddcutil setvcp 10 "$value" || true
    done
}
install_canon_package() {
    local model="$1"
    case "$model" in 246|465) ;; *) return 1 ;; esac
    [[ $(dpkg --print-architecture) == amd64 ]] || {
        log_message "Canon UFR II package requires amd64"; return 1;
    }
    install_project_deb "Canon_$model.deb" 85f731a7ea0ea530bcf6fc0dc33a9404146e13a2
}
install_canon() {
    confirm_action || return 125
    install_canon_package "$1" && log_message "Canon UFR II package installed"
}
canon_auto() {
    confirm_action || return 125
    if ! command -v lsusb >/dev/null 2>&1; then
        refresh_packages && install_packages usbutils || return 1
    fi
    local devices description model
    devices=$(lsusb -d 04a9:) || return 1
    [[ -n $devices ]] || { log_message "No Canon USB device found"; return 1; }
    printf '%s\n' "$devices"
    description=$(printf '%s\n' "$devices" | sed -E 's/^.*ID [[:xdigit:]]{4}:[[:xdigit:]]{4}[[:space:]]*//')
    if [[ $description =~ (^|[^0-9])246([^0-9]|$) && ! $description =~ (^|[^0-9])465([^0-9]|$) ]]; then
        model=246
    elif [[ $description =~ (^|[^0-9])465([^0-9]|$) && ! $description =~ (^|[^0-9])246([^0-9]|$) ]]; then
        model=465
    else
        printf 'Select model 246 or 465, or press Enter to cancel: '
        read -r model || return 1
        [[ -n $model ]] || return 125
    fi
    [[ $model == 246 || $model == 465 ]] || { log_message "Invalid Canon model"; return 1; }
    install_canon_package "$model" && log_message "Canon UFR II package installed"
}
reset_cups() {
    local backup
    log_message "This resets CUPS configuration. Existing printer queues may be affected."
    confirm_action || return 125
    [[ -f /usr/share/cups/cupsd.conf.default ]] || { log_message "Default CUPS config missing"; return 1; }
    backup="/etc/cups/cupsd.conf.bak.$(date +%Y%m%d-%H%M%S).$$"
    if [[ -f /etc/cups/cupsd.conf ]]; then
        cp -a /etc/cups/cupsd.conf "$backup" || return 1
        log_message "Saved backup: $backup"
    fi
    cp /usr/share/cups/cupsd.conf.default /etc/cups/cupsd.conf || return 1
    if command -v cupsd >/dev/null && ! run_logged cupsd -t; then
        [[ ! -f $backup ]] || cp -a "$backup" /etc/cups/cupsd.conf
        log_message "Invalid CUPS configuration; restored backup if available"
        return 1
    fi
    run_logged systemctl restart cups && log_message "CUPS restarted"
}
health_summary() {
    printf '\nSystem health summary\nDate: %s\nHost: %s\n' "$(date)" "$(hostname)"
    grep '^PRETTY_NAME=' /etc/os-release || true
    uname -r
    uptime
    free -h
    df -h /
    if command -v nmcli >/dev/null; then nmcli general status; fi
    systemctl is-active cups || true
    if command -v lsusb >/dev/null; then lsusb; fi
    systemctl --failed --no-pager || true
    printf 'Log: %s\n' "$LOG_FILE"
}
install_roznama() (
    confirm_action || return 125
    prepare_local_files
    local ext="$FILES_DIR/librewriter_roznama_extension.oxt" user home tmp="" actual
    user=$(desktop_user) || return 1
    home=$(getent passwd "$user" | cut -d: -f6)
    [[ -n $home && -d $home ]] || { log_message "Desktop home directory not found"; return 1; }
    if ! command -v unopkg >/dev/null 2>&1; then
        refresh_packages && install_packages libreoffice-writer || return 1
    fi
    require_command unopkg || return 1
    if [[ ! -f $ext ]]; then
        if ! command -v curl >/dev/null 2>&1; then
            refresh_packages && install_packages curl ca-certificates || return 1
        fi
        tmp=$(mktemp -d) || return 1
        trap 'rm -rf -- "$tmp"' EXIT
        chmod 755 "$tmp" || return 1
        ext="$tmp/librewriter_roznama_extension.oxt"
        log_message "Downloading Roznama extension from GitHub"
        run_logged curl -fsSL --retry 2 --proto '=https' --proto-redir '=https' \
            https://raw.githubusercontent.com/EcourtSO/EcourtSO/main/files/librewriter_roznama_extension.oxt \
            -o "$ext" || return 1
        actual=$( { printf 'blob %s\0' "$(stat -c %s -- "$ext")"; cat -- "$ext"; } | sha1sum )
        actual=${actual%% *}
        if [[ $actual != 722564e308627289fa69ec93dadbcfe0a0bffe10 ]]; then
            log_message "Roznama extension Git blob checksum mismatch"
            return 1
        fi
        chmod 644 "$ext" || return 1
    fi
    if [[ -z $tmp ]]; then
        tmp=$(mktemp -d) || return 1
        trap 'rm -rf -- "$tmp"' EXIT
        chmod 755 "$tmp" && install -m 644 -- "$ext" "$tmp/librewriter_roznama_extension.oxt" || return 1
        ext="$tmp/librewriter_roznama_extension.oxt"
    fi
    (cd "$home" && run_logged sudo -u "$user" env HOME="$home" unopkg add --force "$ext") &&
        log_message "Roznama extension installed for $user"
)

install_font_manager() {
    if [[ ${1:-} != --confirmed ]]; then confirm_action || return 125; fi
    if ! command -v add-apt-repository >/dev/null 2>&1; then
        refresh_packages && install_packages software-properties-common || return 1
    fi
    run_logged add-apt-repository -y -n ppa:font-manager/staging || return 1
    refresh_packages && install_packages font-manager &&
        log_message "Font Manager installed"
}

install_godrej_layout() (
    local tmp actual
    local url=https://raw.githubusercontent.com/EcourtSO/EcourtSO/main/Font/Goedrej/mr-godrejmar.mim
    local expected=7dbca0ccbfa9578b7d43dd7f6605fd84c00af042
    local target=/usr/share/m17n/mr-godrejmr.mim
    if ! getent passwd www-data >/dev/null || ! getent group www-data >/dev/null; then
        log_message "www-data user or group missing"
        return 1
    fi
    tmp=$(mktemp) || return 1
    trap 'rm -f -- "$tmp"' EXIT
    if ! run_logged curl -fsSL --retry 2 --proto '=https' --proto-redir '=https' "$url" -o "$tmp"; then
        log_message "Godrej layout download failed"
        return 1
    fi
    actual=$( { printf 'blob %s\0' "$(stat -c %s -- "$tmp")"; cat -- "$tmp"; } | sha1sum )
    actual=${actual%% *}
    if [[ $actual != "$expected" ]]; then
        log_message "Godrej layout Git blob checksum mismatch"
        return 1
    fi
    mkdir -p /usr/share/m17n || return 1
    log_message "Installing requested world-writable layout owned by www-data"
    run_logged install -o www-data -g www-data -m 0777 -- "$tmp" "$target" || return 1
    log_message "Godrej layout installed: $target"
)

install_court_fonts() (
    if [[ ${1:-} != --confirmed ]]; then confirm_action || return 125; fi
    refresh_packages && install_packages ibus-m17n || return 1
    log_message "ibus-m17n installed"
    local name src dir encoded tmp actual i dest=/usr/local/share/fonts/court
    local failed=0 installed=0
    local base=https://raw.githubusercontent.com/EcourtSO/EcourtSO/main/Font/Addl%20Required%20Font
    local -a fonts=("CharterBT-Roman.otf" "Kruti_dev55.TTF" "Kruti_dev56.TTF"
        "Lohit Marathi Regular.ttf" "Lohit-Devanagari.ttf")
    # Git blob IDs from the repository. Update these if the fonts change upstream.
    local -a blobs=(729193fa245560fa1db3fa5606d75dae06d6bb2a
        5f77cfe6ac3598457ff160ca0c1483c1fa96d199
        e80d84ff3390ecf771fa8eb7b1f36de1718d931f
        0641429240a90d1253a097bdd04de4253260b968
        97e6f565e54fc971cafad8293b154a92836d5d58)
    if ! command -v fc-scan >/dev/null 2>&1 || ! command -v fc-cache >/dev/null 2>&1 ||
       ! command -v curl >/dev/null 2>&1; then
        install_packages fontconfig curl ca-certificates || return 1
    fi
    install_godrej_layout || ((failed+=1))
    tmp=$(mktemp -d) || return 1
    trap 'rm -rf -- "$tmp"' EXIT
    mkdir -p -- "$dest" || return 1
    for i in "${!fonts[@]}"; do
        name="${fonts[i]}"
        src=
        for dir in "$SCRIPT_DIR/fonts" "$FILES_DIR/fonts" "$FILES_DIR" "$SCRIPT_DIR"; do
            if [[ -f $dir/$name ]]; then src="$dir/$name"; break; fi
        done
        if [[ -z $src ]]; then
            encoded=${name// /%20}
            src="$tmp/$name"
            log_message "Downloading font: $name"
            if ! run_logged curl -fsSL --retry 2 --proto '=https' --proto-redir '=https' \
                "$base/$encoded" -o "$src"; then
                ((failed+=1))
                continue
            fi
            actual=$( { printf 'blob %s\0' "$(stat -c %s -- "$src")"; cat -- "$src"; } | sha1sum )
            actual=${actual%% *}
            if [[ $actual != "${blobs[i]}" ]]; then
                log_message "Git blob checksum mismatch: $name"
                ((failed+=1))
                continue
            fi
        fi
        if ! fc-scan "$src" >/dev/null 2>&1; then
            log_message "Invalid or unreadable font: $name"
            ((failed+=1))
            continue
        fi
        if run_logged install -m 0644 -- "$src" "$dest/$name"; then
            ((installed+=1))
            log_message "Font installed: $name"
        else
            ((failed+=1))
        fi
    done
    if (( installed > 0 )); then
        run_logged fc-cache -f "$dest" || return 1
    fi
    log_message "Fonts installed: $installed; failed or missing: $failed"
    (( failed == 0 ))
)

install_font_suite() {
    confirm_action || return 125
    local failed=0
    install_font_manager --confirmed || ((failed+=1))
    install_court_fonts --confirmed || ((failed+=1))
    if (( failed > 0 )); then
        log_message "Font setup completed with errors in $failed step(s)"
        return 1
    fi
    log_message "Font Manager, court fonts and Godrej layout installed"
}

tasks=("Install NAPS2 Scanner" "Install Epson drivers" "Install Fujitsu driver"
    "Install basic Ubuntu apps" "Install/Update Proxykey" "Repair AnyDesk service"
    "Setup Wi-Fi Hotspot" "Install Brightness Controller + favourites"
    "Install Canon 246 driver" "Install Canon 465 driver" "Auto-detect Canon USB"
    "Reset CUPS" "System health summary" "Install LibreWriter Roznama extension"
    "DDC/CI brightness control" "Install Font Manager + Court fonts and Godrej layout" "Exit")
while true; do
    print_credit
    for i in "${!tasks[@]}"; do printf '%2d. %s\n' "$((i+1))" "${tasks[i]}"; done
    read -r -p "Select an option: " choice || break
    if [[ $choice =~ ^([1-9]|1[0-6])$ ]]; then
        printf "\nSelected: %s\n" "${tasks[choice-1]}"
        progress_line 0 "Task started"
        progress_newline
    fi
    case "$choice" in
        1) install_naps ;; 2) install_epson ;; 3) install_fujitsu ;;
        4) install_apps ;; 5) install_proxykey ;; 6) repair_anydesk ;;
        7) setup_hotspot ;; 8) install_brightness_gui ;;
        9) install_canon 246 ;; 10) install_canon 465 ;; 11) canon_auto ;;
        12) reset_cups ;; 13) health_summary ;; 14) install_roznama ;;
        15) ddc_brightness ;; 16) install_font_suite ;; 17) break ;;
        *) echo "Invalid selection"; continue ;;
    esac
    status=$?
    if (( status == 125 )); then
        log_message "Task cancelled"
    elif (( status != 0 )); then
        log_message "Task did not complete (status $status)"
    else
        progress_line 100 "Task completed"
        progress_newline
        if [[ ! -t 2 || ${TERM:-dumb} == dumb ]]; then printf "Task completed (100%%)\n"; fi
    fi
    read -r -p "Press Enter to return to menu..." _ || break
done


    EXT_FILE="./files/librewriter_roznama_extension.oxt"

    if [ ! -f "$EXT_FILE" ]; then
        log "LibreWriter Roznama Extension not found" true
        echo -e "${bold_red}Roznama extension file not found: $EXT_FILE${reset}"
        return
    fi

    REAL_USER=${SUDO_USER:-$USER}
    REAL_HOME=$(eval echo "~$REAL_USER")

    log "Installing LibreWriter Roznama Extension for user: $REAL_USER" true

    # Ensure LibreOffice exists
    if ! command -v libreoffice >/dev/null 2>&1; then
        echo "LibreOffice not found. Installing LibreOffice Writer..."
        apt install -y libreoffice-writer
    fi

    # Method 1: unopkg (Preferred)
    if command -v unopkg >/dev/null 2>&1; then
        sudo -u "$REAL_USER" \
            env HOME="$REAL_HOME" \
            unopkg add --force "$EXT_FILE" \
            && {
                log "Roznama Extension installed via unopkg" true
                echo -e "${bold_green}Roznama Extension installed successfully (unopkg).${reset}"
                return
            }
    fi

    # Method 2: LibreOffice CLI (Fallback)
    sudo -u "$REAL_USER" \
        env HOME="$REAL_HOME" \
        libreoffice \
        --headless \
        --nologo \
        --nodefault \
        --norestore \
        --install-extension "$EXT_FILE" \
        && {
            log "Roznama Extension installed via libreoffice CLI" true
            echo -e "${bold_green}Roznama Extension installed successfully (CLI fallback).${reset}"
            return
        }

    # If both methods fail
    log "LibreWriter Roznama Extension installation failed (all methods)" true
    echo -e "${bold_red}Failed to install LibreWriter Roznama Extension using all methods${reset}"
}

tasks=(
    "Install Naps Scanner"
    "Install Only Epson Driver and Epson Scanner"
    "Install Fijustu Scanner Driver"
    "Install other Ubuntu Apps (e.g.-Dictionary)"
    "Install/Update Proxykey for ubuntu"
    "Repair the Anydesk issue"
    "Setup Wi-Fi Hotspot (Auto-start)"
    "Install Brightness Controller GUI + Add to Favourites"
    "Install Canon 246 Printer Driver (Offline)"
    "Install Canon 465 Printer Driver (Offline)"
    "Auto-detect Canon Printer (USB)"
    "Reset CUPS (Fix printing service)"
    "System Health Summary Report"
    "Install LibreWriter Roznama Extension"
)

execute_task() {
    case $1 in
        1) install_naps ;;
        2) install_epson ;;
        3) install_fijustu ;;
        4) install_apps ;;
        5) install_proxykey ;;
        6) repair_anydesk ;;
        7) setup_hotspot ;;
        8) install_brightness_controller_gui ;;
        9) install_canon_246 ;;
        10) install_canon_465 ;;
        11) install_canon_auto ;;
        12) reset_cups ;;
        13) health_summary ;;
        14) install_librewriter_roznama_extension ;;
        15) echo "Exiting..."; exit 0 ;;
        *) echo "Invalid entry." ;;
    esac

    # 🔹 UNIVERSAL PAUSE AFTER EVERY TASK
    echo
    read -p "Press Enter to return to menu..."
    clear
    printf '\033[1;30;42m %s \033[0m\n' "System Officer's, District Court, Pune"
}

check_dependency "wget" "unzip"
echo -e "${bold_red}This script is intended for Ubuntu 22.04 on Dell/HP systems.${reset}"
printf '\033[1;30;42m %s \033[0m\n' "System Officer's, District Court, Pune"
PS3="Select an option: "

select option in "${tasks[@]}" "Exit"; do
    if [[ $REPLY -le ${#tasks[@]} ]]; then
        execute_task $REPLY
    else
        echo "Exiting..."
        break
    fi
done

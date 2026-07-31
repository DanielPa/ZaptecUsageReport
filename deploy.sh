#!/bin/bash
set -e

# Zaptec Usage Report - LXC Deployment Script
# This script deploys the application to an LXC container running Debian/Ubuntu
#
# The script is safe to re-run against an existing installation:
#   - appsettings.json and template.xlsx are only installed when missing;
#     an existing copy is preserved (and backed up) across the publish step
#   - existing systemd units are backed up and their live Environment= lines
#     are carried over into the newly installed unit

# Configuration
APP_NAME="zaptec-report"
APP_USER="zaptec"
APP_GROUP="zaptec"
INSTALL_DIR="/opt/${APP_NAME}"
SERVICE_NAME="${APP_NAME}.service"
TIMER_NAME="${APP_NAME}.timer"
# Optional, installed by hand (see DEPLOYMENT.md). This script does not manage
# it, but it runs the same binary out of $INSTALL_DIR and has to be stopped
# while that binary is replaced.
WEB_SERVICE_NAME="${APP_NAME}-web.service"

# Files that carry server-specific state and must never be clobbered
PRESERVE_FILES=("appsettings.json" "template.xlsx")

BACKUP_ROOT="/var/backups/${APP_NAME}"
BACKUP_DIR="${BACKUP_ROOT}/$(date +%Y%m%d-%H%M%S)"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

echo -e "${GREEN}======================================${NC}"
echo -e "${GREEN}Zaptec Report Deployment Script${NC}"
echo -e "${GREEN}======================================${NC}\n"

# Check if running as root
if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}Please run as root (sudo)${NC}"
    exit 1
fi

# Check if this is Debian/Ubuntu
if [ ! -f /etc/debian_version ]; then
    echo -e "${YELLOW}Warning: This script is designed for Debian/Ubuntu systems${NC}"
    read -p "Continue anyway? (y/N) " -n 1 -r
    echo
    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        exit 1
    fi
fi

SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"

# Temporary stash for the files we preserve across the publish step
STASH_DIR=""
RESTORE_DONE=false
cleanup() {
    if [ -n "$STASH_DIR" ] && [ -d "$STASH_DIR" ]; then
        # If we die between the publish and the restore, the sample files are
        # sitting in $INSTALL_DIR - put the real ones back before going away.
        if [ "$RESTORE_DONE" = false ]; then
            for f in "${PRESERVE_FILES[@]}"; do
                if [ -f "$STASH_DIR/$f" ]; then
                    cp -p "$STASH_DIR/$f" "$INSTALL_DIR/$f" || true
                    echo -e "${YELLOW}Aborted - restored $INSTALL_DIR/$f${NC}"
                fi
            done
        fi
        rm -rf "$STASH_DIR"
    fi

    # Bring the web UI back up if we took it down and never restarted it
    if [ "${WEB_WAS_ACTIVE:-false}" = true ] \
       && ! systemctl is-active --quiet ${WEB_SERVICE_NAME} 2>/dev/null; then
        systemctl start ${WEB_SERVICE_NAME} || true
        echo -e "${YELLOW}Restarted ${WEB_SERVICE_NAME}${NC}"
    fi
}
trap cleanup EXIT

# Create the backup directory on first use - backups may contain credentials,
# so keep it root-only.
ensure_backup_dir() {
    mkdir -p "$BACKUP_DIR"
    chmod 700 "$BACKUP_ROOT" "$BACKUP_DIR"
}

echo -e "${GREEN}Step 0: Detecting existing installation${NC}"
EXISTING_INSTALL=false
if [ -x "$INSTALL_DIR/ZaptecUsageReport" ] || [ -f "$INSTALL_DIR/appsettings.json" ]; then
    EXISTING_INSTALL=true
    echo -e "${GREEN}Existing installation found in $INSTALL_DIR - running in UPDATE mode${NC}"
    echo -e "${GREEN}Configuration and the systemd unit's credentials will be preserved${NC}"
    echo -e "${GREEN}Backups for this run: $BACKUP_DIR${NC}"
else
    echo -e "${GREEN}No existing installation - running in FRESH INSTALL mode${NC}"
fi

echo -e "\n${GREEN}Step 1: Installing dependencies${NC}"
apt-get update
apt-get install -y wget curl apt-transport-https

# Install .NET 10.0 ASP.NET Core Runtime
if ! command -v dotnet &> /dev/null; then
    echo -e "${GREEN}Installing .NET 10.0 ASP.NET Core Runtime...${NC}"
    wget https://packages.microsoft.com/config/debian/12/packages-microsoft-prod.deb -O packages-microsoft-prod.deb
    dpkg -i packages-microsoft-prod.deb
    rm packages-microsoft-prod.deb
    apt-get update
    apt-get install -y aspnetcore-runtime-10.0
else
    echo -e "${GREEN}.NET Runtime already installed${NC}"
fi

echo -e "\n${GREEN}Step 2: Creating application user and group${NC}"
if ! id -u $APP_USER > /dev/null 2>&1; then
    useradd --system --no-create-home --shell /bin/false $APP_USER
    echo -e "${GREEN}User $APP_USER created${NC}"
else
    echo -e "${GREEN}User $APP_USER already exists${NC}"
fi

echo -e "\n${GREEN}Step 3: Creating installation directory${NC}"
mkdir -p $INSTALL_DIR
chown $APP_USER:$APP_GROUP $INSTALL_DIR
chmod 750 $INSTALL_DIR

echo -e "\n${GREEN}Step 4: Stopping timer and service while files are replaced${NC}"
TIMER_WAS_ENABLED=false
if systemctl is-enabled --quiet ${TIMER_NAME} 2>/dev/null; then
    TIMER_WAS_ENABLED=true
fi
systemctl stop ${TIMER_NAME} 2>/dev/null || true
systemctl stop ${SERVICE_NAME} 2>/dev/null || true

# The web UI holds the executable open; replacing it while the service runs
# fails with ETXTBSY ("Text file busy") and aborts the deployment.
WEB_WAS_ACTIVE=false
if systemctl is-active --quiet ${WEB_SERVICE_NAME} 2>/dev/null; then
    WEB_WAS_ACTIVE=true
    echo -e "${GREEN}Stopping ${WEB_SERVICE_NAME} - it holds the binary being replaced${NC}"
    systemctl stop ${WEB_SERVICE_NAME}
fi

echo -e "\n${GREEN}Step 5: Preserving server-specific files${NC}"
STASH_DIR="$(mktemp -d)"
for f in "${PRESERVE_FILES[@]}"; do
    if [ -f "$INSTALL_DIR/$f" ]; then
        ensure_backup_dir
        cp -p "$INSTALL_DIR/$f" "$STASH_DIR/$f"
        cp -p "$INSTALL_DIR/$f" "$BACKUP_DIR/$f"
        echo -e "${GREEN}Preserved $f (backup: $BACKUP_DIR/$f)${NC}"
    else
        echo -e "${YELLOW}$f not present yet - the version shipped with this deployment will be installed${NC}"
    fi
done

echo -e "\n${GREEN}Step 6: Building and publishing application${NC}"

# Check if pre-built binaries exist
if [ -d "$SCRIPT_DIR/publish" ]; then
    echo -e "${GREEN}Found pre-built binaries, copying to $INSTALL_DIR${NC}"
    cp -r "$SCRIPT_DIR/publish/"* "$INSTALL_DIR/"
else
    echo -e "${YELLOW}Pre-built binaries not found, building from source...${NC}"

    # The project targets net10.0, so a 10.x SDK is required. The container
    # frequently only has an older SDK, in which case the build must happen
    # locally via ./build-for-deployment.sh.
    if ! dotnet --list-sdks 2>/dev/null | grep -q '^10\.'; then
        echo -e "${RED}No .NET 10.x SDK found in this container.${NC}"
        echo -e "${YELLOW}Installed SDKs:${NC}"
        dotnet --list-sdks 2>/dev/null || echo "  (none)"
        echo -e "\n${YELLOW}Either install one:${NC}"
        echo -e "  apt-get install -y dotnet-sdk-10.0"
        echo -e "${YELLOW}or (recommended) build on your workstation and re-run this script:${NC}"
        echo -e "  ./build-for-deployment.sh"
        echo -e "  scp -r . root@<container-ip>:/tmp/ZaptecUsageReport"
        exit 1
    fi

    cd "$SCRIPT_DIR/ZaptecUsageReport"

    # Publish the application
    echo -e "${GREEN}Running: dotnet publish -c Release -r linux-x64 --self-contained false${NC}"
    dotnet publish -c Release -r linux-x64 --self-contained false -o "$INSTALL_DIR"
fi

echo -e "\n${GREEN}Step 7: Restoring server-specific files${NC}"
# The publish output always contains appsettings.json and template.xlsx
# (template.xlsx is CopyToOutputDirectory=Always), so the sample versions have
# just overwritten the real ones. Put the real ones back.
for f in "${PRESERVE_FILES[@]}"; do
    if [ -f "$STASH_DIR/$f" ]; then
        cp -p "$STASH_DIR/$f" "$INSTALL_DIR/$f"
        echo -e "${GREEN}Restored existing $f${NC}"
    fi
done
RESTORE_DONE=true

# The repo's template.xlsx is only a sample; install it if the server has none
if [ ! -f "$INSTALL_DIR/template.xlsx" ] && [ -f "$SCRIPT_DIR/ZaptecUsageReport/template.xlsx" ]; then
    cp "$SCRIPT_DIR/ZaptecUsageReport/template.xlsx" "$INSTALL_DIR/"
    echo -e "${GREEN}Sample template.xlsx installed - replace it with your real template${NC}"
fi

echo -e "\n${GREEN}Step 8: Setting permissions${NC}"
chown -R $APP_USER:$APP_GROUP $INSTALL_DIR
chmod -R 750 $INSTALL_DIR
chmod +x $INSTALL_DIR/ZaptecUsageReport
if [ -f "$INSTALL_DIR/appsettings.json" ]; then
    chmod 640 "$INSTALL_DIR/appsettings.json"
fi
if [ -f "$INSTALL_DIR/template.xlsx" ]; then
    chmod 644 "$INSTALL_DIR/template.xlsx"
fi

echo -e "\n${GREEN}Step 9: Installing systemd units${NC}"

# Install a unit file, preserving the credentials of an already-installed unit.
# Existing units are backed up first, then any live Environment= /
# EnvironmentFile= lines are re-injected into the new unit.
install_unit() {
    local src="$1"
    local name dest env_lines tmp env_file
    name="$(basename "$src")"
    dest="/etc/systemd/system/$name"

    if [ ! -f "$dest" ]; then
        install -m 600 "$src" "$dest"
        echo -e "${GREEN}Installed $name${NC}"
        return
    fi

    ensure_backup_dir
    cp -p "$dest" "$BACKUP_DIR/$name"
    echo -e "${GREEN}Backed up existing $name to $BACKUP_DIR/$name${NC}"

    # Only active (uncommented) assignments carry real credentials
    env_lines="$(grep -E '^[[:space:]]*Environment(File)?=' "$dest" || true)"

    if [ -z "$env_lines" ]; then
        install -m 600 "$src" "$dest"
        echo -e "${GREEN}Updated $name (no Environment= lines to carry over)${NC}"
        return
    fi

    if ! grep -q '^\[Service\]' "$src"; then
        echo -e "${RED}$name has Environment= lines but the new unit has no [Service] section.${NC}"
        echo -e "${RED}Leaving the existing $name untouched - merge it by hand.${NC}"
        return
    fi

    # Drop any active Environment= lines coming from the repo template, then
    # re-insert the ones the server is actually running with. The lines are
    # handed to awk through a file: mawk and BSD awk reject -v values that
    # contain newlines.
    env_file="$(mktemp)"
    printf '%s\n' "$env_lines" > "$env_file"
    tmp="$(mktemp)"
    awk -v env_file="$env_file" '
        /^[[:space:]]*Environment(File)?=/ { next }
        { print }
        /^\[Service\]/ && !injected {
            while ((getline line < env_file) > 0) print line
            close(env_file)
            injected = 1
        }
    ' "$src" > "$tmp"

    # Never install a merge that lost the credentials
    if [ ! -s "$tmp" ] || [ "$(grep -cE '^[[:space:]]*Environment(File)?=' "$tmp")" -ne "$(printf '%s\n' "$env_lines" | wc -l)" ]; then
        echo -e "${RED}Merging $name failed - the existing unit was left untouched.${NC}"
        echo -e "${RED}Its backup is at $BACKUP_DIR/$name${NC}"
        rm -f "$tmp" "$env_file"
        return 1
    fi

    install -m 600 "$tmp" "$dest"
    rm -f "$tmp" "$env_file"

    echo -e "${GREEN}Updated $name, carried over $(printf '%s\n' "$env_lines" | wc -l | tr -d ' ') Environment= line(s)${NC}"
}

UNIT_WARNING=false
install_unit "$SCRIPT_DIR/systemd/${SERVICE_NAME}" || UNIT_WARNING=true
install_unit "$SCRIPT_DIR/systemd/${TIMER_NAME}" || UNIT_WARNING=true

# Reload systemd
systemctl daemon-reload

echo -e "\n${GREEN}Step 10: Enabling and starting timer${NC}"
systemctl enable ${TIMER_NAME}
systemctl start ${TIMER_NAME}
if [ "$EXISTING_INSTALL" = true ] && [ "$TIMER_WAS_ENABLED" = false ]; then
    echo -e "${YELLOW}Note: the timer was not enabled before this run, it is enabled now${NC}"
fi

if [ "$WEB_WAS_ACTIVE" = true ]; then
    systemctl start ${WEB_SERVICE_NAME}
    echo -e "${GREEN}Restarted ${WEB_SERVICE_NAME}${NC}"
fi

echo -e "\n${GREEN}======================================${NC}"
if [ "$UNIT_WARNING" = true ]; then
    echo -e "${YELLOW}One or more systemd units could not be updated automatically${NC}"
    echo -e "${YELLOW}and were left as they are - see the messages above.${NC}"
fi
if [ "$EXISTING_INSTALL" = true ]; then
    echo -e "${GREEN}Update Complete!${NC}"
else
    echo -e "${GREEN}Deployment Complete!${NC}"
fi
echo -e "${GREEN}======================================${NC}\n"

if [ "$EXISTING_INSTALL" = true ]; then
    echo -e "${YELLOW}What was kept:${NC}"
    echo -e "  - $INSTALL_DIR/appsettings.json (InstallationId, recipients, pricing, report info)"
    echo -e "  - $INSTALL_DIR/template.xlsx"
    echo -e "  - Environment= credentials in /etc/systemd/system/${SERVICE_NAME}"
    echo -e "  - Backups of all of the above: $BACKUP_DIR"
    echo -e "\n${YELLOW}Next steps:${NC}"
    echo -e "  1. Verify credentials survived: systemctl show ${SERVICE_NAME} | grep Environment"
    echo -e "  2. Test the service manually: systemctl start ${SERVICE_NAME}"
    echo -e "  3. Check logs: journalctl -u ${SERVICE_NAME} -f"
    echo -e "  4. Check timer status: systemctl list-timers ${TIMER_NAME}"
else
    echo -e "${YELLOW}Next steps:${NC}"
    echo -e "  1. Edit configuration: nano $INSTALL_DIR/appsettings.json"
    echo -e "     (InstallationId, Email recipients, Pricing:CostPerKwh, ReportInfo)"
    echo -e "  2. Replace the sample template: $INSTALL_DIR/template.xlsx"
    echo -e "  3. Add credentials to the systemd service:"
    echo -e "     nano /etc/systemd/system/${SERVICE_NAME}"
    echo -e "     Environment=\"Zaptec__Username=your_email@example.com\""
    echo -e "     Environment=\"Zaptec__Password=your_password\""
    echo -e "     Environment=\"Email__Username=smtp_username\""
    echo -e "     Environment=\"Email__Password=smtp_password\""
    echo -e "     (the unit is mode 600 because it holds secrets - keep it that way)"
    echo -e "  4. Reload systemd: systemctl daemon-reload"
    echo -e "  5. Test the service manually: systemctl start ${SERVICE_NAME}"
    echo -e "  6. Check logs: journalctl -u ${SERVICE_NAME} -f"
    echo -e "  7. List next scheduled runs: systemctl list-timers ${TIMER_NAME}"
fi

echo -e "\n${YELLOW}Important:${NC}"
echo -e "  - The report will run automatically on the last day of each month at 08:00 AM"
echo -e "  - Make sure your template.xlsx file is in $INSTALL_DIR"
echo -e "  - Make sure SMTP settings are correctly configured"
echo -e "  - Check firewall rules for SMTP port (usually 587 or 465)"

echo -e "\n${GREEN}Installation directory: ${INSTALL_DIR}${NC}"
echo -e "${GREEN}Service: systemctl status ${SERVICE_NAME}${NC}"
echo -e "${GREEN}Timer: systemctl status ${TIMER_NAME}${NC}\n"

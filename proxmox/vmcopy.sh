
#!/usr/bin/env bash

set -Eeuo pipefail

# ============================================================
# Proxmox VM Backup Script
# ============================================================

# ------------------------------------------------------------
# Configuration
# ------------------------------------------------------------

BACKUP_DIR="/mnt/pve/backup"
BACKUP_MODE="stop"
COMPRESS="zstd"

STOP_TIMEOUT=180

LOG_DIR="/var/log/proxmox-backup"

# Remote backup destination
REMOTE_USER="backup"
REMOTE_HOST="192.168.1.50"
REMOTE_DIR="/backup/proxmox"
SSH_KEY="/root/.ssh/proxmox_backup"
SSH_PORT=22

# ------------------------------------------------------------
# Command-line arguments
# ------------------------------------------------------------

VMID=""
START_VM=1

usage() {
    echo "Usage: $0 <VMID> [--no-start]"
    echo
    echo "Options:"
    echo "  --no-start    Do not restart VM after backup"
    echo "  -h, --help    Show this help"
    exit 0
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --no-start)
            START_VM=0
            shift
            ;;
        -h|--help)
            usage
            ;;
        *)
            if [[ -z "$VMID" && "$1" =~ ^[0-9]+$ ]]; then
                VMID="$1"
                shift
            else
                echo "Unknown argument: $1"
                usage
            fi
            ;;
    esac
done

[[ -n "$VMID" ]] || {
    echo "ERROR: VMID is required."
    usage
}

# ------------------------------------------------------------
# Logging
# ------------------------------------------------------------

mkdir -p "$LOG_DIR"

LOG_FILE="${LOG_DIR}/backup-${VMID}-$(date +%Y%m%d-%H%M%S).log"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" |
        tee -a "$LOG_FILE"
}

error_exit() {
    log "ERROR: $*"
    exit 1
}

# ------------------------------------------------------------
# Cleanup / VM restart
# ------------------------------------------------------------

cleanup() {

    if [[ "${WAS_RUNNING:-0}" == "1" &&
          "$START_VM" == "1" ]]; then

        local status
        status=$(qm status "$VMID" 2>/dev/null || true)

        if [[ "$status" == *"stopped"* ]]; then
            log "Restarting VM $VMID..."

            if qm start "$VMID"; then
                log "VM $VMID restarted successfully."
            else
                log "ERROR: Failed to restart VM $VMID"
            fi
        fi

    elif [[ "${WAS_RUNNING:-0}" == "1" &&
            "$START_VM" == "0" ]]; then

        log "VM $VMID will remain stopped (--no-start)."
    fi
}

trap cleanup EXIT

# ------------------------------------------------------------
# Validation
# ------------------------------------------------------------

[[ $EUID -eq 0 ]] ||
    error_exit "Run this script as root."

command -v qm >/dev/null ||
    error_exit "qm command not found."

command -v vzdump >/dev/null ||
    error_exit "vzdump command not found."

command -v ssh >/dev/null ||
    error_exit "ssh command not found."

command -v scp >/dev/null ||
    error_exit "scp command not found."

qm config "$VMID" >/dev/null 2>&1 ||
    error_exit "VM $VMID does not exist."

[[ -d "$BACKUP_DIR" ]] ||
    error_exit "Backup directory does not exist: $BACKUP_DIR"

[[ -r "$SSH_KEY" ]] ||
    error_exit "SSH private key not found or not readable."

log "=========================================="
log "Starting backup for VM $VMID"
log "Backup directory: $BACKUP_DIR"
log "Remote destination: $REMOTE_USER@$REMOTE_HOST:$REMOTE_DIR"
log "Restart after backup: $START_VM"
log "=========================================="

# ------------------------------------------------------------
# Check VM status
# ------------------------------------------------------------

STATUS=$(qm status "$VMID" | awk '{print $2}')

if [[ "$STATUS" == "running" ]]; then

    WAS_RUNNING=1

    log "VM $VMID is running."
    log "Stopping VM $VMID gracefully..."

    qm shutdown "$VMID" --timeout "$STOP_TIMEOUT" ||
        error_exit "Graceful shutdown failed."

    # Wait until stopped
    for ((i=0; i<STOP_TIMEOUT; i++)); do

        STATUS=$(qm status "$VMID" | awk '{print $2}')

        [[ "$STATUS" == "stopped" ]] && break

        sleep 1
    done

    [[ "$STATUS" == "stopped" ]] ||
        error_exit "VM did not stop within timeout."

    log "VM $VMID stopped successfully."

else

    WAS_RUNNING=0
    log "VM $VMID is already stopped."

fi

# ------------------------------------------------------------
# Create backup
# ------------------------------------------------------------

log "Creating backup for VM $VMID..."

vzdump "$VMID" \
    --mode "$BACKUP_MODE" \
    --compress "$COMPRESS" \
    --dumpdir "$BACKUP_DIR" \
    --remove 0 \
    --notes-template "Automated backup of VM $VMID"

log "Local backup completed successfully."

# ------------------------------------------------------------
# Identify backup file
# ------------------------------------------------------------

BACKUP_FILE=$(find "$BACKUP_DIR" \
    -maxdepth 1 \
    -type f \
    -name "vzdump-qemu-${VMID}-*.vma.zst" \
    -printf '%T@ %p\n' |
    sort -nr |
    head -n 1 |
    cut -d' ' -f2-)

if [[ -z "$BACKUP_FILE" || ! -f "$BACKUP_FILE" ]]; then
    error_exit "Backup file not found in $BACKUP_DIR"
fi

log "Backup file found: $BACKUP_FILE"

# ------------------------------------------------------------
# Create remote directory
# ------------------------------------------------------------

log "Checking remote backup directory..."

ssh -i "$SSH_KEY" \
    -p "$SSH_PORT" \
    -o BatchMode=yes \
    "$REMOTE_USER@$REMOTE_HOST" \
    "mkdir -p '$REMOTE_DIR'" ||
    error_exit "Could not create remote backup directory."

# ------------------------------------------------------------
# Transfer backup using SCP
# ------------------------------------------------------------

log "Transferring backup to remote server..."

scp -i "$SSH_KEY" \
    -P "$SSH_PORT" \
    -o BatchMode=yes \
    "$BACKUP_FILE" \
    "$REMOTE_USER@$REMOTE_HOST:$REMOTE_DIR/" ||
    error_exit "SCP transfer failed."

log "Remote backup transfer completed successfully."

# ------------------------------------------------------------
# Verify remote backup checksum
# ------------------------------------------------------------

log "Verifying remote backup checksum..."

LOCAL_CHECKSUM=$(sha256sum "$BACKUP_FILE" | awk '{print $1}')

REMOTE_FILE="${REMOTE_DIR}/$(basename "$BACKUP_FILE")"

REMOTE_CHECKSUM=$(ssh -i "$SSH_KEY" \
    -p "$SSH_PORT" \
    -o BatchMode=yes \
    "$REMOTE_USER@$REMOTE_HOST" \
    "sha256sum '$REMOTE_FILE' | awk '{print \$1}'") ||
    error_exit "Remote checksum verification failed."

[[ "$LOCAL_CHECKSUM" == "$REMOTE_CHECKSUM" ]] ||
    error_exit "Backup checksum mismatch!"

log "Remote backup checksum verified successfully."

# ------------------------------------------------------------
# Restart VM
# ------------------------------------------------------------

if [[ "$WAS_RUNNING" == "1" && "$START_VM" == "1" ]]; then

    log "Restarting VM $VMID..."

    qm start "$VMID" ||
        error_exit "Backup succeeded, but VM restart failed."

    WAS_RUNNING=0

    log "VM $VMID restarted successfully."

elif [[ "$WAS_RUNNING" == "1" && "$START_VM" == "0" ]]; then

    log "VM $VMID intentionally left stopped."

fi

# ------------------------------------------------------------
# Finished
# ------------------------------------------------------------

log "=========================================="
log "BACKUP COMPLETED SUCCESSFULLY"
log "VM ID: $VMID"
log "Local backup: $BACKUP_FILE"
log "Remote backup: $REMOTE_FILE"
log "SHA256: $LOCAL_CHECKSUM"
log "=========================================="



#!/usr/bin/env bash

set -Eeuo pipefail

# ============================================================
# Configuration
# ============================================================

CTID="${1:-}"

BACKUP_STORAGE="local"
BACKUP_MODE="stop"
COMPRESS="zstd"

REMOTE_USER="backup"
REMOTE_HOST="192.168.1.100"
REMOTE_DIR="/backup/proxmox/lxc"
SSH_KEY="/root/.ssh/proxmox_backup"
SSH_PORT=22


LOG_PREFIX="[LXC-BACKUP]"

# ============================================================
# Functions
# ============================================================

log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') ${LOG_PREFIX} $*"
}

error_exit() {
    log "ERROR: $*"
    exit 1
}

error() {
    log "ERROR: $*"
}

cleanup() {
    local exit_code=$?

    # Restart container if it was originally running
    if [[ "${WAS_RUNNING:-false}" == "true" ]]; then
        log "Starting container ${CTID}..."
        if ! pct start "$CTID"; then
            error "Failed to restart container ${CTID}!"
            exit_code=1
        fi
    fi

    exit "$exit_code"
}

# ============================================================
# Validation
# ============================================================

if [[ -z "$CTID" ]]; then
    echo "Usage: $0 <CTID>"
    exit 1
fi

if [[ $EUID -ne 0 ]]; then
    error "This script must run as root."
    exit 1
fi

if ! pct status "$CTID" &>/dev/null; then
    error "LXC container ${CTID} does not exist."
    exit 1
fi

WAS_RUNNING=false

if pct status "$CTID" | grep -q "status: running"; then
    WAS_RUNNING=true
fi

trap cleanup EXIT

# ============================================================
# Stop container
# ============================================================

if [[ "$WAS_RUNNING" == "true" ]]; then
    log "Stopping container ${CTID}..."
    pct shutdown "$CTID" --timeout 120

    if pct status "$CTID" | grep -q "status: running"; then
        error "Container ${CTID} is still running."
        exit 1
    fi
else
    log "Container ${CTID} is already stopped."
fi

# ============================================================
# Create backup
# ============================================================

log "Creating backup of container ${CTID}..."

vzdump "$CTID" \
    --storage "$BACKUP_STORAGE" \
    --mode "$BACKUP_MODE" \
    --compress "$COMPRESS"

# ============================================================
# Identify backup file
# ============================================================

BACKUP_DIR="/var/lib/vz/dump"

BACKUP_FILE=$(find "$BACKUP_DIR" \
    -maxdepth 1 \
    -type f \
    -name "vzdump-lxc-${CTID}-*.tar.zst" \
    -printf '%T@ %p\n' |
    sort -nr |
    head -n 1 |
    cut -d' ' -f2-)

if [[ -z "$BACKUP_FILE" || ! -f "$BACKUP_FILE" ]]; then
    error "Could not identify backup file."
    exit 1
fi

log "Backup created: ${BACKUP_FILE}"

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

# ============================================================
# Finished
# ============================================================

log "Backup process completed successfully."

# Proxmox backups
Basic backup of proxmox vm or lxc.

## **SSH configuration**

Configuring SSH key authentication.

On the Proxmox host:

```
ssh-keygen -t ed25519 -f /root/.ssh/backup_key
ssh-copy-id -i /root/.ssh/backup_key.pub backup@192.168.1.100
```

You can then configure SSH to use this key:

```
ssh -i /root/.ssh/backup_key backup@192.168.1.100
```

### Containsers

`lxc-backup.sh`

A script that backs up a Proxmox LXC container using `vzdump`.

The script:

1. Checks whether the container exists and is running.
2. Stops the container.
3. Creates a compressed backup using `vzdump`.
4. Identifies the generated backup file.
5. Copies the backup to a remote machine using `scp`.
6. Restarts the container if it was running before the backup.
7. Cleans up and handles errors.


## **Configuration**

Adjust these variables at the beginning of the script:

| Variable         | Description                |
| ---------------- | -------------------------- |
| `BACKUP_STORAGE` | Proxmox backup storage     |
| `REMOTE_USER`    | SSH user on remote machine |
| `REMOTE_HOST`    | Remote hostname/IP         |
| `REMOTE_DIR`     | Destination directory      |

## **Usage**

Make the script executable:

```
chmod +x backup-lxc.sh
```

Back up container 101:

```
./backup-lxc.sh 101
```

### Virtual Machine
This script makes a backup of a virtual machine.

**Behaviour:**

- Default: Stop VM → Backup → SCP transfer → Restart VM.
- `--no-start`: Stop VM → Backup → SCP transfer → Leave VM stopped.
- If backup or SCP fails, the VM is restarted by default.
- If graceful shutdown fails, the backup is aborted.


## **Usage**

```
# Normal backup (restart VM afterwards)
/usr/local/sbin/backup-vm.sh 100

# Backup without restarting VM
/usr/local/sbin/backup-vm.sh 100 --no-start

# Display help
/usr/local/sbin/backup-vm.sh --help
```

## **Configuration checklist**

| Item               | Configuration              |
| ------------------ | -------------------------- |
| Local backup       | `/mnt/pve/backup`          |
| Remote server      | `192.168.1.50`             |
| Remote user        | `backup`                   |
| Remote directory   | `/backup/proxmox`          |
| SSH authentication | Dedicated Ed25519 key      |
| Compression        | Zstandard                  |
| Integrity          | SHA256 verification        |
| Logs               | `/var/log/proxmox-backup/` |

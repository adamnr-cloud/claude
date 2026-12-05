#!/bin/bash
# build-hurd64-vanilla2.sh — install stock, unmodified 64-bit (x86_64-gnu)
# GNU/Hurd from the latest Guix to /hurd, then reconfigure the Guix Linux
# system so GRUB picks up the new menu entry.
#
# Usage: sudo bash /home/adam/guix-backup/build-hurd64-vanilla2.sh [--no-pull]
#
# Uses hurd-config-vanilla2.scm: your hurd-config.scm without the hurd-fb
# module / operating-system-with-fb-console, so gnumach and the Hurd are
# upstream Guix's.  No -L, no patched packages.
#
# What it does:
#   1. guix pull (as the invoking user) for the latest Guix, unless --no-pull.
#   2. Back up configs to ~/guix-backup/backups/
#   3. guix system init --target=x86_64-pc-gnu hurd-config-vanilla2.scm /hurd
#   4. Copy the generated grub.cfg to /hurd/boot/grub/grub.cfg
#      (--no-bootloader skips writing it, and sys-config2.scm reads it).
#   5. guix system reconfigure sys-config2.scm
#      NOTE: after a fresh pull this also upgrades the Linux system.
#
# Substitutes: ensure https://bordeaux.guix.gnu.org is authorised in
#   /etc/guix/acl so Hurd binaries are fetched rather than cross-compiled.

set -euo pipefail

HURD_CONFIG="/home/adam/guix-backup/hurd-config-vanilla2.scm"
SYS_CONFIG="/home/adam/guix-backup/sys-config2.scm"
HURD_MOUNT="/hurd"
HURD_DEVICE="/dev/sda4"
BACKUP_DIR="/home/adam/guix-backup/backups"
INIT_LOG="/tmp/hurd-init.log"

DO_PULL=1
[ "${1:-}" = "--no-pull" ] && DO_PULL=0

die() { echo "Error: $*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "Run with sudo."
[ -n "${SUDO_USER:-}" ] && [ "${SUDO_USER}" != "root" ] \
  || die "Run via sudo from your normal user (needed for guix pull)."
mountpoint -q "${HURD_MOUNT}"   || die "${HURD_MOUNT} is not mounted."
[ "$(findmnt -no SOURCE "${HURD_MOUNT}" | head -1)" = "${HURD_DEVICE}" ] \
  || die "${HURD_MOUNT} is not ${HURD_DEVICE}"
[ -f "${HURD_CONFIG}" ]         || die "Missing ${HURD_CONFIG}"
[ -f "${SYS_CONFIG}" ]          || die "Missing ${SYS_CONFIG}"
! grep -v '^[[:space:]]*;' "${HURD_CONFIG}" | grep -q 'hurd-fb\|with-fb-console' \
  || die "${HURD_CONFIG} still references hurd-fb; it is not a stock config."

# sudo guix runs the user's guix on Guix System; call it by path to be sure
# we use the freshly pulled one.
USER_HOME=$(awk -F: -v u="${SUDO_USER}" '$1 == u { print $6 }' /etc/passwd)
[ -n "${USER_HOME}" ] || die "Cannot find home directory of ${SUDO_USER} in /etc/passwd."
GUIX="${USER_HOME}/.config/guix/current/bin/guix"

# Step 1 — get the latest Guix
if [ "${DO_PULL}" -eq 1 ]; then
  echo "==> guix pull as ${SUDO_USER}..."
  sudo -u "${SUDO_USER}" -i guix pull
fi
[ -x "${GUIX}" ] || die "No pulled guix at ${GUIX}; run guix pull as ${SUDO_USER}."
echo "==> Using:"; "${GUIX}" describe

# Step 2 — back up both configs
STAMP=$(date +%Y%m%d-%H%M%S)
mkdir -p "${BACKUP_DIR}"
cp "${HURD_CONFIG}" "${BACKUP_DIR}/hurd-config-vanilla2.${STAMP}.scm"
cp "${SYS_CONFIG}"  "${BACKUP_DIR}/sys-config.${STAMP}.scm"
echo "==> Configs backed up to ${BACKUP_DIR}/"

# Step 3 — build + install stock 64-bit Hurd
echo "==> Building and installing stock 64-bit GNU/Hurd to ${HURD_MOUNT}..."
"${GUIX}" system init \
  --target=x86_64-pc-gnu \
  --no-bootloader \
  --skip-checks -v3 \
  "${HURD_CONFIG}" \
  "${HURD_MOUNT}" 2>&1 | tee "${INIT_LOG}"

# Step 4 — install the grub.cfg that init just built
NEW_GRUB_CFG=$(grep -o '/gnu/store/[a-z0-9]*-grub\.cfg' "${INIT_LOG}" | tail -1 || true)
[ -n "${NEW_GRUB_CFG}" ] || die "could not find the new grub.cfg in ${INIT_LOG}"
mkdir -p "${HURD_MOUNT}/boot/grub"
cp "${NEW_GRUB_CFG}" "${HURD_MOUNT}/boot/grub/grub.cfg"
echo "==> Installed ${NEW_GRUB_CFG} as ${HURD_MOUNT}/boot/grub/grub.cfg"

ENTRY=$(grep -c 'menuentry "GNU with the Hurd' "${HURD_MOUNT}/boot/grub/grub.cfg" || true)
echo "    Found ${ENTRY} Hurd menu entry/entries in grub.cfg."

# Step 5 — regenerate the Linux GRUB menu with the new Hurd entries
echo "==> Reconfiguring Guix Linux system (Linux GRUB + Hurd entries)..."
"${GUIX}" system reconfigure "${SYS_CONFIG}"

KERNEL=$(grep -m1 -o '/gnu/store/[^ ]*gnumach[^ ]*' /boot/grub/grub.cfg || true)
echo ""
echo "==> Done.  Hurd kernel in the GRUB menu: ${KERNEL:-<not found>}"
echo "    Hurd GRUB config : ${HURD_MOUNT}/boot/grub/grub.cfg"

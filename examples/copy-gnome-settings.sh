#!/usr/bin/env bash
# Copy the look of your GNOME desktop on Linux to your account on the Hurd:
# fonts, dark style, themes, clock, wallpaper, window buttons and GNOME
# Terminal's colours.  Run it on Linux as yourself, not with sudo, with the
# Hurd's partition mounted:
#
#   bash copy-gnome-settings.sh [HOME-ON-THE-HURD]
#
# Settings that are still GNOME's defaults are the same on the Hurd already.
# An existing settings file there is kept as keyfile.old.
set -eu
dest=${1:-/hurd/home/$(id -un)}
[ "$(id -u)" -ne 0 ] || { echo "Run this as yourself, without sudo." >&2; exit 1; }
[ -d "$dest" ] || { echo "$dest doesn't exist; is /hurd mounted?" >&2; exit 1; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

${DCONF:-guix shell dconf -- dconf} dump / > "$tmp/all"
# Only what the Hurd's desktop uses; nothing about files, accounts or search.
awk '/^\[/ { keep = /^\[org\/gnome\/(desktop\/(interface|background|wm\/(preferences|keybindings))|terminal\/.*)\]$/ }
     keep' "$tmp/all" > "$tmp/keyfile"

# The wallpaper, cut to the X230's screen so that it loads quickly, in a
# format known there.
for key in picture-uri picture-uri-dark; do
  uri=$(sed -n "s/^$key='\(.*\)'\$/\1/p" "$tmp/keyfile" | head -n 1)
  [ -n "$uri" ] || continue
  file=${uri#file://}
  file=$(printf '%b' "${file//%/\\x}")
  case $file in
    *.jxl) ${IMAGE:-guix shell libjxl imagemagick --} sh -c \
             'djxl "$1" "$2.ppm" && convert "$2.ppm" -resize "1366x768^" -gravity center -extent 1366x768 "$2"' \
             sh "$file" "$tmp/$key.jpg" ;;
    *) ${IMAGE:-guix shell imagemagick --} convert "$file[0]" -resize '1366x768^' -gravity center -extent 1366x768 "$tmp/$key.jpg" ;;
  esac || { echo "Can't convert $file; the Hurd will show GNOME's wallpaper." >&2; rm -f "$tmp/$key.jpg"; }
done

# Point the copy at the wallpaper's place on the Hurd, whose / is not /hurd.
home=/home/$(basename "$dest")
for key in picture-uri picture-uri-dark; do
  if [ -f "$tmp/$key.jpg" ]; then
    sed -i "s|^$key=.*|$key='file://$home/.local/share/backgrounds/$key.jpg'|" "$tmp/keyfile"
  else
    sed -i "/^$key=/d" "$tmp/keyfile"
  fi
done

# Files there belong to the Hurd's user, whose number may differ from yours.
owner=$(stat -c %u:%g "$dest")
settings=$dest/.config/glib-2.0/settings
${SUDO-sudo} bash -eu -c '
  dest=$1 owner=$2 tmp=$3 settings=$4
  mkdir -p "$settings" "$dest/.local/share/backgrounds"
  if [ -e "$settings/keyfile" ]; then
    mv "$settings/keyfile" "$settings/keyfile.old"
  fi
  cp "$tmp/keyfile" "$settings/keyfile"
  for f in "$tmp"/picture-uri*.jpg; do
    if [ -e "$f" ]; then cp "$f" "$dest/.local/share/backgrounds/"; fi
  done
  chmod 644 "$settings/keyfile"
  chown "$owner" "$dest/.config" "$dest/.config/glib-2.0" "$settings" \
    "$settings"/keyfile* "$dest/.local" "$dest/.local/share"
  chown -R "$owner" "$dest/.local/share/backgrounds"
  sync' _ "$dest" "$owner" "$tmp" "$settings"

echo "Copied to $settings/keyfile:"
cat "$tmp/keyfile"

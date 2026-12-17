#!/usr/bin/env bash
set -euo pipefail
case "$1" in
  gnome) packages=(gnome-shell gnome-control-center xdg-desktop-portal-gnome) ;;
  kde) packages=(kwin xdg-desktop-portal-kde qt6-qtwayland) ;;
  *) exit 2 ;;
esac
dnf install -y --setopt=install_weak_deps=False \
  shadow-utils util-linux dbus-daemon dbus-tools glib2 gtk4 at-spi2-core python3-gobject \
  mesa-dri-drivers mesa-libEGL mesa-libGL google-noto-sans-fonts \
  pipewire pipewire-pulseaudio wireplumber pulseaudio-utils xdg-desktop-portal \
  python3-pyqt6-base firefox chromium "${packages[@]}"
useradd -u "$2" -m tester
mkdir -p /run/dbus
dbus-uuidgen --ensure=/etc/machine-id
dbus-daemon --system --fork
exec runuser -u tester -- env HOME=/home/tester ZEN_OUT=/results bash /lab/session.sh "$1"

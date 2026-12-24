#!/bin/bash
# Flow OS 1.0 - builds a bootable, installable ISO (64-bit PC).
# Base: Debian 13 "trixie" with the Cinnamon desktop.
# Run as root on Debian 13, or in a privileged debian:trixie container.
# The finished ISO appears in ./out
set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "Run as root: sudo bash build.sh"; exit 1; }
. /etc/os-release
[ "${VERSION_CODENAME:-}" = "trixie" ] || { echo "This script needs Debian 13 (trixie)."; exit 1; }

OUT="$PWD/out"
WORK="$(mktemp -d /var/tmp/flowos.XXXXXX)"

export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y live-build ca-certificates

cd "$WORK"

lb config \
  --distribution trixie \
  --architecture amd64 \
  --archive-areas "main contrib non-free-firmware" \
  --binary-image iso-hybrid \
  --image-name flowos \
  --iso-volume "FLOWOS" \
  --iso-application "Flow OS" \
  --bootappend-live "boot=live components quiet splash hostname=flowos username=flow"

# ---- Apps that ship with Flow OS (add or remove lines) ----
cat > config/package-lists/flowos.list.chroot <<'EOF'
live-task-cinnamon
calamares
calamares-settings-debian
firmware-linux
firmware-iwlwifi
firmware-realtek
firmware-atheros
arc-theme
papirus-icon-theme
firefox-esr
vlc
gparted
timeshift
flatpak
git
curl
htop
fastfetch
plymouth
plymouth-themes
EOF

# ---- Original wallpaper ----
mkdir -p config/includes.chroot/usr/share/backgrounds/flowos
cat > config/includes.chroot/usr/share/backgrounds/flowos/flow.svg <<'EOF'
<svg xmlns="http://www.w3.org/2000/svg" width="1920" height="1080" viewBox="0 0 1920 1080">
  <defs>
    <linearGradient id="sky" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#0b1026"/>
      <stop offset="1" stop-color="#123a5a"/>
    </linearGradient>
  </defs>
  <rect width="1920" height="1080" fill="url(#sky)"/>
  <path d="M0 720 C 420 560 760 900 1200 720 S 1720 560 1920 640 V1080 H0Z" fill="#1d6f8c" opacity="0.55"/>
  <path d="M0 830 C 380 720 820 990 1260 840 S 1740 760 1920 800 V1080 H0Z" fill="#27a9a0" opacity="0.45"/>
  <path d="M0 940 C 460 860 900 1060 1380 950 S 1780 900 1920 920 V1080 H0Z" fill="#6fe0c4" opacity="0.35"/>
</svg>
EOF

# ---- Default look ----
mkdir -p config/includes.chroot/usr/share/glib-2.0/schemas
cat > config/includes.chroot/usr/share/glib-2.0/schemas/90_flowos.gschema.override <<'EOF'
[org.cinnamon.desktop.background]
picture-uri='file:///usr/share/backgrounds/flowos/flow.svg'
picture-options='zoom'

[org.cinnamon.desktop.interface]
gtk-theme='Arc-Dark'
icon-theme='Papirus-Dark'

[org.cinnamon.theme]
name='Arc-Dark'

[org.cinnamon]
desktop-effects=true
desktop-effects-on-menus=true
desktop-effects-on-dialogs=true
desktop-effects-change-size=true
desktop-effects-workspace=true
EOF

# ---- Name the system and apply the look ----
mkdir -p config/hooks/normal
cat > config/hooks/normal/0500-flowos.hook.chroot <<'EOF'
#!/bin/sh
set -e
sed -i 's/^PRETTY_NAME=.*/PRETTY_NAME="Flow OS 1.0"/' /usr/lib/os-release
glib-compile-schemas /usr/share/glib-2.0/schemas
# Animated boot screen
plymouth-set-default-theme -R spinfinity
EOF
chmod +x config/hooks/normal/0500-flowos.hook.chroot

lb build

mkdir -p "$OUT"
cp ./*.iso "$OUT/"
(cd "$OUT" && sha256sum ./*.iso > SHA256SUMS)
echo "Done. Your ISO is in $OUT"

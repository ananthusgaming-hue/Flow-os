
#!/usr/bin/env bash
set -Eeuo pipefail

export DEBIAN_FRONTEND=noninteractive

echo "================================"
echo "       FLOWLITE OS BUILDER"
echo "================================"

# Install build tools
apt-get update
apt-get install -y \
  live-build \
  debootstrap \
  squashfs-tools \
  xorriso \
  grub-pc-bin \
  grub-efi-amd64-bin \
  mtools \
  dosfstools

# Prepare desktop packages
mkdir -p config/package-lists

cat > config/package-lists/flowlite.list.chroot <<'EOF'
xfce4
xfce4-terminal
xfce4-whiskermenu-plugin
xfce4-power-manager
thunar
thunar-volman
tumbler
xserver-xorg
lightdm
lightdm-gtk-greeter
network-manager
network-manager-gnome
wpasupplicant
picom
plank
papirus-icon-theme
fonts-noto
pavucontrol
firefox-esr
mousepad
xfce4-screenshooter
EOF

echo "Configuring Debian 13..."

lb config \
  --mode debian \
  --distribution trixie \
  --architectures amd64 \
  --binary-images iso-hybrid \
  --archive-areas "main contrib non-free non-free-firmware" \
  --apt-recommends false \
  --iso-volume FLOWLITE_OS

echo "Building FlowLite OS..."

lb build

# Rename generated ISO
ISO=$(find . -maxdepth 1 -type f -name '*.iso' | head -n 1)

if [[ -z "$ISO" ]]; then
  echo "ERROR: ISO was not generated!"
  exit 1
fi

cp "$ISO" FlowLite-OS.iso

echo "================================"
echo " FLOWLITE OS BUILD SUCCESSFUL!"
echo "================================"
ls -lh FlowLite-OS.iso

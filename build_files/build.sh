#!/bin/bash

set -ouex pipefail

# Copy the contents of system_files/ of the git repo to /
cp -avf "/ctx/system_files"/. /

### Packages

dnf5 -y copr enable kreed/quad9ctl

INCLUDED_PACKAGES=(
  gaze
  gaze-gnome-extension
  gaze-gui
  gnome-shell-extension-quad9
  java-25-openjdk
  kitty-terminfo
  quad9ctl
  xpra
  )

dnf5 -y --enablerepo=gundulabs install "${INCLUDED_PACKAGES[@]}"
dnf5 -y copr disable kreed/quad9ctl

### Face authentication

# RPM scriptlets do not enable the daemon in an image build, and upstream
# tolerates SELinux policy installation failures. Make both explicit here.
systemctl enable gazed.service
semodule -i /usr/share/gaze/gaze-gdm-camera.pp
test -f /etc/pam.d/gdm-face
test -f /usr/lib64/security/pam_gaze.so

### Captive portal sign-in

test -x /usr/libexec/quad9ctl-portal-helper
cat > /usr/share/dbus-1/services/org.gnome.Shell.PortalHelper.service <<'EOF'
[D-BUS Service]
Name=org.gnome.Shell.PortalHelper
Exec=/usr/libexec/quad9ctl-portal-helper
EOF

### dconf

# Compile /etc/dconf/db/*.d/ overrides shipped in system_files/
dconf update

### GNOME Shell extensions

# Enable the Quad9 and Gaze extensions by default. The base image sets
# its own enabled-extensions default in a gschema override, and overrides
# replace rather than merge, so append to whichever list currently wins:
# glib compiles overrides in sorted filename order and the last wins, hence
# the zz9 prefix and the matching sorted() scan below. The winning section is
# preserved because the key may live in a session-scoped section like
# [org.gnome.shell:GNOME].
python3 - <<'EOF'
import ast, configparser, glob, os

OWN = "/usr/share/glib-2.0/schemas/zz9-bluefin-ce.gschema.override"
UUIDS = ("quad9@kreed.github.io", "gaze@gundulabs.com")

section, extensions = "org.gnome.shell", []
for path in sorted(glob.glob("/usr/share/glib-2.0/schemas/*.override")):
    if path == OWN:  # ignore our own output when the build layer is re-run
        continue
    config = configparser.ConfigParser(interpolation=None, strict=False)
    config.read(path)
    for candidate in config.sections():
        if candidate == "org.gnome.shell" or candidate.startswith("org.gnome.shell:"):
            if config.has_option(candidate, "enabled-extensions"):
                value = config.get(candidate, "enabled-extensions")
                # GVariant text allows an optional type prefix Python doesn't.
                value = value.removeprefix("@as").strip()
                section, extensions = candidate, ast.literal_eval(value)

for uuid in UUIDS:
    if uuid not in extensions:
        extensions.append(uuid)
with open(OWN, "w") as f:
    f.write("[%s]\nenabled-extensions=%r\n" % (section, extensions))
    # GDM's packaged dconf default remains false; this enables user lock screens.
    f.write("\n[org.gnome.shell.extensions.gaze]\nenable-face-authentication=true\n")
EOF
glib-compile-schemas /usr/share/glib-2.0/schemas

### Plymouth

# remove logo
rm -f /usr/share/plymouth/themes/spinner/*watermark.png

# rebuild initramfs
KERNEL_SUFFIX=""
QUALIFIED_KERNEL="$(rpm -qa | grep -P 'kernel-(|'"$KERNEL_SUFFIX"'-)(\d+\.\d+\.\d+)' | sed -E 's/kernel-(|'"$KERNEL_SUFFIX"'-)//')"
export DRACUT_NO_XATTR=1
/usr/bin/dracut --no-hostonly --kver "$QUALIFIED_KERNEL" --reproducible -v --add ostree -f "/lib/modules/$QUALIFIED_KERNEL/initramfs.img"
chmod 0600 "/lib/modules/$QUALIFIED_KERNEL/initramfs.img"

### Nix

# Empty mountpoint for the Determinate installer's nix.mount; it can't be
# created at runtime on a composefs (read-only /) system. See
# https://github.com/DeterminateSystems/nix-installer/issues/1445
mkdir /nix

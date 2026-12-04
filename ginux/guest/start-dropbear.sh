#!/bin/sh
# Recovery SSH. OpenSSH owns port 2222. This listener is 2201.
# -F stays in the foreground. -s refuses passwords.
set -eu
key=/etc/dropbear/dropbear_ed25519_host_key
if [ ! -s "$key" ]; then
    mkdir -p /etc/dropbear
    /opt/dropbear/dropbearkey -t ed25519 -f "$key"
fi
exec /opt/dropbear/dropbear -F -p 2201 -s -r "$key"

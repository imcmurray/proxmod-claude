#!/bin/sh
# Package manager, apt probe, and a Docker socket probe.
# The image is Rocky, so dnf is the package manager. apt is checked, not faked.
# OpenSSH is the guest SSH server on port 2222 once the runtime has
# patches/49b4230-openssh.patch. Dropbear from
# scripts/build-guest-dropbear.sh is the recovery listener on 2201.
# Do not run the official docker client. A syscall it issues kills the guest.
# Run from a guest shell: sh /root/dev-parity.sh
set +e

printf '%s\n' PARITY_BEGIN

printf '%s\n' '--- writes ---'
if touch /etc/ginux-write-probe; then
    printf '%s\n' ETC_WRITE_OK
else
    printf '%s\n' ETC_WRITE_FAIL
fi
if touch /usr/ginux-write-probe; then
    printf '%s\n' USR_WRITE_OK
else
    printf '%s\n' USR_WRITE_FAIL
fi
if touch /boot/ginux-write-probe; then
    printf '%s\n' BOOT_WRITE_UNEXPECTED
else
    printf '%s\n' BOOT_WRITE_DENIED
fi
rm -f /etc/ginux-write-probe /usr/ginux-write-probe

printf '%s\n' '--- egress ---'
curl -fsS -o /dev/null -w 'https:%{http_code}\n' --max-time 25 https://example.com/ \
    || printf '%s\n' HTTPS_FAIL
curl -fsS -o /dev/null -w 'http:%{http_code}\n' --max-time 25 http://example.com/ \
    || printf '%s\n' HTTP_FAIL

printf '%s\n' '--- dnf ---'
if ! command -v dnf >/dev/null 2>&1; then
    printf '%s\n' DNF_ABSENT
else
    dnf -y install openssh-server openssh-clients
    printf 'DNF_EXIT:%s\n' $?
fi

printf '%s\n' '--- sshd ---'
if [ ! -x /usr/sbin/sshd ]; then
    printf '%s\n' SSHD_ABSENT
else
    if [ -s /root/ginux-trial.pub ]; then
        mkdir -p /root/.ssh
        # Keep an existing key file and append only a new line.
        if ! grep -qxF "$(cat /root/ginux-trial.pub)" /root/.ssh/authorized_keys 2>/dev/null; then
            cat /root/ginux-trial.pub >> /root/.ssh/authorized_keys
        fi
    fi
    if ! getent passwd sshd >/dev/null 2>&1; then
        useradd -r -M -d /usr/share/empty.sshd -s /sbin/nologin sshd
        printf 'USERADD_SSHD:%s\n' $?
    fi
    mkdir -p /usr/share/empty.sshd /run/sshd
    ssh-keygen -A
    printf 'KEYGEN:%s\n' $?
    cat > /etc/ssh/sshd_config.ginux << 'EOF'
Port 2222
ListenAddress 0.0.0.0
PermitRootLogin prohibit-password
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM no
PidFile /tmp/sshd.pid
AuthorizedKeysFile .ssh/authorized_keys
EOF
    if [ -x /usr/libexec/openssh/sftp-server ]; then
        printf '%s\n' 'Subsystem sftp /usr/libexec/openssh/sftp-server' >> /etc/ssh/sshd_config.ginux
    fi
    mkdir -p /etc/systemd/system/sshd.service.d
    cat > /etc/systemd/system/sshd.service.d/ginux.conf << 'EOF'
[Service]
ExecStart=
ExecStart=/usr/sbin/sshd -D -f /etc/ssh/sshd_config.ginux
EOF
    if /usr/sbin/sshd -t -f /etc/ssh/sshd_config.ginux >/tmp/sshd.err 2>&1; then
        printf '%s\n' SSHD_TEST_OK
        systemctl daemon-reload >/tmp/sshd.err 2>&1 || true
        systemctl enable sshd.service >/tmp/sshd.err 2>&1 || true
        systemctl restart sshd.service >/tmp/sshd.err 2>&1 || true
        printf '%s\n' SSHD_START_REQUESTED
    else
        printf '%s\n' SSHD_TEST_FAILED
    fi
    if [ -s /tmp/sshd.err ]; then
        printf '%s\n' '--- sshd.err ---'
        cat /tmp/sshd.err
    fi
fi

printf '%s\n' '--- apt ---'
if command -v apt-get >/dev/null 2>&1; then
    apt-get --version | head -n 1
    printf '%s\n' APT_PRESENT
else
    printf '%s\n' APT_ABSENT
    dnf -q repoquery apt 2>/tmp/apt-query.err | head -n 5
    printf 'APT_QUERY:%s\n' $?
    if [ -s /tmp/apt-query.err ]; then
        cat /tmp/apt-query.err
    fi
fi

printf '%s\n' '--- docker socket ---'
if [ -S /run/docker.sock ]; then
    curl -sS --max-time 15 --unix-socket /run/docker.sock http://localhost/v1.45/version
    printf '\nDOCKER_API:%s\n' $?
else
    printf '%s\n' DOCKER_SOCK_ABSENT
fi
printf '%s\n' 'Do not run /opt/docker/docker. It kills the guest.'

printf '%s\n' PARITY_DONE

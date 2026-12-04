#!/bin/sh
# Run inside the claude guest as root: sh /root/code-server.sh
#
# Stands up the same browser IDE endpoint agentic.sh serves on :8443.
# The official installer writes under /usr, which this guest denies, so this
# uses Coder's standalone tarball and starts it in the background. There is
# no systemd unit. Ginux shares the VM network namespace: 0.0.0.0:8443 is
# the VM's LAN address.
set -eu

version=4.145.2
prefix=/opt/code-server-${version}-linux-amd64
url=https://github.com/coder/code-server/releases/download/v${version}/code-server-${version}-linux-amd64.tar.gz
launcher=/root/.local/bin/code-server
config=/root/.config/code-server/config.yaml
cert=/root/.config/code-server/code-server.crt
key=/root/.config/code-server/code-server.key

need() {
    command -v "$1" >/dev/null 2>&1 || {
        printf 'missing required command: %s\n' "$1" >&2
        exit 1
    }
}

write_launcher() {
    mkdir -p /root/.local/bin /root/.config/code-server /root/.local/share/code-server/User /project
    cat > "$launcher" << EOF
#!/bin/sh
prefix=$prefix
node=\$prefix/lib/node
entry=\$prefix/out/node/entry.js
LD_LIBRARY_PATH="/opt/lib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"
export LD_LIBRARY_PATH
if [ ! -f "\$node" ] || [ ! -f "\$entry" ]; then
    printf '%s\\n' "code-server is not unpacked under \$prefix" >&2
    exit 127
fi
if [ -x "\$node" ]; then
    exec "\$node" "\$entry" "\$@"
fi
exec /lib64/ld-linux-x86-64.so.2 "\$node" "\$entry" "\$@"
EOF
    chmod 755 "$launcher" 2>/dev/null || true

    # Same wrapper agentic.sh installs. Claude's IDE probe runs
    # "code --force --install-extension ..." and code-server's session shim
    # drops that stream. This routes those flags to the code-server CLI.
    cat > /root/.local/bin/code << EOF
#!/bin/bash
SELF="\$(readlink -f "\$0" 2>/dev/null || echo "\$0")"
for arg in "\$@"; do
    case "\$arg" in
        --install-extension|--list-extensions|--uninstall-extension|--locate-extension|--show-versions)
            args=()
            for a in "\$@"; do
                [ "\$a" = "--force" ] || args+=("\$a")
            done
            exec $launcher "\${args[@]}"
            ;;
    esac
done
IFS=':' read -ra paths <<< "\$PATH"
for p in "\${paths[@]}"; do
    cand="\$p/code"
    if [ -x "\$cand" ]; then
        real_resolved="\$(readlink -f "\$cand" 2>/dev/null || echo "\$cand")"
        [ "\$real_resolved" = "\$SELF" ] && continue
        exec "\$cand" "\$@"
    fi
done
echo "code: no shim available (not running inside code-server's integrated terminal)" >&2
exit 127
EOF
    chmod 755 /root/.local/bin/code 2>/dev/null || true

    if [ ! -f /root/.local/share/code-server/User/settings.json ]; then
        cat > /root/.local/share/code-server/User/settings.json << 'CSSETTINGS'
{
  "claudeCode.useTerminal": true
}
CSSETTINGS
    fi
}

ensure_cert() {
    if [ -s "$cert" ] && [ -s "$key" ]; then
        return
    fi
    # cert: true asks code-server to run openssl via the pem module.
    # This Rocky image has no openssl binary, and /usr is not writable.
    if ! command -v openssl >/dev/null 2>&1; then
        printf '%s\n' 'openssl is not available in this guest.'
        printf 'Place a certificate at %s and a key at %s, then rerun.\n' "$cert" "$key"
        printf '%s\n' 'CODE_SERVER_NEEDS_CERT'
        exit 1
    fi
    mkdir -p /root/.config/code-server
    openssl req -x509 -newkey rsa:2048 -keyout "$key" -out "$cert" -days 3650 -nodes \
        -subj /CN=ginux-claude \
        -addext 'subjectAltName=DNS:ginux-claude,DNS:localhost'
    chmod 600 "$key" "$cert" 2>/dev/null || true
}

write_config() {
    ensure_cert
    if [ ! -f "$config" ]; then
        password=$(python3 -c 'import secrets, string
alphabet = string.ascii_letters + string.digits
print("".join(secrets.choice(alphabet) for _ in range(20)))')
        cat > "$config" << EOF
bind-addr: 0.0.0.0:8443
auth: password
password: ${password}
cert: ${cert}
cert-key: ${key}
EOF
        chmod 600 "$config" 2>/dev/null || true
        return
    fi
    if grep -q '^cert: true' "$config"; then
        grep -v '^cert:' "$config" | grep -v '^# Self-signed' > "${config}.tmp"
        printf 'cert: %s\ncert-key: %s\n' "$cert" "$key" >> "${config}.tmp"
        mv "${config}.tmp" "$config"
    fi
}

unpack() {
    if [ -f "$prefix/lib/node" ] && [ -f "$prefix/out/node/entry.js" ]; then
        printf '%s\n' 'code-server tree already present'
        return
    fi
    need curl
    printf '%s\n' '>>> code-server tarball'
    mkdir -p /opt /tmp
    curl -fL --retry 3 -o /tmp/code-server.tar.gz "$url"
    # tar returns non-zero when chmod is denied. The files are still unpacked.
    tar -xf /tmp/code-server.tar.gz -C /opt >/tmp/tar-code-server.err 2>&1 || true
    denied=$(grep -c "Cannot change mode" /tmp/tar-code-server.err || true)
    printf 'tar chmod denials: %s\n' "$denied"
    test -f "$prefix/lib/node"
    test -f "$prefix/out/node/entry.js"
    # argon2's default is 4 lanes. Those clones filled the 128-slot virtual
    # task table and killed the guest (native virtual child failed). One
    # lane stays on the calling thread. The hash still verifies.
    if [ -f "$prefix/node_modules/argon2/argon2.cjs" ]; then
        sed -i 's/parallelism: 4,/parallelism: 1,/' "$prefix/node_modules/argon2/argon2.cjs" \
            || true
    fi
}

server_up() {
    # The listen socket and the log line are the check inside the guest.
    # Confirm the page from the LAN. A curl of this port from inside the
    # guest is an outbound connect to the VM's own address.
    grep -q 'HTTPS server listening' /tmp/code-server.log 2>/dev/null || return 1
    pid=$(cat /tmp/code-server.pid 2>/dev/null || true)
    if [ -n "${pid:-}" ] && kill -0 "$pid" 2>/dev/null; then
        return 0
    fi
    grep -h ':20FB' /proc/net/tcp /proc/net/tcp6 >/dev/null 2>&1
}

start_server() {
    if server_up; then
        printf '%s\n' 'code-server already listening'
        return
    fi
    printf '%s\n' '>>> code-server extension'
    if sh "$launcher" --install-extension anthropic.claude-code >/tmp/cs-ext-install.log 2>&1; then
        printf '%s\n' 'extension installed'
    else
        printf '%s\n' 'extension install failed; see /tmp/cs-ext-install.log'
    fi
    printf '%s\n' '>>> code-server start'
    # Bind address, password, and cert come from config.yaml. The argument
    # is the folder the IDE opens. Detach from the console: a process that
    # dups the console onto a high fd can trip the supervisor's fixed table.
    if command -v setsid >/dev/null 2>&1; then
        setsid sh "$launcher" /project \
            >/tmp/code-server.log 2>&1 </dev/null &
    else
        nohup sh "$launcher" /project \
            >/tmp/code-server.log 2>&1 </dev/null &
    fi
    echo $! >/tmp/code-server.pid
    i=0
    while [ "$i" -lt 45 ]; do
        if server_up; then
            return
        fi
        i=$((i + 1))
        sleep 2
    done
    printf '%s\n' 'CODE_SERVER_FAILED'
    tail -n 40 /tmp/code-server.log 2>/dev/null || true
    exit 1
}

need python3
unpack
write_launcher
write_config
start_server
printf '%s\n' 'CODE_SERVER_READY'
printf '%s\n' 'https://<vm-lan-address>:8443'
grep '^password:' "$config"
printf '%s\n' 'workspace: /project'

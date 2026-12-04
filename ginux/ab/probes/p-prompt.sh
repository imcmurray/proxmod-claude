#!/bin/bash
# One authenticated, non-interactive request. Needs a login already stored in
# the guest at /tmp/htui (made through p-tui).
echo PROBE start
export HOME=/tmp/htui
ls $HOME/.claude/.credentials.json >/dev/null 2>&1 || { echo "PROBE no-login"; exit 0; }
timeout 240 /opt/claude -p 'Reply with exactly: ginux ok' 2>&1 | tail -5
echo "PROBE prompt rc=${PIPESTATUS[0]}"
echo PROBE end

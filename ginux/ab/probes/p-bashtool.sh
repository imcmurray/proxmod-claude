#!/bin/bash
# One authenticated request that must use the Bash tool. Needs the p-tui login.
echo PROBE start
export HOME=/tmp/htui; cd /tmp
[ -f /opt/extra/bun-env ] && . /opt/extra/bun-env
timeout 240 /opt/claude -p 'Use the Bash tool to run: echo bash-tool-ok; pwd. Then reply with its output only.' \
  --allowedTools Bash --debug-file /tmp/bashtool.debug 2>&1 | tail -6
echo "PROBE bashtool rc=${PIPESTATUS[0]}"
grep -iE 'EPERM|mkdir|claude-0|sandbox' /tmp/bashtool.debug | head -15 | cut -c1-220
echo PROBE end

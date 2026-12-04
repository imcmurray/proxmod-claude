#!/bin/bash
# Interactive Claude on the console. Run through tui-drive.py, which gives the
# guest a host pty as its console. Uses the host copy at /opt/claude.
echo PROBE start
echo "PROBE tty $(tty 2>&1) size $(stty size 2>&1) TERM=$TERM"
export HOME=/tmp/htui TERM=xterm-256color; mkdir -p $HOME
[ -e /opt/extra/claude-credentials.json ] && mkdir -p $HOME/.claude && cp /opt/extra/claude-credentials.json $HOME/.claude/.credentials.json
/opt/claude; echo "PROBE claude rc=$?"
echo PROBE end

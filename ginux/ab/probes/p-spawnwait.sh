#!/bin/bash
# Bun's spawn/wait and mkdir calls in isolation (see spawnwait.c).
echo PROBE start
rm -rf /tmp/claude-0 /tmp/sw-at /tmp/sw-plain
/opt/extra/spawnwait
echo "PROBE spawnwait rc=$?"
echo PROBE end

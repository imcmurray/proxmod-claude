#!/bin/bash
echo PROBE start
/opt/n/ld --library-path /opt/n/lib /opt/n/node --jitless -p process.version
echo "PROBE jitless rc=$?"
echo PROBE end

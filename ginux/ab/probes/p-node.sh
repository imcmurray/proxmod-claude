#!/bin/bash
echo PROBE start
/opt/n/ld --library-path /opt/n/lib /opt/n/node -p process.version+1
echo "PROBE node rc=$?"
echo PROBE end

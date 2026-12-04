#!/bin/bash
echo PROBE start
HOME=/tmp /opt/claude --version
echo "PROBE claude rc=$?"
echo PROBE end

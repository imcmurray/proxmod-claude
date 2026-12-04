#!/bin/bash
echo PROBE start
/opt/n/ld --library-path /opt/n/lib /opt/n/node -e 'require("crypto").pbkdf2("a","b",1000,32,"sha256",(e,k)=>console.log("pool ok",!e))'
echo "PROBE pthread rc=$?"
echo PROBE end

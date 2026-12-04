#!/bin/bash
echo PROBE start
/opt/n/ld --library-path /opt/n/lib /opt/n/node -e 'const{spawn}=require("child_process");let d=0;for(let i=0;i<30;i++)spawn("/bin/echo",["x"]).on("close",()=>{if(++d==30)console.log("kids ok")})'
echo "PROBE nodekids rc=$?"
echo PROBE end

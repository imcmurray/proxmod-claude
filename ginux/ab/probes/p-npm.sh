#!/bin/bash
# Install Node from the official tarball inside the guest, then install
# Claude Code with npm. Needs WORK/extra/node.tar.gz. If WORK/extra/jitless
# exists, Node runs with --jitless (runtimes without the W+X allowance).
echo PROBE start
export PATH=/usr/local/bin:$PATH HOME=/tmp/hnpm
[ -e /opt/extra/jitless ] && export NODE_OPTIONS=--jitless
rm -rf $HOME /usr/local/lib/node_modules /usr/local/bin/{node,npm,npx,claude} /usr/lib/node_modules/@anthropic-ai /usr/bin/claude; mkdir -p $HOME
# Rocky ships /usr/bin, /usr/lib64 and others as 555. Guest root is an
# unprivileged host uid with no DAC override, so it cannot write there until
# the owner write bit is added. Path-form chmod(2) works; coreutils chmod does not.
python3 -c 'import os,stat
n=0
for top in ("/usr","/etc","/var"):
  for d,ds,fs in os.walk(top):
    m=os.lstat(d).st_mode
    if stat.S_ISDIR(m) and not m&0o200: os.chmod(d,(m|0o200)&0o7777); n+=1
print("PROBE u+w dirs",n)'
if ! rpm -q libatomic >/dev/null; then
  dnf -y install libatomic >/tmp/dnf.out 2>&1; echo "PROBE dnf-install rc=$?"; grep -iE 'error|fail|unpack|cpio' /tmp/dnf.out | head -6
  if [ ! -e /usr/lib64/libatomic.so.1 ]; then
    # Fallback: fetch the package and unpack it with tar, skipping rpm.
    (cd /tmp && rm -rf rpms && dnf -q -y install --downloadonly --downloaddir=/tmp/rpms libatomic && rpm2archive - < rpms/libatomic*.rpm | tar xzf - -C / 2>/tmp/cpio.err); echo "PROBE rpm2archive rc=$? lib=$(ls /usr/lib64/libatomic.so.1 2>&1)"; head -3 /tmp/cpio.err
  fi
fi
# tar's follow-up fchmod fails (EPERM); files are still created with their modes.
tar xzf /opt/extra/node.tar.gz -C /usr/local --strip-components=1 --no-same-owner 2>/tmp/tar.err
echo "PROBE tar rc=$? mode-errors=$(grep -c 'Cannot change mode' /tmp/tar.err) other-errors=$(grep -vc 'Cannot change mode\|Exiting with failure' /tmp/tar.err)"
echo "PROBE node-mode=$(stat -c %a /usr/local/bin/node)"
node --version; echo "PROBE node rc=$?"
npm --version; echo "PROBE npm rc=$?"
npm install -g --no-fund --no-audit --ignore-scripts @anthropic-ai/claude-code 2>&1 | tail -3
echo "PROBE npm-install-noscripts rc=${PIPESTATUS[0]}"
echo "PROBE execPath $(node -p process.execPath) prefix $(npm prefix -g)"
P=$(npm root -g)/@anthropic-ai/claude-code; G=$(npm prefix -g)/bin/claude
(cd $P && node install.cjs 2>&1 | tail -5; echo "PROBE postinstall-direct rc=${PIPESTATUS[0]}")
node -e 'process.report.getReport();console.log("report ok")'; echo "PROBE getReport rc=$?"
node -e 'console.log(require("os").networkInterfaces().lo?"if ok":"if none")'; echo "PROBE networkInterfaces rc=$?"
node -e 'console.log(process.resourceUsage().maxRSS>0?"ru ok":"ru zero")'; echo "PROBE resourceUsage rc=$?"
# What install.cjs does after detection: link the platform binary over the stub.
ln -f $P/node_modules/@anthropic-ai/claude-code-linux-x64/claude $P/bin/claude.exe || cp $P/node_modules/@anthropic-ai/claude-code-linux-x64/claude $P/bin/claude.exe
echo "PROBE manual-place rc=$?"
t=$(readlink -f $G); echo "PROBE bin-target $t mode=$(stat -c %a "$t")"
$G --version; echo "PROBE claude rc=$?"
echo PROBE end

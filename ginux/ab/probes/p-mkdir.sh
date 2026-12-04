#!/bin/bash
echo PROBE start
python3 - <<'P'
import os
def t(name, fn):
    try: fn(); r = "ok"
    except OSError as e: r = f"{e.errno} {e.strerror}"
    print("PROBE", name, r)
os.makedirs("/tmp/mk", exist_ok=True)
t("mkdir-plain", lambda: os.mkdir("/tmp/mk/a"))
t("mkdir-dash", lambda: os.mkdir("/tmp/mk/-"))
t("mkdir-0700", lambda: os.mkdir("/tmp/mk/b", 0o700))
os.mkdir("/tmp/mk/p", 0o700)
t("mkdir-in-0700", lambda: os.mkdir("/tmp/mk/p/c"))
t("mkdir-claude0", lambda: os.mkdir("/tmp/claude-0/-"))
t("mkdir-claude0-x", lambda: os.mkdir("/tmp/claude-0/x"))
t("stat-claude0", lambda: print("PROBE  mode", oct(os.stat("/tmp/claude-0").st_mode), "uid", os.stat("/tmp/claude-0").st_uid, "me", os.getuid()))
t("write-claude0", lambda: open("/tmp/claude-0/w","w").write("x"))
P
echo PROBE end

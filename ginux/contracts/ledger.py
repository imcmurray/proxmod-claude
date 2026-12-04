#!/usr/bin/env python3
"""Serve the ginux-claude feature ledger and talk to VM 117 only.

    python3 contracts/ledger.py

The page is http://192.168.1.117:8765/contracts/features.html

GET /api/state reads the claude contract and classifies audit.log.
POST /api/apply stops that guest, writes the known switches, and starts it.
ginux set and ginux unlock both refuse while a supervisor is running, so
Apply is one restart. It is not a live flip.

The reader never returns hook lines. Those carry the root shadow hash.
Apply accepts only the filesystem deny paths this page switches, the two
outbound lists, and unlock for the exact Maintenance preset.
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse

GINUX = Path(__file__).resolve().parent.parent
CONTRACTS = Path(__file__).resolve().parent
INSTANCE = "claude"
VM = "ianm@192.168.1.146"
VM_KNOWN = "/tmp/ginux-trial-known_hosts"
GUEST_KNOWN = "/tmp/ginux-guest-known_hosts"
GUEST_KEY = "/home/ianm/.ssh/id_ed25519"
GUEST = "root@192.168.1.146"
GINUX_BIN = "/usr/local/bin/ginux"
DENY_PATHS = ("/boot", "/etc", "/usr")
WIDE_OUTBOUND = ["tcp:*", "udp:*"]
TIGHT_OUTBOUND = ["tcp:443", "udp:53"]
INBOUND = ["tcp:*", "udp:*"]

_read_lock = threading.Lock()
_apply_lock = threading.Lock()
_cache: dict = {"at": 0.0, "body": None}

_SAFE_LOG = re.compile(r"^(claude: |\+ |Instance |WARNING: |name: |state: |contract: )")


def project_line(line: str) -> str | None:
    """Keep a decision token. Drop every other byte, including hook bodies.

    The regexes live in this function so the VM reader can run the same source.
    """
    import re

    policy = re.search(r"GINUX_POLICY_AUDIT: action=deny policy=([a-z0-9-]+) result=(-?\d+)", line)
    if policy:
        return f"policy {policy.group(1)} {policy.group(2)}"
    network = re.search(
        r"GINUX_NETWORK_AUDIT: action=deny direction=(egress|ingress) port=(\d+) result=(-?\d+)",
        line,
    )
    if network:
        return f"network {network.group(1)} {network.group(2)} {network.group(3)}"
    if "GINUX_LIFECYCLE_AUDIT:" in line and "action=deny" in line:
        reason = re.search(r"reason=([A-Za-z0-9_-]+)", line)
        return "lifecycle " + (reason.group(1) if reason else "deny")
    if line.startswith("deny result="):
        reason = re.search(r"reason=([A-Za-z0-9_-]+)", line)
        return "lifecycle " + (reason.group(1) if reason else "deny")
    emulate = re.search(r"emulate surface=([a-z0-9-]+) result=(-?\d+|ok|pending)", line)
    if emulate:
        return f"emulate {emulate.group(1)} {emulate.group(2)}"
    if re.search(r"GINUX_HOOK_AUDIT:.*\bresult=pass\b", line):
        return "hook pass"
    if "GINUX_NATIVE_CHECK: PASS" in line:
        return "check pass"
    if "GINUX_AUDIT_DROPPED:" in line:
        return "dropped"
    return None


def _negative(result: str) -> bool:
    return result.startswith("-") and result[1:].isdigit()


def describe(token: str, count: int) -> dict | None:
    parts = token.split()
    kind = parts[0]
    if kind == "dropped":
        return None
    if kind == "policy" and len(parts) == 3:
        policy = parts[1]
        titles = {
            "filesystem-write": (
                "Filesystem write",
                "A write was refused because the path is on the deny list.",
            ),
            "setid": (
                "Setuid or setgid",
                "The privilege lists are empty, so the call was refused.",
            ),
            "device-node": (
                "Device node",
                "Creating a device node was refused.",
            ),
            "clone-arguments": (
                "Clone arguments",
                "clone was refused because of its arguments.",
            ),
        }
        title, detail = titles.get(
            policy,
            (policy, "The contract refused this call."),
        )
        return {"tone": "denied", "kind": "policy", "title": title, "detail": detail, "count": count}
    if kind == "network" and len(parts) == 4:
        direction, port = parts[1], parts[2]
        if direction == "ingress":
            title = "Inbound port " + port
            detail = "A bind on this port was refused by the contract."
        else:
            title = "Outbound port " + port
            detail = "A connect to this port was refused by the contract."
        return {"tone": "denied", "kind": "network", "title": title, "detail": detail, "count": count}
    if kind == "lifecycle" and len(parts) >= 2:
        reason = parts[1]
        return {
            "tone": "denied",
            "kind": "lifecycle",
            "title": reason,
            "detail": "The supervisor refused this lifecycle call.",
            "count": count,
        }
    if kind == "emulate" and len(parts) == 3:
        surface, result = parts[1], parts[2]
        if surface == "audit-netlink":
            return {
                "tone": "denied",
                "kind": "emulate",
                "title": "Audit socket",
                "detail": (
                    "OpenSSH asked for a kernel audit socket. The supervisor answers "
                    "“protocol not supported” so sshd continues. This is expected, and it is most of the log."
                ),
                "count": count,
            }
        if surface == "kernel-setsid" and not _negative(result):
            return {
                "tone": "approved",
                "kind": "emulate",
                "title": "New session",
                "detail": (
                    "setsid ran in the kernel. The guest still sees its virtual session id. "
                    "This is what lets bash do job control."
                ),
                "count": count,
            }
        if surface == "kernel-setpgid" and not _negative(result):
            return {
                "tone": "approved",
                "kind": "emulate",
                "title": "Process group",
                "detail": "setpgid ran in the kernel after the virtual process group was updated.",
                "count": count,
            }
        if surface == "kernel-ctty" and not _negative(result):
            return {
                "tone": "approved",
                "kind": "emulate",
                "title": "Controlling terminal",
                "detail": "The guest took the controlling terminal on its pty.",
                "count": count,
            }
        if _negative(result):
            return {
                "tone": "denied",
                "kind": "emulate",
                "title": surface,
                "detail": "The supervisor refused this and returned " + result + ".",
                "count": count,
            }
        return {
            "tone": "approved",
            "kind": "emulate",
            "title": surface,
            "detail": "The supervisor recorded a successful " + surface + " call.",
            "count": count,
        }
    if token == "hook pass":
        return {
            "tone": "approved",
            "kind": "hook",
            "title": "Boot hook",
            "detail": "A boot hook finished.",
            "count": count,
        }
    if token == "check pass":
        return {
            "tone": "approved",
            "kind": "check",
            "title": "Supervisor check",
            "detail": "The native check reported pass at start.",
            "count": count,
        }
    return None


def classify(projected: list[str]) -> dict:
    counts: dict[str, int] = {}
    dropped = False
    for token in projected:
        if token == "dropped":
            dropped = True
            continue
        counts[token] = counts.get(token, 0) + 1
    denied = []
    approved = []
    for token, count in counts.items():
        row = describe(token, count)
        if row is None:
            continue
        if row["tone"] == "denied":
            denied.append(row)
        else:
            approved.append(row)

    def rank(row: dict) -> tuple:
        policy_first = 0 if row["kind"] in ("policy", "network", "lifecycle") else 1
        return (policy_first, -row["count"], row["title"])

    denied.sort(key=rank)
    approved.sort(key=lambda row: (-row["count"], row["title"]))
    return {
        "dropped": dropped,
        "denied": denied[:24],
        "approved": approved[:24],
        "denied_total": sum(row["count"] for row in denied),
        "approved_total": sum(row["count"] for row in approved),
    }


def scrub(text: str) -> str:
    kept = []
    for line in text.splitlines():
        if not _SAFE_LOG.match(line):
            continue
        if any(word in line.lower() for word in ("password", "shadow", "private", "digest", "hook")):
            continue
        kept.append(line[:180])
    return "\n".join(kept[-20:])


def ssh_vm(script: str, timeout: int) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [
            "ssh",
            "-o",
            "UserKnownHostsFile=" + VM_KNOWN,
            "-o",
            "BatchMode=yes",
            "-o",
            "ConnectTimeout=8",
            "-o",
            "StrictHostKeyChecking=yes",
            VM,
            "sudo -n python3 -",
        ],
        input=script,
        text=True,
        capture_output=True,
        timeout=timeout,
        check=False,
    )


def reader_script() -> str:
    projector = open(__file__, encoding="utf-8").read().split("def project_line", 1)[1]
    projector = "def project_line" + projector.split("\ndef _negative", 1)[0]
    return projector + READER_TAIL.format(name=json.dumps(INSTANCE), ginux=json.dumps(GINUX_BIN))


READER_TAIL = r"""
import json, subprocess
from pathlib import Path
name = {name}
ginux = {ginux}
base = Path("/var/lib/ginux/instances") / name
if not base.is_dir() or not base.resolve().is_relative_to(Path("/var/lib/ginux/instances")):
    raise SystemExit(2)
status = subprocess.check_output([ginux, "status", name], text=True, stderr=subprocess.STDOUT)
info = {{}}
for line in status.splitlines():
    if ":" not in line:
        continue
    key, value = line.split(":", 1)
    info[key.strip()] = value.strip()
section = ""
wanted = {{
    "contract.filesystem.deny": "deny",
    "contract.network.outbound": "outbound",
    "contract.network.inbound": "inbound",
}}
found = {{"deny": [], "outbound": [], "inbound": []}}
config = (base / "config.toml").read_text(errors="replace")
for raw in config.splitlines():
    line = raw.strip()
    if line.startswith("[hooks") or line.startswith("[[hooks"):
        break
    if line.startswith("[") and line.endswith("]"):
        section = line[1:-1]
        continue
    if not line or line.startswith("#") or "=" not in line:
        continue
    key, value = line.split("=", 1)
    full = section + "." + key.strip() if section else key.strip()
    slot = wanted.get(full)
    if slot is None:
        continue
    value = value.strip()
    items = []
    if value.startswith("["):
        body = value[1:value.rfind("]")] if "]" in value else value[1:]
        for part in body.split(","):
            part = part.strip().strip('"').strip("'")
            if part:
                items.append(part)
    found[slot] = items
audit_path = base / "audit.log"
projected = []
dropped = False
size = 0
if audit_path.is_file():
    size = audit_path.stat().st_size
    lines = audit_path.read_text(errors="replace").splitlines()[-2000:]
    for line in lines:
        token = project_line(line)
        if token == "dropped":
            dropped = True
        elif token:
            projected.append(token)
print(json.dumps({{
    "state": info.get("state", ""),
    "contract": info.get("contract", ""),
    "pid": info.get("pid", ""),
    "deny": found["deny"],
    "outbound": found["outbound"],
    "inbound": found["inbound"],
    "audit_bytes": size,
    "projected": projected,
    "dropped": dropped,
}}))
"""


def _string_list(value, allowed: set[str] | None = None) -> list[str]:
    if not isinstance(value, list) or any(not isinstance(item, str) for item in value):
        raise ValueError("expected a list of strings")
    if allowed is not None and any(item not in allowed for item in value):
        raise ValueError("unexpected value")
    return value


def normalize_request(payload: dict) -> dict:
    if not isinstance(payload, dict):
        raise ValueError("expected an object")
    if payload.get("instance", INSTANCE) != INSTANCE:
        raise ValueError("this page only changes the claude guest")
    extra = set(payload) - {"instance", "maintenance", "deny", "wide"}
    if extra:
        raise ValueError("unexpected field")
    maintenance = payload.get("maintenance", False)
    if not isinstance(maintenance, bool):
        raise ValueError("maintenance must be true or false")
    wide = payload.get("wide", False)
    if not isinstance(wide, bool):
        raise ValueError("wide must be true or false")
    deny = _string_list(payload.get("deny", []), set(DENY_PATHS))
    ordered = [path for path in DENY_PATHS if path in deny]
    if maintenance:
        if ordered or not wide:
            raise ValueError("unlock is only the Maintenance preset")
        return {"maintenance": True, "deny": [], "outbound": list(WIDE_OUTBOUND)}
    outbound = list(WIDE_OUTBOUND if wide else TIGHT_OUTBOUND)
    return {"maintenance": False, "deny": ordered, "outbound": outbound}


def toml_array(values: list[str]) -> str:
    return "[" + ", ".join(json.dumps(item) for item in values) + "]"


def apply_argv(plan: dict) -> list[list[str]]:
    if plan["maintenance"]:
        return [["stop", INSTANCE], ["unlock", INSTANCE], ["start", INSTANCE]]
    sets = [
        "contract.filesystem.deny=" + toml_array(plan["deny"]),
        'contract.filesystem.write=["/"]',
        'contract.filesystem.create=["/"]',
        "contract.network.inbound=" + toml_array(INBOUND),
        "contract.network.outbound=" + toml_array(plan["outbound"]),
    ]
    command = ["set", INSTANCE]
    for entry in sets:
        command.extend(["--set", entry])
    return [["stop", INSTANCE], ["lock", INSTANCE], command, ["start", INSTANCE]]


def apply_script(plan: dict) -> str:
    commands = apply_argv(plan)
    return APPLY_TEMPLATE.format(ginux=json.dumps(GINUX_BIN), commands=json.dumps(commands))


APPLY_TEMPLATE = r"""
import json, subprocess, sys
ginux = {ginux}
commands = {commands}

def run(args):
    print("+ " + " ".join(args), flush=True)
    completed = subprocess.run([ginux, *args], text=True, capture_output=True)
    sys.stdout.write(completed.stdout)
    sys.stderr.write(completed.stderr)
    return completed.returncode

# stop, then either unlock or lock+set. A failed write starts the guest again
# on whatever contract is already on disk.
rc = run(commands[0])
if rc != 0:
    sys.exit(rc)
if len(commands) == 3:
    rc = run(commands[1])
    if rc != 0:
        run(commands[-1])
        sys.exit(rc)
    rc = run(commands[2])
    sys.exit(rc)
rc = run(commands[1])
if rc != 0:
    run(commands[-1])
    sys.exit(rc)
rc = run(commands[2])
if rc != 0:
    run(commands[-1])
    sys.exit(rc)
sys.exit(run(commands[3]))
"""


def read_remote() -> dict:
    completed = ssh_vm(reader_script(), timeout=25)
    if completed.returncode != 0:
        detail = scrub(completed.stdout + "\n" + completed.stderr) or "ssh failed"
        raise RuntimeError(detail)
    try:
        payload = json.loads(completed.stdout)
    except json.JSONDecodeError as exc:
        raise RuntimeError("the guest reply was not json") from exc
    for key in ("deny", "outbound", "inbound"):
        values = payload.get(key, [])
        if not isinstance(values, list) or any(not isinstance(item, str) for item in values):
            raise RuntimeError("the guest reply was incomplete")
        if any(len(item) > 80 or "\n" in item for item in values):
            raise RuntimeError("the guest reply was incomplete")
    projected = payload.get("projected", [])
    if not isinstance(projected, list):
        raise RuntimeError("the guest reply was incomplete")
    audit = classify([item for item in projected if isinstance(item, str)])
    if payload.get("dropped"):
        audit["dropped"] = True
    return {
        "ok": True,
        "instance": INSTANCE,
        "state": str(payload.get("state", ""))[:40],
        "contract": str(payload.get("contract", ""))[:40],
        "pid": str(payload.get("pid", ""))[:20],
        "deny": payload["deny"],
        "outbound": payload["outbound"],
        "inbound": payload["inbound"],
        "audit_bytes": int(payload.get("audit_bytes") or 0),
        "audit": audit,
        "read_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    }


def cached_state(force: bool = False) -> dict:
    now = time.time()
    if not force and _cache["body"] is not None and now - _cache["at"] < 1.5:
        return _cache["body"]
    with _read_lock:
        now = time.time()
        if not force and _cache["body"] is not None and now - _cache["at"] < 1.5:
            return _cache["body"]
        body = read_remote()
        _cache["at"] = time.time()
        _cache["body"] = body
        return body


def restart_code_server() -> str:
    """Start code-server inside the guest. Its stdout contains the password, so discard it."""
    remote = "sh /root/code-server.sh >/dev/null 2>&1"
    last = "down"
    for _ in range(15):
        completed = subprocess.run(
            [
                "ssh",
                "-o",
                "UserKnownHostsFile=" + GUEST_KNOWN,
                "-o",
                "BatchMode=yes",
                "-o",
                "ConnectTimeout=5",
                "-o",
                "StrictHostKeyChecking=yes",
                "-p",
                "2222",
                "-i",
                GUEST_KEY,
                GUEST,
                remote,
            ],
            text=True,
            capture_output=True,
            timeout=130,
            check=False,
        )
        if completed.returncode == 0:
            break
        last = "ssh"
        time.sleep(2)
    else:
        return last
    health = subprocess.run(
        ["curl", "-kfsS", "-o", "/dev/null", "-w", "%{http_code}", "--max-time", "8",
         "https://192.168.1.146:8443/healthz"],
        text=True,
        capture_output=True,
        timeout=15,
        check=False,
    )
    code = (health.stdout or "").strip()
    return code if code else "down"


def apply_plan(plan: dict) -> dict:
    if not _apply_lock.acquire(blocking=False):
        raise Busy()
    try:
        completed = ssh_vm(apply_script(plan), timeout=150)
        detail = scrub(completed.stdout + "\n" + completed.stderr)
        if completed.returncode != 0:
            raise RuntimeError(detail or "ginux did not apply the contract")
        code_server = restart_code_server()
        _cache["at"] = 0.0
        body = cached_state(force=True)
        body = dict(body)
        body["applied"] = True
        body["code_server"] = code_server
        if detail:
            body["ginux"] = detail
        return body
    finally:
        _apply_lock.release()


class Busy(Exception):
    pass


STATIC = {
    "/contracts/features.html": CONTRACTS / "features.html",
    "/contracts/claude-node.toml": CONTRACTS / "claude-node.toml",
}


class Handler(BaseHTTPRequestHandler):
    server_version = "ginux-ledger/1"

    def log_message(self, fmt: str, *args) -> None:
        message = fmt % args if args else fmt
        if any(word in message.lower() for word in ("password", "shadow", "digest")):
            message = "redacted"
        sys_stderr_write(message)

    def _send(self, status: int, body: bytes, content_type: str) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _json(self, status: int, payload: dict) -> None:
        self._send(status, json.dumps(payload).encode("utf-8"), "application/json; charset=utf-8")

    def do_GET(self) -> None:
        path = urlparse(self.path).path
        if path == "/":
            self.send_response(302)
            self.send_header("Location", "/contracts/features.html")
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            return
        if path == "/api/state":
            try:
                self._json(200, cached_state())
            except Exception as exc:
                self._json(502, {"ok": False, "error": scrub(str(exc)) or "could not read the guest"})
            return
        target = STATIC.get(path)
        if target is None or not target.is_file():
            self._json(404, {"ok": False, "error": "not found"})
            return
        data = target.read_bytes()
        kind = "text/html; charset=utf-8" if target.suffix == ".html" else "text/plain; charset=utf-8"
        self._send(200, data, kind)

    def do_POST(self) -> None:
        path = urlparse(self.path).path
        if path != "/api/apply":
            self._json(404, {"ok": False, "error": "not found"})
            return
        length = int(self.headers.get("Content-Length", "0") or "0")
        if length <= 0 or length > 8192:
            self._json(400, {"ok": False, "error": "expected a small json body"})
            return
        try:
            payload = json.loads(self.rfile.read(length).decode("utf-8"))
            plan = normalize_request(payload)
        except (json.JSONDecodeError, UnicodeDecodeError, ValueError) as exc:
            self._json(400, {"ok": False, "error": str(exc) or "bad request"})
            return
        try:
            self._json(200, apply_plan(plan))
        except Busy:
            self._json(409, {"ok": False, "error": "an apply is already running"})
        except Exception as exc:
            self._json(502, {"ok": False, "error": scrub(str(exc)) or "apply failed"})


def sys_stderr_write(message: str) -> None:
    import sys
    sys.stderr.write("%s [%s] %s\n" % (time.strftime("%H:%M:%S"), INSTANCE, message))


def self_test() -> None:
    sample = "\n".join([
        "emulate surface=audit-netlink result=-93",
        "emulate surface=kernel-setsid result=ok",
        "emulate surface=kernel-setpgid result=0",
        "emulate surface=kernel-ctty result=0",
        "GINUX_POLICY_AUDIT: action=deny policy=filesystem-write result=-1",
        "GINUX_POLICY_AUDIT: action=deny policy=setid result=-1",
        "GINUX_POLICY_AUDIT: action=deny policy=device-node result=-1",
        "GINUX_NETWORK_AUDIT: action=deny direction=egress port=80 result=-1",
        "GINUX_LIFECYCLE_AUDIT: action=deny result=-1 reason=invalid-virtual-poweroff",
        "GINUX_HOOK_AUDIT: action=complete result=pass",
        "GINUX_HOOK_AUDIT: action=dispatch index=0 failure=stop context=instance",
        "GINUX_NATIVE_CHECK: PASS",
        "GINUX_NATIVE_AUDIT: sequence=1 contract=deadbeef phase=entry syscall=1",
        "GINUX_AUDIT_DROPPED: instance=claude",
        'password: should-never-appear',
        "shadow = should-never-appear",
    ])
    projected = [token for token in (project_line(line) for line in sample.splitlines()) if token]
    assert "deadbeef" not in " ".join(projected)
    assert not any("password" in token or "shadow" in token for token in projected)
    grouped = classify(projected)
    denied = {row["title"]: row["count"] for row in grouped["denied"]}
    approved = {row["title"] for row in grouped["approved"]}
    assert denied["Filesystem write"] == 1
    assert denied["Audit socket"] == 1
    assert denied["Outbound port 80"] == 1
    assert "New session" in approved
    assert "Boot hook" in approved
    assert grouped["dropped"] is True
    workbench = normalize_request({"instance": "claude", "maintenance": False, "deny": ["/boot"], "wide": True})
    argv = apply_argv(workbench)
    assert argv[0] == ["stop", "claude"]
    assert argv[1] == ["lock", "claude"]
    assert "contract.filesystem.deny=[\"/boot\"]" in argv[2]
    assert "contract.network.outbound=[\"tcp:*\", \"udp:*\"]" in argv[2]
    assert "contract.network.inbound=[\"tcp:*\", \"udp:*\"]" in argv[2]
    assert not any("namespace" in item or "setuid" in item for item in argv[2])
    maintenance = normalize_request({"maintenance": True, "deny": [], "wide": True})
    assert apply_argv(maintenance) == [["stop", "claude"], ["unlock", "claude"], ["start", "claude"]]
    try:
        normalize_request({"maintenance": True, "deny": ["/boot"], "wide": True})
        raise AssertionError("maintenance with a deny list must fail")
    except ValueError:
        pass
    try:
        normalize_request({"deny": ["/root"], "wide": True, "maintenance": False})
        raise AssertionError("unknown deny path must fail")
    except ValueError:
        pass
    try:
        normalize_request({"instance": "rocky", "deny": ["/boot"], "wide": True, "maintenance": False})
        raise AssertionError("other instances must fail")
    except ValueError:
        pass
    leaked = scrub('shadow = abc\nclaude: started detached\npassword: no\n+ stop claude\n')
    assert "shadow" not in leaked and "password" not in leaked
    assert "claude: started detached" in leaked
    script = reader_script()
    assert "def project_line" in script
    assert "[hooks" in script
    remote: dict = {}
    exec(script.split("import json, subprocess", 1)[0], remote)
    assert remote["project_line"]("emulate surface=audit-netlink result=-93") == "emulate audit-netlink -93"
    assert remote["project_line"]("GINUX_NATIVE_AUDIT: contract=deadbeef phase=entry") is None
    print("self-test ok")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--bind", default="192.168.1.117")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return
    server = ThreadingHTTPServer((args.bind, args.port), Handler)
    print(f"ledger http://{args.bind}:{args.port}/contracts/features.html", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()

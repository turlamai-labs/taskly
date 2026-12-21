#!/usr/bin/env python3
"""Check the Glaze business schema, route bindings and generated client."""
import json
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

def main() -> int:
    glaze = json.loads((ROOT / "glaze-schema.json").read_text(encoding="utf-8"))
    schema = glaze["schema"]
    errors = []
    routes = {r["path"].removeprefix("/api/rpc/") for r in glaze["routes"]
              if r["method"] == "POST" and r["path"].startswith("/api/rpc/")}
    commands = {c["name"][3:4].lower() + c["name"][4:]: c
                for c in schema["commands"] if c["name"].startswith("rpc")}
    if routes != set(commands):
        errors.append(f"route/command mismatch: {routes ^ set(commands)}")
    records = {r["name"]: r for r in schema["records"]}
    def check_type(t, where):
        kind = t["kind"]
        if kind in ("optional", "list"):
            check_type(t["element"], where)
        elif kind == "reference":
            if t["name"] not in records:
                errors.append(f"{where}: missing record {t['name']}")
        elif kind != "scalar" or t["name"] not in ("String", "Int64", "Bool", "Null"):
            errors.append(f"{where}: untyped business value {t}")
    for name, cmd in commands.items():
        for p in cmd["parameters"]:
            check_type(p["type"], name + "." + p["name"])
        check_type(cmd["result"], name + " result")
    for name, rec in records.items():
        for f in rec["fields"]:
            check_type(f["type"], name + "." + f["name"])
    client = ROOT / "packages/core/src/rpc.ts"
    before = client.read_text(encoding="utf-8")
    probe = subprocess.run([sys.executable, str(ROOT / "scripts/gen-rpc-types.py")],
                           capture_output=True, text=True)
    if probe.returncode:
        errors.append(probe.stderr)
    elif before != client.read_text(encoding="utf-8"):
        errors.append("generated client is stale")
    if errors:
        print("\n".join(errors))
        return 1
    print(f"Glaze business surface PASS: {len(routes)} routes")
    return 0

if __name__ == "__main__":
    sys.exit(main())

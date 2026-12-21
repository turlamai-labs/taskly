#!/usr/bin/env python3
"""Generate the typed Taskly client from the Glaze schema baseline."""
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SCHEMA = ROOT / "glaze-schema.json"
OUT = ROOT / "packages" / "core" / "src" / "rpc.ts"


def camel(name: str) -> str:
    parts = re.split(r"[-_]", name)
    return parts[0] + "".join(p[:1].upper() + p[1:] for p in parts[1:])


def ts_type(t: dict) -> str:
    kind = t["kind"]
    if kind == "scalar":
        return {
            "String": "string",
            "Int64": "number",
            "Bool": "boolean",
            "Null": "null",
            "Value": "unknown",
        }[t["name"]]
    if kind == "optional":
        return f"{ts_type(t['element'])} | null"
    if kind == "list":
        return f"Array<{ts_type(t['element'])}>"
    if kind == "reference":
        return t["name"]
    raise SystemExit(f"unsupported type kind: {kind}")


def main() -> None:
    schema = json.loads(SCHEMA.read_text(encoding="utf-8"))["schema"]
    rpcs = [
        {"name": c["name"][3:4].lower() + c["name"][4:],
         "arguments": c["parameters"], "result": c["result"]}
        for c in schema["commands"] if c["name"].startswith("rpc")
    ]
    records = [r for r in schema["records"] if r["name"] != "Health"]
    lines = [
        "// Generated from glaze-schema.json by scripts/gen-rpc-types.py — do not edit.",
        "// Regenerate: pnpm gen:rpc (review the diff; the schema is the single source).",
        "",
        "import { apiPost } from './bridge';",
        "",
        "// ---- records (camelCase DTOs from Glaze) ----",
        "",
    ]
    for rec in records:
        lines.append(f"export interface {rec['name']} {{")
        for f in rec["fields"]:
            lines.append(f"  {camel(f['name'])}: {ts_type(f['type'])};")
        lines.append("}")
        lines.append("")

    lines.append("// ---- RPC surface ----")
    lines.append("")
    names = sorted(r["name"] for r in rpcs)
    lines.append("export const RPC_NAMES = [")
    for n in names:
        lines.append(f"  '{n}',")
    lines.append("] as const;")
    lines.append("")

    for rpc in sorted(rpcs, key=lambda r: r["name"]):
        name = rpc["name"]
        fn = camel(name)
        args = rpc["arguments"]
        params = []
        body = []
        for a in args:
            key = camel(a["name"])
            ty = ts_type(a["type"])
            optional = a["type"]["kind"] == "optional"
            # Optional DTO fields are nullable-but-required parameters:
            # TS forbids an optional parameter before a required one
            # (load_snapshot's list-id sits between view and show-completed),
            # and the wire codec treats null as the absent marker anyway.
            params.append(f"{key}: {ty}")
            body.append(f"{key}: {key} ?? null" if optional else key)
        result = ts_type(rpc["result"])
        ret = "Promise<void>" if rpc["result"] == {"kind": "scalar", "name": "Null"} else f"Promise<{result}>"
        lines.append(f"export function {fn}({', '.join(params)}): {ret} {{")
        if rpc["result"]["kind"] == "scalar" and rpc["result"]["name"] == "Null":
            lines.append(f"  return apiPost<null>('api/rpc/{name}', {{ {', '.join(body)} }}).then(() => undefined);")
        else:
            lines.append(f"  return apiPost<{result}>('api/rpc/{name}', {{ {', '.join(body)} }});")
        lines.append("}")
        lines.append("")

    OUT.write_text("\n".join(lines), encoding="utf-8", newline="\n")
    print(f"generated {OUT.relative_to(ROOT)}: {len(records)} records, {len(names)} RPCs")


if __name__ == "__main__":
    sys.exit(main())
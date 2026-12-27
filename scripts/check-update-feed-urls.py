#!/usr/bin/env python3
"""Keep Taskly's signed artifact URLs and client update feeds on one canonical owner.

This checks source configuration, not a generated/cryptographically verified
release manifest. Actual release assets, signatures and N→N+1 must be tested
at the exact release candidate before publication.
"""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parent.parent
CANONICAL = "https://github.com/turlamai-labs/taskly"
# Release assets are served through the Cloudflare download edge in front of
# the GitHub release; the update feeds stay on the canonical owner.
ASSET_BASE = "https://dl.jrtx.site/turlamai-labs/taskly"

REQUIRED = {
    "scripts/make-update-manifest.sh":
        'BASE_URL="${RELEASE_ASSET_BASE_URL:-' + ASSET_BASE
        + '/releases/download/$TAG}"',
    "racket/taskly/updater.rkt":
        '"' + CANONICAL + '/releases/latest/download"',
    "shared/spec/UPDATE.md":
        CANONICAL + '/releases/latest/download/update-manifest.json',
}

errors = []
for relative, expected in REQUIRED.items():
    text = (ROOT / relative).read_text(encoding="utf-8")
    if expected not in text:
        errors.append(f"{relative}: expected canonical release URL not found")

if errors:
    for error in errors:
        print(f"error: {error}", file=sys.stderr)
    raise SystemExit(1)
print("Taskly signed artifact and update-feed URL contracts match canonical owner")

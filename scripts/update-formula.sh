#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Furkan Köykıran
#
# Update Formula/fcode.rb from the latest ftooling/fcode GitHub release.
# Fails when the release or any platform checksum is missing.

set -euo pipefail

repo="${FCODE_REPO:-ftooling/fcode}"
api_base="https://api.github.com/repos/${repo}"
download_base="https://github.com/${repo}/releases/download"
headers=(-H "Accept: application/vnd.github+json")
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
  headers+=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
fi

tag="$(curl -fsSL --proto '=https' --tlsv1.2 "${headers[@]}" "${api_base}/releases/latest" \
  | python3 -c 'import json, sys; print(json.load(sys.stdin)["tag_name"])')"
version="${tag#v}"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z.-]+)?$ ]]; then
  echo "invalid release tag: ${tag}" >&2
  exit 1
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl -fsSL --proto '=https' --tlsv1.2 "${headers[@]}" \
  "${download_base}/${tag}/SHA256SUMS" -o "${tmp}/SHA256SUMS"

python3 - "$version" "${tmp}/SHA256SUMS" Formula/fcode.rb <<'PY'
import pathlib
import re
import sys

version, sums_path, formula_path = sys.argv[1:4]
suffixes = [
    "aarch64-apple-darwin",
    "x86_64-apple-darwin",
    "aarch64-unknown-linux-gnu",
    "x86_64-unknown-linux-gnu",
]
assets = {suffix: f"fcode-v{version}-{suffix}.tar.gz" for suffix in suffixes}
wanted = set(assets.values())
digests: dict[str, str] = {}
for line in pathlib.Path(sums_path).read_text().splitlines():
    parts = line.split()
    if len(parts) < 2:
        continue
    digest = parts[0].lower()
    name = parts[1].lstrip("*")
    if name.startswith("./"):
        name = name[2:]
    if name not in wanted:
        continue
    if not re.fullmatch(r"[0-9a-f]{64}", digest):
        raise SystemExit(f"malformed checksum for {name}")
    if name in digests and digests[name] != digest:
        raise SystemExit(f"conflicting checksums for {name}")
    digests[name] = digest

missing = sorted(name for name in wanted if name not in digests)
if missing:
    raise SystemExit("missing checksum(s): " + ", ".join(missing))

formula = pathlib.Path(formula_path)
lines = formula.read_text().splitlines(keepends=True)
pending = None
seen = set()
for index, line in enumerate(lines):
    if 'url "https://github.com/' in line and '/releases/download/' in line:
        matched = None
        for suffix, name in assets.items():
            pattern = re.compile(
                r'(releases/download/)v[^/"\']+(/fcode-v)[^/"\']+(-' + re.escape(suffix) + r'\.tar\.gz")'
            )
            if pattern.search(line):
                matched = (suffix, name, pattern)
                break
        if matched is not None:
            suffix, name, pattern = matched
            lines[index] = pattern.sub(
                rf"\g<1>v{version}\g<2>{version}\g<3>", line
            )
            pending = (suffix, name)
        continue
    if pending is not None and 'sha256 "' in line:
        suffix, name = pending
        indent = line[: len(line) - len(line.lstrip())]
        lines[index] = f'{indent}sha256 "{digests[name]}"\n'
        seen.add(suffix)
        pending = None

missing_blocks = [suffix for suffix in suffixes if suffix not in seen]
if missing_blocks:
    raise SystemExit("could not update formula block(s): " + ", ".join(missing_blocks))

formula.write_text("".join(lines))
print(f"updated Formula/fcode.rb to {version}")
PY

if grep -q "REPLACE_WITH_RELEASE_SHA256" Formula/fcode.rb; then
  echo "formula still contains a checksum placeholder" >&2
  exit 1
fi

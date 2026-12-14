#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "::error::Usage: promotion-guard.sh <env> <sha>" >&2
  exit 1
fi

TARGET_ENV="$1"
TARGET_SHA="$2"

if [ -z "${GITHUB_REPOSITORY:-}" ]; then
  echo "::error::GITHUB_REPOSITORY environment variable must be set." >&2
  exit 1
fi
if [[ ! "${TARGET_ENV}" =~ ^[A-Za-z0-9_-]+$ ]]; then
  echo "::error::Invalid target environment: ${TARGET_ENV}" >&2
  exit 1
fi
if [[ ! "${TARGET_SHA}" =~ ^[0-9a-fA-F]{40}$ ]]; then
  echo "::error::Invalid commit SHA: ${TARGET_SHA}" >&2
  exit 1
fi

DEPLOYMENTS_JSON="$(gh api "repos/${GITHUB_REPOSITORY}/deployments?environment=${TARGET_ENV}&sha=${TARGET_SHA}")"

PASSED="$(
  DEPLOYMENTS_JSON="${DEPLOYMENTS_JSON}" REPO="${GITHUB_REPOSITORY}" python3 - << 'PY'
import json
import os
import subprocess
import sys

deployments = json.loads(os.environ["DEPLOYMENTS_JSON"] or "[]")
if not isinstance(deployments, list):
    sys.exit(1)

repo = os.environ["REPO"]
for dep in deployments:
    if not isinstance(dep, dict):
        continue
    dep_id = dep.get("id")
    if dep_id is None:
        continue
    proc = subprocess.run(
        ["gh", "api", f"repos/{repo}/deployments/{dep_id}/statuses"],
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        print(proc.stderr, file=sys.stderr)
        sys.exit(proc.returncode)
    statuses = json.loads(proc.stdout or "[]")
    if not isinstance(statuses, list) or not statuses:
        continue
    if any(isinstance(s, dict) and s.get("created_at") for s in statuses):
        latest = max(
            enumerate(statuses),
            key=lambda pair: (str(pair[1].get("created_at") or ""), -pair[0]),
        )[1]
    else:
        latest = statuses[0]
    if isinstance(latest, dict) and latest.get("state") == "success":
        print("true")
        sys.exit(0)

print("false")
PY
)"

if [ "${PASSED}" != "true" ]; then
  echo "::error::Commit ${TARGET_SHA} has no successful ${TARGET_ENV} deployment. Promote to ${TARGET_ENV} first." >&2
  exit 1
fi

echo "Verified successful ${TARGET_ENV} deployment for ${TARGET_SHA}."

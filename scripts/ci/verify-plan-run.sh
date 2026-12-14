#!/usr/bin/env bash
set -euo pipefail

RUN_ID=""
ENV_NAME=""
STAGE_NAME=""
META_PATH=""
ACTOR=""
EXPECTED_WORKFLOW=".github/workflows/terraform-deploy.yml"
TWO_PERSON_ENVS="${TWO_PERSON_ENVS:-shared,prod}"
PROD_APPROVERS="${PROD_APPROVERS:-}"
CONFIRM_INPUT="${CONFIRM_INPUT:-}"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --run-id)
      RUN_ID="${2:-}"
      shift 2
      ;;
    --env)
      ENV_NAME="${2:-}"
      shift 2
      ;;
    --stage)
      STAGE_NAME="${2:-}"
      shift 2
      ;;
    --meta)
      META_PATH="${2:-}"
      shift 2
      ;;
    --actor)
      ACTOR="${2:-}"
      shift 2
      ;;
    --workflow)
      EXPECTED_WORKFLOW="${2:-}"
      shift 2
      ;;
    --two-person-envs)
      TWO_PERSON_ENVS="${2:-}"
      shift 2
      ;;
    --prod-approvers)
      PROD_APPROVERS="${2:-}"
      shift 2
      ;;
    --confirm)
      CONFIRM_INPUT="${2:-}"
      shift 2
      ;;
    *)
      echo "::error::Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

if [ -z "${GITHUB_REPOSITORY:-}" ]; then
  echo "::error::GITHUB_REPOSITORY environment variable must be set." >&2
  exit 1
fi
if [[ ! "${RUN_ID}" =~ ^[0-9]+$ ]]; then
  echo "::error::plan_run_id must be a numeric GitHub Actions run ID (got '${RUN_ID}')." >&2
  exit 1
fi
if [ -z "${ENV_NAME}" ] || [ -z "${STAGE_NAME}" ] || [ -z "${ACTOR}" ]; then
  echo "::error::--env, --stage, and --actor are required." >&2
  exit 1
fi
if [ -z "${META_PATH}" ] || [ ! -f "${META_PATH}" ]; then
  echo "::error::Saved plan metadata file not found: ${META_PATH}" >&2
  exit 1
fi

RUN_JSON="$(gh api "repos/${GITHUB_REPOSITORY}/actions/runs/${RUN_ID}")"

RUN_JSON="${RUN_JSON}" \
RUN_ID="${RUN_ID}" \
ENV_NAME="${ENV_NAME}" \
STAGE_NAME="${STAGE_NAME}" \
META_PATH="${META_PATH}" \
ACTOR="${ACTOR}" \
EXPECTED_WORKFLOW="${EXPECTED_WORKFLOW}" \
TWO_PERSON_ENVS="${TWO_PERSON_ENVS}" \
PROD_APPROVERS="${PROD_APPROVERS}" \
CONFIRM_INPUT="${CONFIRM_INPUT}" \
REPO="${GITHUB_REPOSITORY}" \
python3 - << 'PY'
import json
import os
import re
import sys

def fail(msg: str) -> None:
    print(f"::error::{msg}", file=sys.stderr)
    raise SystemExit(1)

run = json.loads(os.environ["RUN_JSON"] or "{}")
expected_workflow = os.environ["EXPECTED_WORKFLOW"].strip()
if run.get("path") != expected_workflow:
    fail(f"Plan run {os.environ['RUN_ID']} workflow path {run.get('path')!r} != {expected_workflow!r}.")
if run.get("event") != "workflow_dispatch":
    fail(f"Plan run {os.environ['RUN_ID']} event {run.get('event')!r} must be 'workflow_dispatch'.")
if run.get("head_branch") != "main":
    fail(f"Plan run {os.environ['RUN_ID']} head_branch {run.get('head_branch')!r} must be 'main'.")
if run.get("conclusion") != "success":
    fail(f"Plan run {os.environ['RUN_ID']} conclusion {run.get('conclusion')!r} must be 'success'.")

run_head_sha = str(run.get("head_sha") or "").strip()
if not re.fullmatch(r"[0-9a-f]{40}", run_head_sha):
    fail(f"Plan run {os.environ['RUN_ID']} head_sha {run_head_sha!r} is missing or invalid.")

triggering_actor = (run.get("triggering_actor") or {}).get("login")
fallback_actor = (run.get("actor") or {}).get("login")
run_actor = str(triggering_actor or fallback_actor or "").strip()
if not run_actor:
    fail(f"Plan run {os.environ['RUN_ID']} missing triggering_actor/actor login.")

with open(os.environ["META_PATH"], "r", encoding="utf-8") as fh:
    meta = json.load(fh)

required_keys = ("repo", "env", "stage", "sha", "actor", "run_id", "destroy", "created_at")
missing_keys = [k for k in required_keys if k not in meta]
if missing_keys:
    fail(f"plan-meta.json missing required keys: {', '.join(missing_keys)}.")

if meta["repo"] != os.environ["REPO"]:
    fail(f"plan-meta.json repo {meta['repo']!r} != {os.environ['REPO']!r}.")
if str(meta["run_id"]) != os.environ["RUN_ID"]:
    fail(f"plan-meta.json run_id {meta['run_id']!r} != {os.environ['RUN_ID']!r}.")
if meta["env"] != os.environ["ENV_NAME"]:
    fail(f"plan-meta.json env {meta['env']!r} != input env {os.environ['ENV_NAME']!r}.")
if meta["stage"] != os.environ["STAGE_NAME"]:
    fail(f"plan-meta.json stage {meta['stage']!r} != input stage {os.environ['STAGE_NAME']!r}.")

plan_sha = str(meta["sha"]).strip()
if not re.fullmatch(r"[0-9a-f]{40}", plan_sha):
    fail(f"plan-meta.json sha {plan_sha!r} is not a 40-char commit SHA.")
if plan_sha != run_head_sha:
    fail(f"plan-meta.json sha {plan_sha!r} != run.head_sha {run_head_sha!r}.")

meta_actor = str(meta["actor"]).strip()
if meta_actor != run_actor:
    fail(f"plan-meta.json actor {meta_actor!r} != run actor {run_actor!r}.")

two_person_envs = {
    item.strip() for item in os.environ.get("TWO_PERSON_ENVS", "").split(",") if item.strip()
}
if os.environ["ENV_NAME"] in two_person_envs:
    actor = os.environ["ACTOR"].strip()
    if actor == run_actor:
        fail(f"Two-person rule: approver '{actor}' cannot be the plan author '{run_actor}'.")
    approvers = {
        item.strip() for item in os.environ.get("PROD_APPROVERS", "").split(",") if item.strip()
    }
    if not approvers or actor not in approvers:
        fail(f"Approver '{actor}' is not in PROD_APPROVERS for environment '{os.environ['ENV_NAME']}'.")

destroy_flag = meta["destroy"]
if not isinstance(destroy_flag, bool):
    fail("plan-meta.json 'destroy' must be a boolean.")
if destroy_flag:
    expected_confirm = f"DESTROY {os.environ['ENV_NAME']}/{os.environ['STAGE_NAME']}"
    if os.environ.get("CONFIRM_INPUT", "") != expected_confirm:
        fail(f"Applying a destroy plan requires confirm='{expected_confirm}'.")

github_output = os.environ.get("GITHUB_OUTPUT", "").strip()
if github_output:
    with open(github_output, "a", encoding="utf-8") as out_fh:
        out_fh.write(f"plan_sha={plan_sha}\n")
        out_fh.write(f"plan_destroy={'true' if destroy_flag else 'false'}\n")

print(f"Verified plan run {os.environ['RUN_ID']} for {os.environ['ENV_NAME']}/{os.environ['STAGE_NAME']} at {plan_sha}.")
PY

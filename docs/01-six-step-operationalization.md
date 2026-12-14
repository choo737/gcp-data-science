# Six-Step Enterprise Operationalization Guide

Use this guide to take `gcp-data-science` from Day-0 setup to Day-2 regulated operations.

## Step 1: Day 0 - Private Repository and MRM Environments

1. Create a private repository from `choo737/gcp-data-science` (`gh repo create --private`).
2. Protect the `main` branch and require `CODEOWNERS` reviews across `modules/`, `src/`, and `stages/`.
3. Configure GitHub Environments `dev`, `uat`, `model-validator`, and `prod` (private repos need `github_team` or `github_enterprise`).
4. Set `PROD_APPROVERS` for two-person `prod` applies, and require `model-validator` and `prod` reviewers on `github_enterprise`.
5. Configure `GCP_WIF_PROVIDER`, `GCP_DS_WIF_SA`, and `GCP_TFSTATE_BUCKET`. Also set `IAC_OUTPUTS_BUCKET`, `ARTIFACT_REGISTRY_REPOSITORY`, and `PROD_APPROVERS`.
6. Set `MRM_EVAL_INPUT_JSON` inside `model-validator`. Set `ALLOW_INFRA_ONLY_PROD_APPLY` to `true` for infrastructure-only `prod` applies.

## Step 2: Day 1 - Link Upstream Landing Zone Outputs

Link upstream `gcp-foundation` outputs into `stages/enterprise/` before running Terraform.

```bash
./scripts/link-stages.sh --env dev \
  --from-gcs gs://<outputs-bucket>/foundation-outputs.json \
  stages/enterprise
```

For Brownfield estates, generate `stages/enterprise/00_linked.auto.tfvars.json` via `gcp-launchpad/scripts/generate-brownfield-link.py`.

## Step 3: Day 1 - Build Signed CPR and Scorer Containers

1. Run `.github/workflows/build-cpr-and-scorer.yml` to build `cpr-treeshap` and `xai-scorer`.
2. Both Dockerfiles enforce `--require-hashes --no-deps` against locked `requirements.lock` files.
3. Its `publish` job commits `@sha256` digests to `stages/enterprise/images.tfvars.json` on `bump/images-<short_sha>`.
4. Merge that PR from the printed compare link so identical digests flow `dev`, `uat`, and `prod`.

## Step 4: Day 1 - Deploy Baseline (`dev` and `uat`)

1. Copy `stages/enterprise/envs/dev.tfvars.example` to `stages/enterprise/envs/dev.tfvars`.
2. Deploy Track A (`ds_serving_track = "bqml_batch"`, `enable_bqml_schedule = false`) first in `dev`.
3. Promote `uat` with `ds_serving_track = "both"` and `enable_online_feature_store = false` to avoid idle Bigtable cost.
4. Opt into `enable_online_feature_store = true` in `asia-southeast1` only when `<25 ms` online serving is required.

## Step 5: Day 2 - Execute Mathematical MRM Gate Before `prod`

1. Run `python3 -m src.mrm_validation.evaluate_gate --input-json <eval.json> --output-card model_card.json`.
2. Confirm ROC-AUC and KS beat thresholds without regressing against the incumbent model.
3. Confirm subgroup disparate impact is `>= 0.80` and false-positive-rate gap is `<= 0.05`.
4. Confirm TreeSHAP vs BQML log-odds parity drift stays `<= 0.00001`.
5. Set `MRM_EVAL_INPUT_JSON` inside `model-validator`. Or set `ALLOW_INFRA_ONLY_PROD_APPLY` to `true` for infrastructure-only applies.
6. Dispatch `terraform-deploy.yml` for `prod` with `mode=plan`, then have an approver run `mode=apply` with `plan_run_id`.
   Applying any plan that deletes resources needs `confirm=DESTROY <env>/<stage>`.
7. `apply` runs `promotion-guard-prod` (`promotion-guard.sh uat` and `verify-plan-run.sh`). It then runs `model-validator-gate` and `apply-prod`.

## Step 6: Day 2 - Operate, Reconcile, and Audit

- Monitor `ml_xai_audit_ledger` daily and reconcile against `vertex_predict_raw_tap`.
- Verify Cloud Monitoring alerts on Track A Workflows (formerly Cloud Workflows) failures.
- Rotate models through challenger evaluation rather than editing production endpoints manually.

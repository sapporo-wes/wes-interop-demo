#!/usr/bin/env bash
# submit_weskit_nf.sh — Run the Nextflow workflow for both populations on a
# WESkit endpoint and compare the summaries with the Snakemake reference.
# Usage: bash scripts/submit_weskit_nf.sh
#
# Workflow: workflow/snp-freq.nf, sent as workflow attachments together with
#           workflow/nextflow.config and workflow/envs/bcftools-nf.yaml. WESkit
#           stores attachments under flattened names (envs/x becomes envs_x),
#           so the env file is attached as bcftools-nf.yaml and named by the
#           bcftools_env parameter.
# Params:   params/jpt_params_weskit_nf.json, params/ceu_params_weskit_nf.json
#           (override with JPT_PARAMS / CEU_PARAMS). No engine parameters:
#           WESkit does not let clients choose a Nextflow profile, and conda is
#           the default in nextflow.config. workflow_type_version must be one
#           of the NFL versions in WESkit's service-info.
# Outputs:  WESkit does not pass --outdir, so the summary is results/summary.tsv
#           in the run directory.
# Reference: example-results/ (or $REFERENCE_DIR), the Snakemake summaries.
# Output:    run-logs/<date>_weskit-nf/ (or $RESULTS_DIR):
#            service-info.json, {JPT,CEU}/{request/,post_response.json,
#            client.log,run_log.json,summary.tsv,engine/nextflow.log} and
#            combined/
set -euo pipefail

WESKIT_ENDPOINT="${WESKIT_ENDPOINT:-https://192.168.49.2:30132}"
WESKIT_CACERT="${WESKIT_CACERT-$HOME/interoperability/helm-deployment/certs/weskit.crt}"
RESULTS_DIR="${RESULTS_DIR:-run-logs/$(date -u +%F)_weskit-nf}"
REFERENCE_DIR="${REFERENCE_DIR:-example-results}"
JPT_PARAMS="${JPT_PARAMS:-params/jpt_params_weskit_nf.json}"
CEU_PARAMS="${CEU_PARAMS:-params/ceu_params_weskit_nf.json}"
NF_WORKFLOW="workflow/snp-freq.nf"
NF_CONFIG="workflow/nextflow.config"
NF_CONDA_ENV="workflow/envs/bcftools-nf.yaml"

WES="$WESKIT_ENDPOINT/ga4gh/wes/v1"
OUTPUTS="$WESKIT_ENDPOINT/weskit/v1/runs"
CURL=(curl)
if [[ -n "$WESKIT_CACERT" && -f "$WESKIT_CACERT" ]]; then
    CURL+=(--cacert "$WESKIT_CACERT")
fi
ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }

if [[ -e "$RESULTS_DIR/JPT" || -e "$RESULTS_DIR/CEU" ]]; then
    echo "$RESULTS_DIR already has run records; set RESULTS_DIR to a new directory." >&2
    exit 1
fi
mkdir -p "$RESULTS_DIR/combined"

# submit_site <params.json> <POP>: submit one run, wait for it, and keep the
# request, POST response, status trace, run log, summary and engine logs in
# $RESULTS_DIR/<POP>/.
submit_site() {
    local params="$1" label="$2"
    local out="$RESULTS_DIR/$label"
    mkdir -p "$out/request" "$out/engine"
    cp "$params" "$out/request/params.json"
    cp "$NF_WORKFLOW" "$NF_CONFIG" "$NF_CONDA_ENV" "$out/request/"
    (cd "$out/request" && sha256sum params.json snp-freq.nf nextflow.config bcftools-nf.yaml > SHA256SUMS)
    local p="$out/request/params.json"

    echo "submitted_at: $(ts)" > "$out/client.log"
    "${CURL[@]}" -fsS -X POST "$WES/runs" \
        -H "Accept: application/json" \
        -F workflow_type="$(jq -r .workflow_type "$p")" \
        -F workflow_type_version="$(jq -r .workflow_type_version "$p")" \
        -F workflow_url="$(jq -r .workflow_url "$p")" \
        -F workflow_engine="$(jq -r .workflow_engine "$p")" \
        -F workflow_engine_parameters="$(jq -c .workflow_engine_parameters "$p")" \
        -F workflow_params="$(jq -c .workflow_params "$p")" \
        -F tags="$(jq -c .tags "$p")" \
        -F "workflow_attachment=@$out/request/snp-freq.nf;filename=snp-freq.nf" \
        -F "workflow_attachment=@$out/request/nextflow.config;filename=nextflow.config" \
        -F "workflow_attachment=@$out/request/bcftools-nf.yaml;filename=bcftools-nf.yaml" \
        > "$out/post_response.json"
    local run_id state
    run_id="$(jq -r .run_id "$out/post_response.json")"
    echo "run_id: $run_id" | tee -a "$out/client.log"

    while true; do
        state="$("${CURL[@]}" -fsS "$WES/runs/$run_id/status" | jq -r .state)"
        echo "$(ts) $state" >> "$out/client.log"
        echo "[$label] $state"
        case "$state" in COMPLETE|EXECUTOR_ERROR|SYSTEM_ERROR|CANCELED) break ;; esac
        sleep 10
    done
    echo "finished_at: $(ts) state: $state" >> "$out/client.log"

    "${CURL[@]}" -fsS "$WES/runs/$run_id" | jq . > "$out/run_log.json"
    # Keep the Nextflow log: it names the Nextflow version that ran (WESkit's
    # service-info gives a configured label). The outputs endpoint serves only
    # files listed in the run log's outputs, which leave out the engine's
    # stdout/stderr under .weskit/; those stay in the run directory.
    "${CURL[@]}" -fsS -o "$out/engine/nextflow.log" "$OUTPUTS/$run_id/outputs/.nextflow.log" \
        || echo "[$label] could not fetch .nextflow.log" >&2
    if [[ "$state" != COMPLETE ]]; then
        echo "[$label] Run failed: $state (engine logs in $out/engine/)" >&2
        jq '{exit_code: .run_log.exit_code, stderr: .run_log.stderr}' "$out/run_log.json" >&2
        return 1
    fi
    "${CURL[@]}" -fsS -o "$out/summary.tsv" "$OUTPUTS/$run_id/outputs/results/summary.tsv"
}

"${CURL[@]}" -fsS "$WES/service-info" | jq . > "$RESULTS_DIR/service-info.json"

# Runs are sequential: concurrent runs on one worker race on the shared conda
# package cache while creating the bcftools env.
echo "==> Submitting JPT to WESkit (Nextflow)..."
submit_site "$JPT_PARAMS" JPT

echo "==> Submitting CEU to WESkit (Nextflow)..."
submit_site "$CEU_PARAMS" CEU

echo "==> Aggregating..."
# Use uv for aggregate.py's dependencies when available; else plain python3.
if command -v uv >/dev/null; then
    PY=(uv run --no-project --with scipy --with matplotlib --with numpy python3)
else
    PY=(python3)
fi
"${PY[@]}" scripts/aggregate.py \
    "$RESULTS_DIR/JPT/summary.tsv" \
    "$RESULTS_DIR/CEU/summary.tsv" \
    --output "$RESULTS_DIR/combined/combined_results.tsv" \
    --plot "$RESULTS_DIR/combined/allele_freq_comparison.png"

echo ""
echo "==> Comparing against $REFERENCE_DIR/ ..."
FAIL=0
# reference file : result file
for pair in "summary_jpt.tsv:JPT/summary.tsv" \
            "summary_ceu.tsv:CEU/summary.tsv" \
            "combined_results.tsv:combined/combined_results.tsv"; do
    ref="$REFERENCE_DIR/${pair%%:*}"; res="$RESULTS_DIR/${pair#*:}"
    if diff -u "$ref" "$res" > "$res.diff"; then
        echo "  IDENTICAL  $res"
        rm -f "$res.diff"
    else
        echo "  DIFFERS    $res  (see $res.diff)"
        FAIL=1
    fi
done

echo ""
if [[ $FAIL -eq 0 ]]; then
    echo "PASS: Nextflow results on WESkit match the Snakemake reference."
else
    echo "FAIL: results differ from reference." >&2
    exit 1
fi

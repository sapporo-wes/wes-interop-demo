#!/usr/bin/env bash
# Local execution tests for workflow/snp-freq.nf. See tests/nextflow/README.md.
#
#   bash tests/nextflow/run_tests.sh [output-dir]
#
# Needs on PATH: nextflow, snakemake, bcftools, bgzip, tabix, python3, and
# conda (conda profile) or docker (docker profile).
#
# Environment:
#   NF_PROFILE          profile that provides bcftools: conda (default), docker, or
#                       none (no -profile: the config's default, conda)
#   NXF_VER             Nextflow version to run (the launcher fetches it if needed)
#   NXF_CONDA_CACHEDIR  conda env cache for Nextflow (default: tests/nextflow/output/conda-cache)
#   SMK_CONDA_PREFIX    conda env cache for Snakemake (default: tests/nextflow/output/snakemake-conda)
#
# Every workflow run gets a fresh launch directory, work directory and outdir;
# -resume is never used. The env caches only hold software environments.
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
PROFILE=${NF_PROFILE:-conda}
OUT=${1:-$HERE/output/run-$(date +%Y%m%dT%H%M%S)-$PROFILE${NXF_VER:+-nf$NXF_VER}}
NXF_CONDA_CACHEDIR=${NXF_CONDA_CACHEDIR:-$HERE/output/conda-cache}
SMK_CONDA_PREFIX=${SMK_CONDA_PREFIX:-$HERE/output/snakemake-conda}
mkdir -p "$NXF_CONDA_CACHEDIR" "$SMK_CONDA_PREFIX"
NXF_CONDA_CACHEDIR=$(cd "$NXF_CONDA_CACHEDIR" && pwd)
SMK_CONDA_PREFIX=$(cd "$SMK_CONDA_PREFIX" && pwd)
export NXF_CONDA_CACHEDIR

WF=$REPO/workflow/snp-freq.nf
SMK=$REPO/workflow/snp-freq.smk
BED=$REPO/data/target_snps.bed
FIXTURE=$HERE/fixture
EXPECTED=$HERE/expected/fixture_expected.tsv
ARCHIVE=$REPO/run-logs/2026-10-09_sapporo-only
CHECK=(python3 "$HERE/check_summary.py")

case $PROFILE in
  conda|none) need_engine=conda; PROFILE_ARGS=() ;;
  docker) need_engine=docker; PROFILE_ARGS=() ;;
  *) echo "NF_PROFILE must be conda, docker or none, not '$PROFILE'" >&2; exit 2 ;;
esac
[[ $PROFILE == none ]] || PROFILE_ARGS=(-profile "$PROFILE")
for tool in nextflow snakemake conda bcftools bgzip tabix python3 $need_engine; do
  command -v "$tool" >/dev/null || { echo "Not on PATH: $tool" >&2; exit 2; }
done
if [[ -e $OUT ]]; then
  echo "Output directory already exists: $OUT (give a new one)" >&2
  exit 2
fi
OUT=$(mkdir -p "$OUT" && cd "$OUT" && pwd)
REPORT=$OUT/report.txt

npass=0
nfail=0
note() { echo "$*" | tee -a "$REPORT"; }
pass() { note "PASS  $*"; npass=$((npass + 1)); }
fail() { note "FAIL  $*"; nfail=$((nfail + 1)); }
# Run a command, keep its output in the report, and count it as one check.
check() {
  local label=$1; shift
  local log
  if log=$("$@" 2>&1); then
    pass "$label"
  else
    fail "$label"
  fi
  [[ -z $log ]] || sed 's/^/        /' <<<"$log" | tee -a "$REPORT"
}

# run_nf NAME SITE VCF SAMPLES REGIONS: one Nextflow run in a fresh directory.
run_nf() {
  local name=$1 site=$2 vcf=$3 samples=$4 regions=$5
  local dir=$OUT/nf/$name rc=0
  mkdir -p "$dir"
  local cmd=(nextflow -log "$dir/nextflow.log" run "$WF" "${PROFILE_ARGS[@]}" -ansi-log false
             -work-dir "$dir/work" --vcf "$vcf" --samples "$samples" --regions "$regions"
             --site_id "$site" --outdir "$dir/results")
  printf '%q ' "${cmd[@]}" > "$dir/command.txt"
  (cd "$dir" && "${cmd[@]}") > "$dir/console.txt" 2>&1 || rc=$?
  echo "$rc" > "$dir/exit_code"
}

# run_nf_wes NAME SITE VCF SAMPLES REGIONS: launch the way a WES server that
# flattens attachment names (WESkit) does: snp-freq.nf, nextflow.config and
# bcftools-nf.yaml side by side in the launch directory, with no envs/
# directory, the parameters in a -params-file, and no -profile.
run_nf_wes() {
  local name=$1 site=$2 vcf=$3 samples=$4 regions=$5
  local dir=$OUT/nf/$name rc=0
  mkdir -p "$dir"
  cp "$REPO/workflow/snp-freq.nf" "$REPO/workflow/nextflow.config" "$dir/"
  cp "$REPO/workflow/envs/bcftools-nf.yaml" "$dir/bcftools-nf.yaml"
  python3 -c 'import json, sys
keys = ["vcf", "samples", "regions", "site_id", "bcftools_env"]
print(json.dumps(dict(zip(keys, sys.argv[1:]))))' \
    "$vcf" "$samples" "$regions" "$site" bcftools-nf.yaml > "$dir/params.json"
  local cmd=(nextflow -log "$dir/nextflow.log" run snp-freq.nf -ansi-log false
             -params-file params.json -work-dir work)
  printf '%q ' "${cmd[@]}" > "$dir/command.txt"
  (cd "$dir" && "${cmd[@]}") > "$dir/console.txt" 2>&1 || rc=$?
  echo "$rc" > "$dir/exit_code"
}

# run_smk NAME SITE VCF SAMPLES REGIONS: one run of the unmodified snp-freq.smk.
run_smk() {
  local name=$1 site=$2 vcf=$3 samples=$4 regions=$5
  local dir=$OUT/smk/$name rc=0
  mkdir -p "$dir"
  printf 'vcf: %s\nsamples: %s\nregions: %s\nsite_id: %s\n' "$vcf" "$samples" "$regions" "$site" > "$dir/config.yaml"
  local cmd=(snakemake --snakefile "$SMK" --directory "$dir" --configfile "$dir/config.yaml"
             --use-conda --conda-prefix "$SMK_CONDA_PREFIX" --cores 1)
  printf '%q ' "${cmd[@]}" > "$dir/command.txt"
  "${cmd[@]}" > "$dir/console.txt" 2>&1 || rc=$?
  echo "$rc" > "$dir/exit_code"
}

# A successful Nextflow run publishes summary.tsv and nothing else.
nf_succeeded() {
  local dir=$OUT/nf/$1
  [[ $(cat "$dir/exit_code") == 0 ]] || { echo "exit code $(cat "$dir/exit_code"); see $dir/console.txt"; return 1; }
  [[ $(ls -A "$dir/results") == summary.tsv ]] || { echo "published: $(ls -A "$dir/results")"; return 1; }
  echo "exit 0; published only summary.tsv"
}

# The run executed all three processes and took nothing from a cache.
nf_fresh() {
  local console=$OUT/nf/$1/console.txt
  local submitted cached
  submitted=$(grep -c 'Submitted process >' "$console" || true)
  cached=$(grep -c 'Cached process >' "$console" || true)
  echo "submitted processes: $submitted; cached: $cached"
  [[ $submitted == 3 && $cached == 0 ]]
}

same_file() {
  if cmp -s "$1" "$2"; then
    echo "identical: $1 $2"
  else
    diff "$1" "$2" || true
    return 1
  fi
}

# recount_agrees VCF SAMPLES REGIONS OUT EXPECTED: recount AC/AN in Python and
# compare the table with EXPECTED.
recount_agrees() {
  "${CHECK[@]}" expected --vcf "$1" --samples "$2" --regions "$3" > "$4" && "${CHECK[@]}" agree "$5" "$4"
}

sha256_is() {
  local got
  got=$(sha256sum "$1" | cut -d' ' -f1)
  echo "$got"
  [[ $got == "$2" ]]
}

merged_is_complete() {
  local n r
  n=$(bcftools query -l "$1" | wc -l)
  r=$(bcftools view -H "$1" | wc -l)
  echo "samples=$n records=$r ($(wc -l < "$2") JPT, $(wc -l < "$3") CEU)"
  [[ $n == 203 && $r == 3 ]]
}

different_dirs() {
  echo "$1"
  echo "$2"
  [[ $1 != "$2" && -d $1 && -d $2 ]]
}

nf_failed() {
  local rc
  rc=$(cat "$OUT/nf/$1/exit_code")
  echo "exit code $rc"
  [[ $rc != 0 ]]
}

nothing_published() {
  if [[ -n $(ls -A "$OUT/nf/$1/results" 2>/dev/null) ]]; then
    echo "published: $(ls -A "$OUT/nf/$1/results")"
    return 1
  fi
  echo "results/ is absent or empty"
}

# All three tasks activated a conda env from the cache, and the launch
# directory has no envs/, so the env came from the flat bcftools-nf.yaml.
used_flat_conda_env() {
  local dir=$OUT/nf/$1 n
  [[ ! -e $dir/envs ]] || { echo "$dir/envs exists"; return 1; }
  n=$(grep -l "activate $NXF_CONDA_CACHEDIR/" "$dir"/work/*/*/.command.run 2>/dev/null | wc -l)
  echo "tasks that activate a conda env from $NXF_CONDA_CACHEDIR: $n of 3; no envs/ in the launch directory"
  [[ $n == 3 ]]
}

failed_in_subset_on_s99() {
  grep -m1 "Error executing process > 'SUBSET'" "$1" && grep -m1 "S99" "$1"
}

smk_matches_nf() {
  local rc
  rc=$(cat "$OUT/smk/$1/exit_code")
  [[ $rc == 0 ]] || { echo "snakemake exit code $rc; see $OUT/smk/$1/console.txt"; return 1; }
  same_file "$OUT/smk/$1/summary.tsv" "$OUT/nf/$1/results/summary.tsv"
}

note "snp-freq.nf local tests  (profile: $PROFILE)"
note "output: $OUT"
note "started: $(date -u +%FT%TZ)"

# ---------------------------------------------------------------------------
note ""
note "== 1. Inputs (prepared without either workflow)"
FX=$OUT/fixture
mkdir -p "$FX"
bgzip -c "$FIXTURE/fixture.vcf" > "$FX/chr.vcf.gz"
tabix -p vcf "$FX/chr.vcf.gz"
# Same records with plain contig names (2, 12, 15), as in the 1000 Genomes GRCh38 release.
sed -e 's/^##contig=<ID=chr/##contig=<ID=/' -e 's/^chr//' "$FIXTURE/fixture.vcf" | bgzip -c > "$FX/nochr.vcf.gz"
tabix -p vcf "$FX/nochr.vcf.gz"
sed 's/^chr//' "$BED" > "$FX/target_snps.nochr.bed"

check "fixture: recount of AC/AN from the genotypes equals the hand-derived table" \
  recount_agrees "$FIXTURE/fixture.vcf" "$FIXTURE/samples.txt" "$BED" "$FX/expected.recount.tsv" "$EXPECTED"
check "fixture: excluded samples and off-target records would change the result if mishandled" \
  "${CHECK[@]}" sanity --vcf "$FIXTURE/fixture.vcf" --samples "$FIXTURE/samples.txt" --regions "$BED"
check "fixture: plain-contig VCF + chr BED gives the same expected table" \
  recount_agrees "$FX/nochr.vcf.gz" "$FIXTURE/samples.txt" "$BED" "$FX/expected.nochr.tsv" "$EXPECTED"

RD=$OUT/realdata
mkdir -p "$RD"
for pop in JPT CEU; do
  src=$ARCHIVE/$pop/server_run_dir/exe/subset.raw.vcf.gz
  want=$(awk '$2 == "./exe/subset.raw.vcf.gz" {print $1}' "$ARCHIVE/$pop/genotype_intermediates.sha256")
  check "real data: archived $pop subset.raw.vcf.gz matches its recorded sha256" \
    sha256_is "$src" "$want"
  bcftools sort -T "$RD/sort.$pop." -Oz -o "$RD/$pop.vcf.gz" "$src" 2> "$RD/sort.$pop.log"
  tabix -p vcf "$RD/$pop.vcf.gz"
  bcftools query -l "$RD/$pop.vcf.gz" > "$RD/${pop}_samples.txt"
done
bcftools merge -Oz -o "$RD/JPT_CEU.vcf.gz" "$RD/JPT.vcf.gz" "$RD/CEU.vcf.gz"
tabix -p vcf "$RD/JPT_CEU.vcf.gz"
check "real data: merged JPT+CEU VCF has 104 + 99 = 203 samples and 3 records" \
  merged_is_complete "$RD/JPT_CEU.vcf.gz" "$RD/JPT_samples.txt" "$RD/CEU_samples.txt"
for pop in JPT CEU; do
  "${CHECK[@]}" expected --vcf "$RD/JPT_CEU.vcf.gz" --samples "$RD/${pop}_samples.txt" --regions "$BED" \
    > "$RD/expected_$pop.tsv"
done

# ---------------------------------------------------------------------------
note ""
note "== 2. Nextflow runs"
run_nf fixture_chr        TEST "$FX/chr.vcf.gz"   "$FIXTURE/samples.txt"         "$BED"
run_nf fixture_chr_rep    TEST "$FX/chr.vcf.gz"   "$FIXTURE/samples.txt"         "$BED"
run_nf fixture_nochr      TEST "$FX/nochr.vcf.gz" "$FIXTURE/samples.txt"         "$BED"
run_nf fixture_bed_nochr  TEST "$FX/chr.vcf.gz"   "$FIXTURE/samples.txt"         "$FX/target_snps.nochr.bed"
run_nf fail_missing_sample TEST "$FX/chr.vcf.gz"  "$FIXTURE/samples_missing.txt" "$BED"
run_nf real_JPT           JPT  "$RD/JPT_CEU.vcf.gz" "$RD/JPT_samples.txt"        "$BED"
run_nf real_CEU           CEU  "$RD/JPT_CEU.vcf.gz" "$RD/CEU_samples.txt"        "$BED"
run_nf_wes wes_flat_fixture TEST "$FX/chr.vcf.gz" "$FIXTURE/samples.txt"         "$BED"
note "runs: $(cd "$OUT/nf" && echo *)"

# ---------------------------------------------------------------------------
note ""
note "== 3. Nextflow output vs independently derived expected values"
for name in fixture_chr fixture_nochr fixture_bed_nochr; do
  check "nf/$name: run succeeded" nf_succeeded "$name"
  check "nf/$name: summary matches the hand-derived expected values" \
    "${CHECK[@]}" check --summary "$OUT/nf/$name/results/summary.tsv" --expected "$EXPECTED" --site TEST
done
for pop in JPT CEU; do
  check "nf/real_$pop: run succeeded" nf_succeeded "real_$pop"
  check "nf/real_$pop: summary matches AC/AN recounted from the genotypes" \
    "${CHECK[@]}" check --summary "$OUT/nf/real_$pop/results/summary.tsv" --expected "$RD/expected_$pop.tsv" --site "$pop"
done

# ---------------------------------------------------------------------------
note ""
note "== 4. Two runs in fresh work directories, no -resume"
check "nf/fixture_chr: all processes executed, none cached" nf_fresh fixture_chr
check "nf/fixture_chr_rep: run succeeded" nf_succeeded fixture_chr_rep
check "nf/fixture_chr_rep: all processes executed, none cached" nf_fresh fixture_chr_rep
check "nf/fixture_chr_rep: work directory is not the first run's" \
  different_dirs "$OUT/nf/fixture_chr/work" "$OUT/nf/fixture_chr_rep/work"
check "nf: the two runs give byte-identical summary.tsv" \
  same_file "$OUT/nf/fixture_chr/results/summary.tsv" "$OUT/nf/fixture_chr_rep/results/summary.tsv"

# ---------------------------------------------------------------------------
note ""
note "== 5. Deliberate failure: sample list names S99, which is not in the VCF"
check "nf/fail_missing_sample: Nextflow exits non-zero" nf_failed fail_missing_sample
check "nf/fail_missing_sample: no summary.tsv is published" nothing_published fail_missing_sample
check "nf/fail_missing_sample: the SUBSET process failed on the bcftools error about S99" \
  failed_in_subset_on_s99 "$OUT/nf/fail_missing_sample/console.txt"

# ---------------------------------------------------------------------------
note ""
note "== 6. Real data: Nextflow vs archived Snakemake results (Sapporo-only run, 2026-10-09)"
for pop in JPT CEU; do
  check "nf/real_$pop vs run-logs/2026-10-09_sapporo-only/$pop/summary.tsv" \
    same_file "$OUT/nf/real_$pop/results/summary.tsv" "$ARCHIVE/$pop/summary.tsv"
done

# ---------------------------------------------------------------------------
note ""
note "== 7. Cross-workflow: snp-freq.smk vs snp-freq.nf on identical inputs"
run_smk fixture_chr       TEST "$FX/chr.vcf.gz"     "$FIXTURE/samples.txt"   "$BED"
run_smk fixture_nochr     TEST "$FX/nochr.vcf.gz"   "$FIXTURE/samples.txt"   "$BED"
run_smk fixture_bed_nochr TEST "$FX/chr.vcf.gz"     "$FIXTURE/samples.txt"   "$FX/target_snps.nochr.bed"
run_smk real_JPT          JPT  "$RD/JPT_CEU.vcf.gz" "$RD/JPT_samples.txt"    "$BED"
run_smk real_CEU          CEU  "$RD/JPT_CEU.vcf.gz" "$RD/CEU_samples.txt"    "$BED"
for name in fixture_chr fixture_nochr fixture_bed_nochr real_JPT real_CEU; do
  check "smk/$name vs nf/$name" smk_matches_nf "$name"
done

# ---------------------------------------------------------------------------
note ""
note "== 8. WES-style launch: flat attachments, -params-file, no -profile"
check "nf/wes_flat_fixture: run succeeded" nf_succeeded wes_flat_fixture
check "nf/wes_flat_fixture: summary matches the hand-derived expected values" \
  "${CHECK[@]}" check --summary "$OUT/nf/wes_flat_fixture/results/summary.tsv" --expected "$EXPECTED" --site TEST
check "nf/wes_flat_fixture: tasks ran in the conda env from the flat bcftools-nf.yaml (bcftools_env)" \
  used_flat_conda_env wes_flat_fixture

# ---------------------------------------------------------------------------
note ""
note "== Versions used"
# Read from what the runs left behind. Missing pieces are reported, not fatal.
report_versions() {
  local nflog=$OUT/nf/fixture_chr/nextflow.log vcf prefix image
  note "nextflow: $(grep -m1 -o 'Version: .*' "$nflog" 2>/dev/null || echo unknown)"
  note "runtime:  $(grep -m1 -o 'Runtime: .*' "$nflog" 2>/dev/null || echo unknown)"
  note "host:     $(uname -srm), $(. /etc/os-release 2>/dev/null && echo "$PRETTY_NAME")"
  note "profile:  $PROFILE"
  vcf=$(find "$OUT/nf/fixture_chr/work" -name subset.vcf.gz 2>/dev/null | head -1)
  if [[ -n $vcf ]]; then
    note "bcftools in the Nextflow tasks: $(bcftools view -h "$vcf" | grep -m1 '^##bcftools_viewVersion=' | cut -d= -f2)"
  else
    note "bcftools in the Nextflow tasks: unknown (no subset.vcf.gz)"
  fi
  if [[ $PROFILE != docker ]]; then
    note "conda:    $(conda --version)"
    prefix=$(grep -h -o "activate $NXF_CONDA_CACHEDIR/[^ ]*" "$OUT"/nf/fixture_chr/work/*/*/.command.run 2>/dev/null | head -1 | cut -d' ' -f2)
    if [[ -n $prefix ]]; then
      conda list -p "$prefix" > "$OUT/nf-bcftools-env.txt"
      conda list -p "$prefix" --explicit --md5 > "$OUT/nf-bcftools-env.explicit.txt"
      note "conda env $prefix:"
      grep -E '^(bcftools|htslib) ' "$OUT/nf-bcftools-env.txt" | sed 's/^/        /' | tee -a "$REPORT"
    fi
  else
    note "docker:   $(docker version --format '{{.Server.Version}}')"
    image=$(grep -h -o "quay.io/biocontainers/bcftools:[^ ']*" "$OUT"/nf/fixture_chr/work/*/*/.command.run 2>/dev/null | head -1)
    if [[ -n $image ]]; then
      note "container: $image $(docker image inspect --format '{{index .RepoDigests 0}}' "$image" | cut -d@ -f2)"
    fi
  fi
  note "snakemake: $(snakemake --version)"
  vcf=$OUT/smk/fixture_chr/subset.vcf.gz
  if [[ -f $vcf ]]; then
    note "bcftools in the Snakemake jobs: $(bcftools view -h "$vcf" | grep -m1 '^##bcftools_viewVersion=' | cut -d= -f2)"
  fi
  note "test harness: $(bcftools --version | head -1), $(python3 --version)"
}
report_versions || note "(some versions could not be read)"

note ""
note "finished: $(date -u +%FT%TZ)"
note "RESULT: $npass passed, $nfail failed"
[[ $nfail == 0 ]]

# Nextflow version of the SNP-frequency workflow

`workflow/snp-freq.nf` is a Nextflow DSL2 version of `workflow/snp-freq.smk`.
It runs the same three bcftools steps as three processes (`SUBSET`,
`FILL_TAGS`, `QUERY`), takes the same parameters and writes the same
`summary.tsv`.

**Status (2026-12-09): validated by local execution and through local
Sapporo and WESkit servers.** The tests below ran Nextflow on one
workstation. The same workflow was then submitted over the WES API to a
Sapporo 2.2.5 server set up like the demo host and to a WESkit server with the
configuration of the German site's Helm chart, both on that workstation. It
has not yet run on the AWS demo host or on the German site's WESkit; see
[WES integration](#wes-integration).

## Files

```
workflow/snp-freq.nf             the workflow
workflow/nextflow.config         conda by default; profile docker
workflow/envs/bcftools-nf.yaml   conda env for bcftools (bcftools 1.21, htslib 1.24)
tests/nextflow/                  fixture, expected values, checker, test runner, reports
params/*_sapporo_nf.json         WES requests for Sapporo (JPT, CEU)
params/*_weskit_nf.json          WES requests for WESkit (JPT, CEU)
scripts/submit_sapporo_nf.sh     submit both requests to Sapporo, record and compare
scripts/submit_weskit_nf.sh      the same for WESkit
```

## Prerequisites

- Nextflow 23.04 or later, and a Java version it supports. Nextflow 23.04.1
  does not start on Java 21 ("Unsupported class file major version 65"); it
  was tested on Java 11 through `NXF_JAVA_HOME`. Nextflow 25.10 needs Java 17
  or later.
- bcftools, provided in one of two ways:
  - by default (or `-profile conda`): conda on `PATH`; Nextflow builds the
    env from the file named by `bcftools_env`
    (`workflow/envs/bcftools-nf.yaml`) on first use.
  - `-profile docker`: Docker; tasks run in
    `quay.io/biocontainers/bcftools:1.21--h3a4d415_1`.

  Conda is the default rather than a profile only because not every WES
  server lets a client choose a profile (see [WESkit](#weskit)). To use a
  bcftools already on `PATH`, set `conda.enabled = false` in a config of
  your own (`-c`); this was not tested.

## Run locally

From the repository root. This builds a small input from the test fixture
and runs the workflow on it:

```bash
out=$(mktemp -d)
bgzip -c tests/nextflow/fixture/fixture.vcf > "$out/fixture.vcf.gz"
tabix -p vcf "$out/fixture.vcf.gz"
nextflow run workflow/snp-freq.nf -work-dir "$out/work" \
  --vcf "$out/fixture.vcf.gz" \
  --samples tests/nextflow/fixture/samples.txt \
  --regions data/target_snps.bed \
  --site_id TEST \
  --outdir "$out/results"
cat "$out/results/summary.tsv"
```

Expected output:

```
#SNP_ID	REF	ALT	AC	AN	AF	SITE
rs671	G	A	7	11	0.636364	TEST
rs4988235	G	A	4	10	0.4	TEST
rs1426654	A	G	9	10	0.9	TEST
```

On a site's real data, for example the JPT site:

```bash
nextflow run workflow/snp-freq.nf \
  --vcf /data/1000g/ALL.chr2_12_15.GRCh38.phased.vcf.gz \
  --samples /data/1000g/jpt_samples.txt \
  --regions data/target_snps.bed \
  --site_id JPT \
  --outdir results/JPT
```

The parameters can also come from a JSON or YAML file with `-params-file`,
which is how Sapporo and WESkit pass `workflow_params`.

## Parameters

| Parameter | Required | Meaning |
|---|---|---|
| `vcf` | yes | bgzipped multi-sample VCF. The index must be next to it as `<vcf>.tbi` or `<vcf>.csi`. |
| `samples` | yes | text file, one sample ID per line. Every ID must be in the VCF, otherwise the run fails. |
| `regions` | yes | BED file of target SNPs (0-based start); column 4 is the SNP ID. `chr`-prefixed or plain contig names. |
| `site_id` | yes | label written to the `SITE` column; letters, digits, `.`, `_`, `-`. |
| `outdir` | no | directory that receives `summary.tsv` (default `results`). |
| `bcftools_env` | no | conda environment file for bcftools (default `envs/bcftools-nf.yaml`). A relative path is taken relative to the directory of `snp-freq.nf`, as Snakemake does for the `bcftools_env` key of `snp-freq.smk`. Through WESkit, which flattens attachment names, attach the file as `bcftools-nf.yaml` and set `bcftools_env` to `bcftools-nf.yaml`. |

## Output

`<outdir>/summary.tsv`, tab-separated, one row per target SNP found in the
VCF, in the order of the BED file:

| Column | Content |
|---|---|
| `#SNP_ID` | ID from BED column 4 |
| `REF`, `ALT` | alleles as in the VCF |
| `AC`, `AN` | ALT allele count and number of called alleles in the selected samples |
| `AF` | AC/AN, as computed by `bcftools +fill-tags` (six significant digits) |
| `SITE` | `site_id` |

Nothing else is published. The intermediate VCFs (`subset.raw.vcf.gz`,
`subset.vcf.gz`, `tagged.vcf.gz`) hold per-sample genotypes and stay in the
Nextflow work directory; delete it after the run if that matters.

## Differences from snp-freq.smk

The analysis is the same: the bcftools commands are those of `snp-freq.smk`,
and the tests require byte-identical `summary.tsv` from both workflows.
Around it:

1. Only `summary.tsv` is published. In the archived Snakemake runs, both
   Sapporo (native executor) and WESkit listed the intermediate VCFs among the
   run's outputs as well (see the READMEs in `run-logs/`).
2. `site_id` must match `[A-Za-z0-9._-]+`, because it is written into a shell
   command. `snp-freq.smk` does not check it.
3. A `.csi` index is accepted as well as `.tbi`.
4. The conda environment is used by default; `-profile docker` switches to
   a container instead. `snp-freq.smk` uses conda only when the engine is
   given `--use-conda`.
5. The contig style is read from the first `##contig` header line, as in
   `snp-freq.smk`, but the header is read to the end instead of stopping
   early. Under `pipefail`, stopping early could fail a run when the header is
   longer than a pipe buffer.
6. Inputs are staged into subdirectories of the task directory, so an input
   that happens to be named like an output (for example `subset.vcf.gz`) is
   never overwritten through its link.

## Tests

```bash
conda env create -p ./snp-freq-test-env -f tests/nextflow/test-env.yaml
conda activate ./snp-freq-test-env
bash tests/nextflow/run_tests.sh                     # conda profile
NF_PROFILE=docker bash tests/nextflow/run_tests.sh   # docker profile
NF_PROFILE=none bash tests/nextflow/run_tests.sh     # no -profile (conda default)
NXF_VER=25.10.4 bash tests/nextflow/run_tests.sh     # a given Nextflow version
NXF_VER=23.04.1 NXF_JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64 \
  bash tests/nextflow/run_tests.sh                   # 23.04.1 needs Java <= 20
```

The fixture, the checks and the AF tolerance (1e-6) are described in
[`tests/nextflow/README.md`](../tests/nextflow/README.md). In short, each call
runs Nextflow eight times (synthetic fixture with both contig conventions,
a repeat in a fresh work directory, a deliberate failure, JPT and CEU on
real 1000 Genomes genotypes, and the fixture launched the way WESkit launches
it), checks the results against values derived
without either workflow, compares the real-data results with the archived
Sapporo-only run, and runs `snp-freq.smk` on the same inputs for a
byte-for-byte comparison. The runner exits non-zero if any check fails.

### Tested versions

Run on 2026-12-09 on one workstation (Ubuntu 24.04.5, Linux 6.8, x86_64)
with the code of commit `334be54`. Every combination passed all 34 checks.

| Profile | Nextflow | Java | bcftools in the tasks | Result |
|---|---|---|---|---|
| conda  | 23.04.1 build 5866  | OpenJDK 11.0.32 | 1.21 + htslib 1.24 | 34/34 |
| conda  | 24.10.5 build 5935  | OpenJDK 21.0.12 | 1.21 + htslib 1.24 | 34/34 |
| conda  | 25.04.3 build 5949  | OpenJDK 21.0.12 | 1.21 + htslib 1.24 | 34/34 |
| conda  | 25.10.4 build 11173 | OpenJDK 21.0.12 | 1.21 + htslib 1.24 | 34/34 |
| docker | 23.04.1 build 5866  | OpenJDK 11.0.32 | 1.21 + htslib 1.21 | 34/34 |
| docker | 24.10.5 build 5935  | OpenJDK 21.0.12 | 1.21 + htslib 1.21 | 34/34 |
| docker | 25.04.3 build 5949  | OpenJDK 21.0.12 | 1.21 + htslib 1.21 | 34/34 |
| docker | 25.10.4 build 11173 | OpenJDK 21.0.12 | 1.21 + htslib 1.21 | 34/34 |
| none   | 23.04.1 build 5866  | OpenJDK 11.0.32 | 1.21 + htslib 1.24 | 34/34 |
| none   | 25.04.3 build 5949  | OpenJDK 21.0.12 | 1.21 + htslib 1.24 | 34/34 |
| none   | 25.10.4 build 11173 | OpenJDK 21.0.12 | 1.21 + htslib 1.24 | 34/34 |

- 25.04.3 is the Nextflow in the WESkit image (see [WESkit](#weskit));
  25.10.4 is the one stock Sapporo 2.2.5 runs; 23.04.1 is what WESkit's
  `service-info` advertises.
- `none` runs without `-profile`, so conda comes from the default in
  `nextflow.config`. In every suite, the WES-style run (check 8) also runs
  without a profile.
- conda: conda 26.3.2. The env from `envs/bcftools-nf.yaml` resolved
  to bcftools 1.21 `h3a4d415_1` and htslib 1.24 `ha79157c_0` (bioconda), the
  same builds as in the archived Snakemake runs; the full package list is in
  `tests/nextflow/reports/2026-12-08/conda-bcftools-nf-env.explicit.txt` and
  was the same on 2026-12-09.
- docker profile: Docker 29.9.2, image
  `quay.io/biocontainers/bcftools:1.21--h3a4d415_1`
  (`sha256:e32f39e2c692c4a6ec8ba4a48b1f9b5b6c01616aba46affdaca0b943014e794e`).
  Its htslib is 1.21; the summaries are identical to the conda runs'.
- Snakemake side of the comparison: Snakemake 9.22.0 (the version that ran on
  Sapporo on 2026-10-09) with `--use-conda` and `envs/bcftools.yaml`, which
  resolved to bcftools 1.21 + htslib 1.24.
- Test harness: bcftools/htslib 1.21/1.24 and Python 3.12.16 from
  `tests/nextflow/test-env.yaml`.
- `nextflow lint` (25.10.4) reports no errors or warnings for `snp-freq.nf`
  and `nextflow.config`.

The report of each run is in `tests/nextflow/reports/2026-12-09/`; those of
the previous version of the workflow (31 checks) are in
`tests/nextflow/reports/2026-12-08/`. Nextflow 23.04.1 does not start on
Java 21; on that JVM every run fails at config parsing, and the test runner
reports the failures.

## Limitations

- **WES execution was tested on local servers only.** See
  [WES integration](#wes-integration) for what that covers.
- **The real-data test uses archived genotypes, not the cohort VCF.** Its
  input is the `subset.raw.vcf.gz` of the JPT and CEU runs in
  `run-logs/2026-10-09_sapporo-only/` (checked against their recorded
  SHA-256), merged into one 203-sample VCF. These are real 1000 Genomes
  genotypes at the three targets, but they were produced by the Snakemake
  workflow's first step, and the 2.1 GB merged chr2/12/15 VCF was not
  downloaded for this task. The region lookup in the full cohort VCF is
  therefore tested only on the synthetic fixture.
- **Biallelic SNP targets only.** `--regions-file` selects every record that
  overlaps a target, so an indel spanning a target position would be counted
  under that SNP ID, and a multi-allelic record would give one row with
  comma-separated values. The 1000 Genomes release used here is biallelic and
  has one record per target. The same holds for `snp-freq.smk`.
- **A target missing from the VCF gives no row and no error**, as in
  `snp-freq.smk`; `scripts/aggregate.py` then warns and skips that SNP.
  Check the number of rows.
- **Contig names**: only the `chr` prefix is reconciled, judged from the
  first `##contig` line. A VCF that mixes styles, or names such as `chrM`
  vs `MT`, is not handled.
- The docker profile was tested with Docker only; Apptainer/Singularity was
  not tested, nor was running with conda turned off and bcftools on `PATH`.

## WES integration

### Request

The same request works on both servers; only the data paths and the
`workflow_type_version` label differ.

- Attach `snp-freq.nf`, `nextflow.config` and `envs/bcftools-nf.yaml`, the
  last as `bcftools-nf.yaml` at the top level, and set `bcftools_env` to
  `bcftools-nf.yaml`. WESkit stores attachments under flattened names
  (`envs/bcftools-nf.yaml` would become `envs_bcftools-nf.yaml`); Sapporo keeps
  directories, but the flat form works on both.
- `workflow_type` `NFL`, `workflow_url` `file:snp-freq.nf`, the workflow
  parameters as `workflow_params`, and no `workflow_engine_parameters`
  (`{}`): conda is the default in `nextflow.config`, and WESkit does not let a
  client choose a profile anyway. `workflow_type_version` is `DSL2` for Sapporo
  and `23.04.1` for WESkit, the only values their `service-info` lists.
- Requests: `params/{jpt,ceu}_params_sapporo_nf.json` for the demo host and
  `params/{jpt,ceu}_params_weskit_nf.json` for the German site, with the data
  paths of the October runs. Their `workflow_params` and `tags` are those of
  the Snakemake requests, with `bcftools_env` naming the Nextflow env file.
- `scripts/submit_sapporo_nf.sh` and `scripts/submit_weskit_nf.sh` submit JPT
  and then CEU, keep the client-side records (request files and checksums,
  POST response, status trace, run log, summary; for WESkit also
  `.nextflow.log`), aggregate, and compare with `example-results/`:

  ```bash
  SAPPORO_ENDPOINT=https://<sapporo-host> bash scripts/submit_sapporo_nf.sh
  WESKIT_ENDPOINT=https://<weskit-host> WESKIT_CACERT=<ca.crt> bash scripts/submit_weskit_nf.sh
  ```

- Record the engine version that actually ran (`.nextflow.log`, or the first
  line of the run's stdout). The versions in `service-info` are configuration
  values: the Sapporo-only and WESkit-only bundles in `run-logs/` both show
  advertised Snakemake versions that differ from what ran, and the WESkit image
  runs Nextflow 25.04.3 while advertising 23.04.1.

### Sapporo

**Tested on a local Sapporo 2.2.5 server (2026-12-09).** The server used the
demo host's native executor (`run.native.sh`, see
`run-logs/2026-10-09_sapporo-only/host-config/`). Its `run_nextflow` was
replaced as well, so that Nextflow runs on the host like Snakemake does:

```bash
cd "${exe_dir}"
env NXF_VER=25.10.4 NXF_ANSI_LOG=false NXF_DISABLE_CHECK_LATEST=true \
  nextflow run "${exe_dir}/snp-freq.nf" <workflow_engine_parameters> \
  -params-file "${wf_params}" --outdir "${outputs_dir}" -work-dir "${exe_dir}/work"
```

It ran with Nextflow 25.10.4 (the version stock Sapporo 2.2.5 runs and
advertises), Java 21 and conda. Each run built its own conda environment,
which resolved to bcftools 1.21 and htslib 1.24, the same builds as the
archived Snakemake runs. With `scripts/submit_sapporo_nf.sh` and the requests
above, data paths changed to local ones:

- JPT and CEU: COMPLETE. Only `summary.tsv` is in the outputs. The JPT, CEU
  and combined results are byte-identical to `example-results/`, and
  therefore to the Snakemake run on the AWS Sapporo host in
  `run-logs/2026-10-09_sapporo-only/`.
- Fixture (`tests/nextflow/fixture/`): COMPLETE, and the summary matches the
  hand-derived table in `tests/nextflow/expected/`.
- A sample list with a sample that is not in the VCF: EXECUTOR_ERROR, no
  outputs, and the run log names the missing sample.

Record: `tests/nextflow/reports/2026-12-09/sapporo-local.txt`.

Notes:

- Stock Sapporo's `run_nextflow` runs `nextflow/nextflow:25.10.4` in Docker
  with the host's Docker socket. That image has no conda, so stock Sapporo
  would need `-profile docker`, the data directories mounted into the
  Nextflow container at the same paths, and a `workflow_url` without the
  `file:` prefix (the native executor strips it; the stock one passes it to
  Nextflow as is). This route has not been tested.
- When Docker is on the server's `PATH`, Sapporo's RO-Crate step runs extra
  containers (MultiQC, tataki) on the run directory. The demo host has no
  Docker, so the local server was given a `docker` that always fails, and the
  crates were generated without them, as on the demo host.

### WESkit

**Tested on a local WESkit server (2026-12-09).** The server ran the current
WESkit image (`registry.gitlab.com/one-touch-pipeline/weskit/api:latest`,
`sha256:43805ef5…`, built 2026-12-03) as REST server, submission and
monitoring workers and scheduler, with MongoDB and Redis, executor `local`, no
login. Its engine configuration was copied from `example-values.yaml` of the
weskit-0.2.0 Helm chart, the chart of the German site's October run; its
`service-info` lists the same NFL versions and client-settable engine
parameters as `run-logs/2026-10-01_weskit-only/service-info.json`. The data
were placed at the paths of that run, so the WESkit requests above were sent
unchanged with `scripts/submit_weskit_nf.sh`.

- JPT and CEU: COMPLETE. `results/summary.tsv` of both, and the combined
  result, are byte-identical to `example-results/` and to the Snakemake
  WESkit-only run in `run-logs/2026-10-01_weskit-only/`.
- Fixture: COMPLETE, and the summary matches the hand-derived table.
- Missing sample: EXECUTOR_ERROR, no `results/summary.tsv`, and
  `.nextflow.log` names the missing sample.
- A request with the engine parameter `profile` is refused with HTTP 400
  ("Parameter frozenset({'profile'}) is forbidden").

Record: `tests/nextflow/reports/2026-12-09/weskit-local.txt`.

What WESkit does with the request:

- It runs `nextflow -Djava.io.tmpdir=/tmp run snp-freq.nf -params-file
  config.yaml -with-trace -with-timeline -with-dag -with-report -w ./` in the
  run directory, where the attachments are. `nextflow.config` is read from
  there. The image has Nextflow 25.04.3, Java 17 and conda 26.1.1; the
  `23.04.1` in the request only selects the engine configuration. The conda
  env resolved to bcftools 1.21 and htslib 1.24, as on Sapporo.
- It does not pass `--outdir`, so the summary is `results/summary.tsv` in the
  run directory, served at `/weskit/v1/runs/<run_id>/outputs/results/summary.tsv`.
- Its outputs endpoint serves every file it lists for the run, and with the
  work directory being the run directory that includes the task directories:
  the intermediate VCFs with per-sample genotypes and the conda env (about
  6,600 files per run). The same was true of the Snakemake run in October.
  The engine's stdout and stderr (`.weskit/<time>/`) are not listed and stay
  in the run directory; `.nextflow.log` is listed.
- A request refused for a forbidden engine parameter still returns a
  `run_id`, and that run stays in INITIALIZING.
- Concurrent runs on one worker may race on the conda package cache while
  they create the env, as noted for the October run; the submit script runs
  JPT and CEU one after the other.

The German site's deployment may differ from this one (chart values, image
version, executor). Its run should record the image digest, `service-info`
and `.nextflow.log`.

# Nextflow version of the SNP-frequency workflow

`workflow/snp-freq.nf` is a Nextflow DSL2 version of `workflow/snp-freq.smk`.
It runs the same three bcftools steps as three processes (`SUBSET`,
`FILL_TAGS`, `QUERY`), takes the same parameters and writes the same
`summary.tsv`.

**Status (2026-12-09): validated by local execution and through a local
Sapporo 2.2.5 server.** The tests below ran Nextflow on one workstation, and
the same workflow was then submitted over the WES API to a Sapporo server on
that workstation, set up like the demo host. It has not yet run on the AWS
demo host or on WESkit; see [WES integration](#wes-integration).

## Files

```
workflow/snp-freq.nf             the workflow
workflow/nextflow.config         profiles: conda, docker
workflow/envs/bcftools-nf.yaml   conda env for the conda profile (bcftools 1.21, htslib 1.24)
tests/nextflow/                  fixture, expected values, checker, test runner
```

## Prerequisites

- Nextflow 23.04 or later, and a Java version it supports. Nextflow 23.04.1
  does not start on Java 21 ("Unsupported class file major version 65"); it
  was tested on Java 11 through `NXF_JAVA_HOME`. Nextflow 25.10 needs Java 17
  or later.
- bcftools, provided in one of three ways:
  - `-profile conda`: conda on `PATH`; Nextflow builds the env from
    `workflow/envs/bcftools-nf.yaml` on first use.
  - `-profile docker`: Docker; tasks run in
    `quay.io/biocontainers/bcftools:1.21--h3a4d415_1`.
  - no profile: bcftools 1.21 (with its `fill-tags` plugin) on `PATH`.
    This mode was not tested.

## Run locally

From the repository root. This builds a small input from the test fixture
and runs the workflow on it:

```bash
out=$(mktemp -d)
bgzip -c tests/nextflow/fixture/fixture.vcf > "$out/fixture.vcf.gz"
tabix -p vcf "$out/fixture.vcf.gz"
nextflow run workflow/snp-freq.nf -profile conda -work-dir "$out/work" \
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
nextflow run workflow/snp-freq.nf -profile conda \
  --vcf /data/1000g/ALL.chr2_12_15.GRCh38.phased.vcf.gz \
  --samples /data/1000g/jpt_samples.txt \
  --regions data/target_snps.bed \
  --site_id JPT \
  --outdir results/JPT
```

The parameters can also come from a JSON or YAML file with `-params-file`,
which is how Sapporo passes `workflow_params`.

## Parameters

| Parameter | Required | Meaning |
|---|---|---|
| `vcf` | yes | bgzipped multi-sample VCF. The index must be next to it as `<vcf>.tbi` or `<vcf>.csi`. |
| `samples` | yes | text file, one sample ID per line. Every ID must be in the VCF, otherwise the run fails. |
| `regions` | yes | BED file of target SNPs (0-based start); column 4 is the SNP ID. `chr`-prefixed or plain contig names. |
| `site_id` | yes | label written to the `SITE` column; letters, digits, `.`, `_`, `-`. |
| `outdir` | no | directory that receives `summary.tsv` (default `results`). |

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
4. There is no `bcftools_env` parameter: the profile chooses the environment.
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
NXF_VER=25.10.4 bash tests/nextflow/run_tests.sh     # a given Nextflow version
NXF_VER=23.04.1 NXF_JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64 \
  bash tests/nextflow/run_tests.sh                   # 23.04.1 needs Java <= 20
```

The fixture, the checks and the AF tolerance (1e-6) are described in
[`tests/nextflow/README.md`](../tests/nextflow/README.md). In short, each call
runs Nextflow seven times (synthetic fixture with both contig conventions,
a repeat in a fresh work directory, a deliberate failure, and JPT and CEU on
real 1000 Genomes genotypes), checks the results against values derived
without either workflow, compares the real-data results with the archived
Sapporo-only run, and runs `snp-freq.smk` on the same inputs for a
byte-for-byte comparison. The runner exits non-zero if any check fails.

### Tested versions

Run on 2026-12-08 on one workstation (Ubuntu 24.04.5, Linux 6.8, x86_64)
with the final code of this branch. Every combination passed all 31 checks.

| Profile | Nextflow | Java | bcftools in the tasks | Result |
|---|---|---|---|---|
| conda  | 23.04.1 build 5866  | OpenJDK 11.0.32 | 1.21 + htslib 1.24 | 31/31 |
| conda  | 24.10.5 build 5935  | OpenJDK 21.0.12 | 1.21 + htslib 1.24 | 31/31 |
| conda  | 25.10.4 build 11173 | OpenJDK 21.0.12 | 1.21 + htslib 1.24 | 31/31 |
| docker | 23.04.1 build 5866  | OpenJDK 11.0.32 | 1.21 + htslib 1.21 | 31/31 |
| docker | 24.10.5 build 5935  | OpenJDK 21.0.12 | 1.21 + htslib 1.21 | 31/31 |
| docker | 25.10.4 build 11173 | OpenJDK 21.0.12 | 1.21 + htslib 1.21 | 31/31 |

- conda profile: conda 26.3.2. The env from `envs/bcftools-nf.yaml` resolved
  to bcftools 1.21 `h3a4d415_1` and htslib 1.24 `ha79157c_0` (bioconda), the
  same builds as in the archived Snakemake runs; the full package list is in
  `tests/nextflow/reports/2026-12-08/conda-bcftools-nf-env.explicit.txt`.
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

The report of each run is in `tests/nextflow/reports/2026-12-08/`.
Nextflow 23.04.1 does not start on Java 21; on that JVM every run fails at
config parsing, and the test runner reports the failures.

## Limitations

- **No WES execution yet.** Nothing here shows that Sapporo or WESkit can run
  the workflow.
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
- The docker profile was tested with Docker only; Apptainer/Singularity and
  the no-profile mode were not tested.

## WES integration

### Request

- Send `snp-freq.nf`, `nextflow.config` and `envs/bcftools-nf.yaml` as
  `workflow_attachment`, the last with its `envs/` directory (the conda
  directive looks for `envs/bcftools-nf.yaml` next to the workflow).
- `workflow_type` `NFL`, `workflow_type_version` `DSL2`, `workflow_engine`
  `nextflow`, and the workflow parameters as `workflow_params`.
- Select the profile through `workflow_engine_parameters`, for example
  `{"-profile": "conda"}`. Without a profile the tasks use whatever `bcftools`
  is on the server's `PATH`; on the demo host that is Ubuntu's bcftools 1.19,
  not the pinned 1.21.
- `params/jpt_params_sapporo_nf.json` and `params/ceu_params_sapporo_nf.json`
  are the Sapporo requests for the demo host. Apart from the workflow fields,
  their `workflow_params` and `tags` are the same as those of the Snakemake
  requests `params/*_params_sapporo.json`.
- `scripts/submit_sapporo_nf.sh` submits both, keeps the client-side records
  and compares the summaries with `example-results/`:

  ```bash
  SAPPORO_ENDPOINT=https://<sapporo-host> bash scripts/submit_sapporo_nf.sh
  ```

- Record the engine version that actually ran (`.nextflow.log`, or the first
  line of the run's stdout). The versions in `service-info` are configuration
  values: the Sapporo-only and WESkit-only bundles in `run-logs/` both show
  advertised Snakemake versions that differ from what ran.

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
advertises), Java 21 and conda, through `-profile conda`. Each run built its
own conda environment, which resolved to bcftools 1.21 and htslib 1.24, the
same builds as the archived Snakemake runs. Results, submitted with
`scripts/submit_sapporo_nf.sh` and the requests above with local data paths:

- JPT and CEU: COMPLETE. Only `summary.tsv` is in the outputs. The JPT, CEU
  and combined results are byte-identical to `example-results/`, and
  therefore to the Snakemake run on the AWS Sapporo host in
  `run-logs/2026-10-09_sapporo-only/`.
- Fixture (`tests/nextflow/fixture/`): COMPLETE, and the summary matches the
  hand-derived table in `tests/nextflow/expected/`.
- A sample list with a sample that is not in the VCF: EXECUTOR_ERROR, no
  outputs, and the run log names the missing sample.

The input VCF for JPT and CEU was the 203-sample VCF that
`tests/nextflow/run_tests.sh` builds from the archived genotypes, not the full
1000 Genomes cohort VCF. The record is in
`tests/nextflow/reports/2026-12-09/sapporo-local.txt`.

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

- Its `service-info` lists Nextflow 23.04.1 (`NFL`). Locally, 23.04.1 passes
  the tests, but which Nextflow the worker runs is not known until a run
  records it.
- Unknown so far: how WESkit passes `workflow_params` and engine options to
  Nextflow, whether it reads `nextflow.config` from the attachments, whether
  its worker has conda or Docker, and which files its outputs endpoint
  serves. Without an `outdir` from the server, the summary is written to
  `results/summary.tsv` in the run directory.

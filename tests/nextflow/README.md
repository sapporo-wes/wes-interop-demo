# Local tests for `workflow/snp-freq.nf`

These tests run the Nextflow workflow with a real Nextflow runtime and real
bcftools, on a synthetic fixture and on archived 1000 Genomes genotypes. They
also run the unmodified `workflow/snp-freq.smk` on the same inputs and compare
the two. They do not involve any WES server. Usage, tested versions and
limitations are in [`docs/nextflow.md`](../../docs/nextflow.md).

## Run

```bash
conda env create -p ./snp-freq-test-env -f tests/nextflow/test-env.yaml
conda activate ./snp-freq-test-env
bash tests/nextflow/run_tests.sh                      # conda profile, default Nextflow
NF_PROFILE=docker bash tests/nextflow/run_tests.sh    # bcftools from the container
NF_PROFILE=none bash tests/nextflow/run_tests.sh      # no -profile (conda, the default)
NXF_VER=25.10.4 bash tests/nextflow/run_tests.sh      # another Nextflow version
```

Each call writes to a new `tests/nextflow/output/run-<time>-<profile>[-nf<version>]/`
(ignored by git): `report.txt`, and per run the command, console output,
Nextflow log, work directory and `results/`. It exits non-zero if any check
fails. The conda environments are cached in `tests/nextflow/output/conda-cache`
and `tests/nextflow/output/snakemake-conda`; the first call builds them.

`reports/2026-12-09/` keeps the `report.txt` of the runs behind the tested
versions listed in `docs/nextflow.md` (local paths replaced by `<repo>`).
`reports/2026-12-08/` has those of the previous version of the workflow (31
checks, before `bcftools_env` and the conda default), and the explicit
package list of the conda env, which is unchanged.
`reports/2026-12-09/sapporo-local.txt` and `weskit-local.txt` record runs
through local Sapporo and WESkit servers (see "WES integration" in
`docs/nextflow.md`). Those runs are not made by `run_tests.sh`.

## Fixture

`fixture/fixture.vcf` is synthetic: 8 samples, GRCh38 contigs with the `chr`
prefix, and the three targets of `data/target_snps.bed` at their real
positions and in their real REF/ALT orientation. The older fixture in
`tests/data/` is not used: its four SNPs sit at other coordinates (no record
falls in `data/target_snps.bed`), and two of them have gene-strand alleles.

| Record | Role |
|---|---|
| chr12:111803962 G>A, ID `chr12_111803962_G_A` | target rs671; its ID must be replaced from the BED |
| chr2:135851076 G>A, ID `.` | target rs4988235 |
| chr15:48134287 A>G, ID `.`, INFO `AC=1;AN=2;AF=0.5` | target rs1426654; the stale INFO must be recomputed |
| chr2:108999271 rs3827760 | off-target (EDAR, no longer in the BED) |
| chr2:135851077 | off-target, 1 bp after a target |
| chr15:48128819 | off-target (a coordinate of the old fixture) |

The genotypes include `0/0`, `0/1`, `1/1`, phased calls, `./.` and `./1`.
`fixture/samples.txt` selects S01–S03 and S05–S07 in a shuffled order; S04
and S08 are excluded, and including them would change AC/AN at every target.
`fixture/samples_missing.txt` adds `S99`, which is not in the VCF, for the
failure case.

`expected/fixture_expected.tsv` holds AC/AN derived by hand from the
genotypes, with the arithmetic in its comments. `check_summary.py` recounts
them from the VCF text in Python (no bcftools), and the tests require the two
to agree before any workflow output is checked.

The test runner derives the other inputs from the fixture: a copy with plain
contig names (`2`, `12`, `15`, as in the 1000 Genomes GRCh38 release), and a
copy of the BED without `chr`.

## What `run_tests.sh` checks

1. **Inputs.** The hand-derived table equals the Python recount; the fixture
   has excluded samples and off-target records that would change the result if
   mishandled. For real data, the archived `subset.raw.vcf.gz` of the JPT and
   CEU runs in `run-logs/2026-10-09_sapporo-only/` match their recorded SHA-256
   and are merged into one 203-sample VCF (104 JPT + 99 CEU, 3 records).
2. **Nextflow runs**, each in a fresh launch directory, work directory and
   outdir, without `-resume`: fixture with chr VCF + chr BED (twice), plain VCF
   + chr BED, chr VCF + plain BED; a failing run; JPT and CEU on the merged
   real VCF with their sample lists; and the fixture launched as WESkit
   launches it (see 8).
3. **Independent expected values.** `check_summary.py check`: exact header
   `#SNP_ID REF ALT AC AN AF SITE`; exactly the target SNPs, no duplicates and
   no off-target rows; REF/ALT as expected; AC and AN exactly equal;
   |AF − AC/AN| ≤ 1e-6; SITE label. Only `summary.tsv` is published.
4. **Repeat run.** Both fixture runs execute all three processes (none cached)
   in different work directories and give byte-identical `summary.tsv`.
5. **Failure.** With `S99` in the sample list, `bcftools view` fails in SUBSET,
   Nextflow exits non-zero, and no `summary.tsv` is published.
6. **Real data vs archive.** The JPT and CEU summaries are byte-identical to
   `run-logs/2026-10-09_sapporo-only/{JPT,CEU}/summary.tsv`.
7. **Cross-workflow.** `snp-freq.smk` (Snakemake with `--use-conda`, its own
   `envs/bcftools.yaml`) runs on the same five inputs; each `summary.tsv` is
   byte-identical to the Nextflow one.

8. **WES-style launch.** `snp-freq.nf`, `nextflow.config` and
   `bcftools-nf.yaml` side by side in the launch directory with no `envs/`
   (WESkit flattens attachment names), parameters in a `-params-file` with
   `bcftools_env: bcftools-nf.yaml`, and no `-profile`: the run succeeds, the
   summary matches the hand-derived values, and all three tasks ran in a conda
   env. This run uses conda whatever `NF_PROFILE` is.

Checks 3 and 7 are kept apart: check 3 compares against values derived
without either workflow, check 7 only compares the workflows with each other.

## AF tolerance

bcftools stores AF as a 32-bit float and prints it with six significant
digits (`7/11` → `0.636364`), so AF is compared with AC/AN within an absolute
tolerance of 1e-6. AC and AN are compared exactly.

#!/usr/bin/env python3
"""Independent checks for snp-freq summaries, used by run_tests.sh.

Allele counts are computed here from the VCF text (plain or gzip/bgzip),
without bcftools and without either workflow.

  expected --vcf V --samples S --regions B
      Print the expected AC/AN table (BED order) for the given inputs.
  agree A B
      Compare two expected tables ('##' comment lines are ignored).
  sanity --vcf V --samples S --regions B
      Check that the fixture can catch filtering errors: some samples are
      excluded, including them would change every target's counts, and there
      are off-target records.
  check --summary T --expected E --site SITE [--af-tol 1e-6]
      Check a summary.tsv: columns, target membership, REF/ALT, exact AC and
      AN, AF = AC/AN within the tolerance, and the SITE label.
"""

import argparse
import gzip
import re
import sys

SUMMARY_HEADER = ["#SNP_ID", "REF", "ALT", "AC", "AN", "AF", "SITE"]
EXPECTED_HEADER = ["#SNP_ID", "REF", "ALT", "AC", "AN"]


class CheckError(Exception):
    pass


def strip_chr(contig):
    return contig[3:] if contig.startswith("chr") else contig


def open_text(path):
    with open(path, "rb") as fh:
        magic = fh.read(2)
    return gzip.open(path, "rt") if magic == b"\x1f\x8b" else open(path)


def read_bed(path):
    """Targets as (contig without 'chr', 0-based start, end, SNP ID), in file order."""
    targets = []
    with open(path) as fh:
        for line in fh:
            if not line.strip() or line.startswith("#"):
                continue
            fields = line.split()
            targets.append((strip_chr(fields[0]), int(fields[1]), int(fields[2]), fields[3]))
    return targets


def read_samples(path):
    with open(path) as fh:
        samples = [line.strip() for line in fh if line.strip()]
    if len(set(samples)) != len(samples):
        raise CheckError(f"{path}: duplicate sample IDs")
    return samples


def count_alleles(gt_field, gt_index):
    """(ALT allele count, called allele count) of one sample's GT."""
    gt = gt_field.split(":")[gt_index]
    ac = an = 0
    for allele in re.split(r"[/|]", gt):
        if allele == ".":
            continue
        if allele not in ("0", "1"):
            raise CheckError(f"unexpected allele {allele!r} in GT {gt!r}")
        an += 1
        ac += allele == "1"
    return ac, an


def scan_vcf(vcf, selected, targets):
    """Return (per-target list of (REF, ALT, AC, AN), all sample names, off-target record count).

    AC/AN are counted over `selected` samples, or over all samples if `selected` is None.
    """
    hits = [[] for _ in targets]
    names = None
    off_target = 0
    with open_text(vcf) as fh:
        for line in fh:
            if line.startswith("##"):
                continue
            fields = line.rstrip("\n").split("\t")
            if line.startswith("#CHROM"):
                names = fields[9:]
                wanted = names if selected is None else selected
                missing = [s for s in wanted if s not in names]
                if missing:
                    raise CheckError(f"samples not in {vcf}: {missing}")
                columns = [9 + names.index(s) for s in wanted]
                continue
            contig, pos, ref, alt = strip_chr(fields[0]), int(fields[1]), fields[3], fields[4]
            matched = [i for i, (c, start, end, _) in enumerate(targets) if c == contig and start < pos <= end]
            if not matched:
                off_target += 1
                continue
            if "," in alt:
                raise CheckError(f"multi-allelic record at {fields[0]}:{pos} is not supported")
            gt_index = fields[8].split(":").index("GT")
            ac = an = 0
            for col in columns:
                a, n = count_alleles(fields[col], gt_index)
                ac += a
                an += n
            for i in matched:
                hits[i].append((ref, alt, ac, an))
    if names is None:
        raise CheckError(f"{vcf}: no #CHROM header line")
    return hits, names, off_target


def expected_rows(vcf, samples, regions, all_samples=False):
    targets = read_bed(regions)
    selected = None if all_samples else read_samples(samples)
    hits, _, _ = scan_vcf(vcf, selected, targets)
    rows = []
    for (contig, start, end, snp_id), found in zip(targets, hits):
        # A target without exactly one record is an error, never a skipped row.
        if len(found) != 1:
            raise CheckError(f"{snp_id} ({contig}:{start + 1}-{end}): {len(found)} records in {vcf}, expected 1")
        ref, alt, ac, an = found[0]
        rows.append([snp_id, ref, alt, str(ac), str(an)])
    return rows


def read_expected(path):
    rows = []
    header = None
    with open(path) as fh:
        for line in fh:
            if line.startswith("##") or not line.strip():
                continue
            fields = line.rstrip("\n").split("\t")
            if header is None:
                header = fields
                if header != EXPECTED_HEADER:
                    raise CheckError(f"{path}: header {header} != {EXPECTED_HEADER}")
                continue
            rows.append(fields)
    return rows


def cmd_expected(args):
    print("\t".join(EXPECTED_HEADER))
    for row in expected_rows(args.vcf, args.samples, args.regions):
        print("\t".join(row))
    return 0


def cmd_agree(args):
    a, b = read_expected(args.a), read_expected(args.b)
    if a != b:
        print(f"FAIL expected tables differ:\n  {args.a}: {a}\n  {args.b}: {b}")
        return 1
    print(f"ok   {len(a)} rows agree")
    return 0


def cmd_sanity(args):
    targets = read_bed(args.regions)
    selected = read_samples(args.samples)
    _, names, off_target = scan_vcf(args.vcf, selected, targets)
    problems = []
    excluded = [s for s in names if s not in selected]
    if not excluded:
        problems.append("no sample is excluded")
    sel = expected_rows(args.vcf, args.samples, args.regions)
    full = expected_rows(args.vcf, args.samples, args.regions, all_samples=True)
    for s, f in zip(sel, full):
        if s[3:5] == f[3:5]:
            problems.append(f"{s[0]}: including the excluded samples would not change AC/AN")
    if off_target < 1:
        problems.append("no off-target records")
    if problems:
        for p in problems:
            print(f"FAIL {p}")
        return 1
    print(f"ok   excluded samples {excluded}; with them AC/AN would be "
          + ", ".join(f"{f[0]} {f[3]}/{f[4]}" for f in full)
          + f"; {off_target} off-target records")
    return 0


def cmd_check(args):
    failures = []
    try:
        with open(args.summary) as fh:
            lines = fh.read().splitlines()
    except FileNotFoundError:
        print(f"FAIL no summary file: {args.summary}")
        return 1
    if not lines or lines[0].split("\t") != SUMMARY_HEADER:
        failures.append(f"header {lines[:1]} != {SUMMARY_HEADER}")
    rows = [line.split("\t") for line in lines[1:]]
    for row in rows:
        if len(row) != len(SUMMARY_HEADER):
            failures.append(f"row with {len(row)} columns: {row}")
    rows = [r for r in rows if len(r) == len(SUMMARY_HEADER)]

    expected = {r[0]: r for r in read_expected(args.expected)}
    ids = [r[0] for r in rows]
    if len(set(ids)) != len(ids):
        failures.append(f"duplicate SNP IDs: {ids}")
    missing = [i for i in expected if i not in ids]
    extra = [i for i in ids if i not in expected]
    if missing:
        failures.append(f"targets missing from the summary: {missing}")
    if extra:
        failures.append(f"rows that are not expected targets: {extra}")

    for snp_id, ref, alt, ac, an, af, site in rows:
        if snp_id not in expected:
            continue
        _, e_ref, e_alt, e_ac, e_an = expected[snp_id]
        if (ref, alt) != (e_ref, e_alt):
            failures.append(f"{snp_id}: REF/ALT {ref}/{alt} != expected {e_ref}/{e_alt}")
        if (ac, an) != (e_ac, e_an):
            failures.append(f"{snp_id}: AC/AN {ac}/{an} != expected {e_ac}/{e_an}")
        if site != args.site:
            failures.append(f"{snp_id}: SITE {site!r} != {args.site!r}")
        try:
            ac_i, an_i = int(ac), int(an)
        except ValueError:
            failures.append(f"{snp_id}: AC/AN not integers: {ac}/{an}")
            continue
        if an_i == 0:
            if af != ".":
                failures.append(f"{snp_id}: AN=0 but AF={af!r} (expected '.')")
            continue
        try:
            af_f = float(af)
        except ValueError:
            failures.append(f"{snp_id}: AF {af!r} is not a number")
            continue
        diff = abs(af_f - ac_i / an_i)
        if diff > args.af_tol:
            failures.append(f"{snp_id}: AF {af} differs from AC/AN = {ac_i / an_i:.9f} by {diff:.2e} > {args.af_tol}")
        else:
            print(f"ok   {snp_id} {ref}>{alt} AC={ac} AN={an} AF={af} "
                  f"(AC/AN={ac_i / an_i:.9f}, |diff|={diff:.1e}) SITE={site}")

    for f in failures:
        print(f"FAIL {f}")
    if not failures:
        print(f"ok   {len(rows)} rows, columns {' '.join(SUMMARY_HEADER)}")
    return 1 if failures else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)

    for name in ("expected", "sanity"):
        p = sub.add_parser(name)
        p.add_argument("--vcf", required=True)
        p.add_argument("--samples", required=True)
        p.add_argument("--regions", required=True)
    p = sub.add_parser("agree")
    p.add_argument("a")
    p.add_argument("b")
    p = sub.add_parser("check")
    p.add_argument("--summary", required=True)
    p.add_argument("--expected", required=True)
    p.add_argument("--site", required=True)
    p.add_argument("--af-tol", type=float, default=1e-6)

    args = parser.parse_args()
    handler = {"expected": cmd_expected, "agree": cmd_agree, "sanity": cmd_sanity, "check": cmd_check}[args.command]
    try:
        return handler(args)
    except CheckError as e:
        print(f"FAIL {e}")
        return 1


if __name__ == "__main__":
    sys.exit(main())

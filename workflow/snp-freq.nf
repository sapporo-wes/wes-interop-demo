#!/usr/bin/env nextflow
/*
 * snp-freq.nf — SNP allele frequency summary (Nextflow DSL2)
 *
 * Nextflow version of snp-freq.smk. Computes AC/AN/AF for target SNPs from a
 * population VCF and writes summary.tsv (#SNP_ID REF ALT AC AN AF SITE).
 * Only summary.tsv is published; the per-sample intermediate VCFs stay in the
 * work directory.
 *
 * Parameters (the same names as the Snakemake config keys):
 *   --vcf      bgzipped multi-sample VCF. The index must sit next to it as
 *              <vcf>.tbi (or <vcf>.csi).
 *   --samples  text file, one sample ID per line. Every ID must be in the VCF.
 *   --regions  BED file of target SNPs (0-based); column 4 is the SNP ID.
 *   --site_id  label written to the SITE column (letters, digits, . _ -).
 *   --outdir   directory that receives summary.tsv (default: results).
 *   --bcftools_env
 *              conda environment file for bcftools (default:
 *              envs/bcftools-nf.yaml). A relative path is taken relative to
 *              the directory of this script, as Snakemake does for the
 *              bcftools_env key of snp-freq.smk. A WES server that flattens
 *              attachment names (WESkit stores envs/bcftools-nf.yaml as
 *              envs_bcftools-nf.yaml) needs the file attached as
 *              bcftools-nf.yaml and --bcftools_env bcftools-nf.yaml.
 *
 * bcftools comes from that conda environment unless -profile docker is
 * given (see nextflow.config).
 *
 * Example:
 *   nextflow run workflow/snp-freq.nf \
 *     --vcf ALL.chr2_12_15.GRCh38.phased.vcf.gz --samples jpt_samples.txt \
 *     --regions data/target_snps.bed --site_id JPT --outdir results
 */

params.vcf     = null
params.samples = null
params.regions = null
params.site_id = null
params.outdir  = 'results'
params.bcftools_env = 'envs/bcftools-nf.yaml'


process SUBSET {
    // Restrict the VCF to the site's samples and the target SNPs, then set
    // each record's ID from BED column 4.
    conda "${moduleDir.resolve(params.bcftools_env.toString())}"
    container 'quay.io/biocontainers/bcftools:1.21--h3a4d415_1'

    input:
    // Inputs are staged in subdirectories, so an input named like one of the
    // outputs below (e.g. subset.vcf.gz) cannot be overwritten through its link.
    tuple path(vcf, stageAs: 'vcf/*'), path(index, stageAs: 'vcf/*')
    path samples, stageAs: 'samples/*'
    path regions, stageAs: 'regions/*'

    output:
    path 'subset.vcf.gz', emit: vcf

    script:
    """
    set -euo pipefail

    # Match BED chromosome naming to the VCF contig style (chr-prefixed vs plain),
    # judged from the first ##contig header line, as snp-freq.smk does.
    first_contig=\$(bcftools view --header-only ${vcf} \\
      | awk -F'[=,]' '/^##contig=<ID=/ && !found {print \$3; found = 1}')
    if [[ "\$first_contig" == chr* ]]; then
      awk 'BEGIN{OFS="\\t"} /^#/ {print; next} {if (\$1 !~ /^chr/) \$1 = "chr"\$1; print}' \\
        ${regions} > regions.normalized.bed
    else
      awk 'BEGIN{OFS="\\t"} /^#/ {print; next} {sub(/^chr/, "", \$1); print}' \\
        ${regions} > regions.normalized.bed
    fi

    bcftools view \\
      --samples-file ${samples} \\
      --regions-file regions.normalized.bed \\
      --output-type z \\
      --output subset.raw.vcf.gz \\
      ${vcf}

    # Replace/define the VCF ID from BED column 4, so the summary has stable SNP labels.
    bcftools annotate \\
      --annotations regions.normalized.bed \\
      --columns CHROM,FROM,TO,ID \\
      --output-type z \\
      --output subset.vcf.gz \\
      subset.raw.vcf.gz
    """
}


process FILL_TAGS {
    // Recompute AC, AN and AF from the genotypes of the selected samples.
    conda "${moduleDir.resolve(params.bcftools_env.toString())}"
    container 'quay.io/biocontainers/bcftools:1.21--h3a4d415_1'

    input:
    path vcf

    output:
    path 'tagged.vcf.gz', emit: vcf

    script:
    """
    bcftools +fill-tags ${vcf} \\
      --output-type z \\
      --output tagged.vcf.gz \\
      -- --tags=AC,AN,AF
    """
}


process QUERY {
    // Write the summary table. No per-sample data.
    conda "${moduleDir.resolve(params.bcftools_env.toString())}"
    container 'quay.io/biocontainers/bcftools:1.21--h3a4d415_1'
    publishDir params.outdir, mode: 'copy'

    input:
    path vcf
    val site_id

    output:
    path 'summary.tsv', emit: summary

    script:
    """
    set -euo pipefail
    printf '#SNP_ID\\tREF\\tALT\\tAC\\tAN\\tAF\\tSITE\\n' > summary.tsv
    bcftools query \\
      --format '%ID\\t%REF\\t%ALT\\t%AC\\t%AN\\t%AF\\t${site_id}\\n' \\
      ${vcf} >> summary.tsv
    """
}


workflow {
    def vcfPath    = requiredParam('vcf', params.vcf)
    def samplesTxt = requiredParam('samples', params.samples)
    def regionsBed = requiredParam('regions', params.regions)
    def siteId     = requiredParam('site_id', params.site_id)

    if (!(siteId ==~ /[A-Za-z0-9._-]+/)) {
        error "Invalid --site_id '${siteId}': use letters, digits, '.', '_' or '-'"
    }

    def vcfFile = file(vcfPath, checkIfExists: true)
    def indexFile = [file("${vcfPath}.tbi"), file("${vcfPath}.csi")].find { f -> f.exists() }
    if (indexFile == null) {
        error "No index found for --vcf ${vcfPath}: expected ${vcfPath}.tbi or ${vcfPath}.csi"
    }
    def samplesFile = file(samplesTxt, checkIfExists: true)
    def regionsFile = file(regionsBed, checkIfExists: true)

    log.info "snp-freq.nf: site_id=${siteId}"
    log.info "  vcf     ${vcfFile} (index: ${indexFile.name})"
    log.info "  samples ${samplesFile}"
    log.info "  regions ${regionsFile}"
    log.info "  outdir  ${params.outdir}"

    SUBSET(channel.value([vcfFile, indexFile]), samplesFile, regionsFile)
    FILL_TAGS(SUBSET.out.vcf)
    QUERY(FILL_TAGS.out.vcf, siteId)
}


// Return a required parameter as a string; fail if it is unset or given without a value.
def requiredParam(String name, value) {
    if (value == null || value instanceof Boolean || value.toString().trim().isEmpty()) {
        error "Missing required parameter --${name} (see the header of snp-freq.nf)"
    }
    return value.toString().trim()
}

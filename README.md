# TargetTranslator

**TargetTranslator** is an algorithm that systematically identifies candidate
drug targets associated with a clinical or molecular feature of a cancer cohort.
Given gene-expression and clinical data for one or more patient groups, it:

1. fits an **mRNA signature** that approximates a chosen risk factor, genetic
   aberration, or disease process (e.g. *MYCN* amplification, high-risk status);
2. matches that signature against drug- and shRNA-induced expression profiles
   from the **LINCS/L1000** database to score every perturbation;
3. integrates **drug–target links** from the **STITCH** network to rank the
   protein targets whose perturbation best reverses the signature, with an
   empirical false-discovery rate.

This repository contains the R implementation of the method together with a
standalone command-line runner, so the analysis that used to run behind the
[targettranslator.org](http://www.targettranslator.org/) web service can now be
run directly in R.

## Background and citation

TargetTranslator was developed and published in:

> Almstedt E, Elgendy R, Hekmati N, Rosén E, Wärn C, Olsen TK, Dyberg C,
> Doroszko M, Larsson I, Sundström A, Arsenian Henriksson M, Påhlman S,
> Bexell D, Vanlandewijck M, Kogner P, Jörnsten R, Krona C, Nelander S.
> **Integrative discovery of treatments for high-risk neuroblastoma.**
> *Nature Communications* 11, 71 (2020).
> https://doi.org/10.1038/s41467-019-13817-8

In the paper, the method was applied to neuroblastoma cohorts (R2, NIH-TARGET,
SEQC) and predicted **>80 protein targets** associated with high-risk disease.
Two of these — **MAPK8 (JNK)** and the cannabinoid receptor **CNR2** — were
validated experimentally as suppressing tumour growth in zebrafish and mouse
xenograft models. Please cite the paper if you use this tool.

The drug screen integrates LINCS/L1000 expression responses for ~19,700 chemical
compounds across 14 cell lines and ~17,000 unique protein targets from STITCH.

## Repository layout

```
.
├── run_targettranslator.R   # standalone command-line runner (start here)
├── install_packages.R       # installs all required R packages
├── download_data.R          # fetches the large L1000 data file(s)
├── r_scripts/               # the analysis engine
│   ├── preprocessData.R         # load/clean/impute expression + clinical data
│   ├── estimateSignature.R      # fit the mRNA signature (LDA / SVD / Cox)
│   ├── estimateScores.R         # score every L1000 perturbation
│   ├── estimateFDR.R            # empirical FDR from a permuted null signature
│   ├── createResultTable.R      # rank perturbations
│   ├── estimateEnrichment.R     # KS-test target enrichment over STITCH priors
│   ├── plotEnrichment.R         # ECDF plots for the top targets
│   ├── discover.R               # original web-app orchestrator (reference)
│   ├── createHeatmap.R          # original web-app stratification heatmap (reference)
│   ├── L1000_drugs_genes.RData      # 978 landmark genes
│   ├── L1000_drugs_multinom.RData   # per-compound reproducibility weights
│   └── stitch.RData                 # drug–target prior network
│       (L1000_drugs_reduced.RData is large and fetched by download_data.R)
└── data/
    └── demo/                # neuroblastoma demo cohorts (R2 and TARGET)
```

## Requirements

* **R ≥ 3.6** (tested on R 4.4).
* A C/C++ build toolchain, needed to compile `DiscriMiner` from source:
  * Windows: [Rtools](https://cran.r-project.org/bin/windows/Rtools/)
  * macOS: Xcode Command Line Tools (`xcode-select --install`)
  * Linux: `build-essential` (or your distro's equivalent)
* ~3–4 GB of free RAM and ~2 GB of disk for the L1000 drug library.

R package dependencies (installed by `install_packages.R`):
`jsonlite`, `base64enc`, `tictoc`, `data.table`, `MASS`, `ggplot2`, `dplyr`,
`survival`, `mice`, and `DiscriMiner`.

> **Note on `DiscriMiner`:** it has been archived on CRAN, so it is installed
> from the CRAN source archive (`install_packages.R` handles this automatically).

## Setup

```bash
# 1. install R package dependencies
Rscript install_packages.R

# 2. download the large L1000 drug library (~2 GB)
#    First edit download_data.R and set BASE_URL to your data host, then:
Rscript download_data.R
```

The three small data files (`L1000_drugs_genes.RData`,
`L1000_drugs_multinom.RData`, `stitch.RData`) are included in the repository.
Only `L1000_drugs_reduced.RData` (~2 GB) is hosted externally because it exceeds
GitHub's file-size limit.

## Usage

The runner takes one or more cohorts (matched expression + clinical files) and a
definition of the signature to fit — either by naming clinical **stratification
variables** or by supplying explicit **marker gene lists**.

### Example 1 — stratify by a clinical/genomic variable

Fit a signature for *MYCN* amplification in the R2 neuroblastoma cohort and rank
candidate targets:

```bash
Rscript run_targettranslator.R \
    --expression data/demo/r2_expression.tsv \
    --clinical   data/demo/r2_clinical.tsv \
    --stratifications MYCN \
    --log2-transformed true \
    --out results/r2_mycn
```

### Example 2 — survival (Cox) signature

```bash
Rscript run_targettranslator.R \
    --expression data/demo/target_expression.tsv \
    --clinical   data/demo/target_clinical.tsv \
    --run-cox true --survival survival --is-alive vitalstat \
    --out results/target_survival
```

### Example 3 — marker gene list

```bash
Rscript run_targettranslator.R \
    --expression data/demo/r2_expression.tsv \
    --clinical   data/demo/r2_clinical.tsv \
    --markers-positive MYCN,GATA3 --markers-negative PHOX2B \
    --out results/r2_markers
```

Run `Rscript run_targettranslator.R --help` for the full list of options.

### Input file format

* **Expression** (`--expression`): tab-separated. First column = gene symbols;
  the header row = sample identifiers; remaining cells = expression values.
* **Clinical** (`--clinical`): tab-separated. First column = sample identifiers
  (matching the expression header); the header row = variable names; remaining
  cells = numeric values. Binary variables (0/1) are treated as categorical;
  other numeric variables are treated as continuous.
* Multiple cohorts can be analysed jointly by passing comma-separated paths to
  both `--expression` and `--clinical` (same number, same order).

### Output

Results are written to the `--out` directory:

| File | Contents |
|------|----------|
| `results_table.tsv` | Top perturbations per direction (rank, name, score, FDR) |
| `enrichment.tsv`    | Top enriched protein targets (D-value, p-value, direction) |
| `plots/`            | ECDF plots for each top target (PNG) |
| `results.json`      | Machine-readable copy of both tables |

A `positive` direction means the perturbation **mimics** the signature; a
`negative` direction means it **reverses** it (typically the therapeutically
interesting hits).

## Method summary

For each cohort, `estimateSignature()` fits weights over the L1000 landmark
genes that best explain the chosen variable — using linear discriminant analysis
for binary variables, correlation for continuous variables, a regularised
SVD/least-squares fit for multivariate stratifications, or a Cox model for
survival. `estimateScores()` then correlates each L1000 perturbation profile
with the signature across cell lines, converts the correlations to
pseudo-probabilities, and weights them by per-compound reproducibility.
`estimateFDR()` repeats the signature fit on a permuted (null) variable to give
an empirical false-discovery rate. Finally `estimateEnrichment()` uses a
two-sample Kolmogorov–Smirnov test to ask, for every protein target in the
STITCH network, whether the compounds known to hit that target score higher than
the rest — yielding the ranked target list.

## Limitations and notes

* **Drug perturbations only.** The original web app exposed a choice between the
  LINCS/L1000 **drug** and **shRNA** perturbation libraries, but this code path
  is wired exclusively to the drug library (`discover.R` and the runner load the
  `L1000_drugs_*` data regardless of the `--l1000-type` value). The shRNA data
  is therefore not included here and the shRNA mode is non-functional.
* **Data versions.** The L1000 / STITCH data shipped here is the
  internally-consistent, published-scale set (~19,751 compounds, 14 cell lines,
  17,086 targets). It reproduces the scale described in the paper; exact
  numerical results may differ slightly from the historical website depending on
  package versions.
* **`DiscriMiner` is archived on CRAN** and is installed from the CRAN source
  archive, which requires a compiler toolchain (see Requirements).
* **Memory/time.** Loading the ~2 GB drug library needs several GB of RAM, and
  the target-enrichment step is the slowest part of a run.

## License

The TargetTranslator source code is released under the **GNU General Public
License v3.0** — see [LICENSE](LICENSE). If you use the tool in your work,
please cite the publication above.

The bundled demo and L1000-derived data originate from public resources
(R2, NIH-TARGET, LINCS/L1000, STITCH) and remain subject to their respective
terms of use.

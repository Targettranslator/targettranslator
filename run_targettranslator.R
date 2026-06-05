#!/usr/bin/env Rscript
# =============================================================================
# TargetTranslator -- standalone command-line runner
# =============================================================================
# This script is a pure-R replacement for the original PHP web layer
# (server/run_analysis.php). It takes one or more patient cohorts (gene
# expression + clinical/stratification data), builds an mRNA signature, scores
# every LINCS/L1000 perturbation against that signature, estimates an empirical
# FDR, and ranks candidate drug targets by enrichment.
#
# It produces, in the output directory:
#   * results_table.tsv  -- top ranked perturbations (score, FDR, direction)
#   * enrichment.tsv     -- top enriched protein targets (D-value, p-value)
#   * plots/             -- ECDF plots for the top enriched targets (PNG)
#   * results.json       -- machine-readable copy of both tables
#
# See README.md for the underlying method and the publication it implements.
#
# Example:
#   Rscript run_targettranslator.R \
#       --expression data/demo/r2_expression.tsv \
#       --clinical   data/demo/r2_clinical.tsv \
#       --stratifications MYCN \
#       --log2-transformed true \
#       --out results/r2_mycn
# =============================================================================

suppressWarnings(suppressMessages({
  library(jsonlite)
  library(base64enc)
  library(tictoc)
  library(data.table)
  library(MASS)
}))

# ----------------------------------------------------------------- arg parsing
parse_args <- function(argv) {
  opts <- list()
  i <- 1
  while (i <= length(argv)) {
    a <- argv[i]
    if (startsWith(a, "--")) {
      key <- sub("^--", "", a)
      # boolean flags with no following value
      if (i == length(argv) || startsWith(argv[i + 1], "--")) {
        opts[[key]] <- TRUE
        i <- i + 1
      } else {
        opts[[key]] <- argv[i + 1]
        i <- i + 2
      }
    } else {
      i <- i + 1
    }
  }
  opts
}

usage <- function() {
  cat("
TargetTranslator standalone runner

Required:
  --expression FILE[,FILE...]   Tab-separated expression matrix per cohort
                                (first column = gene symbols, header = sample IDs)
  --clinical   FILE[,FILE...]   Tab-separated clinical matrix per cohort
                                (first column = sample IDs, header = variables)

Signature definition (choose ONE):
  --stratifications VAR[,VAR..] Clinical variable name(s) to build the signature from
  --markers-positive GENE[,..]  Gene list defining a positive marker signature
  --markers-negative GENE[,..]  Gene list defining a negative marker signature

Options:
  --log2-transformed true|false Is the expression data ALREADY log2-transformed?
                                (default false -> log2(x + 0.5) is applied)
  --run-cox true|false          Use a Cox proportional-hazards survival model
                                (default false). Requires --survival and --is-alive.
  --survival VAR                Clinical variable holding survival time (for Cox)
  --is-alive VAR               Clinical variable holding vital status (for Cox)
  --l1000-type drug            Perturbation library to use (default 'drug')
  --scripts-dir DIR            Folder with the R analysis scripts (default: ./r_scripts)
  --data-dir DIR               Folder with the L1000 .RData files
                                (default: same as --scripts-dir)
  --num-results N              Number of targets to report per direction (default 10)
  --out DIR                    Output directory (default ./results)
  --help                       Show this message
\n")
}

argv <- commandArgs(trailingOnly = TRUE)
opts <- parse_args(argv)

if (isTRUE(opts[["help"]]) || length(argv) == 0) {
  usage()
  quit(status = 0)
}

as_bool <- function(x, default = FALSE) {
  if (is.null(x)) return(default)
  if (isTRUE(x)) return(TRUE)
  tolower(as.character(x)) %in% c("true", "t", "1", "yes", "y")
}
split_csv <- function(x) {
  if (is.null(x) || isTRUE(x)) return(character(0))
  trimws(strsplit(as.character(x), ",")[[1]])
}

# locate the runner so default paths work regardless of working directory
runner_dir <- tryCatch({
  cmd <- commandArgs(FALSE)
  f <- sub("^--file=", "", cmd[grep("^--file=", cmd)])
  if (length(f)) normalizePath(dirname(f)) else getwd()
}, error = function(e) getwd())

expression_paths <- split_csv(opts[["expression"]])
clinical_paths   <- split_csv(opts[["clinical"]])
if (length(expression_paths) == 0 || length(clinical_paths) == 0) {
  cat("ERROR: --expression and --clinical are both required.\n\n"); usage(); quit(status = 1)
}
if (length(expression_paths) != length(clinical_paths)) {
  cat("ERROR: the number of --expression and --clinical files must match.\n"); quit(status = 1)
}

scripts_dir <- if (!is.null(opts[["scripts-dir"]]) && !isTRUE(opts[["scripts-dir"]]))
  normalizePath(opts[["scripts-dir"]]) else file.path(runner_dir, "r_scripts")
data_dir <- if (!is.null(opts[["data-dir"]]) && !isTRUE(opts[["data-dir"]]))
  normalizePath(opts[["data-dir"]]) else scripts_dir
out_dir <- if (!is.null(opts[["out"]]) && !isTRUE(opts[["out"]])) opts[["out"]] else "results"

log2_transformed <- as_bool(opts[["log2-transformed"]], FALSE)
run_cox          <- as_bool(opts[["run-cox"]], FALSE)
l1000_type       <- if (!is.null(opts[["l1000-type"]]) && !isTRUE(opts[["l1000-type"]])) opts[["l1000-type"]] else "drug"
survival_var     <- if (!is.null(opts[["survival"]])) as.character(opts[["survival"]]) else ""
is_alive_var     <- if (!is.null(opts[["is-alive"]])) as.character(opts[["is-alive"]]) else ""
num_results      <- if (!is.null(opts[["num-results"]])) as.integer(opts[["num-results"]]) else 10L

stratifications  <- split_csv(opts[["stratifications"]])
markers_positive <- split_csv(opts[["markers-positive"]])
markers_negative <- split_csv(opts[["markers-negative"]])

use_markers <- length(markers_positive) > 0 || length(markers_negative) > 0
if (!use_markers && length(stratifications) == 0) {
  cat("ERROR: provide either --stratifications or --markers-positive/--markers-negative.\n"); quit(status = 1)
}
if (run_cox && (survival_var == "" || is_alive_var == "")) {
  cat("ERROR: --run-cox requires --survival and --is-alive.\n"); quit(status = 1)
}

# resolve input files to absolute paths before we change the working directory
expression_paths <- normalizePath(expression_paths, mustWork = TRUE)
clinical_paths   <- normalizePath(clinical_paths,   mustWork = TRUE)
out_dir <- normalizePath(out_dir, mustWork = FALSE)
dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
dir.create(file.path(out_dir, "plots"), recursive = TRUE, showWarnings = FALSE)

# ----------------------------------------------------- write the small job files
job_dir <- file.path(out_dir, ".job")
dir.create(job_dir, recursive = TRUE, showWarnings = FALSE)

strat_file <- file.path(job_dir, "stratifications.tsv")
if (use_markers) {
  # a gene-list run leaves the stratification file empty (matches the web app)
  file.create(strat_file)
} else {
  writeLines(stratifications, strat_file)
}

settings_file <- file.path(job_dir, "settings.tsv")
settings <- rbind(
  c("log2_transformed", toupper(as.character(log2_transformed))),
  c("run_cox",          toupper(as.character(run_cox))),
  c("L1000_type",       l1000_type),
  c("survival",         survival_var),
  c("is_alive",         is_alive_var)
)
write.table(rbind(c("setting", "value"), settings), settings_file,
            sep = "\t", quote = FALSE, row.names = FALSE, col.names = FALSE)

markers_file <- file.path(job_dir, "markers.tsv")
if (use_markers) {
  md <- rbind(
    if (length(markers_negative)) cbind(markers_negative, -1) else NULL,
    if (length(markers_positive)) cbind(markers_positive,  1) else NULL
  )
  write.table(rbind(c("gene", "direction"), md), markers_file,
              sep = "\t", quote = FALSE, row.names = FALSE, col.names = FALSE)
} else {
  # header + an empty row -> the pipeline reads marker.weights as NULL
  writeLines(c("gene\tdirection", "\t"), markers_file)
}

strat_file    <- normalizePath(strat_file)
settings_file <- normalizePath(settings_file)
markers_file  <- normalizePath(markers_file)

# --------------------------------------------------------------- load the engine
for (f in c("preprocessData.R", "estimateSignature.R", "estimateScores.R",
            "estimateFDR.R", "createResultTable.R", "estimateEnrichment.R",
            "plotEnrichment.R")) {
  source(file.path(scripts_dir, f))
}

reduced_file  <- file.path(data_dir, "L1000_drugs_reduced.RData")
multinom_file <- file.path(data_dir, "L1000_drugs_multinom.RData")
stitch_file   <- file.path(data_dir, "stitch.RData")
genes_file    <- file.path(data_dir, "L1000_drugs_genes.RData")
missing <- c(reduced_file, multinom_file, stitch_file, genes_file)[
  !file.exists(c(reduced_file, multinom_file, stitch_file, genes_file))]
if (length(missing)) {
  cat("ERROR: required L1000 data file(s) not found:\n  ",
      paste(missing, collapse = "\n  "),
      "\nRun  Rscript download_data.R  first, or pass --data-dir.\n", sep = "")
  quit(status = 1)
}

# the engine loads its .RData files and writes plots relative to the working
# directory, so run from data_dir and point the plot output at out_dir/plots
options(tt.plotdir = file.path(out_dir, "plots"))
old_wd <- getwd(); setwd(data_dir); on.exit(setwd(old_wd), add = TRUE)

run <- function() {
  num.datasets <- length(expression_paths)

  message("[1/6] Pre-processing ", num.datasets, " cohort(s) ...")
  data <- vector("list", num.datasets)
  res1 <- NULL
  for (i in seq_len(num.datasets)) {
    res <- preprocessData(path.expression = expression_paths[i],
                          path.clinical   = clinical_paths[i],
                          path.conversions = strat_file,
                          path.settings    = settings_file)
    data[[i]] <- res$data
    if (i == 1) res1 <- res
  }
  run.cox    <- res1$run.cox
  L1000.type <- res1$L1000.type

  load(genes_file)  # provides L1000.genes

  message("[2/6] Estimating signature(s) ...")
  marker.weights.raw <- fread(markers_file, na.strings = c("", "NaN", "NA", "NULL"),
                              showProgress = FALSE, sep = "\t")
  if (!is.na(marker.weights.raw[1, 1])) {
    marker.weights <- as.matrix(marker.weights.raw$direction)
    rownames(marker.weights) <- marker.weights.raw$gene
  } else {
    marker.weights <- NULL
  }

  signatures      <- vector("list", num.datasets)
  signatures.null <- vector("list", num.datasets)
  for (i in seq_len(num.datasets)) {
    signatures[[i]]      <- estimateSignature(data[[i]]$clinical, data[[i]]$expression,
                                              L1000.genes, marker.weights, run.cox)
    signatures.null[[i]] <- estimateSignature(data[[i]]$clinical, data[[i]]$expression,
                                              L1000.genes, marker.weights, run.cox,
                                              test.null.hypothesis = TRUE)
  }

  message("[3/6] Loading L1000 perturbation library and scoring ...")
  load(reduced_file)    # provides L1000
  load(multinom_file)   # provides multinom
  L1000$probabilities <- multinom$probabilities
  L1000$coefficients  <- multinom$coefficients

  scores      <- estimateScores(signatures,      L1000)
  scores.null <- estimateScores(signatures.null, L1000)
  rm(L1000, multinom); invisible(gc())

  message("[4/6] Estimating empirical FDR ...")
  fdr <- estimateFDR(scores, scores.null)

  message("[5/6] Building result table ...")
  result.table <- createResultTable(scores, fdr, table.length = num_results)
  if (identical(L1000.type, "drug")) {
    result.table$perturbation <- gsub("MINUS", "-", result.table$perturbation)
    result.table$perturbation <- gsub("....", " ", result.table$perturbation, fixed = TRUE)
    result.table$perturbation <- paste(result.table$perturbation, "uM", sep = "")
    rownames(scores) <- gsub("MINUS", "-", rownames(scores))
    rownames(scores) <- gsub("\\..*", "", rownames(scores))
  }

  message("[6/6] Estimating target enrichment (this is the slow step) ...")
  load(stitch_file)     # provides priors
  enrichment <- estimateEnrichment(scores, priors, priors.cutoff = 900,
                                   job.id = "run", num.results = num_results)

  list(result.table = result.table, enrichment = enrichment)
}

out <- tryCatch(run(), error = function(e) {
  setwd(old_wd)
  cat("ERROR during analysis: ", conditionMessage(e), "\n", sep = "")
  quit(status = 1)
})

setwd(old_wd)

# ------------------------------------------------------------------- write output
result.table <- out$result.table
enrichment   <- out$enrichment

# strip the (large, base64) plot column out of the flat TSV; plots are saved as files
enr_tab <- enrichment[, c("target", "dvalue", "pvalue", "direction")]

write.table(result.table, file.path(out_dir, "results_table.tsv"),
            sep = "\t", quote = FALSE, row.names = FALSE)
write.table(enr_tab, file.path(out_dir, "enrichment.tsv"),
            sep = "\t", quote = FALSE, row.names = FALSE)
writeLines(toJSON(list(results = result.table, enrichment = enr_tab),
                  dataframe = "rows", pretty = TRUE),
           file.path(out_dir, "results.json"))

# tidy: drop the temporary job folder
unlink(job_dir, recursive = TRUE)

cat("\nDone. Results written to: ", out_dir, "\n", sep = "")
cat("  - results_table.tsv  (top ", num_results, " perturbations per direction)\n", sep = "")
cat("  - enrichment.tsv     (top enriched protein targets)\n")
cat("  - plots/             (ECDF plots for top targets)\n")
cat("  - results.json\n\n")
cat("Top targets:\n")
print(enr_tab, row.names = FALSE)

#!/usr/bin/env Rscript
# =============================================================================
# Downloads the large data files that are too big to keep in the git repository.
# =============================================================================
# Only one file is strictly required to run an analysis:
#   r_scripts/L1000_drugs_reduced.RData   (~2 GB)   the LINCS/L1000 drug library
#
# The TCGA "Pan-Can" demo expression matrices are optional (used only as extra
# demo cohorts) and can be fetched with:  Rscript download_data.R --tcga
#
# -----------------------------------------------------------------------------
# BEFORE FIRST USE: set BASE_URL below to wherever you have uploaded the data
# (e.g. a Zenodo / Figshare record or a GitHub release). Each entry's URL is
# BASE_URL + the file name unless an absolute URL is given.
# -----------------------------------------------------------------------------

BASE_URL <- ""   # <-- FILL THIS IN, e.g. "https://zenodo.org/records/XXXXXXX/files/"

argv  <- commandArgs(trailingOnly = TRUE)
want_tcga <- "--tcga" %in% argv

runner_dir <- tryCatch({
  cmd <- commandArgs(FALSE)
  f <- sub("^--file=", "", cmd[grep("^--file=", cmd)])
  if (length(f)) normalizePath(dirname(f)) else getwd()
}, error = function(e) getwd())

# manifest: name, destination (relative to repo root), expected sha256 (optional)
required <- list(
  list(name = "L1000_drugs_reduced.RData",
       dest = file.path("r_scripts", "L1000_drugs_reduced.RData"),
       sha256 = "60109f64187fa1f36640891765a31729c530571a0e365b5d46cbfd2f2c5158f0")
)

tcga_cancers <- c("ACC","BLCA","BRCA","CESC","CHOL","COAD","DLBC","ESCA","GBM",
                  "HNSC","KICH","KIRC","KIRP","LAML","LGG","LIHC","LUAD","LUSC",
                  "MESO","OV","PAAD","PCPG","PRAD","READ","SARC","SKCM","STAD",
                  "TGCT","THCA","THYM","UCEC","UCS","UVM")
tcga <- lapply(tcga_cancers, function(c) {
  fn <- paste0(c, "_Pan-Can_expression.tsv")
  list(name = fn, dest = file.path("data", "tcga", fn), sha256 = NA_character_)
})

manifest <- required
if (want_tcga) manifest <- c(manifest, tcga)

if (BASE_URL == "") {
  stop("Please edit download_data.R and set BASE_URL to your data host.")
}

sha256_of <- function(path) {
  if (!requireNamespace("digest", quietly = TRUE)) return(NA_character_)
  digest::digest(path, algo = "sha256", file = TRUE)
}

download_one <- function(item) {
  dest <- file.path(runner_dir, item$dest)
  dir.create(dirname(dest), recursive = TRUE, showWarnings = FALSE)
  if (file.exists(dest) && !is.na(item$sha256) && nzchar(item$sha256)) {
    if (identical(sha256_of(dest), item$sha256)) {
      message("OK (already present): ", item$dest); return(invisible())
    }
  } else if (file.exists(dest)) {
    message("OK (already present): ", item$dest); return(invisible())
  }
  url <- if (grepl("^https?://", item$name)) item$name else paste0(BASE_URL, item$name)
  message("Downloading ", item$name, " -> ", item$dest)
  utils::download.file(url, dest, mode = "wb", quiet = FALSE)
  if (!is.na(item$sha256) && nzchar(item$sha256)) {
    got <- sha256_of(dest)
    if (!is.na(got) && !identical(got, item$sha256)) {
      stop("Checksum mismatch for ", item$name, "\n  expected: ", item$sha256,
           "\n  got:      ", got)
    }
  }
}

invisible(lapply(manifest, download_one))
message("\nAll requested data files are in place.")
if (!want_tcga) message("(Re-run with --tcga to also fetch the optional TCGA demo cohorts.)")

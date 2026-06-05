#!/usr/bin/env Rscript
# Installs the R packages required by TargetTranslator.
#
# Note: DiscriMiner has been archived on CRAN, so it is installed from the CRAN
# source archive rather than the main repository. Building it from source needs
# a C/C++ toolchain (Rtools on Windows, build-essential on Linux, Xcode CLT on
# macOS).

repos <- "https://cloud.r-project.org"

cran_packages <- c(
  "jsonlite",
  "base64enc",
  "tictoc",
  "data.table",
  "MASS",
  "ggplot2",
  "dplyr",
  "survival",
  "mice"
)

installed <- rownames(installed.packages())
missing   <- setdiff(cran_packages, installed)

if (length(missing)) {
  message("Installing from CRAN: ", paste(missing, collapse = ", "))
  install.packages(missing, repos = repos)
} else {
  message("All CRAN packages already installed.")
}

# DiscriMiner -- archived on CRAN, install from the source archive
if (!"DiscriMiner" %in% rownames(installed.packages())) {
  message("Installing DiscriMiner from the CRAN archive ...")
  url <- "https://cran.r-project.org/src/contrib/Archive/DiscriMiner/DiscriMiner_0.1-29.tar.gz"
  install.packages(url, repos = NULL, type = "source")
}

# verify
need <- c(cran_packages, "DiscriMiner")
still_missing <- setdiff(need, rownames(installed.packages()))
if (length(still_missing)) {
  stop("Failed to install: ", paste(still_missing, collapse = ", "))
}
message("All required packages are installed.")

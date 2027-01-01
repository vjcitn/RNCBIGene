# The OSN folder this version of the package reads.  Folders are named
# <Collection>_<Bioconductor major>_<minor>.  Files can change while that
# Bioconductor version is in devel and are frozen four weeks before its release.
# The folder is set here, not looked up from the user's Bioconductor version, so
# a released package keeps reading the data it was tested with.  Change it on
# the devel branch after each release; inst/preps/GNUmakefile reads it too.
.OSN_FOLDER <- "BiocNCBIParq_3_25"

.OSN_BUCKET <- "https://mghp.osn.xsede.org/bir190004-bucket01"

.osn_url <- function(file) sprintf("%s/%s/%s", .OSN_BUCKET, .OSN_FOLDER, file)

OSN_LISTING_URL    <- sprintf("%s?prefix=%s/", .OSN_BUCKET, .OSN_FOLDER)
OSN_PROVENANCE_URL <- .osn_url("provenance.json")

# Keys of the parquet files directly in the folder.  The bucket listing is
# recursive, so files in nested folders are dropped.
.top_level_parquet <- function(keys) {
  startsWith(keys, paste0(.OSN_FOLDER, "/")) &
    grepl("^[^/]+/[^/]+\\.parquet$", keys)
}

# Name of a cached taxon file.  It starts with the OSN folder, so data cached
# for one Bioconductor version is never used for another.
.taxon_key <- function(gres, taxid, tag = NULL) {
  sprintf("%s_%s_taxid%s%s.parquet", .OSN_FOLDER, gres, .taxid_text(taxid),
          if (is.null(tag)) "" else paste0("_frozen_", tag))
}

# as.character(1e5) is "1e+05"
.taxid_text <- function(taxid) format(taxid, scientific = FALSE, trim = TRUE)

# Cache entries for this package version's OSN folder, one row per file.
.taxon_entries <- function(cache, taxid = NULL) {
  pa <- as.data.frame(BiocFileCache::bfcinfo(cache))
  pa <- pa[startsWith(pa$rname, paste0(.OSN_FOLDER, "_")), , drop = FALSE]
  pat <- "^(.+)_taxid([0-9]+)(_frozen_(.+))?\\.parquet$"
  name <- substring(pa$rname, nchar(.OSN_FOLDER) + 2L)
  ok   <- grepl(pat, name)
  pa   <- pa[ok, , drop = FALSE]
  name <- name[ok]
  pa$resource <- sub(pat, "\\1", name)
  pa$taxid    <- as.integer(sub(pat, "\\2", name))
  pa$frozen   <- sub(pat, "\\3", name) != ""
  pa$tag      <- ifelse(pa$frozen, sub(pat, "\\4", name), NA_character_)
  if (!is.null(taxid)) pa <- pa[pa$taxid == taxid, , drop = FALSE]
  rownames(pa) <- NULL
  pa
}

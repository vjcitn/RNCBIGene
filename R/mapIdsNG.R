#' analog of mapIds from AnnotationDbi using lazy duckdb queries on NCBI Gene parquet
#' @param taxid integer(1) taxonomy code, defaults to 9606L for Homo sapiens
#' @param keys character vector of keys to translate
#' @param keytype character(1) one of "Symbol", "GeneID", or "Ensembl"
#' @param column character(1) name of the output annotation column; use "Ensembl" to
#'   retrieve Ensembl gene identifiers via gene2ensembl.parquet
#' @param multi_vals character(1) what to do when a key has several distinct values.
#'   \code{"lex_first"} (default) returns the first in sorted order: numeric for
#'   integer columns such as GeneID, otherwise by character code, whatever the
#'   locale.  \code{"fail"} stops with a message naming the keys and their values.
#'   NCBI's \code{"-"} (missing) is ignored when a key also has a real value.
#' @return named vector conformant to \code{keys}, with NA for unrecognised keys
#' @section Ambiguous keys:
#' With \code{"lex_first"} each column is resolved separately, so looking up two
#' columns for the same ambiguous key can return values that belong to different
#' genes.  Use \code{"fail"} where that matters.
#' @note All filtering is pushed to duckdb before a single collect() retrieves only
#'   the matched rows and columns. Ensembl keytype or column requires gene2ensembl.parquet
#'   in the OSN bucket.
#' @examples
#' if (is_online()) {
#'   mapIdsNG(keys = c("ORMDL3", "TP53", "XyZZY"), keytype = "Symbol",
#'            column = "GeneID")
#'   # HBD is the symbol of two human genes
#'   mapIdsNG(keys = "HBD")
#'   try(mapIdsNG(keys = "HBD", multi_vals = "fail"))
#' }
#' @export
mapIdsNG <- function(taxid = 9606L, keys = character(0),
                     keytype = "Symbol", column = "GeneID",
                     multi_vals = c("lex_first", "fail")) {
  multi_vals <- match.arg(multi_vals)
  stopifnot(length(column) == 1 && is.atomic(column))
  if (length(keys) == 0L) stop("keys must be a non-empty character vector")
  if (!keytype %in% c("Symbol", "GeneID", "Ensembl"))
    stop(sprintf("%s keytype not supported, file issue", keytype))

  eid_col <- "Ensembl_gene_identifier"

  if (keytype == "Ensembl") {
    g2e <- open_ncbi_gene("gene2ensembl", taxid) |>
             dplyr::filter(.data[[eid_col]] %in% keys) |>
             dplyr::select(dplyr::all_of(c("GeneID", eid_col)))
    if (column == "GeneID") {
      dat <- dplyr::collect(g2e)
    } else {
      info <- open_ncbi_gene("gene_info", taxid) |>
                dplyr::select(dplyr::all_of(c("GeneID", column)))
      dat <- dplyr::left_join(g2e, info, by = "GeneID") |> dplyr::collect()
    }
    names(dat)[names(dat) == eid_col] <- "Ensembl"
    key_col <- "Ensembl"

  } else if (column == "Ensembl") {
    info <- open_ncbi_gene("gene_info", taxid) |>
              dplyr::filter(.data[[keytype]] %in% keys) |>
              dplyr::select(dplyr::all_of(c("GeneID", keytype)))
    g2e  <- open_ncbi_gene("gene2ensembl", taxid) |>
              dplyr::select(dplyr::all_of(c("GeneID", eid_col)))
    dat  <- dplyr::left_join(info, g2e, by = "GeneID") |> dplyr::collect()
    names(dat)[names(dat) == eid_col] <- "Ensembl"
    key_col <- keytype

  } else {
    dat <- open_ncbi_gene("gene_info", taxid) |>
             dplyr::filter(.data[[keytype]] %in% keys) |>
             dplyr::select(dplyr::all_of(c(keytype, column))) |>
             dplyr::collect()
    key_col <- keytype
  }

  hits <- .distinct_hits(dat[[key_col]], dat[[column]])
  if (multi_vals == "fail") .stop_if_multiple(hits, keys, column)

  # GeneID is numeric in the tables, but may be given as text
  lookup <- if (is.numeric(hits$key)) as.numeric(keys) else keys
  vals <- hits$value[match(lookup, hits$key)]
  names(vals) <- keys
  vals
}

# One row per distinct (key, value), sorted by value so that the order does not
# depend on file layout or locale.  NCBI writes "-" for missing: it is kept only
# for keys that have nothing else.
.distinct_hits <- function(key, value) {
  hits <- unique(data.frame(key = key, value = value, stringsAsFactors = FALSE))
  hits <- hits[!is.na(hits$value), ]
  real <- hits$value != "-"
  hits <- hits[real | !hits$key %in% hits$key[real], ]
  hits[order(hits$value, method = "radix"), ]   # radix sorts text by code
}

.stop_if_multiple <- function(hits, keys, column) {
  lookup <- if (is.numeric(hits$key)) as.numeric(keys) else keys
  multi  <- intersect(lookup, hits$key[duplicated(hits$key)])
  if (length(multi) == 0L) return(invisible())
  show  <- function(x) format(x, scientific = FALSE, trim = TRUE)
  shown <- vapply(utils::head(multi, 5L), function(k)
    sprintf("'%s': %s", show(k),
            paste(show(hits$value[hits$key == k]), collapse = ", ")),
    character(1))
  more <- if (length(multi) > 5L) sprintf("; and %d more", length(multi) - 5L) else ""
  stop(sprintf(
    "%d key(s) map to multiple '%s' values: %s%s. Use multi_vals=\"lex_first\" to take the first.",
    length(multi), column, paste(shown, collapse = "; "), more), call. = FALSE)
}

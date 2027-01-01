# Offline tests of mapIdsNG(multi_vals=) on a small cached taxon.  The cases
# match tests/test_multi_vals.py in pyNCBIGene.

with_small_cache <- function(code) {
  env <- RNCBIGene:::.rncbigene_env
  old <- if (exists("cache", envir = env)) env$cache else NULL
  env$cache <- BiocFileCache::BiocFileCache(tempfile())
  on.exit({
    if (is.null(old)) rm("cache", envir = env) else env$cache <- old
  }, add = TRUE)

  put <- function(df, gres) {
    names(df)[1] <- "#tax_id"
    f <- tempfile(fileext = ".parquet")
    arrow::write_parquet(df, f)
    BiocFileCache::bfcadd(env$cache, sprintf("%s_taxid9606.parquet", gres),
                          fpath = f, action = "move")
  }
  put(data.frame(tax = 9606L, GeneID = c(100187828L, 3045L, 7157L, 1L),
                 Symbol = c("HBD", "HBD", "TP53", "NOLOC"),
                 map_location = c("-", "11p15.4", "17p13.1", "-")), "gene_info")
  put(data.frame(tax = 9606L,
                 GeneID = c(7157L, 7157L, 7157L, 3045L, 3045L, 7157L, 3045L),
                 Ensembl_gene_identifier = c("ENSG2", "ENSG1", "ENSG1", "ENSG3",
                                             "ENSG3", "ENSG9", "ENSG9")),
      "gene2ensembl")
  force(code)
}

test_that("lex_first returns the first value in sorted order and fail stops", {
  with_small_cache({
    check <- function(keytype, column, key, expected) {
      f <- function(...) mapIdsNG(keys = key, keytype = keytype, column = column, ...)
      expect_equal(f(), setNames(expected, key))    # the default
      expect_equal(f(multi_vals = "lex_first"), setNames(expected, key))
      expect_error(f(multi_vals = "fail"), "map to multiple")
    }
    check("Symbol",  "GeneID",  "HBD",   3045)      # numeric, not text, order
    check("Symbol",  "Ensembl", "TP53",  "ENSG1")
    check("GeneID",  "Ensembl", 7157,    "ENSG1")
    check("GeneID",  "Ensembl", "7157",  "ENSG1")
    check("Ensembl", "GeneID",  "ENSG9", 3045)
    check("Ensembl", "Symbol",  "ENSG9", "HBD")
  })
})

test_that("the fail message names only the ambiguous keys", {
  with_small_cache({
    msg <- tryCatch(mapIdsNG(keys = c("TP53", "HBD"), multi_vals = "fail"),
                    error = conditionMessage)
    expect_match(msg, "1 key(s)", fixed = TRUE)
    expect_match(msg, "'HBD': 3045, 100187828", fixed = TRUE)
    expect_no_match(msg, "TP53")
  })
})

test_that("repeated rows, unknown keys and '-' are not multiple hits", {
  with_small_cache({
    expect_equal(mapIdsNG(keys = c("ENSG3", "nope"), keytype = "Ensembl",
                          column = "GeneID", multi_vals = "fail"),
                 c(ENSG3 = 3045, nope = NA))
    expect_equal(mapIdsNG(keys = c("HBD", "NOLOC", "HBD"),
                          column = "map_location", multi_vals = "fail"),
                 c(HBD = "11p15.4", NOLOC = "-", HBD = "11p15.4"))
  })
})

test_that("an unknown multi_vals option is rejected", {
  expect_error(mapIdsNG(keys = "TP53", multi_vals = "first"), "should be one of")
})

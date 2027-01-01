# Offline tests of version-specific folder and cache names.
ns <- asNamespace("RNCBIGene")

test_that("the OSN folder is named for a Bioconductor version", {
  expect_match(ns$.OSN_FOLDER, "^BiocNCBIParq_[0-9]+_[0-9]+$")
  expect_match(ns$ngurl("gene_info"),
               paste0("/", ns$.OSN_FOLDER, "/gene_info.parquet"), fixed = TRUE)
  expect_match(ns$.taxon_key("gene_info", 1e5), "gene_info_taxid100000.parquet",
               fixed = TRUE)
})

test_that("only this version's files for exactly this taxon are used", {
  cache <- BiocFileCache::BiocFileCache(tempfile(), ask = FALSE)
  add <- function(name) {
    f <- tempfile()
    writeLines(name, f)
    unname(BiocFileCache::bfcadd(cache, name, fpath = f, action = "move"))
  }
  other <- c("BiocNCBIParq_3_24_gene_info_taxid10.parquet",  # another version
             "gene_info_taxid10.parquet")                     # before versioning
  for (x in other) add(x)
  mouse <- add(ns$.taxon_key("gene_info", 10090L))
  local_mocked_bindings(.ncbi_cache = function() cache, .package = "RNCBIGene")

  expect_null(ns$.cached_parquet_path("gene_info", 10L))
  expect_equal(ns$.cached_parquet_path("gene_info", 10090L), mouse)
  expect_equal(cached_ncbi_resources(cache)$taxid, 10090L)
  expect_equal(nrow(taxon_cache_info(10L, cache)), 0L)

  suppressMessages(freeze_taxon_cache(10090L, "v_1.2", cache = cache))
  res <- cached_ncbi_resources(cache)
  expect_setequal(res$tag, c(NA, "v_1.2"))
  expect_equal(res$resource, rep("gene_info", 2L))

  suppressMessages(clear_taxon_cache(10L, cache))
  expect_equal(ns$.cached_parquet_path("gene_info", 10090L), mouse)
  suppressMessages(clear_taxon_cache(cache = cache))
  expect_setequal(BiocFileCache::bfcinfo(cache)$rname,
                  c(other, ns$.taxon_key("gene_info", 10090L, "v_1.2")))
})

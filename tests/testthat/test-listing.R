# Offline: a bucket listing that also holds a dated folder of older copies.
test_that("files in nested bucket folders are ignored", {
  entry <- function(key, size) sprintf(
    "<Contents><Key>%s/%s</Key><LastModified>2027-01-01T00:00:00Z</LastModified><Size>%d</Size></Contents>",
    RNCBIGene:::.OSN_FOLDER, key, size)
  listing <- tempfile()
  writeLines(paste0("<ListBucketResult>", paste(c(
    entry("2026-07-22/gene2go.parquet", 1L), entry("2026-07-22/gene_info.parquet", 2L),
    entry("gene2go.parquet", 30L), entry("gene_info.parquet", 40L),
    entry("provenance.json", 5L)), collapse = ""), "</ListBucketResult>"), listing)
  local_mocked_bindings(OSN_LISTING_URL = listing, OSN_PROVENANCE_URL = tempfile(),
                        is_online = function(...) TRUE,
                        .package = "RNCBIGene")

  found <- available_ncbi_parquet()
  expect_length(found, 2L)
  expect_setequal(found, c("gene_info.parquet", "gene2go.parquet"))
  info <- suppressWarnings(ncbi_parquet_info())
  expect_setequal(info$resource, c("gene_info.parquet", "gene2go.parquet"))
  expect_setequal(info$size_bytes, c(30, 40))
  expect_named(info, c("resource", "size_bytes", "bucket_modified", "ncbi_last_modified"))
})

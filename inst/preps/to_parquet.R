# Convert one NCBI Gene .gz (tab-delimited) file to parquet.
# Usage: Rscript to_parquet.R <input.gz> <output.parquet>

args <- commandArgs(trailingOnly = TRUE)
if (length(args) != 2)
  stop("Usage: Rscript to_parquet.R <input.gz> <output.parquet>")

gz_file     <- args[1]
parquet_file <- args[2]

library(DBI)
library(duckdb)

# Cache the httpfs extension permanently.
ext_dir <- tools::R_user_dir("RNCBIGene", "data")
dir.create(ext_dir, recursive = TRUE, showWarnings = FALSE)
options(duckdb.extension_directory = ext_dir)

# Use a temp dir in cwd (same disk as the output parquet, adequate space).
# Cleaned up on exit.
duck_tmp <- file.path(getwd(), ".duckdb_tmp")
dir.create(duck_tmp, recursive = TRUE, showWarnings = FALSE)

con <- dbConnect(duckdb())
on.exit({
  dbDisconnect(con, shutdown = TRUE)
  unlink(duck_tmp, recursive = TRUE)
})

dbExecute(con, sprintf("SET temp_directory='%s'", duck_tmp))
# Allow generous disk spilling (max_temp_directory_size defaults to the
# memory limit, not disk space, which is far too small for multi-GB files).
dbExecute(con, "SET max_temp_directory_size='20GiB'")
# Keep NCBI's row order.  Its files are grouped by organism, so readers can
# skip the row groups that hold other organisms.
dbExecute(con, "SET preserve_insertion_order=true")

# Column types are declared here, not guessed by DuckDB from the start of the
# file, so they stay the same from one NCBI release to the next.  Any column
# not listed, including one NCBI adds later, is kept as text exactly as written.
#
# Always present.  A '-' or other non-integer here stops the build.
id_cols <- c("#tax_id", "GeneID", "Other_tax_id", "Other_GeneID", "PubMed_ID",
             "NCBI_tax_id", "UniProtKB_tax_id", "Modification_date")
# NCBI writes '-' where these are missing; it becomes NULL.  Any other
# non-integer stops the build.
nullable_cols <- c("RNA_nucleotide_gi", "protein_gi", "genomic_nucleotide_gi",
                   "mature_peptide_gi",
                   "start_position_on_the_genomic_accession",
                   "end_position_on_the_genomic_accession")

gz  <- gzfile(gz_file, "rt")
hdr <- strsplit(readLines(gz, n = 1L), "\t", fixed = TRUE)[[1]]
close(gz)

select <- vapply(hdr, function(col) {
  if (col %in% id_cols)
    sprintf('CAST("%s" AS BIGINT) AS "%s"', col, col)
  else if (col %in% nullable_cols)
    sprintf('CAST(NULLIF("%s", \'-\') AS BIGINT) AS "%s"', col, col)
  else
    sprintf('"%s"', col)
}, character(1))

# All NCBI files but this one are already grouped by organism.
order_by <- if ("NCBI_tax_id" %in% hdr)
  'ORDER BY CAST("NCBI_tax_id" AS BIGINT), "#NCBI_protein_accession",
     "UniProtKB_protein_accession"' else ""

# Stream from text to parquet.  A row that cannot be read stops the build;
# ignore_errors would drop it silently.  NCBI does not quote fields, so a
# quotation mark is ordinary text.
dbExecute(con, sprintf(
  "COPY (SELECT %s FROM read_csv('%s',
     delim       = '\t',
     header      = true,
     quote       = '',
     escape      = '',
     all_varchar = true,
     compression = 'gzip') %s) TO '%s'
   (FORMAT parquet, COMPRESSION zstd, COMPRESSION_LEVEL 15)",
  paste(select, collapse = ", "), gz_file, order_by, parquet_file))

message(sprintf("wrote %s", parquet_file))

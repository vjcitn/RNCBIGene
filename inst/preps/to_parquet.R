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

# Stream from text to parquet without holding the table in memory.
# A row that cannot be read stops the build; ignore_errors would drop it
# silently.
#
# DuckDB guesses column types from the start of the file.  In gene2refseq these
# columns look numeric there but hold '-' further on, so they are declared as
# text, which is also how they come out in gene2accession.
text_cols <- if (sub("\\.gz$", "", basename(gz_file)) == "gene2refseq")
  c("genomic_nucleotide_gi", "start_position_on_the_genomic_accession",
    "end_position_on_the_genomic_accession")
types <- if (length(text_cols))
  sprintf(", types = {%s}", paste0("'", text_cols, "': 'VARCHAR'", collapse = ", ")) else ""

dbExecute(con, sprintf(
  "COPY (SELECT * FROM read_csv_auto('%s',
     delim        = '\t',
     header       = true,
     compression  = 'gzip'%s)) TO '%s'
   (FORMAT parquet, COMPRESSION zstd, COMPRESSION_LEVEL 15)",
  gz_file, types, parquet_file))

message(sprintf("wrote %s", parquet_file))

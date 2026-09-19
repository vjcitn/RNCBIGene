# Evaluating an Iceberg-backed source for RNCBIGene

Date: 2026-09-19

## Background

RNCBIGene currently serves NCBI Gene data from static Parquet files on an NSF
OSN bucket (`mghp.osn.xsede.org/bir190004-bucket01/BiocParquetNCBI/`), queried
lazily via duckdb+httpfs (`R/remote.R`). Offline/reproducibility support is
handled by a homegrown taxon-level caching layer (`R/cache_ops.R`):
`cache_by_taxon()` materializes a per-taxon local Parquet file into
BiocFileCache, and `freeze_taxon_cache()` copies that live cache into a
permanently tagged snapshot for reproducibility.

A candidate replacement/companion data source was proposed: a
duckdb Iceberg REST catalog serving Bioconductor annotation tables
("bioconice"), attached via:

```sql
INSTALL iceberg; LOAD iceberg;
ATTACH 'bioconice' AS bioc (
    TYPE ICEBERG,
    ENDPOINT 'https://icegate-bioconice.seandavi.workers.dev',
    AUTHORIZATION_TYPE 'none'
);

SELECT * FROM bioc.annotation.ncbi__gene LIMIT 10;

-- current rows only:
SELECT * FROM bioc.annotation.ncbi__gene WHERE valid_to IS NULL LIMIT 10;
```

The `valid_from`/`valid_to` columns indicate the table is maintained as an
SCD2-style versioned history (native to Iceberg's snapshot model), which is
potentially attractive: it could replace the manual `_frozen_<tag>` file-copy
mechanism with real point-in-time queries against NCBI's own version history.

## Latency comparison

### First pass (single-shot, fixed order, shared connection)

Initial benchmark ran each query once, in a fixed order (OSN queries first,
then iceberg queries), reusing a single duckdb connection. Neither source
went through `open_ncbi_gene()`/BiocFileCache, so local-cache contamination
was not a factor — but this design could not rule out Cloudflare Worker
cold-start or connection-ordering effects.

| Query | OSN parquet (current) | Iceberg (bioconice) |
|---|---:|---:|
| `LIMIT 10`, no filter (cold) | 0.57 s | 3.93 s |
| filter `taxid=9606` + `LIMIT 10` | 2.15 s | 18.4 s |
| filter `taxid=9606`, `count(*)` | 0.12 s | 3.63 s |
| `Symbol IN (...)`, taxid=9606 | 0.09 s | not tested |
| current-rows-only (`valid_to IS NULL`) + `LIMIT 10` | n/a | 28.9 s |

### Second pass: repeated trials, alternating order, fresh connections

To check whether the gap was an artifact of query order or a one-time
Worker wake-up cost, reran the `count(*)` comparison (taxid=9606,
`valid_to IS NULL` for iceberg) 5 times, **alternating which source ran
first** and opening a **brand-new duckdb connection for every trial** (so
neither source could benefit from the other's warm HTTP/catalog state, and
neither could benefit from having run earlier in the session).

| source | median | min | max |
|---|---:|---:|---:|
| OSN parquet | 0.80 s | 0.74 s | 1.39 s |
| Iceberg | 11.36 s | 5.16 s | 26.72 s |

OSN wins regardless of whether it ran first or second in a given trial, so
the gap is not an ordering artifact.

Separately, ran the same iceberg query 5 times **within a single fresh
connection** to check for a simple cold-start-then-fast pattern:
`4.30s, 2.45s, 11.39s, 13.39s, 13.51s` — no convergence toward a fast steady
state (if anything, later repeats were slower). This rules out a one-time
serverless cold start as the explanation; each query appears to pay a real,
variable per-query cost against the catalog/manifest, not a one-off
wake-up penalty.

**Conclusion: Iceberg is consistently and substantially slower than the OSN
parquet approach — roughly an order of magnitude at the median in the
controlled comparison, with high variance (5x-25x+) — and this is not
explained by connection ordering, warm-cache bias, or Worker cold start.**

### Iceberg table schema observed

```
column_name   column_type
gene_id       VARCHAR
taxon_id      INTEGER
symbol        VARCHAR
description   VARCHAR
gene_type     VARCHAR
chromosome    VARCHAR
map_location  VARCHAR
valid_from    VARCHAR
valid_to      VARCHAR
```

Note the schema is a reduced/curated subset of NCBI's `gene_info.parquet`
columns (no `dbXrefs`, no `type_of_gene` code, etc.) — a scope difference,
not just a performance one.

### Likely cause of latency

The `DESCRIBE` output shows no visible partition metadata on `taxon_id`, so
duckdb's iceberg extension cannot prune manifests by taxon at query time. The
observed pattern (full-table queries and taxon-filtered queries both slow,
`valid_to IS NULL` slowest of all, and no speedup across repeated queries in
the same connection) is consistent with the REST catalog requiring a full
manifest-list round trip **per query** against
`icegate-bioconice.seandavi.workers.dev`, with no predicate pushdown to
file-level statistics for the `valid_to` column and no client-side caching
of resolved manifests across calls. This is a catalog/latency characteristic
of the current bioconice deployment and duckdb's iceberg extension maturity,
not an inherent limitation of Iceberg as a format — and not a cold-start
artifact (see repeated-trial data above).

## Conclusion

Iceberg's snapshot/versioning model is valuable and worth adopting, but at
current latency it cannot be queried live on the interactive path (each
`open_ncbi_gene()`-equivalent call would cost seconds to tens of seconds).
It should sit **behind** the existing organism-level caching layer as a
materialization source, not replace live per-call querying.

## Proposed design: organism-specific caching over Iceberg

Keep `open_ncbi_gene()`, `mapIdsNG()`, and `join_ncbi_gene()` completely
unchanged — they already only ever read local BiocFileCache Parquet paths
and are backend-agnostic by construction.

### 1. `source` argument on the caching functions

```r
cache_by_taxon(taxid, resources = ..., source = c("osn", "iceberg"), ...)
freeze_taxon_cache(taxid, tag, resources = NULL, ...)   # source inferred from
                                                         # cache metadata
```

No new user-facing API surface; existing functions grow a backend switch.

### 2. Iceberg connection helper

```r
.iceberg_con <- function() {
  con <- ncbi_gene_con()
  if (!isTRUE(.rncbigene_env$iceberg_attached)) {
    DBI::dbExecute(con, "INSTALL iceberg; LOAD iceberg;")
    DBI::dbExecute(con, "ATTACH 'bioconice' AS bioc (
        TYPE ICEBERG, ENDPOINT 'https://icegate-bioconice.seandavi.workers.dev',
        AUTHORIZATION_TYPE 'none')")
    .rncbigene_env$iceberg_attached <- TRUE
  }
  con
}
```

### 3. Snapshot-pinned materialization

Capture the current Iceberg `snapshot_id` **before** materializing, so the
cached file is reproducibly tied to a specific point in NCBI's version
history even if the upstream table advances mid-session:

```r
snap <- DBI::dbGetQuery(con,
  "SELECT snapshot_id FROM bioc.annotation.\"ncbi__gene$snapshots\"
   ORDER BY committed_at DESC LIMIT 1")$snapshot_id

DBI::dbExecute(con, sprintf(
  "COPY (SELECT * FROM bioc.annotation.ncbi__gene
     WHERE taxon_id = %s AND valid_to IS NULL)
   TO '%s' (FORMAT parquet, COMPRESSION zstd)", taxid, tmp))
```

Note: the `"ncbi__gene$snapshots"` metadata-table syntax needs to be
confirmed against the duckdb iceberg extension version actually pinned in
`ext_dir` before relying on it — not yet verified live.

### 4. Snapshot provenance registry

A small RDS sidecar under `tools::R_user_dir("RNCBIGene","data")` (not a
BiocFileCache schema change): rows of
`(resource, taxid, source, snapshot_id, cached_at)`.
`taxon_cache_info()` gains `source`/`snapshot_id` columns when present.

### 5. Snapshot-aware `freeze_taxon_cache()`

For iceberg-sourced entries, freezing re-queries **at the pinned
snapshot_id** rather than copying whatever is currently in the live local
cache:

```r
DBI::dbExecute(con, sprintf(
  "COPY (SELECT * FROM bioc.annotation.ncbi__gene
     FOR VERSION AS OF %s
     WHERE taxon_id = %s AND valid_to IS NULL)
   TO '%s' (FORMAT parquet, COMPRESSION zstd)", snapshot_id, taxid, frozen_tmp))
```

This gives exact reproducibility tied to NCBI's own versioned history via
Iceberg, rather than "whatever happened to be in BiocFileCache when
`freeze_taxon_cache()` was called."

Scripts (not committed, scratchpad only):
`bench_iceberg.R` (first pass), `bench_iceberg2.R` (repeated-trial,
alternating-order, fresh-connection pass).

## Open questions / next steps

- Confirm the correct duckdb syntax for reading Iceberg snapshot metadata
  and time-travel (`FOR VERSION AS OF` vs `AT (VERSION => ...)`) against the
  actual extension version.
- Determine whether `bioc.annotation.ncbi__gene` will gain partitioning on
  `taxon_id` upstream (bioconice side) — this is the single biggest lever on
  live-query latency and would change the "cache-only" recommendation above.
- Reconcile schema differences: the iceberg table is a reduced column set
  relative to `gene_info.parquet`; decide whether iceberg becomes a parallel
  resource or eventually the source of truth for `gene_info`.
- Decide default `source` for `cache_by_taxon()` — recommend keeping `"osn"`
  as default until manifest pruning improves, with `"iceberg"` opt-in.
- Implementation not yet started; this document records the plan only.

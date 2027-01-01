#!/bin/sh
# Upload one file to this Bioconductor version's OSN folder via rclone in docker.
# Stops if the folder holds a file named FROZEN, or if that cannot be checked.
#
# Required environment variables:
#   RCLONE_CONFIG_DIR  path to directory containing rclone.conf
#   PARQUET_DIR        path to directory containing the parquet / json files
#   OSN_FOLDER         <Collection>_<major>_<minor>, e.g. BiocNCBIParq_3_25
#                      (set by the GNUmakefile from R/osn_folder.R)
#
# Usage: sh putNCBI.sh <filename>
#   e.g. sh putNCBI.sh gene_info.parquet
#        sh putNCBI.sh provenance.json

: "${RCLONE_CONFIG_DIR:?set RCLONE_CONFIG_DIR to the rclone config directory}"
: "${PARQUET_DIR:?set PARQUET_DIR to the directory containing the files to upload}"
: "${OSN_FOLDER:?set OSN_FOLDER to the versioned OSN folder, e.g. BiocNCBIParq_3_25}"

if ! echo "$OSN_FOLDER" | grep -Eq '^[A-Za-z]+_[0-9]+_[0-9]+$'; then
  echo "OSN_FOLDER '$OSN_FOLDER' is not named <Collection>_<major>_<minor>" >&2
  exit 1
fi

osn() {
  docker run --rm \
    -v "${RCLONE_CONFIG_DIR}:/config/rclone" \
    -v "${PARQUET_DIR}:/data" \
    rclone/rclone:latest "$@"
}

target="osn:/bir190004-bucket01/${OSN_FOLDER}"

if ! listing=$(osn lsf "$target"); then
  echo "could not check whether $OSN_FOLDER is frozen; nothing uploaded" >&2
  exit 1
fi
if echo "$listing" | grep -q '^FROZEN$'; then
  echo "$OSN_FOLDER is frozen; put changes in the next version's folder" >&2
  exit 1
fi

osn copyto "$1" "${target}/$1" -v

#!/bin/bash --login
#SBATCH --job-name=chl-backfill
#SBATCH --account=pawsey1362
#SBATCH --partition=work
#SBATCH --nodes=1 --ntasks=1 --cpus-per-task=24 --mem=96G
#SBATCH --time=08:00:00
#SBATCH --output=%x-%j.out
## refresh the catalog, backfill missing (and changed-source) composites,
## publish sums, mapping, catalog and manifest to the bucket.
##   sbatch backfill-chl.sh      # from the repo root, AFTER the oracle passed
## Resumable: rerun after any interruption and only the remaining
## composites are done.
set -eu
cd "${SLURM_SUBMIT_DIR:-$PWD}"
export SLURM_SUBMIT_DIR="$PWD"
bash build_catalog.sh
source ./config.sh
[ -f "mapping/$SRC/meta.rds" ] || { echo "no mapping: run onboard-chl.sh first" >&2; exit 1; }

## workers: CHL_WORKERS (data-raw/weekly.sh), else sbatch's
## SLURM_CPUS_PER_TASK, else 24; GDAL_CACHEMAX=256 per worker (config.sh)
$RUN Rscript - <<'R'
library(arrow)      # with GDAL's libarrow also loaded, open_dataset (grist's
                    # pulse check) fails in either load order: two Arrow C++
                    # copies, R arrow 25.0.1 and the system libarrow 26
library(grist)
reg <- read_parquet("s2_registry.parquet")
files <- read_parquet("chlfiles.parquet")
src <- stat_source(Sys.getenv("SRC"), files, transform = "log10")
backfill(src, reg, workers = as.integer(Sys.getenv("CHL_WORKERS",
                                        Sys.getenv("SLURM_CPUS_PER_TASK", "24"))))
R

module load rclone/1.68.1
## --copy-links: the $MYSOFTWARE clone links its data files (manifest.json,
## catalogs, registry) to scratch, and rclone skips symlinked files without it
rclone copy --copy-links --checksum sums/ $BUCKET/sums/ || echo "WARNING: sums copy FAILED" >&2
rclone copy --copy-links --checksum mapping/ $BUCKET/mapping/ || echo "WARNING: mapping copy FAILED" >&2
for f in s2_registry.parquet chlfiles.parquet; do
  rclone copyto --copy-links --checksum $f $BUCKET/$f || echo "WARNING: $f copy FAILED" >&2
done
$RUN Rscript -e 'grist::write_manifest(".")' \
  && rclone copyto --copy-links manifest.json $BUCKET/manifest.json \
  || echo "WARNING: manifest FAILED" >&2

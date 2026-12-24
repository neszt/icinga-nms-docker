#!/bin/bash

#
# Apply the local fixes of third party files, called by run.sh at every container start.
# The paths in the patches are relative to the root directory (a/usr/lib/...).
#

PATCH_DIR="${1:-/usr/local/patches}"

run_patch() {
    # No fuzz: a patch made for another version of the file must not be applied by guessing
    patch -d / -p1 --force --fuzz=0 --no-backup-if-mismatch --reject-file=- "$@" 2>&1
}

applied=0
skipped=0
failed=0

echo "Applying patches from ${PATCH_DIR} .."

for patch_file in "$PATCH_DIR"/*.patch; do
    test -f "$patch_file" || continue
    name=$(basename "$patch_file")
    echo " - ${name}: started"

    # The files are already patched if the container is restarted, but not recreated
    if run_patch --reverse --dry-run -i "$patch_file" > /dev/null; then
        echo " - ${name}: finished, already applied"
        skipped=$((skipped + 1))
    # The dry run prevents that only a part of the patch is applied
    elif output=$(run_patch --dry-run -i "$patch_file") && output=$(run_patch -i "$patch_file"); then
        echo " - ${name}: finished, applied"
        applied=$((applied + 1))
    else
        # A failed patch must not stop the monitoring
        echo "$output"
        echo " - ${name}: finished, ERROR: can not be applied, the original files are used"
        failed=$((failed + 1))
    fi
done

echo "Applying patches finished: ${applied} applied, ${skipped} already applied, ${failed} failed"

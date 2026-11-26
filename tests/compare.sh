#!/bin/bash
# Compare two tests/run.sh output directories, masking the values that change
# on every run: one-time endpoint keys, session ids, cookie expiry times,
# IndieAuth state/PKCE values and the times things were stored.
#
#   tests/compare.sh <baseline-out> <new-out> [sed -E expression ...]
#
# Extra sed expressions are applied to both sides, to accept a known change.
# Prints a diff and exits 1 if anything else differs.
A=${1:?usage: tests/compare.sh <baseline-out> <new-out> [sed -E expression ...]}
B=${2:?usage: tests/compare.sh <baseline-out> <new-out> [sed -E expression ...]}
shift 2
[ -d "$A/responses" ] && [ -d "$B/responses" ] || { echo "both arguments must be tests/run.sh output directories" >&2; exit 2; }
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
MASKS=(
  -e 's/(key=)[A-Za-z0-9]{20}/\1KEY/g'
  -e 's#(webmention-endpoint/|page/|onetime/)[A-Za-z0-9]{20}#\1KEY#g'
  -e 's/PHPSESSID=[A-Za-z0-9,-]+/PHPSESSID=ID/g'
  -e 's/(expires=)[^;]+/\1TIME/g'
  -e 's/(state=|code_challenge=|code_verifier=)[A-Za-z0-9_%-]+/\1VALUE/g'
  -e 's/("date": ")[^"]+/\1TIME/g'
  -e 's/("date":")[^"]+/\1TIME/g'
  -e 's/(\\"Date\\": \\"|"Date":")[^"\\]+/\1TIME/g'
  # When a receiver test was started: the time the harness ran
  -e 's/(<time class="dt-published" datetime=")[^"]+(">\s*)$/\1TIME\2/'
  -e 's/^(\s*)[A-Z][a-z]+day [A-Z][a-z]+ [0-9]+, 20[0-9]{2} [0-9]+:[0-9]+[ap]m -0[78]:00/\1TIME/'
)
for side in A B; do
  cp -r "${!side}/responses" "$TMP/$side"
  extra=()
  for e in "$@"; do extra+=(-e "$e"); done
  find "$TMP/$side" -type f -exec sed -i -E "${MASKS[@]}" "${extra[@]}" {} +
done
if diff -r "$TMP/A" "$TMP/B" > "$TMP/diff"; then
  echo "identical: $(find "$TMP/A" -type f | wc -l) files"
else
  sed "s#$TMP/##g" "$TMP/diff"
  echo "--- $(grep -c '^diff \|^Only in' "$TMP/diff") of $(find "$TMP/A" -type f | wc -l) files differ"
  exit 1
fi

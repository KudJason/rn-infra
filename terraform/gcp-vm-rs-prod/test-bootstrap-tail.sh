#!/usr/bin/env bash
# Regression test for the tail<->wrapper same-file cp failure.
# The launcher must hand the wrapper a LOCAL_ARCHIVE path distinct
# from the wrapper canonical /tmp/assets-<sha>.tar.gz, otherwise
# the wrapper `cp` onto itself fails closed (observed in prod
# status: fetch/local-archive-copy-failed). Static checks on the
# shipped tail + a behavioural replica of the wrapper fetch step.
# Run: bash terraform/gcp-vm-rs-prod/test-bootstrap-tail.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TAIL="${HERE}/bootstrap-tail.sh"
pass=0 fail=0
report() { if [ "$2" = "0" ]; then echo "PASS: $1"; pass=$((pass + 1)); else echo "FAIL: $1"; fail=$((fail + 1)); fi; }

[ -r "${TAIL}" ] || { echo "FAIL: missing ${TAIL}"; exit 1; }
bash -n "${TAIL}" && report "syntax-ok" 0 || report "syntax-ok" 1

# 1. No canonical wrapper path assignment in the tail.
if grep -Eq 'ARCHIVE="/tmp/assets-\$\{BOOTSTRAP_ASSET_SHA\}' "${TAIL}"; then
  report "no-canonical-assets-path" 1
else
  report "no-canonical-assets-path" 0
fi

# 2. Launcher archive comes from mktemp.
grep -Eq 'ARCHIVE="\$\(mktemp ' "${TAIL}" \
  && report "mktemp-launcher-archive" 0 || report "mktemp-launcher-archive" 1

# 3. Trap cleanup covers the launcher file.
grep -Eq "trap 'rm -f .*ARCHIVE" "${TAIL}" \
  && report "trap-cleanup" 0 || report "trap-cleanup" 1

# 4. Behavioural replica: wrapper mode A copies LOCAL_ARCHIVE onto
#    its canonical path. Distinct paths must succeed; identical
#    paths must fail (the original incident).
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
printf 'pinned-fixture\n' >"${work}/src.tar.gz"
local_archive="${work}/rn-rs-prod-launcher-assets.AbC123.tar.gz"
canonical="${work}/assets-fixture.tar.gz"
printf 'pinned-fixture\n' >"${local_archive}"
if cp "${local_archive}" "${canonical}" 2>/dev/null \
   && cmp -s "${local_archive}" "${canonical}"; then
  report "behavior-distinct-path-cp-ok" 0
else
  report "behavior-distinct-path-cp-ok" 1
fi
if cp "${local_archive}" "${local_archive}" 2>/dev/null; then
  report "behavior-same-path-cp-fails" 1
else
  report "behavior-same-path-cp-fails" 0
fi

# 5. Delegation still exports the wrapper contract.
for kv in RS_PROD_BOOTSTRAP_BUCKET RS_PROD_ASSET_SHA RS_PROD_ARCHIVE_SHA256 \
          RS_PROD_IMAGE_SHA RS_PROD_IMAGE_DIGEST RS_PROD_IMAGE_ARCHIVE \
          RS_PROD_IMAGE_ARCHIVE_SHA256 RS_PROD_BACKUP_AFTER_HEALTH \
          RS_PROD_LOCAL_ARCHIVE; do
  grep -q "export ${kv}=" "${TAIL}" \
    && report "export-${kv}" 0 || report "export-${kv}" 1
done

# Origin TLS fetch block (pinned tarball -> root-only dir -> wrapper env)
grep -q 'RS_PROD_ORIGIN_TLS_DIR="/etc/rn-rs/origin-tls"' "${TAIL}" \
  && grep -q 'BOOTSTRAP_ORIGIN_TLS_OBJECT' "${TAIL}" \
  && grep -q 'sha256sum "${TLS_TARBALL}"' "${TAIL}" \
  && grep -q 'chmod 0600 /etc/rn-rs/origin-tls/tls.key' "${TAIL}" \
  && report "behavior-origin-tls-fetch-block" 0 || report "behavior-origin-tls-fetch-block" 1
# main.tf substitutes both new placeholders exactly once each in the
# rendered-active chain (object in chain, sha256 in second pass).
MAIN_TF="${HERE}/main.tf"
[ "$(grep -c '__BOOTSTRAP_ORIGIN_TLS_OBJECT__' "${MAIN_TF}")" = "1" ] \
  && [ "$(grep -c '__BOOTSTRAP_ORIGIN_TLS_SHA256__' "${MAIN_TF}")" = "1" ] \
  && report "main-tf-tls-placeholders" 0 || report "main-tf-tls-placeholders" 1

echo "== summary: ${pass} passed, ${fail} failed =="
[ "${fail}" = "0" ]

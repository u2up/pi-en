#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
if [ ! -f "$repo_root/web/node_modules/markdown-it/package.json" ]; then
  echo 'Install the locked Web test dependencies first: npm ci --prefix web --ignore-scripts' >&2
  exit 1
fi
# The browser suite covers the HTML slice; the two prerequisite suites guard
# the snapshot reader and pairing boundary it is built on.
exec node --test \
  "$repo_root/web/test/snapshot.test.mjs" \
  "$repo_root/web/test/pairing.test.mjs" \
  "$repo_root/web/test/browser.test.mjs"

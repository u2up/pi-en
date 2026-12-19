#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
if [ ! -f "$repo_root/web/node_modules/yaml/package.json" ]; then
  echo 'Install the locked Web test dependencies first: npm ci --prefix web --ignore-scripts' >&2
  exit 1
fi
exec node --test "$repo_root/web/test/snapshot.test.mjs"

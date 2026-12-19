#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
# The pairing boundary uses Node built-ins only, so no locked Web dependency
# install is required to run this focused suite.
exec node --test "$repo_root/web/test/pairing.test.mjs"

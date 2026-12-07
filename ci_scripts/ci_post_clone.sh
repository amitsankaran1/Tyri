#!/bin/bash
# Xcode Cloud runs this before its build actions. Failure stops the workflow.
set -euo pipefail
task_ci_root=$(cd "$(dirname "$0")/.." && pwd)
cd "$task_ci_root"
if [[ "${CI_XCODE_CLOUD:-}" == "TRUE" ]]; then
  # Apple reads this folder next to the project when distributing to TestFlight.
  mkdir -p TestFlight
  target_ref="${CI_COMMIT:-HEAD}"
  short_sha=$(git rev-parse --short "$target_ref")
  recent_changes=$(git log -n 3 --no-merges --format='- %s' "$target_ref")
  custom_notes=$(grep -Ev '^[[:space:]]*(#|$)' release/WhatToTest.txt 2>/dev/null || true)
  {
    printf 'Build %s (%s)\n\n' "${CI_BUILD_NUMBER:?}" "$short_sha"
    if [[ -n "$custom_notes" ]]; then
      printf '%s\n\n' "$custom_notes"
    fi
    printf 'Recent changes:\n%s\n' "$recent_changes"
  } > TestFlight/WhatToTest.en-US.txt
fi
printf 'Running Tyri deterministic checks before Xcode Cloud actions.\n'
exec /bin/bash scripts/check.sh

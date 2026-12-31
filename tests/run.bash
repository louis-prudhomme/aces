#!/usr/bin/env bash
# shellcheck disable=SC2312 # failing commands result in failed scenarios

# Run the test scenarios, several at a time.
# Usage: ./tests/run.bash [NAME]...
#   NAME    only run the scenarios whose name contains one of these
# Return codes:
#   0       every check passed
#   1       some checks failed
#   2       no scenario matches

set -uo pipefail

source "$(dirname "${0}")/lib.bash"
source "${TESTS_DIR}/clubs_scenarios.bash"
source "${TESTS_DIR}/diamonds_scenarios.bash"
source "${TESTS_DIR}/spades_scenarios.bash"
source "${TESTS_DIR}/common_scenarios.bash"

declare -a scenarios=()
while read -r scenario; do
    if [[ ${#} -eq 0 ]]; then
        scenarios+=("${scenario}")
    fi
    for name in "${@}"; do
        if [[ ${scenario} == *"${name}"* ]]; then
            scenarios+=("${scenario}")
            break
        fi
    done
done < <(compgen -A function test_)

if [[ ${#scenarios[@]} -eq 0 ]]; then
    echo "No scenario matches" >&2
    exit 2
fi

workspace=$(mktemp -d "${TMPDIR:-/tmp}/aces-tests.XXXXXX") || exit 1
max_jobs=$(getconf _NPROCESSORS_ONLN 2> /dev/null || echo 2)

for scenario in "${scenarios[@]}"; do
    while [[ $(jobs -pr | wc -l) -ge ${max_jobs} ]]; do
        wait -n
    done
    (
        mkdir "${workspace}/${scenario}" && cd "${workspace}/${scenario}" || exit 1
        install_scripts
        "${scenario}"
        echo "finished"
    ) > "${workspace}/${scenario}.log" 2>&1 &
done
wait

declare -i passed=0 failed=0 skipped=0
for scenario in "${scenarios[@]}"; do
    log="${workspace}/${scenario}.log"
    echo "# ${scenario}"
    grep -v '^finished$' "${log}"
    ((passed += $(grep -c '^ok ' "${log}")))
    ((failed += $(grep -c '^FAILED ' "${log}")))
    ((skipped += $(grep -c '^skipped ' "${log}")))
    if [[ $(tail -n 1 "${log}") != "finished" ]]; then
        echo "FAILED  ${scenario} did not finish"
        ((failed += 1))
    fi
done

echo
echo "${passed} passed, ${failed} failed, ${skipped} skipped"
if [[ ${failed} -gt 0 ]]; then
    echo "Files were kept in ${workspace}"
    exit 1
fi
rm -rf "${workspace}"

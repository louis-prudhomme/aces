#!/usr/bin/env bash
# shellcheck disable=SC2034 # variables are used by the scenarios
# shellcheck disable=SC2312 # failing commands result in unexpected values

# Helpers for the test scenarios, see run.bash.
# Scenarios are functions named test_*, each running in its own empty folder.

TESTS_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
readonly TESTS_DIR
declare -r PROJECT_DIR="${TESTS_DIR%/*}"
declare -r SAMPLES_DIR="${TESTS_DIR}/samples"

# Exit code of the last script launched with run
declare -i STATUS=0

################################################################################
# Copy the scripts into the current folder. As they use /dev/tty, which can
# neither be captured nor is always available, redirect what they write to
# tty.log, and what they read from answers.txt.
################################################################################
function install_scripts() {
    export TTY_LOG="${PWD}/tty.log"
    export TTY_ANSWERS="${PWD}/answers.txt"

    local _script
    for _script in "${PROJECT_DIR}"/*.bash; do
        # shellcheck disable=SC2016 # to be expanded by the scripts
        sed -E -e 's#> ?/dev/tty#>> "${TTY_LOG}"#g' -e 's#< ?/dev/tty#< "${TTY_ANSWERS}"#g' "${_script}" > "${_script##*/}"
        chmod +x "${_script##*/}"
    done
}

################################################################################
# Run a script, without any input unless STDIN is set. Its outputs are written to stdout.log, stderr.log
# & tty.log.
# Arguments:
#   script!     *string* name of the script, without its extension
#   args*       *array* arguments of the script
# Uses globals:
#   STDIN?      *path* of the file to use as standard input
# Sets globals:
#   STATUS      exit code of the script
################################################################################
function run() {
    local _script="${1}"
    shift

    : > tty.log
    # limit the CPU time, to interrupt infinite loops
    (ulimit -t 30 && exec "${BASH}" "${_script}.bash" "${@}") > stdout.log 2> stderr.log < "${STDIN:-/dev/null}"
    STATUS=${?}
}

################################################################################
# Compare a value to the expected one.
# Arguments:
#   description!    *string* what is being checked
#   actual!         *string* value obtained
#   expected!       *string* value wanted
################################################################################
function check() {
    if [[ ${2} == "${3}" ]]; then
        echo "ok      ${1}"
    else
        echo "FAILED  ${1}: got '${2}', expected '${3}'"
        tail -n 5 stderr.log tty.log 2> /dev/null | sed 's/^/        | /'
    fi
}

################################################################################
# Report scenarios which cannot be run.
# Arguments:
#   reason!     *string* why the scenario is skipped
################################################################################
function skip() {
    echo "skipped ${1}"
}

################################################################################
# Generate one second of a tone.
# Arguments:
#   output!     *path* of the file
#   options*    *array* of ffmpeg output options
################################################################################
function tone() {
    ffmpeg -v error -nostdin -y -f lavfi -i "sine=duration=1" "${@:2}" "${1}"
}

# Count the files of some folders
function count() {
    find "${@}" -type f | wc -l | tr -d ' '
}

# Count the lines of a file matching a pattern
function matches() {
    grep -c -e "${1}" "${2}"
}

# Echo "codec,sample rate,bit depth" for a file
function stream() {
    ffprobe -v error -select_streams a:0 -of csv=p=0 \
        -show_entries stream=codec_name,sample_rate,bits_per_raw_sample "${1}"
}

# Echo the codec of a file
function codec() {
    stream "${1}" | cut -d ',' -f 1
}

# Echo the channel layout of a file
function layout() {
    ffprobe -v error -select_streams a:0 -of csv=p=0 -show_entries stream=channel_layout "${1}"
}

# Echo a checksum of the decoded audio of a file
function audio() {
    ffmpeg -v error -nostdin -i "${1}" -map 0:a:0 -c:a pcm_s32le -f md5 -
}

# Echo whether two files are identical
function same() {
    if cmp -s "${1}" "${2}"; then echo "same"; else echo "different"; fi
}

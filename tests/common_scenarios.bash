#!/usr/bin/env bash
# shellcheck disable=SC2312 # failing commands result in unexpected values
# shellcheck disable=SC2153,SC2154 # STATUS comes from lib.bash

function test_common_missing_ffmpeg() {
    local _tool
    mkdir in out
    tone in/a.flac
    tone in/b.flac

    for _tool in ffmpeg ffprobe; do
        mkdir "without_${_tool}"
        printf '#!/bin/sh\nexit 127\n' > "without_${_tool}/${_tool}"
        chmod +x "without_${_tool}/${_tool}"
    done

    PATH="${PWD}/without_ffprobe:${PATH}" run clubs -i in -o out --move
    check "without ffprobe" "${STATUS} $(count in) $(count out)" "11 2 0"
    PATH="${PWD}/without_ffmpeg:${PWD}/without_ffprobe:${PATH}" run clubs -i in -o out --move
    check "without both" "${STATUS} $(count in) $(count out)" "11 2 0"
}

function test_common_help() {
    local _script
    for _script in clubs diamonds spades; do
        run "${_script}" --help
        check "${_script}" "${STATUS} $(matches "^Usage" tty.log)" "0 1"
    done
}

function test_common_input() {
    local _script
    mkdir in out
    touch file

    for _script in clubs diamonds; do
        run "${_script}" -i typo -o out
        check "${_script}: input does not exist" "${STATUS} $(find . -name typo)" "2 "
        run "${_script}" -i file -o out
        check "${_script}: input is a file" "${STATUS}" 2
        run "${_script}" -o out
        check "${_script}: no input" "${STATUS} $(matches "^Usage" tty.log)" "1 1"
        run "${_script}" -i in
        check "${_script}: no output" "${STATUS}" 1
        run "${_script}" -i
        check "${_script}: input without a value" "${STATUS}" 1
    done
}

function test_common_dry_run() {
    local _script
    local _before
    mkdir in out
    tone in/a.flac -metadata TITLE=Title
    _before=$(find in out)

    run clubs -i in -o out --move --dry-run
    check "clubs" "${STATUS} $(find in out)" "0 ${_before}"
    run diamonds -i in -o out --move --dry-run
    check "diamonds to ogg" "${STATUS} $(find in out)" "0 ${_before}"
    run diamonds -i in -o out -c flac --move --dry-run
    check "diamonds to flac" "${STATUS} $(find in out)" "0 ${_before}"
    run spades -i in/a.flac -o out -t A -s 0 -e 1 --dry-run
    check "spades" "${STATUS} $(find in out)" "0 ${_before}"

    for _script in clubs diamonds; do
        run "${_script}" -i in -o missing/out --dry-run
        check "${_script}: output is not created" "${STATUS} $(find . -name missing)" "0 "
    done
}

function test_common_discovery_ignores_current_folder() {
    mkdir -p in/folder.mp3 out
    tone in/a.mp3
    tone in/b.mp3
    touch decoy.mp3

    run clubs -i in -o out -f "{track}{extension}" --dry-run
    check "files are found" "$(matches "(2/2)" tty.log)" 1
}

# Run the examples of the README as they are, with a temporary home folder
function test_common_readme_examples() {
    local _command
    local -i _examples=0

    export HOME="${PWD}/home"
    PATH="${BASH%/*}:${PATH}"
    mkdir -p "${HOME}/Musics/To/Transcode" "${HOME}/Musics/To/Organize" \
        "${HOME}/Musics/Transcoded" "${HOME}/Musics/Organized" "${HOME}/Musics/Split"
    tone "${HOME}/Musics/To/Transcode/a.mp3"
    tone "${HOME}/Musics/To/Organize/a.flac"
    tone "${HOME}/Musics/To/Split.mp3" -af "apad=whole_dur=60"
    printf 'title,start,end\n"Hello, World",0:10,\nOutro,0:20,0:30\n' > "${HOME}/Musics/tracks.csv"

    while read -r _command; do
        (eval "${_command}") > stdout.log 2> stderr.log < /dev/null
        check "${_command}" "${?}" 0
        ((_examples += 1))
    done < <(sed -n -E 's#^\$ (\./(clubs|diamonds|spades)\.bash .*)#\1#p' "${PROJECT_DIR}/README.md")
    check "every script has an example" "${_examples}" 4
    check "files are created" "$(count home/Musics/Transcoded home/Musics/Organized home/Musics/Split)" 5
}

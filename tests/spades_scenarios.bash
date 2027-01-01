#!/usr/bin/env bash
# shellcheck disable=SC2312 # failing commands result in unexpected values
# shellcheck disable=SC2153,SC2154 # STATUS comes from lib.bash

function test_spades_does_not_overwrite() {
    mkdir out
    tone in.mp3 -af "apad=whole_dur=4"

    run spades -i in.mp3 -o out -t A -s 0s -e 1s -t A -s 1s -e 2s -t B -s 2s -e 3s
    check "duplicate titles are reported" "${STATUS}" 5
    check "other tracks are written" "$(count out)" 2

    run spades -i in.mp3 -o out -t C -s "00:00" -e "00:01"
    check "clean split" "${STATUS} $(count out)" "0 3"
}

function test_spades_length() {
    local _extension
    mkdir out
    for _extension in mp3 flac; do
        tone "in.${_extension}" -af "apad=whole_dur=10.9"
        run spades -i "in.${_extension}" -o out -t "A${_extension}" -e 5s -t "B${_extension}"
        check "${_extension} is split" "${STATUS} $(count out/?"${_extension}".*)" "0 2"
        check "${_extension} length is exact" "$(matches "Computed '109[0-9][0-9]' for the end" tty.log)" 1
    done
}

function test_spades_options_after_tracks() {
    mkdir out
    tone in.mp3 -af "apad=whole_dur=10"

    run spades -i in.mp3 -o out -t A -s 0 -e 1 --dry-run
    check "dry run as last option" "${STATUS} $(count out)" "0 0"

    run spades -i in.mp3 -t A -s 0 --dry-run -t B -s 5s -e 6s -l 2 -o out
    check "options between tracks" "${STATUS} $(count out)" "0 0"
    check "tracks are still parsed" "$(matches "from 0ms to 5000ms" tty.log) $(matches "from 5000ms to 6000ms" tty.log)" "1 1"

    run spades -i in.mp3 -o out -t A -s 0 --bogus
    check "unknown options are rejected" "${STATUS}" 1
}

function test_spades_times() {
    local _time
    local -A _expected=([9]=9000 [08]=8000 [010]=10000 [08s]=8000 [1500ms]=1500
        ["0:09"]=9000 ["1:08"]=68000 ["00:01:10"]=70000 ["00:00:02:500"]=2500)
    mkdir out
    tone in.mp3

    for _time in "${!_expected[@]}"; do
        run spades -i in.mp3 -o out -t A -s 0 -e "${_time}" -l 2 --dry-run
        check "${_time} is understood" "${STATUS} $(matches "from 0ms to ${_expected[${_time}]}ms" tty.log)" "0 1"
    done
    for _time in abc 2.5 1:xx 1:2a 1:02.5 1: 1:2:3:4:5; do
        run spades -i in.mp3 -o out -t A -s 0 -e "${_time}" --dry-run
        check "${_time} is rejected" "${STATUS} $(matches "Could not parse track end time" stderr.log)" "2 1"
    done
}

function test_spades_input() {
    mkdir -p out dotted.dir
    tone dotted.dir/a.mp3
    echo "not music" > junk.mp3

    run spades -i ./dotted.dir/a.mp3 -o out -t A -s 0 -e 1
    check "dots in the path" "${STATUS} $(ls out)" "0 A.mp3"
    run spades -i missing.mp3 -o out -t B
    check "missing file" "${STATUS}" 4
    run spades -i junk.mp3 -o out -t B
    check "unreadable file" "${STATUS}" 2
    run spades -i dotted.dir/a.mp3 -o out -t
    check "missing title" "${STATUS} $(matches "Missing track title" stderr.log)" "1 1"
    run spades -o out -t B -s 0 -i
    check "missing value" "${STATUS}" 1
}

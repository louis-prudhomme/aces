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

function test_spades_slashes() {
    mkdir out
    tone in.mp3 -af "apad=whole_dur=10"

    run spades -i in.mp3 -o out -t "AC/DC" -s 0 -e 1 -t "/A//B/" -s 1 -e 2 -t "../C" -s 2 -e 3
    check "slashes in titles" "${STATUS} $(count out/AC-DC.mp3 out/-A--B-.mp3 out/..-C.mp3)" "0 3"
    check "nothing is written elsewhere" "$(count . -name "*.mp3")" 4
    split_csv 'D/E,3,4\n'
    check "slashes in a CSV" "${STATUS} $(count out/D-E.mp3)" "0 1"
    run spades -i in.mp3 -o out -t "F/G" -s 0 -e 1 -t "F-G" -s 1 -e 2
    check "same name once replaced" "${STATUS} $(count out/F-G.mp3)" "5 1"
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

# Split in.mp3 following some CSV, which is interpreted by printf
function split_csv() {
    printf '%b' "${1}" > tracks.csv
    STDIN=tracks.csv run spades -i in.mp3 -o out --csv "${@:2}"
}

# shellcheck disable=SC2016 # titles must not be expanded
function test_spades_csv() {
    mkdir out
    tone in.mp3 -af "apad=whole_dur=20"

    split_csv 'title,start,end\nIntro,0:00,\n"Hello, World",0:05,\n  Spaced  , 8s , 0:10 \n"Say ""Hi""",,12\nOutro,0:15'
    check "every track is written" "${STATUS} $(count out)" "0 5"
    check "titles are kept" "$(cd out && printf '%s|' *)" 'Hello, World.mp3|Intro.mp3|Outro.mp3|Say "Hi".mp3|Spaced.mp3|'

    split_csv 'A,0,\nB,5,\nC,,\n' --dry-run -l 2
    check "no time at all in the middle" "${STATUS}" 2
    split_csv 'A,,\nB,5,7\nC,,9\nD,10,\n' --dry-run -l 2
    check "missing times are computed" \
        "$(grep -oE "'[A-D]': from .* to [0-9]{4,5}ms" tty.log | sed -E 's/20[0-9]{3}ms/END/' | tr '\n' '|')" \
        "'A': from 0ms to 5000ms|'B': from 5000ms to 7000ms|'C': from 7000ms to 9000ms|'D': from 10000ms to END|"

    split_csv '\xEF\xBB\xBFTitle,Start,End\r\n"A, B",0,2\r\n,,\r\n\r\nC,2,4\r\n' --dry-run
    check "files from spreadsheets" "${STATUS} $(matches "Created out/A, B.mp3" tty.log) $(matches "Created" tty.log)" "0 1 2"
    split_csv '12" Mix,0,2\n\xC3\x89t\xC3\xA9,2,4\n* $HOME `id`,4,6\n-n,6,7\n' --dry-run
    check "special characters" "${STATUS} $(matches 'Created out/\(12" Mix\|Été\|\* $HOME `id`\|-n\).mp3' tty.log)" "0 4"

    split_csv 'B,2,4\n' -t C -s 4 -e 6 --dry-run
    check "along with other tracks" "${STATUS} $(matches "Created" tty.log)" "0 2"
}

function test_spades_csv_errors() {
    mkdir out
    tone in.mp3 -af "apad=whole_dur=20"

    split_csv 'A,0,1\nHello, World,1,2\n'
    check "too many columns" "${STATUS} $(matches "line 2: 4 columns" stderr.log)" "2 1"
    split_csv 'A,0,1\n\n,1,2\n'
    check "missing title" "${STATUS} $(matches "line 3: the title is missing" stderr.log)" "2 1"
    split_csv 'A,0,1\nB,1:xx,2\n'
    check "invalid start" "${STATUS} $(matches "line 2: could not parse start time '1:xx'" stderr.log)" "2 1"
    split_csv 'A,0,1.5\n'
    check "invalid end" "${STATUS} $(matches "line 1: could not parse end time '1.5'" stderr.log)" "2 1"
    split_csv '"A,0,1\n'
    check "missing quote" "${STATUS} $(matches "line 1: a double quote" stderr.log)" "2 1"
    split_csv ''
    check "empty file" "${STATUS} $(matches "No track specification" stderr.log)" "1 1"
    split_csv 'title,start,end\n'
    check "header only" "${STATUS}" 1
    check "nothing is written" "$(count out)" 0
}

# The CSV must not be used as an answer, nor prevent from answering
function test_spades_csv_prompt() {
    tone in.mp3

    split_csv 'A,0,1\n'
    check "without terminal" "${STATUS} $(find . -name out)" "4 "
    echo "y" > answers.txt
    split_csv 'A,0,1\n'
    check "with a terminal" "${STATUS} $(count out)" "0 1"
}

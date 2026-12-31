#!/usr/bin/env bash
# shellcheck disable=SC2312 # failing commands result in unexpected values
# shellcheck disable=SC2153,SC2154 # STATUS comes from lib.bash

# Tags of a complete file, but for the disc number
declare -r -a TAGS=(-metadata ALBUMARTIST=Band -metadata ALBUM=Live -metadata TITLE=Intro -metadata TRACKNUMBER=1)

function test_clubs_untagged_files_do_not_replace_each_other() {
    mkdir in out
    tone in/1.flac
    tone in/2.flac
    tone in/3.flac

    run clubs -i in -o out --move --dry-run
    check "dry run reports collisions" "${STATUS}" 5
    check "dry run moves nothing" "$(count in) $(count out)" "3 0"

    run clubs -i in -o out --move
    check "move reports collisions" "${STATUS}" 5
    check "no file is lost" "$(count in) $(count out)" "2 1"
}

function test_clubs_multi_disc_album() {
    mkdir -p in/1 in/2 out custom
    tone in/1/01.flac "${TAGS[@]}" -metadata DISCNUMBER=1
    tone in/2/01.flac "${TAGS[@]}" -metadata DISCNUMBER=2

    run clubs -i in -o custom -f "{disc_number}.{extension}"
    check "{disc_number} is supported" "${STATUS} $(count custom)" "0 2"

    run clubs -i in -o out --move
    check "exit code" "${STATUS}" 0
    check "first disc" "$(count "out/Band/Live/1-1 – Intro.flac")" 1
    check "second disc" "$(count "out/Band/Live/2-1 – Intro.flac")" 1
}

function test_clubs_tag_with_equal_sign() {
    mkdir in out
    tone in/a.flac -metadata TITLE="E=MC2"

    run clubs -i in -o out -f "{title}.{extension}"
    check "title is kept" "${STATUS} $(ls out)" "0 EMC2.flac"
}

function test_clubs_unknown_tag_in_format() {
    mkdir -p in/1 in/2 out
    tone in/1/01.flac
    tone in/2/01.flac

    run clubs -i in -o out -f "{titel}.{extension}" --move
    check "exit code" "${STATUS}" 4
    check "nothing is moved" "$(count in) $(count out)" "2 0"
}

function test_clubs_unwritable_output() {
    if [[ ${EUID} -eq 0 ]]; then
        skip "root can write everywhere"
        return
    fi
    mkdir -p in out/Band/Live
    tone in/a.flac "${TAGS[@]}"
    chmod 555 out/Band/Live

    run clubs -i in -o out --move
    check "exit code" "${STATUS}" 5
    check "original is kept" "$(count in)" 1
    chmod 755 out/Band/Live
}

function test_clubs_without_terminal() {
    mkdir in out
    tone in/a.flac

    TTY_LOG="/nonexistent/tty" run clubs -i in -o out --move
    check "success is not reported as an error" "${STATUS} $(matches "^.Error" stderr.log)" "0 0"
    check "file is moved" "$(count in) $(count out)" "0 1"
}

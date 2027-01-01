#!/usr/bin/env bash
# shellcheck disable=SC2312 # failing commands result in unexpected values
# shellcheck disable=SC2153,SC2154 # STATUS comes from lib.bash

declare -r -a AS_24_BITS=(-sample_fmt s32 -bits_per_raw_sample 24)
declare -r -a AS_32_BITS=(-sample_fmt s32 -bits_per_raw_sample 32 -strict experimental)

################################################################################
# Convert a whole folder to flac, then to opus, then to opus while moving files.
# Arguments:
#   name!       *string* of the format
#   input!      *path* of the folder
# Creates:
#   flac, flac.log & opus, for further checks
################################################################################
function convert_folder() {
    local _expected
    _expected=$(count "${2}")
    mkdir flac opus moved

    run diamonds -i "${2}" -o flac -c flac
    check "${1} to flac" "${STATUS} $(count flac)" "0 ${_expected}"
    cp stderr.log flac.log
    run diamonds -i "${2}" -o opus -c ogg
    check "${1} to opus" "${STATUS} $(count opus)" "0 ${_expected}"
    cp -R "${2}" to_move
    run diamonds -i to_move -o moved -c ogg --move
    check "${1} moved" "${STATUS} $(count to_move) $(count moved)" "0 0 ${_expected}"
}

# Echo a number as an hexadecimal string of a given amount of little endian bytes
function little_endian() {
    local -i _i
    for ((_i = 0; _i < ${2}; _i++)); do
        printf '\\x%02x' $(((${1} >> (8 * _i)) & 255))
    done
}

# Echo a number as an hexadecimal string of a given amount of big endian bytes
function big_endian() {
    local -i _i
    for ((_i = ${2} - 1; _i >= 0; _i--)); do
        printf '\\x%02x' $(((${1} >> (8 * _i)) & 255))
    done
}

# Generate silence in DSD, as ffmpeg cannot encode it. 0x69 is its idle pattern.
function dsd_silence() {
    head -c "${1}" /dev/zero | LC_ALL=C tr '\0' '\151'
}

# Generate a stereo DSD64 file, in a .dsf container
function dsf() {
    local -i _size=$((40 * 4096 * 2))
    {
        printf '%b' "DSD $(little_endian 28 8)$(little_endian $((92 + _size)) 8)$(little_endian 0 8)"
        printf '%b' "fmt $(little_endian 52 8)$(little_endian 1 4)$(little_endian 0 4)$(little_endian 2 4)"
        printf '%b' "$(little_endian 2 4)$(little_endian 2822400 4)$(little_endian 1 4)"
        printf '%b' "$(little_endian $((_size * 4)) 8)$(little_endian 4096 4)$(little_endian 0 4)"
        printf '%b' "data$(little_endian $((12 + _size)) 8)"
        dsd_silence "${_size}"
    } > "${1}"
}

# Generate a stereo DSD64 file, in a .dff container
function dff() {
    local -i _size=$((40 * 4096 * 2))
    {
        printf '%b' "FRM8$(big_endian $((118 + _size)) 8)DSD "
        printf '%b' "FVER$(big_endian 4 8)$(big_endian 0x01050000 4)"
        printf '%b' "PROP$(big_endian 74 8)SND FS  $(big_endian 4 8)$(big_endian 2822400 4)"
        printf '%b' "CHNL$(big_endian 10 8)$(big_endian 2 2)SLFTSRGT"
        printf '%b' "CMPR$(big_endian 20 8)DSD \\x0enot compressed\\x00"
        printf '%b' "DSD $(big_endian "${_size}" 8)"
        dsd_silence "${_size}"
    } > "${1}"
}

function test_diamonds_does_not_overwrite() {
    mkdir in out
    tone in/a.flac
    tone in/a.mp3

    run diamonds -i in -o out --move
    check "collision is reported" "${STATUS}" 5
    check "no file is lost" "$(count in) $(count out)" "1 1"
    run diamonds -i in -o out --move
    check "existing files are not replaced" "${STATUS} $(count in)" "5 1"
}

function test_diamonds_failures_and_leftovers() {
    mkdir in out bad
    tone in/a.mp3
    echo "interrupted" > out/a.part.ogg
    echo "not music" > bad/a.mp3

    run diamonds -i bad -o out --move
    check "unreadable file" "${STATUS} $(count bad)" "3 1"
    run diamonds -i in -o out --move
    check "interrupted file is done again" "${STATUS} $(count in) $(ls out)" "0 0 a.ogg"
}

# shellcheck disable=SC2016 # expanded by the fake ffmpeg
function test_diamonds_rejects() {
    mkdir -p in/sub out bin
    tone in/a.flac
    tone in/z.flac
    tone in/sub/crash.mp3
    echo "not music" > in/c.mp3
    echo "not music" > "in/sub/b [1].mp3"
    cp -R in original
    # ffmpeg fails on some files, after having written something
    printf '#!%s\n[[ "${*}" != *crash* ]] || { echo x > "${!#}"; exit 1; }\nexec "%s" "${@}"\n' \
        "${BASH}" "$(command -v ffmpeg)" > bin/ffmpeg
    chmod +x bin/ffmpeg
    local PATH="${PWD}/bin:${PATH}"

    run diamonds -i in -o out --rejects bad --dry-run
    check "dry run" "${STATUS} $(count out) $(find . -name bad)" "6 0 "
    run diamonds -i in -o out
    check "without the option, stops" "$((STATUS == 3 || STATUS == 4)) $(find . -name bad)" "1 "

    rm -rf out && mkdir out
    run diamonds -i in -o out --rejects bad
    check "rejects are reported" "${STATUS} $(matches "3 out of 5 files were rejected" stderr.log)" "6 1"
    check "other files are transcoded" "$(count out) $(codec out/a.ogg) $(codec out/z.ogg)" "2 opus opus"
    check "rejects are copied" "$(count bad) $(same in/sub/crash.mp3 bad/sub/crash.mp3)" "3 same"
    check "originals are left in place" "$(diff -r in original && echo same)" "same"

    rm -rf out && mkdir out
    run diamonds -i in -o out --rejects bad --move
    check "existing rejects are not replaced" "${STATUS} $(count in) $(count bad)" "6 3 3"
    rm -rf bad
    run diamonds -i in -o out --rejects bad/new/ --move
    check "rejects are moved" "${STATUS} $(count in) $(count bad/new)" "6 0 3"
    check "moved rejects are intact" "$(same original/sub/crash.mp3 bad/new/sub/crash.mp3) $(same original/c.mp3 bad/new/c.mp3)" "same same"
}

# A reject must not prevent a valid file of the same name from being transcoded
# shellcheck disable=SC2016 # expanded by the fake find
function test_diamonds_rejects_same_name() {
    mkdir in out bin
    echo "not music" > in/a.flac
    tone in/a.mp3
    # the order of the files is not guaranteed otherwise
    printf '#!/bin/sh\n"%s" "${@}" | sort\n' "$(command -v find)" > bin/find
    chmod +x bin/find
    local PATH="${PWD}/bin:${PATH}"

    run diamonds -i in -o out --rejects bad
    check "valid file is transcoded" "${STATUS} $(codec out/a.ogg) $(ls bad)" "6 opus a.flac"
}

function test_diamonds_rejects_folder() {
    local _folder
    mkdir in out
    tone in/a.mp3
    touch file

    for _folder in in ./in/ in/bad "${PWD}/in/new/bad" out ../"${PWD##*/}"/out file "b?d" ""; do
        run diamonds -i in -o out --rejects "${_folder}"
        check "'${_folder#"${PWD}"}' is refused" "${STATUS} $(count out)" "1 0"
    done
    run diamonds -i in -o out --rejects in_bad
    check "no folder without rejects" "${STATUS} $(count out) $(find . -name in_bad)" "0 1 "
}

function test_diamonds_paths() {
    mkdir "in [2020]" out "R&B" both
    tone "in [2020]/a.mp3"
    tone both/a.mp3

    run diamonds -i "in [2020]" -o out
    check "brackets in the input" "${STATUS} $(ls out)" "0 a.ogg"
    run diamonds -i "in [2020]" -o "R&B"
    check "ampersand in the output" "${STATUS} $(ls "R&B")" "0 a.ogg"
    run diamonds -i both -o both
    check "same input and output" "${STATUS} $(count both)" "0 2"
}

function test_diamonds_options() {
    local _depth
    mkdir in out
    tone in/a.flac

    run diamonds -i in -o out -c banana
    check "unknown container" "${STATUS}" 1
    for _depth in 8 20 64 abc; do
        run diamonds -i in -o out -c flac --max-bit-depth "${_depth}"
        check "max bit depth ${_depth}" "${STATUS} $(matches "FLAC only supports: 16 24 32" stderr.log)" "1 1"
        run diamonds -i in -o out -c flac --rpkg-bit-depth "${_depth}"
        check "repackaging bit depth ${_depth}" "${STATUS} $(matches "FLAC only supports: 16 24 32" stderr.log)" "1 1"
    done
    run diamonds -i in -o out -c flac -bd
    check "bit depth without a value" "${STATUS} $(matches "FLAC only supports: 16 24 32" stderr.log)" "1 1"
    check "nothing is written" "$(count out)" 0

    run diamonds -i in -o out --bitrate 1000 --rpkg-bit-rate 1000 --dry-run
    check "low bitrates" "${STATUS} $(matches "Warn.*inferior to 64" stderr.log)" "0 2"
}

function test_diamonds_lossless_to_flac() {
    mkdir in out out_16 out_24
    tone in/16.flac
    tone in/24.flac "${AS_24_BITS[@]}"
    tone in/32.flac -af "volume=0.3" "${AS_32_BITS[@]}"
    tone in/96k.flac -ar 96000
    tone in/alac.m4a -c:a alac

    run diamonds -i in -o out -c flac
    check "default options" "${STATUS}" 0
    check "16 bits" "$(stream out/16.flac)" "flac,44100,16"
    check "24 bits" "$(stream out/24.flac)" "flac,44100,24"
    check "32 bits" "$(stream out/32.flac)" "flac,44100,32"
    check "96 kHz is reduced" "$(stream out/96k.flac)" "flac,48000,16"
    check "alac" "$(stream out/alac.flac)" "flac,44100,16"
    check "24 bits audio is identical" "$(audio out/24.flac)" "$(audio in/24.flac)"
    check "32 bits audio is identical" "$(audio out/32.flac)" "$(audio in/32.flac)"
    check "alac audio is identical" "$(audio out/alac.flac)" "$(audio in/alac.m4a)"
    check "compliant file is copied" "$(same in/16.flac out/16.flac)" "same"

    run diamonds -i in -o out_24 -c FLAC -bd 24 --max-sample-rate 96000
    check "container in upper case" "${STATUS}" 0
    check "32 bits capped to 24" "$(stream out_24/32.flac)" "flac,44100,24"
    check "96 kHz is kept" "$(stream out_24/96k.flac)" "flac,96000,16"

    run diamonds -i in -o out_16 -c flac -bd 16
    check "24 bits capped to 16" "${STATUS} $(stream out_16/24.flac)" "0 flac,44100,16"
}

function test_diamonds_lossy_to_flac() {
    mkdir in out out_24 out_ogg
    tone in/a.mp3
    tone in/b.opus -c:a libopus
    tone in/c.m4a -c:a aac

    run diamonds -i in -o out -c flac
    check "mp3" "${STATUS} $(stream out/a.flac)" "0 flac,44100,16"
    check "opus" "$(stream out/b.flac)" "flac,48000,16"
    check "aac" "$(stream out/c.flac)" "flac,44100,16"
    run diamonds -i in -o out_24 -c flac --rpkg-bit-depth 24
    check "in 24 bits" "${STATUS} $(stream out_24/a.flac)" "0 flac,44100,24"
    run diamonds -i in -o out_ogg --rpkg-to-lossless
    check "in ogg" "${STATUS} $(codec out_ogg/a.ogg)" "0 flac"
}

function test_diamonds_to_opus() {
    mkdir in out moved
    tone in/a.ogg -c:a libopus
    tone in/b.opus -c:a libopus
    tone in/c.ogg -c:a vorbis -strict experimental -ac 2
    tone in/d.flac

    run diamonds -i in -o out
    check "flac is transcoded" "${STATUS} $(codec out/d.ogg)" "0 opus"
    check "opus in .ogg is copied" "$(same in/a.ogg out/a.ogg)" "same"
    check "opus in .opus is copied" "$(same in/b.opus out/b.ogg)" "same"
    check "vorbis is copied" "$(same in/c.ogg out/c.ogg)" "same"
    run diamonds -i in -o moved --move
    check "files are moved" "${STATUS} $(count in) $(count moved)" "0 0 4"
}

function test_diamonds_warnings() {
    mkdir in out capped quiet moved usual usual_out
    tone in/32.flac "${AS_32_BITS[@]}"
    tone in/96k.flac -ar 96000
    tone usual/16.flac
    tone usual/24.flac "${AS_24_BITS[@]}"

    run diamonds -i in -o out -c flac
    check "32 bits" "${STATUS} $(matches "32 bits file: few players" stderr.log)" "0 1"
    check "sample rate" "$(matches "reduced from 96000 to 48000 Hz" stderr.log)" 1
    run diamonds -i in -o capped -c flac -bd 24 -sr 96000
    check "32 bits capped" "${STATUS} $(matches "reduced to 24 bits" stderr.log)" "0 1"
    check "sample rate kept" "$(matches "sample rate reduced" stderr.log)" 0
    run diamonds -i in -o moved -c flac --move --dry-run
    check "deletion of the original" "${STATUS} $(matches "original will be deleted" stderr.log)" "0 1"
    run diamonds --log-level 0 -i in -o quiet -c flac
    check "quiet mode" "${STATUS} $(wc -c < stderr.log | tr -d ' ')" "0 0"
    run diamonds -i usual -o usual_out -c flac
    check "usual files" "${STATUS} $(wc -c < stderr.log | tr -d ' ')" "0 0"
}

function test_diamonds_dsd() {
    mkdir in
    dsf in/a.dsf
    dff in/b.dff

    convert_folder "DSD" in
    check "dsf" "$(stream flac/a.flac)" "flac,48000,24"
    check "dff" "$(stream flac/b.flac)" "flac,48000,24"
    check "sample rate warnings" "$(matches "reduced from 352800 to 48000" flac.log)" 2
}

function test_diamonds_dts() {
    mkdir in
    tone in/stereo.dts -ac 2 -c:a dca -strict experimental
    tone in/surround.dts -af "aformat=sample_rates=48000,pan=5.1(side)|FL=c0|FR=c0|FC=c0|LFE=c0|SL=c0|SR=c0" \
        -c:a dca -strict experimental -b:a 1411k

    convert_folder "DTS" in
    check "considered lossy" "$(stream flac/surround.flac)" "flac,48000,16"
    check "stereo" "$(layout opus/stereo.ogg)" "stereo"
    check "surround" "$(layout opus/surround.ogg)" "5.1"
}

function test_diamonds_wma() {
    mkdir in
    tone in/1.wma -ac 2 -c:a wmav1
    tone in/2.wma -ac 2 -c:a wmav2

    convert_folder "WMA" in
}

# Formats which ffmpeg cannot encode, see fetch_samples.bash
function test_diamonds_samples() {
    local _sample
    for _sample in master_audio_7.1_24bit.dts luckynight-partial.wma g2_24bit.wma dst-64fs44-2ch.dff; do
        if [[ ! -f ${SAMPLES_DIR}/${_sample} ]]; then
            skip "samples are missing, download them with fetch_samples.bash"
            return
        fi
    done
    cp -R "${SAMPLES_DIR}" in

    convert_folder "samples" in
    check "DTS-HD MA is lossless" "$(stream flac/master_audio_7.1_24bit.flac)" "flac,48000,24"
    check "DTS-HD MA audio is identical" "$(audio flac/master_audio_7.1_24bit.flac)" "$(audio in/master_audio_7.1_24bit.dts)"
    check "WMA Lossless, 16 bits" "$(stream flac/luckynight-partial.flac)" "flac,44100,16"
    check "WMA Lossless, 24 bits" "$(stream flac/g2_24bit.flac)" "flac,44100,24"
    check "WMA Lossless audio is identical" "$(audio flac/g2_24bit.flac)" "$(audio in/g2_24bit.wma)"
    check "DST" "$(stream flac/dst-64fs44-2ch.flac)" "flac,48000,24"
}

#!/usr/bin/env bash

# Download the samples used to test the formats ffmpeg cannot encode. They come
# from the test suite of FFmpeg, and are not redistributed in this repository.
# Without them, the matching scenarios are skipped.

set -uo pipefail

source "$(dirname "${0}")/lib.bash"

declare -r BASE_URL="https://fate-suite.ffmpeg.org"
declare -r -a SAMPLES=(
    "dst/dst-64fs44-2ch.dff"
    "dts/dts_es.dts"
    "dts/dtsx_7.1.4_24bit.dts"
    "dts/master_audio_7.1_24bit.dts"
    "lossless-audio/g2_24bit.wma"
    "lossless-audio/luckynight-partial.wma"
    "wmapro/8ch_nolfe.wma"
    "wmapro/latin_192_mulitchannel_cut.wma"
    "wmavoice/streaming_CBR-11K.wma"
)

mkdir -p "${SAMPLES_DIR}" || exit 1
for sample in "${SAMPLES[@]}"; do
    destination="${SAMPLES_DIR}/${sample##*/}"
    if [[ -f ${destination} ]]; then
        continue
    fi
    echo "Downloading ${sample}"
    if ! curl -sSf --retry 5 --retry-all-errors -o "${destination}.part" "${BASE_URL}/${sample}"; then
        rm -f "${destination}.part"
        exit 1
    fi
    mv "${destination}.part" "${destination}"
done

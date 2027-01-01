#!/usr/bin/env bash

# This script helps transcode music files to either FLAC or Vorbis .
# Return codes:
# 0     Execution terminated faithfully
# 1     User-related issue (wrong parameters...)
# 2     External issue (directory permission...)
# 3     Source stream issue
# 4     Ffmpeg-related problem
# 5     Some files were skipped (destination already exists, failed copy...)
# 6     Some files were rejected (see --rejects)
# 130   Interrupted with Ctrl+C

# Safeguards
#   -e not specified to allow proper error management
set -uo pipefail
IFS=$'\n\t'

SCRIPT_REAL_PATH=$(dirname "${0}")
readonly SCRIPT_REAL_PATH
source "${SCRIPT_REAL_PATH}/utils.bash"

declare -r PROBABLY_MISTAKE="; while this might be intended, be advised this is likely a mistake"

declare -r DEFAULT_MAX_SAMPLE_RATE=48000
declare -r DEFAULT_BIT_RATE=128000
declare -r DEFAULT_MAX_BIT_DEPTH=32
declare -r DEFAULT_REPACKAGING_BIT_DEPTH=16
declare -r DEFAULT_REPACKAGING_BIT_RATE=128000
declare -r DEFAULT_TARGET_CONTAINER="ogg"
declare -r -i DEFAULT_SHOULD_AVOID_LOSS=0

declare -r -i MAX_BIT_RATE=512000
declare -r BIT_RATE_MULTIPLIER_PER_CHANNELS="2" # can be a float
declare -r -a ACCEPTED_TARGET_CONTAINERS=("flac" "ogg")
declare -r -a ACCEPTED_BIT_DEPTHS=("16" "24" "32") # see footnote #4
# as named by ffprobe
declare -r -a LOSSY_CODECS=("mp3" "mp2" "aac" "vorbis" "opus" "ac3" "dts" "wmav1" "wmav2" "wmapro" "wmavoice" "libvorbis")
declare -r -a LOSSLESS_CODECS=("flac" "alac" "dsd_lsbf" "dsd_lsbf_planar" "dsd_msbf" "dsd_msbf_planar" "dst" "wmalossless" "truehd" "als")

declare -r -A CODEC_NAME_TO_FFMPEG_CODEC_ID=([opus]=libopus [flac]=flac)
declare -r OPUS_CHANNEL_LAYOUTS="mono|stereo|3.0|quad|5.0|5.1|6.1|7.1"

HELP_TEXT="Usage ${0} --input <DIRECTORY> --output <DIRECTORY> [OPTIONS]...
Parameters:
    -i    --input <DIRECTORY>       Input folder containing the music files.
    -o    --output <DIRECTORY>      Output folder into which music files will be transcoded.
    -c    --container <CONTAINER>   Container to package music files into (must be \"FLAC\" or \"OGG\").
                                    This also determines the codec:
                                        FLAC => flac
                                        OGG  => opus (or flac for lossy sources, with -rls)
                                    Files which already comply are copied as is.
                                    (default: ${DEFAULT_TARGET_CONTAINER}).
    -rj   --rejects <DIRECTORY>     Folder into which files which cannot be handled are set aside, instead
                                    of stopping at the first one. They are copied, or moved with --move.
    -bd   --max-bit-depth <DEPTH>   Max bit depth. When transcoding to flac from a lossless codec,
                                    the bit depth will be capped to this value.
                                    Must be one of $(printf "%s " "${ACCEPTED_BIT_DEPTHS[@]}")(default: ${DEFAULT_MAX_BIT_DEPTH}).
                                    Has no effect with the OGG container mode.
    -sr   --max-sample-rate <RATE>  Max sample rate, in Hz. When transcoding to flac,
                                    the sample rate will be capped to this value
                                    (default: ${DEFAULT_MAX_SAMPLE_RATE}).
                                    Has no effect when transcoding to opus.
    -br   --bitrate <RATE>          Desired bitrate, in Hz, when transcoding to opus (default: ${DEFAULT_BIT_RATE}).
                                    Has no effect with the FLAC container mode.
    -rly --rpkg-to-lossy            Flag which sets the mode for the repackaging; ie, whether to encode lossy-encoded
                                    files to another lossy codec or not, thereby risking audio loss (default: YES).
    -rls --rpkg-to-lossless         Flag which sets the mode for the repackaging; ie, whether to encode lossy-encoded
                                    files to a lossless codec or not, to avoid audio loss (default: NO).
    -rbd  --rpkg-bit-depth <DEPTH>  Repackaging bit depth to use when transcoding to flac from a lossy codec.
                                    Must be one of $(printf "%s " "${ACCEPTED_BIT_DEPTHS[@]}")(default: ${DEFAULT_REPACKAGING_BIT_DEPTH}).
                                    Has no effect when transcoding to opus.
    -rbr  --rpkg-bit-rate <RATE>    Repackaging bit rate to use when transcoding to opus/OGG from a lossy codec.
                                    (default: ${DEFAULT_REPACKAGING_BIT_RATE}).
                                    Has no effect with the FLAC container mode."
readonly HELP_TEXT

# Globals
## Once set, they should be read-only
declare source
declare target
declare rejects
declare target_container
declare -i target_max_bit_depth
declare -i target_max_sample_rate
declare -i target_bit_rate
declare -i should_avoid_loss
declare -i target_repackaging_bit_depth
declare -i target_repackaging_bit_rate

################################################################################
# Check that a bit depth is supported by the FLAC encoder (see footnote #4).
# Arguments:
#   option!     *string* name of the option, for the error message
#   bit_depth!  *integer* to check
# Returns:
#   0           bit depth is supported
#   1           bit depth is not supported
################################################################################
function check_bit_depth() {
    local _option="${1}"
    local _bit_depth="${2}"

    if ! is_one_of "${_bit_depth}" "${ACCEPTED_BIT_DEPTHS[@]}"; then
        err "Unsupported bit depth '${_bit_depth}' for ${_option}, FLAC only supports: $(printf "%s " "${ACCEPTED_BIT_DEPTHS[@]}")"
        return 1
    fi
}

################################################################################
# Parse arguments from the command line and set global parameters.
# Arguments:
#   arguments!*             *array* of arguments from the command line
# Sets globals:
#   source!                         *path* to source directory
#   target!                         *path* to target directory
#   rejects?                        *path* to the directory for files which cannot be handled
#   target_container!               *container* to package source files to (FLAC or OGG)
#   target_max_bit_depth?           *integer* representing the wanted max bit depth
#   target_max_sample_rate?         *integer* representing the wanted sample rate
#   target_bit_rate?                *integer* representing the wanted bit rate
#   target_repackaging_bit_rate?    *integer* representing the wanted bit rate for repackaging
#   target_repackaging_bit_depth?   *integer* representing the wanted bit depth for repackaging
#   should_move_files?              *flag* indicating to move / delete files
#   is_dry_run?                     *flag* whether should not do any real file mingling
#   log_level?                      *integer* representing the logging level
# Returns:
#   0                       arguments parsed faithfully
#   1                       Unknown option
#   2                       Bad option
#   10                      Help displayed
################################################################################
function parse_arguments() {
    debug "Parsing arguments"
    while :; do
        case "${1:---}" in
            -i | --input)
                # not readonly because of subsequent formatting
                source="${2}"
                shift 2
                ;;
            -o | --output)
                target="${2}"
                shift 2
                ;;
            -rj | --rejects)
                if [[ -z ${2:-} ]]; then
                    err "The rejects parameter requires a folder"
                    return 2
                fi
                rejects="${2}"
                shift 2
                ;;
            -c | --container)
                if is_one_of "${2,,}" "${ACCEPTED_TARGET_CONTAINERS[@]}"; then
                    target_container="${2,,}"
                    readonly target_container
                    shift 2
                else
                    err "Unknown container: ${2}"
                    return 2
                fi
                ;;
            -bd | --max-bit-depth)
                check_bit_depth "${1}" "${2:-}" || return 2
                target_max_bit_depth="${2}"
                readonly target_max_bit_depth
                shift 2
                ;;
            -rly | --rpkg-to-lossy)
                should_avoid_loss=0
                shift 1
                ;;
            -rls | --rpkg-to-lossless)
                should_avoid_loss=1
                shift 1
                ;;
            -rbd | --rpkg-bit-depth)
                check_bit_depth "${1}" "${2:-}" || return 2
                target_repackaging_bit_depth="${2}"
                readonly target_repackaging_bit_depth
                shift 2
                ;;
            -sr | --max-sample-rate | --sample-rate)
                if [[ ! "${2}" =~ ^[0-9]+$ ]]; then
                    err "The sample rate parameter only accepts integer values (in Hz)"
                    return 2
                fi

                if [[ ${2} -lt 44100 ]]; then
                    warn "Sample rate parameter inferior to 44.1 kHz can lead to information loss ${PROBABLY_MISTAKE}"
                elif [[ ${2} -gt 48000 ]]; then
                    warn "Sample rate parameter superior to 48 kHz will not be read be many services (ex: Sonos) ${PROBABLY_MISTAKE}"
                fi

                target_max_sample_rate="${2}"
                readonly target_max_sample_rate
                shift 2
                ;;
            -br | --bitrate)
                if [[ ! "${2}" =~ ^[0-9]+$ ]]; then
                    err "The bitrate parameter only accepts integer values"
                    return 2
                fi

                if [[ ${2} -lt 64000 ]]; then
                    warn "Bit rates inferior to 64 kb/s can lead to audio distortion ${PROBABLY_MISTAKE}"
                elif [[ ${2} -gt 510000 ]]; then
                    warn "Bit rates superior to 510 kb/s are undefined behavior for Opus ${PROBABLY_MISTAKE}"
                fi

                target_bit_rate="${2}"
                readonly target_bit_rate
                shift 2
                ;;
            -rbr | --rpkg-bit-rate | --rpkg-bitrate)
                if [[ ! "${2}" =~ ^[0-9]+$ ]]; then
                    err "The repackaging bitrate parameter only accepts integer values"
                    return 2
                fi

                if [[ ${2} -lt 64000 ]]; then
                    warn "Bit rates inferior to 64 kb/s can lead to audio distortion ${PROBABLY_MISTAKE}"
                elif [[ ${2} -gt 510000 ]]; then
                    warn "Bit rates superior to 510 kb/s are undefined behavior for Opus ${PROBABLY_MISTAKE}"
                fi

                target_repackaging_bit_rate="${2}"
                readonly target_repackaging_bit_rate
                shift 2
                ;;
            --) # End of all options
                break
                ;;
            -*) # Unknown
                parse_common_arguments "${@}"
                case "${?}" in
                    0)
                        debug "Parsed common argument ${1}"; shift "${SHIFT}"
                        ;;
                    2) break ;;
                    10) return 10 ;;
                    *) return 1 ;;
                esac
                ;;
            *) # No more options
                break
                ;;
        esac
    done
    debug "Parsed arguments"
}

################################################################################
# Check the folder for rejects, which is only created when needed.
# Uses globals:
#   source!     *path* to source directory
#   target!     *path* to target directory
#   rejects!    *path* to check
# Returns:
#   0           folder can be used
#   1           folder is invalid
################################################################################
function check_rejects_argument() {
    rejects=$(remove_trailing_slash "${rejects}")
    if [[ ${rejects} =~ [${FOLDER_FORBIDDEN_CHARS}] ]]; then
        err "Rejects path contains forbidden characters"
        return 1
    fi
    if [[ -e ${rejects} && (! -d ${rejects} || ! -w ${rejects}) ]]; then
        err "Rejects path must be a folder with WRITE permissions (${rejects})"
        return 1
    fi

    local _resolved_source _resolved_target _resolved_rejects
    _resolved_source=$(resolve_path "${source}")
    _resolved_target=$(resolve_path "${target}")
    _resolved_rejects=$(resolve_path "${rejects}")
    # rejects would be handled again by the next run
    if [[ "${_resolved_rejects}/" == "${_resolved_source%/}/"* ]]; then
        err "Rejects folder cannot be inside the input folder (${rejects})"
        return 1
    fi
    # rejects would pass for transcoded files
    if [[ ${_resolved_rejects} == "${_resolved_target}" ]]; then
        err "Rejects folder cannot be the output folder (${rejects})"
        return 1
    fi
}

################################################################################
# Performs operations on global arguments:
#   - checks if correctly set for mandatory arguments
#   - sets defaults for optional arguments
# Sets globals:
#   target_max_bit_depth?   *integer* representing the wanted max bit depth
#   target_max_sample_rate? *integer* representing the wanted sample rate
#   target_bit_rate?        *integer* representing the wanted quality
#   target_rpkg_bit_depth?  *integer* representing the wanted quality
#   should_avoid_loss?      *flag* whether to avoid repackaging to lossy
#   is_dry_run?             *flag* whether to ignore all execution
#   should_move_files?      *flag* indicating to move / delete files
#   log_level?              *integer* representing the logging level
# Returns
#   0                   situation nominal
#   1                   user-related issue (wrong parameter, refusal...)
#   2                   missing parameter
#   3                   external issue (permissions, path exists as file...)
################################################################################
function check_arguments_validity() {
    # Mandatory arguments check
    if [[ -z ${target_container+x} ]]; then
        target_container="${DEFAULT_TARGET_CONTAINER}"
        readonly target_container
    fi

    check_input_argument "${source:-}"
    case "${?}" in
        0) ;;
        *) return ${?} ;;
    esac
    readonly source

    check_output_argument "${target:-}"
    case "${?}" in
        0) ;;
        *) return ${?} ;;
    esac
    readonly target

    if [[ -n ${rejects+x} ]]; then
        check_rejects_argument || return 1
        readonly rejects
    fi

    if [[ -z ${should_avoid_loss+x} ]]; then
        should_avoid_loss="${DEFAULT_SHOULD_AVOID_LOSS}"
    fi
    debug "Should avoid losses: ${should_avoid_loss}"
    readonly should_avoid_loss

    # Incompatibilities
    if [[ -n ${target_max_bit_depth+x} && "${target_container}" == "ogg" ]]; then
        warn "The max bit depth parameter is not supported with ${target_container}"
    fi
    if [[ -n ${target_max_sample_rate+x} && "${target_container}" == "ogg" && ${should_avoid_loss} -eq 0 ]]; then
        warn "The max sample rate parameter is not supported with opus"
    fi
    if [[ -n ${target_bit_rate+x} && "${target_container}" == "flac" ]]; then
        warn "The bitrate parameter is not supported with ${target_container}"
    fi
    if [[ -n ${target_repackaging_bit_depth+x} && "${target_container}" == "ogg" && ${should_avoid_loss} -eq 0 ]]; then
        warn "The repackaging bit depth parameter is not supported with opus"
    fi

    # Optional parameters
    if [[ -z ${target_max_bit_depth+x} ]]; then
        target_max_bit_depth="${DEFAULT_MAX_BIT_DEPTH}"
        readonly target_max_bit_depth
    fi
    if [[ -z ${target_max_sample_rate+x} ]]; then
        target_max_sample_rate="${DEFAULT_MAX_SAMPLE_RATE}"
        readonly target_max_sample_rate
    fi
    debug "Target max bit depth: ${target_max_bit_depth}"
    debug "Target max sample rate: ${target_max_sample_rate}"

    if [[ -z ${target_bit_rate+x} ]]; then
        target_bit_rate="${DEFAULT_BIT_RATE}"
        readonly target_bit_rate
    fi

    if [[ -z ${target_repackaging_bit_depth+x} ]]; then
        target_repackaging_bit_depth="${DEFAULT_REPACKAGING_BIT_DEPTH}"
        readonly target_repackaging_bit_depth
    fi
    if [[ -z ${target_repackaging_bit_rate+x} ]]; then
        debug "zobk"
        target_repackaging_bit_rate="${DEFAULT_REPACKAGING_BIT_RATE}"
        readonly target_repackaging_bit_rate
    fi
    debug "Target bitrate: ${target_bit_rate}"
    debug "Target repackaging bit depth: ${target_repackaging_bit_depth}"
    debug "Target repackaging bit rate: ${target_repackaging_bit_rate}"
}

################################################################################
# Compute the final decoder to use. Essentially, whether to use flac to
# avoid lossy encoding of files already lossy encoded.
# Arguments:
#   source_codec_type!      *string* lossy/lossless
#   target_container!       *string* ogg/flac
#   should_avoid_loss!      *bool* avoid re-encode lossy to lossy
# Returns:
#   echoes      the final sample rate
################################################################################
function get_target_encoder() {
    local _source_codec_type="${1}"
    local _target_container="${2}"
    local _should_avoid_loss="${3}"

    if [[ ${_source_codec_type} == "lossy" && ${_target_container} == "ogg" ]]; then
        if [[ ${_should_avoid_loss} -eq 1 ]]; then
            echo "flac"
        else
            echo "opus"
        fi
    elif [[ ${_source_codec_type} == "lossless" && ${_target_container} == "ogg" ]]; then
        echo "opus"
    elif [[ ${_source_codec_type} == "lossy" && ${_target_container} == "flac" ]]; then
        echo "flac"
    elif [[ ${_source_codec_type} == "lossless" && ${_target_container} == "flac" ]]; then
        echo "flac"
    fi
}

################################################################################
# Compute the final sample rate. If target sample rate is superior to source,
# source sample rate is taken. Otherwise, target rate will be used.
# If source sample rate is unknown, target sample rate is used.
# Arguments:
#   source!     *integer* sample rate of the source file in Hz
#   target!     *integer* sample rate of the target file in Hz
# Returns:
#   echoes      the final sample rate
################################################################################
function get_sample_rate() {
    local _source="${1}"
    local _target="${2}"

    if [[ ! ${_source} =~ ^[0-9]+$ ]]; then
        echo "${_target}"
    else
        if [[ ${_source} -gt ${_target} ]]; then
            echo "${_target}"
        else
            echo "${_source}"
        fi
    fi
}

################################################################################
# Compute the bit depth of a lossless file. ffprobe does not always know it, in
# which case it is deduced from the sample format.
# Arguments:
#   raw_bit_depth!  *integer* bit depth according to ffprobe, or "N/A"
#   sample_fmt!     *string* sample format of the source file
# Returns:
#   echoes      the bit depth
################################################################################
function get_source_bit_depth() {
    local _raw_bit_depth="${1}"
    local _sample_fmt="${2}"

    if [[ ${_raw_bit_depth} =~ ^[0-9]+$ ]]; then
        echo "${_raw_bit_depth}"
        return 0
    fi

    case "${_sample_fmt}" in
        u8*) echo "8" ;;
        s16*) echo "16" ;;
        *) echo "24" ;; # DSD is decoded to floats, 24 bits exceed its precision
    esac
}

################################################################################
# Compute the final bit depth from the bit depth of a file and the one we desire.
# Arguments:
#   source!     *integer* bit depth of the source file
#   target!     *integer* bit depth of the target file
# Returns:
#   echoes      the final bit depth
################################################################################
function get_bit_depth() {
    local _source="${1}"
    local _target="${2}"

    if [[ ${_source} -gt ${_target} ]]; then
        echo "${_target}"
    else
        echo "${_source}"
    fi
}

################################################################################
# Compute the final bit rate from the original encoding & channels
# Arguments:
#   source_encoding_type!   *string* lossy / lossless
#   source_channels!        *integer* number of channels
# Returns:
#   echoes      the final bit rate
################################################################################
function get_bit_rate() {
    local _source_encoding_type="${1}"
    local _source_channels="${2}"
    local _tentative_bit_rate

    if [[ ${_source_encoding_type} == "lossy" ]]; then
        _tentative_bit_rate=${target_repackaging_bit_rate}
    else
        _tentative_bit_rate=${target_bit_rate}
    fi

    if [[ ${_source_channels} -gt 1 ]]; then
        _tentative_bit_rate=$(echo "${_tentative_bit_rate}*${BIT_RATE_MULTIPLIER_PER_CHANNELS}" | bc -l)
        _tentative_bit_rate=$(printf "%.0f" "${_tentative_bit_rate}")
        if [[ ${_tentative_bit_rate} -gt ${MAX_BIT_RATE} ]]; then
            log "Tried to adjust the bitrate for ${_source_channels} channels: ${_tentative_bit_rate} ;" \
                "since this is more than the authorized bitrate, setting it to the maximum: ${MAX_BIT_RATE}."
            echo "${MAX_BIT_RATE}"
        else
            echo "${_tentative_bit_rate}"
        fi
    else
        echo "${_tentative_bit_rate}"
    fi
}

################################################################################
# Compute the final sample format from the bit depth we desire. The FLAC encoder
# only supports s16 and s32, the latter being used for anything above 16 bits.
# See:
#   `ffmpeg -h encoder=flac` for available formats
# Arguments:
#   final_bit_depth!        *int* final bit depth of the target file
# Returns:
#   echoes      the final sample format
################################################################################
function get_sample_fmt() {
    local _final_bit_depth="${1}"

    if [[ ${_final_bit_depth} -gt 16 ]]; then
        echo "s32"
    else
        echo "s16"
    fi
}

################################################################################
# Compute the path of a transcoded file, relatively to the source & target.
# Arguments:
#   input!      *path* of the source file
# Returns:
#   echoes      path of the transcoded file
################################################################################
function get_destination() {
    local _destination="${1#"${source}"}"
    _destination="${target}/${_destination#/}"
    echo "${_destination%.*}.${target_container}"
}

################################################################################
# Transcode a music file to the prescribed codec, or copy it if it complies.
# Arguments:
#   input!      *path* of the file to handle
# Uses globals: see main
# Returns:
#   0                   file was handled
#   2                   cannot write to destination
#   3                   cannot parse source stream data
#   4                   ffmpeg-related error
#   5                   file was skipped, as the destination already exists
################################################################################
function handle_music_file() {
    local input="${1}"
    local destination destination_folder partial_destination
    local source_container source_codec source_codec_type source_profile
    local source_sample_rate source_sample_fmt source_bit_depth source_channels
    local target_codec formatted_target_codec formatted_cmd_parameters
    local final_bit_depth final_bit_rate sample_rate sample_fmt

    # Compute destination folder
    destination=$(get_destination "${input}")

    # Transcode to a temporary file, so that an interrupted run never leaves
    # a truncated file which would pass for a finished one
    partial_destination="${destination%.*}.part.${target_container}"

    # a.flac and a.mp3 would both be transcoded to the same file
    if ! claim_destination "${destination}"; then
        err "Skipped ${input}: ${destination} already exists"
        return 5
    fi

    destination_folder="$(dirname "${destination}")"
    check_path_exists_and_is_directory "${destination_folder}"
    case "${?}" in
        0) ;;
        3)
            err "Path exists but is a file rather than directory"; return 2
            ;;
        4)
            err "Destination path contains forbidden characters"; return 2
            ;;
        *)
            err "Unrecognized error"; return 2
            ;;
    esac

    # Analyze existing music file
    debug "Probing ${input}"

    ffprobe_music_file "${input}"                          # into RAW_MUSIC_FILE_STREAM
    music_data_to_dictionary "${RAW_MUSIC_FILE_STREAM[@]}" # into DICTIONARY
    case "${?}" in
        0) ;;
        *) return 3 ;;
    esac
    # var DICTIONARY is referenced as input_stream_data
    local -n "input_stream_data=DICTIONARY"

    # Base info
    source_container="${input##*.}"
    if [[ ${source_container} == "opus" ]]; then
        source_container="ogg" # .opus files are OGG containers
    fi
    source_codec=$(extract_music_file_data "codec_name")
    case "${?}" in
        0) debug "Source codec is ${source_codec}" ;;
        *)
            err "Cannot parse codec of ${input}"; return 3
            ;;
    esac

    source_profile=$(extract_music_file_data "profile")
    if is_one_of "${source_codec}" "${LOSSLESS_CODECS[@]}"; then
        source_codec_type="lossless"
    elif [[ ${source_codec} == "dts" && ${source_profile} == "DTS-HD MA"* ]]; then
        source_codec_type="lossless" # unlike every other DTS profile
    elif is_one_of "${source_codec}" "${LOSSY_CODECS[@]}"; then
        source_codec_type="lossy"
    else
        err "Codec ${source_codec} could not be profiled."
        return 3
    fi
    debug "${source_codec} is ${source_codec_type}"

    # Sample Rate
    source_sample_rate=$(extract_music_file_data "sample_rate")
    case "${?}" in
        0) debug "Source sample rate is ${source_sample_rate} Hz" ;;
        *)
            err "Cannot parse sample rate of ${input}"; return 3
            ;;
    esac

    # For lossless codecs, sample format
    if [[ ${source_codec_type} == "lossless" ]]; then
        source_sample_fmt=$(extract_music_file_data "sample_fmt")
        case "${?}" in
            0) debug "Source sample format is ${source_sample_fmt}" ;;
            *)
                err "Cannot parse sample format of ${input}"; return 3
                ;;
        esac
        source_bit_depth=$(extract_music_file_data "bits_per_raw_sample")
        case "${?}" in
            0) ;;
            *)
                err "Cannot parse bit depth of ${input}"; return 3
                ;;
        esac
        source_bit_depth=$(get_source_bit_depth "${source_bit_depth}" "${source_sample_fmt}")
        debug "Source bit depth is ${source_bit_depth}"
    fi

    target_codec=$(get_target_encoder "${source_codec_type}" "${target_container}" "${should_avoid_loss}")

    # Build FFMPEG command
    local -a ffmpeg_cmd_flags=()
    ffmpeg_cmd_flags+=(-v fatal)      # only prompt unrecoverable errors
    ffmpeg_cmd_flags+=(-y)            # overwrite leftover partial files
    ffmpeg_cmd_flags+=(-i "${input}") # input file
    ffmpeg_cmd_flags+=(-vn)           # strip non-audio streams (see footnote #1)
    formatted_target_codec=${CODEC_NAME_TO_FFMPEG_CODEC_ID[${target_codec}]}
    ffmpeg_cmd_flags+=(-c:a "${formatted_target_codec}")

    if [[ ${target_codec} == "flac" ]]; then
        if [[ ${source_codec_type} == "lossy" ]]; then
            final_bit_depth="${target_repackaging_bit_depth}"
        else
            final_bit_depth=$(get_bit_depth "${source_bit_depth}" "${target_max_bit_depth}")
            if [[ ${final_bit_depth} -gt 24 ]]; then
                warn "${input} is a ${source_bit_depth} bits file: few players can read such FLAC files, see --max-bit-depth"
            elif [[ ${source_bit_depth} -gt 24 ]]; then
                warn "${input} is a ${source_bit_depth} bits file: reduced to ${final_bit_depth} bits"
            fi
        fi
        # sample rate
        sample_rate=$(get_sample_rate "${source_sample_rate}" "${target_max_sample_rate}")
        ffmpeg_cmd_flags+=(-ar "${sample_rate}")
        if [[ ${source_sample_rate} -gt ${sample_rate} ]]; then
            warn "${input}: sample rate reduced from ${source_sample_rate} to ${sample_rate} Hz, see --max-sample-rate"
            if [[ ${should_move_files:?} -eq 1 ]]; then
                warn "${input}: the original will be deleted, because of --move"
            fi
        fi
        # sample fmt
        sample_fmt=$(get_sample_fmt "${final_bit_depth}")
        ffmpeg_cmd_flags+=(-sample_fmt "${sample_fmt}")

        # see footnote #4
        if [[ ${final_bit_depth} -gt 16 ]]; then
            ffmpeg_cmd_flags+=(-bits_per_raw_sample "${final_bit_depth}")
        fi
        if [[ ${final_bit_depth} -gt 24 ]]; then
            ffmpeg_cmd_flags+=(-strict experimental)
        fi
    elif [[ ${target_codec} == "opus" ]]; then
        source_channels=$(extract_music_file_data "channels")
        final_bit_rate=$(get_bit_rate "${source_codec_type}" "${source_channels}")
        ffmpeg_cmd_flags+=(-b:a "${final_bit_rate}")
        ffmpeg_cmd_flags+=(-vbr on)
        ffmpeg_cmd_flags+=(-compression_level 10)
        ffmpeg_cmd_flags+=(-application audio)
        # libopus refuses other layouts, such as 5.1(side): use the closest one
        ffmpeg_cmd_flags+=(-af "aformat=channel_layouts=${OPUS_CHANNEL_LAYOUTS}")
    fi

    ffmpeg_cmd_flags+=("${partial_destination}")

    log "Handling ${input}... "
    local is_treated_directly=0
    # if input file similar to output file, copy input to output
    if [[ ${source_container} == "${target_container}" ]]; then
        if [[ ${source_codec} == "flac" && ${target_codec} == "flac" ]]; then
            if [[ ${source_bit_depth} == "${final_bit_depth}" && ${source_sample_rate} == "${sample_rate}" ]]; then
                is_treated_directly=1
                debug "Target file would be identical to source."
            fi
        elif [[ ${source_codec} == "vorbis" || ${source_codec} == "opus" ]]; then
            is_treated_directly=1
        else
            is_treated_directly=0
        fi
    fi

    if [[ ${is_treated_directly} -eq 1 ]]; then
        if [[ ${is_dry_run:?} -eq 0 ]]; then
            if ! transfer_file "${input}" "${destination}"; then
                err "Could not write ${destination}"
                return 2
            fi
        fi
        debug "Transferred ${input} to ${destination}"
    else
        formatted_cmd_parameters=$(printf "%s " "${ffmpeg_cmd_flags[@]}")
        debug "Ffmpeg command is \`ffmpeg ${formatted_cmd_parameters}\`"

        if [[ ${is_dry_run} -eq 0 ]]; then
            ffmpeg "${ffmpeg_cmd_flags[@]}" 2> /dev/tty \
                && mv "${partial_destination}" "${destination}"
        else
            true # to mock return code
        fi
        case "${?}" in
            0) debug "Transcoded ${input}" ;;
            *)
                rm -f "${partial_destination}"; return 4
                ;;
        esac
        if [[ ${should_move_files} -eq 1 ]]; then
            if [[ ${is_dry_run} -eq 0 ]]; then
                rm "${input}"
            fi
            debug "Deleted ${destination}"
        fi
    fi
    log "Done !"
}

################################################################################
# Set aside a file which cannot be handled, keeping its path relative to the
# source. If there is already such a file, the rejected one is left in place.
# Arguments:
#   input!      *path* of the file to set aside
# Uses globals:
#  +source!
#  +rejects!
# Returns:
#   0           file was set aside, or left in place
#   1           cannot write to the rejects folder
################################################################################
function reject_music_file() {
    local _input="${1}"
    local _transcoded
    local _destination="${_input#"${source}"}"

    # another file might be transcoded to this path
    _transcoded=$(get_destination "${_input}")
    release_destination "${_transcoded}"

    _destination="${rejects}/${_destination#/}"

    if ! claim_destination "${_destination}"; then
        err "Rejected ${_input}: left in place, as ${_destination} already exists"
        return 0
    fi
    if [[ ${is_dry_run:?} -eq 0 ]]; then
        if ! mkdir -p "${_destination%/*}" || ! transfer_file "${_input}" "${_destination}"; then
            err "Could not write ${_destination}"
            return 1
        fi
    fi
    err "Rejected ${_input}: set aside in ${_destination}"
}

################################################################################
# Does the heavy lifting. Will find and transcode music files to the prescribed
# codec using specified parameters
# Parameters
#  +source!
#  +target!
#  +container!
#  +target_max_bit_depth!
#  +target_max_sample_rate!
#  +target_bit_rate!
#  +should_avoid_loss!
#  +target_repackaging_bit_depth!
#  +target_repackaging_bit_rate!
#  +rejects?
# Returns:
#   0                   completed transcoding
#   1                   no files in source
#   2                   cannot write to destination
#   3                   cannot parse source stream data
#   4                   ffmpeg-related error
#   5                   some files were skipped
#   6                   some files were rejected
################################################################################
function main() {
    find_music_files "${source}"
    declare -r -i music_files_count=${#MUSIC_FILES[@]}
    debug "${music_files_count} files found"

    if [[ ${music_files_count} -eq 0 ]]; then
        err "No files in ${source}"
        return 1
    fi

    music_files_handled_count=0
    music_files_skipped_count=0
    music_files_rejected_count=0
    # An interrupted ffmpeg fails: do not take its input for a reject
    trap 'rm -f "${partial_destination:-}"; exit 130' INT
    # Heavy lifting
    for input in "${MUSIC_FILES[@]}"; do
        handle_music_file "${input}"
        local -i _status=${?}
        case "${_status}" in
            0) ;;
            2) return 2 ;;
            3 | 4)
                if [[ -z ${rejects+x} ]]; then
                    return "${_status}"
                fi
                reject_music_file "${input}" || return 2
                ((music_files_rejected_count += 1))
                continue
                ;;
            *)
                ((music_files_skipped_count += 1))
                continue
                ;;
        esac

        ((music_files_handled_count += 1))
        ratio=$(((100 * music_files_handled_count) / music_files_count))
        log "Handled ${ratio}% of all files (${music_files_handled_count}/${music_files_count})"
    done

    if [[ ${music_files_skipped_count} -gt 0 ]]; then
        err "${music_files_skipped_count} out of ${music_files_count} files were skipped and left untouched"
    fi
    if [[ ${music_files_rejected_count} -gt 0 ]]; then
        err "${music_files_rejected_count} out of ${music_files_count} files were rejected, see ${rejects}"
        return 6
    fi
    if [[ ${music_files_skipped_count} -gt 0 ]]; then
        return 5
    fi
    log "All done, congratulations!"
    return 0
}

# Core
parse_arguments "${@}"
case "${?}" in
    0) ;;
    1)
        err "Unrecognized argument"; exit 1
        ;;
    2)
        err "Bad argument"; exit 1
        ;;
    10)
        debug "Help displayed"; exit 0
        ;;
    *)
        err "Unrecognized error"; exit 255
        ;;
esac

check_common_arguments
check_arguments_validity
case "${?}" in
    0) ;;
    1)
        err "User input issue (wrong parameter, refusal...)"; exit 1
        ;;
    2)
        err "Missing parameter"
        display_help; exit 1
        ;;
    3)
        err "External dysfunction (wrong permissions, path exists but is a file...)"; exit 2
        ;;
    *)
        err "Unrecognized error"; exit 255
        ;;
esac

main
case "${?}" in
    0) ;;
    1)
        err "No files in source"; exit 0
        ;;
    2)
        err "Cannot write to destination"; exit 2
        ;;
    3)
        err "Cannot parse source stream data"; exit 3
        ;;
    4)
        err "Ffmpeg-related error"; exit 4
        ;;
    5)
        err "Some files were skipped"; exit 5
        ;;
    6)
        err "Some files were rejected"; exit 6
        ;;
    *)
        err "Unrecognized error"; exit 255
        ;;
esac

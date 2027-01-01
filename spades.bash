#!/usr/bin/env bash

# This script helps split music files.
# Return codes:
#   0     Execution terminated faithfully
#   1     User-related error (bad arguments)
#   2     Could not parse provided arguments (probably user-related, please otherwise)
#   3     Could not split files
#   4     Issue with input / output paths
#   5     Some tracks were skipped (destination already exists)

# Safeguards
#   -u not specified because of associative array use
#   -e not specified to allow proper error management
set -o pipefail
IFS=$'\n\t'

SCRIPT_REAL_PATH=$(dirname "${0}")
readonly SCRIPT_REAL_PATH
source "${SCRIPT_REAL_PATH}/utils.bash"

# Globals
## Once set, they should be read-only
## Parameters
declare source
declare target
declare -a list_titles=()
declare -a list_starts=()
declare -a list_ends=()
# Constants
declare -r -A TO_MILLISECONDS_MULTIPLIERS=([h]=$((60 * 60 * 1000)) [m]=$((60 * 1000)) [s]=1000 [ms]=1)
# shellcheck disable=SC2034 # used through a nameref
declare -r -A DOTTED_TIME_COMPONENTS_IDENTIFIERS=([0]=s [1]=m [2]=h)
# shellcheck disable=SC2034 # used through a nameref
declare -r -A DOTTED_TIME_COMPONENTS_IDENTIFIERS_WITH_MS=([0]=ms [1]=s [2]=m [3]=h)

HELP_TEXT="Usage ${0} --input <FILE> --output <DIRECTORY> (<TRACK SPEC>+|--csv)
Parameters:
    -i  --input <FILE>          *path* to input file which will be split
    -o  --output <DIRECTORY>    *path* to output folder, into which tracks will be created
    -c  --csv                   *flag* to read tracks from stdin, as CSV: title,start,end
                                Start and end are TIMEs, and can be left empty as below.
                                Titles containing commas must be between double quotes.
                                A title,start,end header is ignored.

TRACK SPEC: --track <TITLE> (--start <TIME>|--end <TIME>)
    -t --track                  *string* which will be used as the track's title
                                Slashes are replaced with dashes in the file name.
    -s --start                  *TIME* of start of track ; optional if --end is specified.
                                If absent, the previous track end time will be taken.
                                If first track, 0 will be taken.
    -e --end                    *TIME* of end of track ; optional if --start is specified.
                                If absent, the next track start time will be taken.
                                If first track, end of music file will be taken.
TIME (S[h|m|s|ms] | [HH:]MM:SS[:MS])
    S                           *int* amount of time
    h,m,s,ms                    *unit* of time (hours, minutes...)
    HH,MM,SS,MS                 *int* amount of time
Somewhat mirrored from ffmpeg time duration format
See: https://ffmpeg.org/ffmpeg-utils.html#Time-duration
"
readonly HELP_TEXT

################################################################################
# Check input path argument.
#   subject!    *path* leading to a file
# Error codes:
#   0           execution nominal, path leads to a valid file
#   1           path is missing or blank
#   2           path exists but is wrong (folder or missing permissions)
################################################################################
function check_input_argument_file() {
    local _subject="${1}"
    # Check if path is null / empty
    if [[ -z ${_subject+x} ]]; then
        err "Input parameter is missing or empty (--input <file> must be set)"
        return 1
    fi

    # Folder permissions check
    if [[ ! -f ${_subject} ]]; then
        err "Input folder must be a valid file (${_subject})"
        return 2
    fi
    if [[ ! -r ${_subject} ]]; then
        err "Lacking READ permissions on input file (${_subject})"
        return 2
    fi
}

################################################################################
# Parse track argument declaration.
#   title!      *string* title of the track
#   args*       *array* containing remaining parameters
# Error codes:
#   0           execution nominal, path leads to a valid file
#   1           could not parse start time
#   2           could not parse end time
#   3           missing track title
################################################################################
declare -i SHIFT
function parse_track_declaration_argument() {
    SHIFT=2
    local _title="${2}"
    local _start
    local _end
    shift 2 || return 3

    while :; do
        case "${1}" in
            -s | --start)
                parse_time_formats "${2}"
                case "${?}" in
                    0) ;;
                    *) return 1 ;;
                esac
                _start="${MILLISECONDS}"
                ((SHIFT += 2))
                shift 2
                ;;
            -e | --end)
                parse_time_formats "${2}"
                case "${?}" in
                    0) ;;
                    *) return 2 ;;
                esac
                _end="${MILLISECONDS}"
                ((SHIFT += 2))
                shift 2
                ;;
            -t | --track)
                # new track specifier
                break
                ;;
            --) # End of all options
                ((SHIFT += 1))
                break
                ;;
            *) # Not part of the track, left to parse_arguments
                break
                ;;
        esac
    done

    list_titles+=("${_title}")
    list_starts+=("${_start}")
    list_ends+=("${_end}")
}

################################################################################
# Strip the whitespace around a string
# Arguments:
#   input!      *string* to strip
################################################################################
function trim() {
    local _input="${1}"
    _input="${_input#"${_input%%[![:space:]]*}"}"
    _input="${_input%"${_input##*[![:space:]]}"}"
    printf '%s\n' "${_input}"
}

################################################################################
# Split a line of CSV into fields. Fields between double quotes can contain
# commas, and double quotes if they are doubled, but no line break.
# Arguments:
#   line!       *string* to split
# Global companion:
#   CSV_FIELDS  use this global var to obtain the result afterwards.
# Returns:
#   0           situation nominal
#   1           quotes are not balanced
################################################################################
declare -a CSV_FIELDS
function parse_csv_line() {
    local -r _quoted_field='^[[:space:]]*"(([^"]|"")*)"[[:space:]]*,(.*)$'
    local -r _bare_field='^([^,]*),(.*)$'
    local _rest="${1},"
    local _field
    CSV_FIELDS=()

    while [[ -n ${_rest} ]]; do
        if [[ ${_rest} =~ ${_quoted_field} ]]; then
            _field="${BASH_REMATCH[1]//\"\"/\"}"
            _rest="${BASH_REMATCH[3]}"
        elif [[ ${_rest} =~ ^[[:space:]]*\" ]]; then
            return 1
        else
            [[ ${_rest} =~ ${_bare_field} ]]
            _field="${BASH_REMATCH[1]}"
            _rest="${BASH_REMATCH[2]}"
        fi
        CSV_FIELDS+=("$(trim "${_field}")")
    done
}

################################################################################
# Read track declarations from stdin, as CSV. Stdin is then given back to the
# terminal, if there is one, as the user might have to answer questions.
# Sets globals:
#   list_titles*        *array* of all track titles
#   list_starts*        *array* of all track starts
#   list_ends*          *array* of all track endings
# Returns:
#   0                   execution nominal
#   1                   a line is invalid
################################################################################
function read_csv_tracks() {
    local _line _start _end
    local -i _line_number=0
    local _is_first=1

    if [[ -t 0 ]]; then
        log "Reading tracks from the terminal, one title,start,end per line; finish with Ctrl+D"
    fi

    while IFS= read -r _line || [[ -n ${_line} ]]; do
        ((_line_number += 1))
        # spreadsheets add a byte order mark, carriage returns and empty rows
        if [[ ${_line_number} -eq 1 ]]; then
            _line="${_line#$'\xEF\xBB\xBF'}"
        fi
        _line="${_line%$'\r'}"
        if [[ ${_line} =~ ^[[:space:],]*$ ]]; then
            continue
        fi

        if ! parse_csv_line "${_line}"; then
            err "CSV line ${_line_number}: a double quote is missing or misplaced"
            return 1
        fi
        if [[ ${_is_first} -eq 1 ]]; then
            _is_first=0
            if [[ ${CSV_FIELDS[*],,} =~ ^title[[:space:]]start([[:space:]]end)?$ ]]; then
                debug "Ignored the CSV header"
                continue
            fi
        fi
        if [[ ${#CSV_FIELDS[@]} -gt 3 ]]; then
            err "CSV line ${_line_number}: ${#CSV_FIELDS[@]} columns instead of 3; put titles containing commas between double quotes"
            return 1
        fi
        if [[ -z ${CSV_FIELDS[0]} ]]; then
            err "CSV line ${_line_number}: the title is missing"
            return 1
        fi

        _start=""
        if [[ -n ${CSV_FIELDS[1]} ]]; then
            if ! parse_time_formats "${CSV_FIELDS[1]}"; then
                err "CSV line ${_line_number}: could not parse start time '${CSV_FIELDS[1]}'"
                return 1
            fi
            _start="${MILLISECONDS}"
        fi
        _end=""
        if [[ -n ${CSV_FIELDS[2]} ]]; then
            if ! parse_time_formats "${CSV_FIELDS[2]}"; then
                err "CSV line ${_line_number}: could not parse end time '${CSV_FIELDS[2]}'"
                return 1
            fi
            _end="${MILLISECONDS}"
        fi

        list_titles+=("${CSV_FIELDS[0]}")
        list_starts+=("${_start}")
        list_ends+=("${_end}")
        debug "Parsed '${CSV_FIELDS[0]}' from CSV line ${_line_number}"
    done

    # opening it fails when there is no terminal
    if [[ ! -t 0 ]] && (: < /dev/tty) 2> /dev/null; then
        exec < /dev/tty
    fi
}

################################################################################
# Parse arguments.
#   args*       *array* containing parameters and options
# Error codes:
#   0           execution nominal
#   1           error while parsing common argument
#   2           unknown argument
#   3           could not parse track time specification
#   4           could not read tracks from the CSV
################################################################################
function parse_arguments() {
    declare -i _track_count=0

    while :; do
        case "${1}" in
            -i | --input)
                # not readonly because of subsequent formatting
                source="${2}"
                shift 2 || return 2
                ;;
            -o | --output)
                target="${2}"
                shift 2 || return 2
                ;;
            -t | --track)
                parse_track_declaration_argument "${@}"
                case "${?}" in
                    0) debug "Parsed $((_track_count++ + 1))-th track specification" ;;
                    1)
                        err "Could not parse track start time"; return 3
                        ;;
                    2)
                        err "Could not parse track end time"; return 3
                        ;;
                    *)
                        err "Missing track title"; return 2
                        ;;
                esac
                shift "${SHIFT}"
                ;;
            -c | --csv)
                read_csv_tracks || return 4
                shift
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
}

################################################################################
# Parse a time argument
# Arguments:
#   subject?    *time* of start or end ; accepted formats :
#                   S[h|m|s|ms]
#                   [HH:]MM:SS[:MS]
#               somewhat mirrored from ffmpeg time duration format
#               see: https://ffmpeg.org/ffmpeg-utils.html#Time-duration
# Error codes:
#   0           execution nominal, time was parsed
#   1           dotted time had a non-standard amount of columns
#   2           time amount was not an int
################################################################################
declare -i PARSED_MILLISECONDS
function parse_dotted_time_components() {
    # necessary to avoid octal cast
    PARSED_MILLISECONDS=10#0

    # read time spec into array
    declare -a _time_components=()
    readarray -d ':' -t _time_components <<< "${1}"
    local _time_components_count="${#_time_components[@]}"

    # detect base unit (second or millisecond)
    if [[ ${_time_components_count} -eq 4 ]]; then
        debug "Parsing millisecond-based dotted time ${1}"
        declare -n _identifiers="DOTTED_TIME_COMPONENTS_IDENTIFIERS_WITH_MS"
    elif [[ ${_time_components_count} -lt 4 && ${_time_components_count} -ne 0 ]]; then
        debug "Parsing second-based dotted time ${1}"
        declare -n _identifiers="DOTTED_TIME_COMPONENTS_IDENTIFIERS"
    else
        err "${_time_components_count} columns detected in the dotted time specification '${1}'; must be between 0-3 included."
        return 1
    fi

    # get time amounts and and units
    declare -i _component
    declare -i _opposite
    for ((i = 0; i < _time_components_count; i++)); do
        ((_opposite = i - _time_components_count + 1))
        _opposite="${_opposite#-}"

        # readarray keeps the newline added by the here-string
        local _amount="${_time_components[${_opposite}]%$'\n'}"
        if [[ ! ${_amount} =~ ^[0-9]+$ ]]; then
            debug "${_amount} is not a number"
            return 2
        fi
        # leading zeros would otherwise denote an octal number
        _component=$((10#${_amount}))
        local _unit=${_identifiers[${i}]}
        local _multiplier=${TO_MILLISECONDS_MULTIPLIERS[${_unit}]}
        debug "Recognized unit '${_unit}' (x${_multiplier})"
        debug "Summing amount $((_component * _multiplier)) (${_component} * ${_multiplier}) into ${PARSED_MILLISECONDS}"
        ((PARSED_MILLISECONDS = PARSED_MILLISECONDS + _component * _multiplier))
    done
    debug "Total is ${PARSED_MILLISECONDS}ms"
}

################################################################################
# Parse a time argument
# Arguments:
#   subject!    *time* of start or end ; accepted formats :
#                   S[h|m|s|ms]
#                   [HH:]MM:SS[:MS]
#               somewhat mirrored from ffmpeg time duration format
#               see: https://ffmpeg.org/ffmpeg-utils.html#Time-duration
# Error codes:
#   0           execution nominal, time was parsed
#   1           time was empty
#   2           could not parse dotted component
#   2           time format was not recognized
################################################################################
declare -i MILLISECONDS
function parse_time_formats() {
    MILLISECONDS=0
    local _subject="${1}"
    local _time_format
    if [[ -z ${_subject+x} ]]; then
        return 1
    fi

    # simple time
    if [[ ${_subject} =~ ^[0-9]+$ ]]; then
        local _multiplier=${TO_MILLISECONDS_MULTIPLIERS["s"]}
        ((MILLISECONDS = 10#${_subject} * _multiplier))
        _time_format="simple time"
    # dotted time
    elif [[ ${_subject} =~ : ]]; then
        parse_dotted_time_components "${_subject}"
        case "${?}" in
            0) ;;
            *) return 2 ;;
        esac
        MILLISECONDS=${PARSED_MILLISECONDS}
        _time_format="dotted time"
    # united time
    elif [[ ${_subject} =~ ^([0-9]+)(h|m|s|ms)$ ]]; then
        local _quantum=${BASH_REMATCH[1]}
        local _unit=${BASH_REMATCH[2]}
        local _multiplier=${TO_MILLISECONDS_MULTIPLIERS[${_unit}]}
        ((MILLISECONDS = 10#${_quantum} * _multiplier))
        _time_format="united time"
    else
        return 3
    fi
    debug "Parsed ${_subject} as ${MILLISECONDS}ms (${_time_format})"
}

################################################################################
# Performs operations on global arguments:
#   - checks if correctly set for mandatory arguments
#   - sets defaults for optional arguments
# Sets globals:
#   list_titles*?       *array* of all track titles
#   list_starts*?       *array* of all track starts
#   list_ends*?         *array* of all track endings
# Returns
#   0                   situation nominal
#   1                   could not parse source file duration
#   2                   start time superior or equal to end time
#   3                   issue with source file
#   4                   issue with target folder
#   5                   no track specification provided
################################################################################
function check_arguments_validity() {
    if [[ ${#list_titles[@]} -eq 0 ]]; then
        return 5
    fi

    # check input / output
    check_input_argument_file "${source}"
    case "${?}" in
        0) ;;
        *) return 3 ;;
    esac
    check_output_argument "${target}"
    case "${?}" in
        0) ;;
        *) return 4 ;;
    esac

    log "Extracting source duration, which can take a long time"
    # extract and parse source music file length
    local _music_file_microseconds
    _music_file_microseconds=$(ffmpeg \
        -v error \
        -nostats \
        -progress - \
        -i "${source}" \
        -f null - \
        | sed -n 's/^out_time_us=//p' \
        | tail -n 1)
    if [[ ! ${_music_file_microseconds} =~ ^[0-9]+$ ]]; then
        return 1
    fi
    # rounded up, so as not to cut the end of the file
    declare -i _music_file_length=$(((_music_file_microseconds + 999) / 1000))
    debug "Music file length is ${_music_file_length}ms"

    # compute starts and ends for each track
    for i in "${!list_titles[@]}"; do
        if [[ -z ${list_starts[${i}]} ]]; then
            if [[ ${i} -eq 0 ]]; then
                list_starts[i]=0
            else
                ((_previous = i - 1))
                list_starts[i]="${list_ends[${_previous}]}"
            fi
            log "Computed '${list_starts[${i}]}' for the start of '${list_titles[${i}]}'"
        fi

        if [[ -z ${list_ends[${i}]} ]]; then
            if [[ $((i + 1)) -eq ${#list_titles[@]} ]]; then
                list_ends[i]=${_music_file_length}
            else
                ((_next = i + 1))
                list_ends[i]="${list_starts[${_next}]}"
            fi
            log "Computed '${list_ends[${i}]}' for the end of '${list_titles[${i}]}'"
        fi

        if [[ ${list_starts[${i}]} -ge ${list_ends[${i}]} ]]; then
            return 2
        fi

        debug "'${list_titles[${i}]}': from ${list_starts[${i}]}ms to ${list_ends[${i}]}ms"
    done
}

################################################################################
# Does the heavy lifting. Will split the provided music file following the spec.
# Uses globals:
#   source
#   target
#   list_titles
#   list_starts
#   list_ends
#   log_level
# Returns:
#   0                   completed split
#   1                   could not copy file (ffmpeg-related error)
#   2                   some tracks were skipped
################################################################################
function main() {
    local _extension="${source##*.}"
    local -i _skipped_count=0
    for i in "${!list_titles[@]}"; do
        # a slash would denote a folder
        local _destination="${target}/${list_titles[${i}]//\//-}.${_extension}"

        if ! claim_destination "${_destination}"; then
            err "Skipped '${list_titles[${i}]}': ${_destination} already exists"
            ((_skipped_count += 1))
            continue
        fi

        if [[ ${is_dry_run:?} -eq 0 ]]; then
            ffmpeg -y -i "${source}" \
                -v error \
                -ss "${list_starts[${i}]}ms" \
                -to "${list_ends[${i}]}ms" \
                -c copy "${_destination}"
        else
            true # to mock return code
        fi
        case "${?}" in
            0) log "Created ${_destination}" ;;
            *)
                err "While handling ${_destination}"
                rm -f "${_destination}"; return 1
                ;;
        esac
    done

    if [[ ${_skipped_count} -gt 0 ]]; then
        err "${_skipped_count} out of ${#list_titles[@]} tracks were skipped"
        return 2
    fi
    log "Finished splitting. Congratulations!"
    return 0
}

# Core
parse_arguments "${@}"
case "${?}" in
    0) ;;
    1)
        err "Bad common argument"; exit 1
        ;;
    2)
        err "Unrecognized argument"; exit 1
        ;;
    3)
        err "Could not parse time specification"; exit 2
        ;;
    4)
        err "Could not read tracks from the CSV"; exit 2
        ;;
    10)
        debug "Help was displayed"; exit 0
        ;;
    *)
        err "Unrecognized error"; exit 255
        ;;
esac

check_common_arguments
if [[ ${should_move_files:?} -eq 1 ]]; then
    log "Move flag enabled; in this script, it is useless."
fi
check_arguments_validity
case "${?}" in
    0) ;;
    1)
        err "Could not parse source file duration"; exit 2
        ;;
    2)
        err "Start time superior or equal to end time"; exit 2
        ;;
    3)
        err "Issue with the source file"; exit 4
        ;;
    4)
        err "Issue with the target folder"; exit 4
        ;;
    5)
        err "No track specification provided"; exit 1
        ;;
    *)
        err "Unrecognized error"; exit 255
        ;;
esac

main
case "${?}" in
    0) ;;
    1)
        err "Could not split files"; exit 3
        ;;
    2)
        err "Some tracks were skipped"; exit 5
        ;;
    *)
        err "Unrecognized error"; exit 255
        ;;
esac

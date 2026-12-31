# Aces

## What is this ?

This is a Bash script toolbox, aiming to help transcode, organize and split music files.
- diamonds: transcode music files to _opus_ and _flac_.
- clubs: organize music file following a pattern.
- spades: break down music files into smaller tracks.

## Requirements 

All scripts were developed using Bash 5 ; they require at least Bash 4.4 and run with the first `bash` found in your `PATH`.

MacOS, notably, ships an outdated Bash version (3.2) which will fail to run these scripts. Install a recent one, with [Homebrew](https://brew.sh/) for instance.

[Ffmpeg](https://ffmpeg.org/download.html) (and Ffprobe) are required (and made heavy use of). It is necessary to have a _libopus_-enabled ffmpeg to transcode to Opus. `bc` is required as well.

## Usage

This section presents base usage of each script. 

Other parameters and options are available ; use the `--help` to learn everything about it.

Do not quote the `~` in paths, otherwise your shell will not replace it with your home folder.

Existing files are never overwritten: when a destination already exists, or when two files would end up on the same path, the file is skipped, its original is left in place and the script exits with code 5. Use `--dry-run` to spot collisions beforehand.

### Diamonds

Helps you transcode music files from various formats to either OGG (Opus) or Flac. Files which already comply are copied as is ; this includes Vorbis files when the container is OGG.

Invoke the script with the `input` and `output` parameters (at least). The `container` parameter is either `ogg` (default) or `flac`.

```bash
$ ./diamonds.bash --input ~/Musics/To/Transcode --output ~/Musics/Transcoded --container ogg
```

**WARNING**: the script stops at the first file it cannot handle. This is notably the case of DSD, DTS and WMA files, which are not supported yet, and of files which crash ffmpeg.

### Clubs

Helps you sort music files in your filesystem, according to their music tags.

Invoke the script with the `input` and `output` parameters (at least).

```bash
$ ./clubs.bash --input ~/Musics/To/Organize --output ~/Musics/Organized
```

### Spades

Helps you split music (or video) files into smaller pieces. No attempt will be made to transcode anything; running the script will result in small pieces of the same media container.

Invoke the script with the `input` and `output` parameters, as well as at least one track specification.

```bash
$ ./spades.bash --input ~/Musics/To/Split.mp3 --output ~/Musics/Split --track "Title" --start "00:00" --end "50s"
```

## Development

Scripts must pass [ShellCheck](https://www.shellcheck.net/) (configured in `.shellcheckrc`) and be formatted with [shfmt](https://github.com/mvdan/sh) (configured in `.editorconfig`).

```bash
$ shellcheck *.bash
$ shfmt -d *.bash # -w to fix
```

# TODOs

- pre-commit hook TODO engine
- "rebuts" for `diamonds`
- redact proper Shellguide
- add read csv from stdin to spades
- wrapper around youtube-dl ?
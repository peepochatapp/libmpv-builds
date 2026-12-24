<div align="center">

# Peepochat libmpv Builds
Minimal LGPLv2.1+ builds of libmpv for Peepochat Desktop.

</div>

## About this repo.

This repository builds and hosts the prebuilt `libmpv` shared libraries bundled inside [Peepochat Desktop](https://github.com/peepochatapp/desktop) builds, specifically for player functionality.

Peepochat Desktop is MIT licensed, so it loads `libmpv` dynamically at runtime for the built-in stream player. Keeping the builds here lets Peepochat ship video playback out of the box without requiring users to go out of their way and install mpv themselves.

Each build is stripped down to what Peepochat actually needs: MPEG-TS/fMP4 demuxing, H.264/HEVC/AV1/AAC decoding, hardware decoding where available, embedded closed captions, loudness normalization, and native audio output. All media dependencies are statically linked into a single self-contained library per platform. On Linux, VA-API and NVDEC are opened at runtime when the system provides them, so neither is required to load the library.

## Supported platforms.

Releases ship verified binaries for all the app's supported platforms:

- **Windows x64** (`libmpv-2.dll`)
- **macOS arm64** (`libmpv.2.dylib`)
- **Linux x64** (`libmpv.so.2`)

Every release also includes `SHA256SUMS.txt`, `manifest.json`, `LICENSE.LGPL-2.1`, and the exact upstream source tarballs used to produce the binaries.

> [!NOTE]
> If you want to swap out the bundled library in Peepochat Desktop with your own build, set the `PEEPOCHAT_LIBMPV_PATH` environment variable to the path of your `libmpv` library.

## Licensing.

The build scripts and workflows in this repository are licensed under the [MIT License](LICENSE). The compiled `libmpv` binaries produced by this repository are licensed under the **GNU Lesser General Public License v2.1 or later** ([LICENSE.LGPL-2.1](LICENSE.LGPL-2.1)), with all pinned dependency versions and source archives listed in [manifest.json](manifest.json).

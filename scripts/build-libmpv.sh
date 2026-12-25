#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
manifest="$repo_root/manifest.json"

platform=""
out_dir=""
work_dir=""
save_sources_dir=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --platform) platform="$2"; shift 2 ;;
        --out-dir) out_dir="$2"; shift 2 ;;
        --work-dir) work_dir="$2"; shift 2 ;;
        --save-sources-dir) save_sources_dir="$2"; shift 2 ;;
        *) echo "Unknown argument: $1" >&2; exit 2 ;;
    esac
done

if [[ -z "$platform" ]]; then
    case "$(uname -s)-$(uname -m)" in
        Linux-x86_64) platform="linux-x86_64" ;;
        Darwin-arm64) platform="macos-arm64" ;;
        MINGW*|MSYS*|CYGWIN*) platform="windows-x64" ;;
        *) echo "Unsupported host platform: $(uname -s)-$(uname -m)" >&2; exit 1 ;;
    esac
fi

out_dir="${out_dir:-$repo_root/dist}"
mkdir -p "$out_dir"
out_dir="$(cd "$out_dir" && pwd)"

cleanup_work=false
if [[ -z "$work_dir" ]]; then
    work_dir="$(mktemp -d)"
    cleanup_work=true
else
    mkdir -p "$work_dir"
    work_dir="$(cd "$work_dir" && pwd)"
fi
trap 'if [[ "$cleanup_work" == true ]]; then rm -rf "$work_dir"; fi' EXIT

prefix="$work_dir/prefix"
src_dir="$work_dir/src"
build_dir="$work_dir/build"
tar_dir="$work_dir/tarballs"
mkdir -p "$prefix/lib/pkgconfig" "$prefix/include" "$prefix/bin" "$src_dir" "$build_dir" "$tar_dir"

if command -v nproc >/dev/null 2>&1; then
    jobs="$(nproc)"
elif command -v sysctl >/dev/null 2>&1; then
    jobs="$(sysctl -n hw.ncpu)"
else
    jobs=4
fi

py="$(command -v python3 || command -v python)"

manifest_field() {
    "$py" - "$manifest" "$1" "$2" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
for item in data["sources"]:
    if item["name"] == sys.argv[2]:
        print(item[sys.argv[3]])
        sys.exit(0)
sys.exit(f"Source {sys.argv[2]} not found in manifest")
PY
}

fetch_and_extract() {
    local name="$1"
    local url sha filename archive dest
    url="$(manifest_field "$name" url)"
    sha="$(manifest_field "$name" sha256)"
    filename="$(basename "$url")"
    archive="$tar_dir/$filename"

    if [[ ! -f "$archive" ]]; then
        echo "==> Downloading $name ($url)"
        curl --fail --location --retry 5 --retry-delay 5 --retry-all-errors --silent --show-error \
            --output "$archive.partial" "$url"
        mv "$archive.partial" "$archive"
    fi

    "$py" - "$archive" "$sha" <<'PY'
import hashlib, sys
h = hashlib.sha256()
with open(sys.argv[1], "rb") as f:
    for chunk in iter(lambda: f.read(1 << 16), b""):
        h.update(chunk)
got = h.hexdigest()
if got != sys.argv[2]:
    sys.exit(f"SHA-256 mismatch for {sys.argv[1]}: expected {sys.argv[2]}, got {got}")
PY

    if [[ -n "$save_sources_dir" ]]; then
        mkdir -p "$save_sources_dir"
        cp "$archive" "$save_sources_dir/$filename"
    fi

    dest="$src_dir/$name"
    rm -rf "$dest"
    mkdir -p "$dest"
    tar -xf "$archive" --strip-components=1 -C "$dest"
}

export PATH="$prefix/bin:$PATH"
export PKG_CONFIG_PATH="$prefix/lib/pkgconfig"

case "$platform" in
    macos-arm64)
        export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-11.0}"
        export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig"
        export CFLAGS="-O2 -fPIC -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
        export CXXFLAGS="-O2 -fPIC -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
        export LDFLAGS="-mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
        ;;
    linux-x86_64)
        export CFLAGS="-O2 -fPIC"
        export CXXFLAGS="-O2 -fPIC"
        ;;
    windows-x64)
        export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig"
        export CFLAGS="-O2"
        export CXXFLAGS="-O2"
        ;;
    *)
        echo "Unsupported platform: $platform" >&2
        exit 1
        ;;
esac

deps=(zlib dav1d ffmpeg freetype fribidi harfbuzz libass fast_float vulkan-headers libplacebo mpv)
if [[ "$platform" == "linux-x86_64" ]]; then
    deps+=(nv-codec-headers libva pipewire)
fi
for dep in "${deps[@]}"; do
    fetch_and_extract "$dep"
done

if [[ -n "$save_sources_dir" ]]; then
    cp "$repo_root"/shims/*.c "$save_sources_dir/"
fi

rm -rf "$src_dir/libplacebo/3rdparty/fast_float" "$src_dir/libplacebo/3rdparty/Vulkan-Headers"
mkdir -p "$src_dir/libplacebo/3rdparty"
cp -R "$src_dir/fast_float" "$src_dir/libplacebo/3rdparty/fast_float"
cp -R "$src_dir/vulkan-headers" "$src_dir/libplacebo/3rdparty/Vulkan-Headers"

# Avoid C++ stdlib runtime dependencies (std::to_chars/std::from_chars for floats)
# in static libplacebo.a, since libmpv is linked with the C driver.
"$py" - "$src_dir/libplacebo/src/convert.cc" <<'PY'
import sys
path = sys.argv[1]
src = open(path, encoding="utf-8").read()
old_to = "constexpr bool has_std_to_chars = has_std_to_chars_impl<T>::value;"
new_to = "constexpr bool has_std_to_chars = !std::is_floating_point_v<T> && has_std_to_chars_impl<T>::value;"
if old_to not in src:
    sys.exit("Could not patch has_std_to_chars in libplacebo convert.cc")
src = src.replace(old_to, new_to, 1)
old_from = "constexpr bool has_std_from_chars = has_std_from_chars_impl<T>::value;"
new_from = "constexpr bool has_std_from_chars = !std::is_floating_point_v<T> && has_std_from_chars_impl<T>::value;"
if old_from not in src:
    sys.exit("Could not patch has_std_from_chars in libplacebo convert.cc")
src = src.replace(old_from, new_from, 1)
open(path, "w", encoding="utf-8").write(src)
PY

if [[ "$platform" == "windows-x64" ]]; then
    # Prevent libass from auto-linking MSYS2's dynamic libiconv-2.dll.
    "$py" - "$src_dir/libass/meson.build" <<'PY'
import sys
path = sys.argv[1]
src = open(path, encoding="utf-8").read()
old = "iconv_dep = dependency('iconv', required: false)"
new = "iconv_dep = dependency('', required: false)"
if old not in src:
    sys.exit("Could not disable iconv in libass meson.build")
open(path, "w", encoding="utf-8").write(src.replace(old, new, 1))
PY
fi

if [[ "$platform" == "macos-arm64" ]]; then
    # mpv only compiles utils-mac.c with cocoa enabled, but the CoreAudio output needs it too.
    "$py" - "$src_dir/mpv/meson.build" <<'PY'
import sys
path = sys.argv[1]
src = open(path, encoding="utf-8").read()
old = "sources += files('audio/out/ao_coreaudio.c',"
new = "sources += files('osdep/utils-mac.c', 'audio/out/ao_coreaudio.c',"
if old not in src:
    sys.exit("Could not add utils-mac.c to the CoreAudio sources in mpv meson.build")
open(path, "w", encoding="utf-8").write(src.replace(old, new, 1))
PY
fi

echo "==> Building zlib"
if [[ "$platform" == "windows-x64" ]]; then
    (
        cd "$src_dir/zlib"
        make -f win32/Makefile.gcc -j"$jobs" libz.a
        cp libz.a "$prefix/lib/"
        cp zlib.h zconf.h "$prefix/include/"
        zlib_ver="$(manifest_field zlib version)"
        cat > "$prefix/lib/pkgconfig/zlib.pc" <<EOF
prefix=$prefix
exec_prefix=\${prefix}
libdir=\${exec_prefix}/lib
includedir=\${prefix}/include

Name: zlib
Description: zlib compression library
Version: $zlib_ver
Libs: -L\${libdir} -lz
Cflags: -I\${includedir}
EOF
    )
else
    (
        cd "$src_dir/zlib"
        ./configure --prefix="$prefix" --static
        make -j"$jobs"
        make install
    )
fi

meson_build_static() {
    local name="$1"
    shift
    echo "==> Building $name"
    local bdir="$build_dir/$name"
    rm -rf "$bdir"
    meson setup "$bdir" "$src_dir/$name" \
        --prefix="$prefix" \
        --libdir=lib \
        --buildtype=release \
        --default-library=static \
        "$@"
    meson compile -C "$bdir" -j "$jobs"
    meson install -C "$bdir"
}

meson_build_static dav1d \
    -Denable_tools=false \
    -Denable_examples=false \
    -Denable_tests=false \
    -Denable_docs=false

if [[ "$platform" == "linux-x86_64" ]]; then
    echo "==> Installing NVDEC headers"
    make -C "$src_dir/nv-codec-headers" PREFIX="$prefix" install

    # Only libva's headers are used. The shim opens the system libva at runtime,
    # so libmpv gains no dependency on it. Headers newer than VA-API 1.20 make
    # FFmpeg call vaMapBuffer2, which older distributions do not provide.
    echo "==> Building VA-API loader shim"
    mkdir -p "$prefix/include/va"
    cp "$src_dir"/libva/va/*.h "$src_dir/libva/va/drm/va_drm.h" "$prefix/include/va/"
    # shellcheck disable=SC2086
    "${CC:-cc}" $CFLAGS -Wall -Wextra -Werror -fvisibility=hidden -I"$prefix/include" \
        -c "$repo_root/shims/libva-dlopen.c" -o "$build_dir/libva-dlopen.o"
    rm -f "$prefix/lib/libva-dlopen.a"
    ar rcs "$prefix/lib/libva-dlopen.a" "$build_dir/libva-dlopen.o"
    va_api_ver="$(awk '/#define VA_(MAJOR|MINOR|MICRO)_VERSION +[0-9]/ { v = v sep $3; sep = "." } END { print v }' \
        "$prefix/include/va/va_version.h")"
    for name in libva libva-drm; do
        cat > "$prefix/lib/pkgconfig/$name.pc" <<EOF
prefix=$prefix
libdir=\${prefix}/lib
includedir=\${prefix}/include

Name: $name
Description: Runtime loader for the system $name
Version: $va_api_ver
Libs: -L\${libdir} -lva-dlopen -ldl -lpthread
Cflags: -I\${includedir}
EOF
    done

    # Only the headers of libpulse and PipeWire are used, as with libva. PipeWire's
    # are pinned to the version Ubuntu 24.04 ships so that no newer function is needed.
    echo "==> Building PulseAudio and PipeWire loader shim"
    pipewire_ver="$(manifest_field pipewire version)"
    IFS=. read -r pipewire_major pipewire_minor pipewire_micro <<< "$pipewire_ver"
    cp -R "$src_dir/pipewire/spa/include/spa" "$prefix/include/"
    mkdir -p "$prefix/include/pipewire"
    cp -R "$src_dir"/pipewire/src/pipewire/{*.h,extensions} "$prefix/include/pipewire/"
    sed -e "s/@PIPEWIRE_VERSION_MAJOR@/$pipewire_major/" \
        -e "s/@PIPEWIRE_VERSION_MINOR@/$pipewire_minor/" \
        -e "s/@PIPEWIRE_VERSION_MICRO@/$pipewire_micro/" \
        -e "s/@PIPEWIRE_API_VERSION@/0.3/" \
        "$src_dir/pipewire/src/pipewire/version.h.in" > "$prefix/include/pipewire/version.h"
    # shellcheck disable=SC2086
    "${CC:-cc}" $CFLAGS -Wall -Wextra -Werror -fvisibility=hidden -isystem "$prefix/include" \
        -c "$repo_root/shims/audio-dlopen.c" -o "$build_dir/audio-dlopen.o"
    rm -f "$prefix/lib/libaudio-dlopen.a"
    ar rcs "$prefix/lib/libaudio-dlopen.a" "$build_dir/audio-dlopen.o"
    pulse_ver="$(awk -F'"' '/#define pa_get_headers_version/ { print $2 }' /usr/include/pulse/version.h)"
    while read -r name version; do
        cat > "$prefix/lib/pkgconfig/$name.pc" <<EOF
prefix=$prefix
libdir=\${prefix}/lib
includedir=\${prefix}/include

Name: $name
Description: Runtime loader for the system $name
Version: $version
Libs: -L\${libdir} -laudio-dlopen -ldl -lpthread
Cflags: -I\${includedir} -D_REENTRANT
EOF
    done <<< "libpulse $pulse_ver
libpipewire-0.3 $pipewire_ver"
fi

echo "==> Building ffmpeg (LGPLv2.1+)"
(
    mkdir -p "$build_dir/ffmpeg"
    cd "$build_dir/ffmpeg"

    ffmpeg_extra_flags=()
    case "$platform" in
        macos-arm64)
            ffmpeg_extra_flags+=(
                --enable-videotoolbox
                --enable-audiotoolbox
                --enable-hwaccel=h264_videotoolbox
                --enable-hwaccel=hevc_videotoolbox
                --enable-hwaccel=vp9_videotoolbox
                "--extra-cflags=$CFLAGS"
                "--extra-ldflags=$LDFLAGS"
            )
            ;;
        windows-x64)
            ffmpeg_extra_flags+=(
                --disable-pthreads
                --enable-w32threads
                --enable-d3d11va
                --enable-dxva2
                --enable-hwaccel=h264_d3d11va
                --enable-hwaccel=h264_d3d11va2
                --enable-hwaccel=hevc_d3d11va
                --enable-hwaccel=hevc_d3d11va2
                --enable-hwaccel=vp9_d3d11va
                --enable-hwaccel=vp9_d3d11va2
                --enable-hwaccel=av1_d3d11va
                --enable-hwaccel=av1_d3d11va2
                --enable-hwaccel=h264_dxva2
                --enable-hwaccel=hevc_dxva2
                --enable-hwaccel=vp9_dxva2
                --enable-hwaccel=av1_dxva2
            )
            ;;
        linux-x86_64)
            ffmpeg_extra_flags+=(
                --enable-ffnvcodec
                --enable-nvdec
                --enable-vaapi
                --enable-hwaccel=h264_nvdec
                --enable-hwaccel=hevc_nvdec
                --enable-hwaccel=vp9_nvdec
                --enable-hwaccel=av1_nvdec
                --enable-hwaccel=h264_vaapi
                --enable-hwaccel=hevc_vaapi
                --enable-hwaccel=vp9_vaapi
                --enable-hwaccel=av1_vaapi
                "--extra-cflags=$CFLAGS"
            )
            ;;
    esac

    "$src_dir/ffmpeg/configure" \
        --prefix="$prefix" \
        --pkg-config-flags="--static" \
        --disable-gpl \
        --disable-nonfree \
        --disable-version3 \
        --enable-static \
        --disable-shared \
        --enable-pic \
        --disable-programs \
        --disable-doc \
        --disable-debug \
        --disable-autodetect \
        --disable-everything \
        --disable-avdevice \
        --disable-postproc \
        --enable-avcodec \
        --enable-avformat \
        --enable-avutil \
        --enable-swscale \
        --enable-swresample \
        --enable-avfilter \
        --enable-zlib \
        --enable-libdav1d \
        --enable-demuxer=mpegts,mov,matroska,flv,aac,mp3,ogg,wav,hls \
        --enable-decoder=h264,hevc,av1,libdav1d,vp8,vp9,aac,aac_latm,opus,mp3,vorbis,flac,pcm_s16le,pcm_s16be,pcm_s24le,pcm_s32le,pcm_f32le,pcm_u8,ccaption \
        --enable-parser=h264,hevc,av1,aac,aac_latm,opus,mpegaudio,vp8,vp9,vorbis,flac \
        --enable-bsf=h264_mp4toannexb,hevc_mp4toannexb,aac_adtstoasc,av1_frame_split,av1_metadata,extract_extradata \
        --enable-protocol=file,pipe,data \
        --enable-filter=dynaudnorm,aformat,aresample,anull,abuffer,abuffersink,format,scale,null,buffer,buffersink,volume \
        "${ffmpeg_extra_flags[@]}"

    if grep -Eq '^CONFIG_GPL=yes$' ffbuild/config.mak; then
        echo "::error::FFmpeg unexpectedly enabled GPL!" >&2
        exit 1
    fi

    # configure silently drops components whose dependencies are missing.
    required_components=(CCAPTION_DECODER)
    for flag in "${ffmpeg_extra_flags[@]}"; do
        if [[ "$flag" == --enable-hwaccel=* ]]; then
            required_components+=("$(tr '[:lower:]' '[:upper:]' <<< "${flag#--enable-hwaccel=}")_HWACCEL")
        fi
    done
    for component in "${required_components[@]}"; do
        if ! grep -q "^#define CONFIG_$component 1$" config_components.h; then
            echo "::error::FFmpeg was configured without $component" >&2
            exit 1
        fi
    done

    make -j"$jobs"
    make install
)

meson_build_static freetype \
    -Dzlib=external \
    -Dbzip2=disabled \
    -Dpng=disabled \
    -Dharfbuzz=disabled \
    -Dbrotli=disabled \
    -Dtests=disabled

meson_build_static fribidi \
    -Ddocs=false \
    -Dbin=false \
    -Dtests=false

meson_build_static harfbuzz \
    -Dfreetype=enabled \
    -Dglib=disabled \
    -Dgobject=disabled \
    -Dcairo=disabled \
    -Dchafa=disabled \
    -Dicu=disabled \
    -Dgraphite=disabled \
    -Dgraphite2=disabled \
    -Dcoretext=disabled \
    -Dgdi=disabled \
    -Ddirectwrite=disabled \
    -Dtests=disabled \
    -Ddocs=disabled \
    -Dutilities=disabled \
    -Dintrospection=disabled \
    -Dbenchmark=disabled

meson_build_static libass \
    -Dtest=false \
    -Dprofile=false \
    -Dfontconfig=disabled \
    -Ddirectwrite=disabled \
    -Dcoretext=disabled \
    -Dlibunibreak=disabled \
    -Drequire-system-font-provider=false

meson_build_static libplacebo \
    -Dcpp_eh=none \
    -Dcpp_rtti=false \
    -Dvulkan=disabled \
    -Dopengl=disabled \
    -Dd3d11=disabled \
    -Dglslang=disabled \
    -Dshaderc=disabled \
    -Dlcms=disabled \
    -Ddovi=disabled \
    -Dlibdovi=disabled \
    -Dxxhash=disabled \
    -Dunwind=disabled \
    -Ddemos=false \
    -Dtests=false \
    -Dbench=false \
    -Dfuzz=false

echo "==> Building libmpv (LGPLv2.1+)"
mpv_platform_args=()
case "$platform" in
    linux-x86_64)
        mpv_platform_args+=(
            -Dalsa=enabled
            -Dpulse=enabled
            -Dpipewire=enabled
            -Djack=disabled
            -Doss-audio=disabled
            -Dsndio=disabled
            # These only add zero-copy GPU output. Without them mpv opens VA-API and
            # NVDEC through FFmpeg for the copying decoders the render API needs.
            -Dvaapi=disabled
            -Dvaapi-drm=disabled
            -Dvaapi-wayland=disabled
            -Dvaapi-x11=disabled
            -Dcuda-hwaccel=disabled
            -Dcuda-interop=disabled
            -Diconv=enabled
        )
        ;;
    macos-arm64)
        mpv_platform_args+=(
            -Dcoreaudio=enabled
            -Davfoundation=disabled
            -Dcocoa=disabled
            -Dswift-build=disabled
            -Dmacos-cocoa-cb=disabled
            -Dmacos-media-player=disabled
            -Dmacos-touchbar=disabled
            -Dvideotoolbox-gl=disabled
            -Dvideotoolbox-pl=disabled
            -Diconv=enabled
        )
        ;;
    windows-x64)
        mpv_platform_args+=(
            -Dwasapi=enabled
            -Dwin32-smtc=disabled
            -Dwin32-threads=enabled
            -Dd3d-hwaccel=enabled
            -Dd3d9-hwaccel=enabled
            -Dgl-dxinterop=disabled
            -Dgl-dxinterop-d3d9=disabled
            -Dvaapi-win32=disabled
            -Dcuda-hwaccel=disabled
            -Dcuda-interop=disabled
            -Diconv=disabled
            "-Dc_link_args=['-static-libgcc','-static-libstdc++','-Wl,-Bstatic,-lwinpthread,-Bdynamic']"
        )
        ;;
esac

rm -rf "$build_dir/mpv"
meson setup "$build_dir/mpv" "$src_dir/mpv" \
    --prefix="$prefix" \
    --libdir=lib \
    --buildtype=release \
    --default-library=shared \
    -Dgpl=false \
    -Dcplayer=false \
    -Dlibmpv=true \
    -Dbuild-date=false \
    -Dtests=false \
    -Dfuzzers=false \
    -Dmanpage-build=disabled \
    -Dhtml-build=disabled \
    -Dpdf-build=disabled \
    -Dlua=disabled \
    -Djavascript=disabled \
    -Dcdda=disabled \
    -Dcplugins=disabled \
    -Ddvbin=disabled \
    -Ddvdnav=disabled \
    -Djpeg=disabled \
    -Dlcms2=disabled \
    -Dlibarchive=disabled \
    -Dlibavdevice=disabled \
    -Dlibbluray=disabled \
    -Drubberband=disabled \
    -Dsdl2-gamepad=disabled \
    -Dsdl2-audio=disabled \
    -Dsdl2-video=disabled \
    -Duchardet=disabled \
    -Dvapoursynth=disabled \
    -Dzimg=disabled \
    -Dzlib=enabled \
    -Dx11-clipboard=disabled \
    -Dgl=disabled \
    -Degl=disabled \
    -Dvdpau=disabled \
    -Dvulkan=disabled \
    -Dcaca=disabled \
    -Dsixel=disabled \
    -Ddrm=disabled \
    -Dgbm=disabled \
    -Dwayland=disabled \
    -Dx11=disabled \
    -Dxv=disabled \
    -Ddmabuf-wayland=disabled \
    -Ddirect3d=disabled \
    -Dd3d11=disabled \
    -Dshaderc=disabled \
    -Dspirv-cross=disabled \
    -Dplain-gl=disabled \
    "${mpv_platform_args[@]}"

if grep -Eq '^#define[[:space:]]+HAVE_GPL[[:space:]]+1$' "$build_dir/mpv/config.h"; then
    echo "::error::mpv unexpectedly enabled GPL!" >&2
    exit 1
fi

meson compile -C "$build_dir/mpv" -j "$jobs"
meson install -C "$build_dir/mpv"

echo "==> Collecting and verifying libmpv for $platform"
case "$platform" in
    linux-x86_64)
        built="$(find "$prefix/lib" -maxdepth 1 -name 'libmpv.so.2*' -type f | head -n 1)"
        if [[ -z "$built" ]]; then
            echo "::error::Could not find built libmpv.so.2 in $prefix/lib" >&2
            exit 1
        fi
        target="$out_dir/libmpv.so.2"
        cp -L "$built" "$target"
        strip --strip-unneeded "$target"
        chmod 0755 "$target"

        echo "ELF NEEDED entries:"
        needed="$(readelf -d "$target" | awk '/\(NEEDED\)/ { gsub(/\[|\]/, "", $5); print $5 }')"
        echo "$needed"
        allowed='^(libc|libm|libpthread|libdl|librt|libgcc_s|libstdc\+\+|libasound|ld-linux-x86-64)\.so(\.[0-9]+)*$'
        while IFS= read -r lib; do
            [[ -z "$lib" ]] && continue
            if [[ ! "$lib" =~ $allowed ]]; then
                echo "::error::Unexpected dynamic dependency in libmpv.so.2: $lib" >&2
                exit 1
            fi
        done <<< "$needed"

        unresolved="$(ldd -r "$target" 2>&1 | grep 'undefined symbol:' || true)"
        if [[ -n "$unresolved" ]]; then
            echo "::error::Unresolved dynamic symbols in libmpv.so.2:" >&2
            echo "$unresolved" >&2
            exit 1
        fi

        exports="$(nm -D --defined-only "$target")"
        if grep -Eq ' (va[A-Z]|p_|pa_|pw_)' <<< "$exports"; then
            echo "::error::libmpv.so.2 exports shim symbols, which would shadow the system libraries" >&2
            exit 1
        fi
        for sym in mpv_client_api_version mpv_create mpv_initialize mpv_render_context_create mpv_stream_cb_add_ro; do
            if ! grep -qw "$sym" <<< "$exports"; then
                echo "::error::Missing required symbol in libmpv.so.2: $sym" >&2
                exit 1
            fi
        done
        ;;

    macos-arm64)
        built="$(find "$prefix/lib" -maxdepth 1 -name 'libmpv.2*.dylib' -type f | head -n 1)"
        if [[ -z "$built" ]]; then
            echo "::error::Could not find built libmpv.2.dylib in $prefix/lib" >&2
            exit 1
        fi
        target="$out_dir/libmpv.2.dylib"
        cp -L "$built" "$target"
        strip -x "$target"
        install_name_tool -id "@rpath/libmpv.2.dylib" "$target"
        codesign --force --sign - "$target"

        echo "Mach-O linked libraries:"
        deps="$(otool -L "$target" | tail -n +2 | awk '{print $1}')"
        echo "$deps"
        while IFS= read -r dep; do
            [[ -z "$dep" ]] && continue
            if [[ "$dep" == "@rpath/libmpv.2.dylib" ]]; then
                continue
            fi
            if [[ "$dep" != /usr/lib/* && "$dep" != /System/Library/Frameworks/* ]]; then
                echo "::error::Unexpected non-system dependency in libmpv.2.dylib: $dep" >&2
                exit 1
            fi
        done <<< "$deps"

        unresolved="$(nm -m -u "$target" | grep 'dynamically looked up' || true)"
        if [[ -n "$unresolved" ]]; then
            echo "::error::Unresolved dynamic symbols in libmpv.2.dylib:" >&2
            echo "$unresolved" >&2
            exit 1
        fi

        exports="$(nm -gU "$target")"
        for sym in _mpv_client_api_version _mpv_create _mpv_initialize _mpv_render_context_create _mpv_stream_cb_add_ro; do
            if ! grep -qw "$sym" <<< "$exports"; then
                echo "::error::Missing required symbol in libmpv.2.dylib: $sym" >&2
                exit 1
            fi
        done
        ;;

    windows-x64)
        built="$(find "$prefix/bin" "$prefix/lib" -maxdepth 1 \( -name 'libmpv-2.dll' -o -name 'mpv-2.dll' \) -type f 2>/dev/null | head -n 1)"
        if [[ -z "$built" ]]; then
            echo "::error::Could not find built libmpv-2.dll in $prefix/bin or $prefix/lib" >&2
            exit 1
        fi
        target="$out_dir/libmpv-2.dll"
        cp "$built" "$target"
        strip --strip-unneeded "$target"

        echo "PE imported DLLs:"
        imports="$(objdump -p "$target" | awk '/DLL Name:/ { print $3 }')"
        echo "$imports"
        allowed='^(KERNEL32|USER32|GDI32|ADVAPI32|OLE32|OLEAUT32|SHELL32|SHLWAPI|SHCORE|PATHCCH|DWMAPI|IMM32|UXTHEME|VERSION|WINMM|BCRYPT|WS2_32|AVRT|D3D11|DXVA2|DXGI|MFPLAT|NTDLL|UCRTBASE|MSVCRT|POWRPROF|CFGMGR32|MMDEVAPI|RPCRT4|CRYPT32|SECUR32|PROPSYS|KSUSER|COMCTL32|COMDLG32|api-ms-win-.*)\.dll$'
        while IFS= read -r dll; do
            [[ -z "$dll" ]] && continue
            if ! grep -Eiq "$allowed" <<< "$dll"; then
                echo "::error::Unexpected non-system DLL import in libmpv-2.dll: $dll" >&2
                exit 1
            fi
        done <<< "$imports"

        exports="$(objdump -p "$target")"
        for sym in mpv_client_api_version mpv_create mpv_initialize mpv_render_context_create mpv_stream_cb_add_ro; do
            if ! grep -qw "$sym" <<< "$exports"; then
                echo "::error::Missing required export in libmpv-2.dll: $sym" >&2
                exit 1
            fi
        done
        ;;
esac

ls -lh "$target"
echo "==> Successfully built and verified $target"

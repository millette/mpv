#!/usr/bin/env bash
# Build and install mpv from this checkout on Debian, then configure it.
#
#   1. Install the -dev packages the build uses (apt, needs sudo).
#   2. Clone or update libplacebo in subprojects/ (Debian's is too old).
#   3. Configure and compile in build/.
#   4. Install to /usr/local, without the libplacebo subproject
#      (it is linked statically into mpv).
#   5. Add defaults to mpv.conf: hardware decoding, and rendering on the
#      integrated GPU on hybrid-graphics machines. Keys already set are kept.
#
# Usage: TOOLS/local-build.sh [--skip-deps] [--skip-install] [--skip-config]

set -euo pipefail

usage() {
    sed -n '2,13s/^# \{0,1\}//p' "$0"
}

skip_deps=0
skip_install=0
skip_config=0
for arg in "$@"; do
    case "$arg" in
        --skip-deps) skip_deps=1 ;;
        --skip-install) skip_install=1 ;;
        --skip-config) skip_config=1 ;;
        -h | --help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $arg" >&2
            usage >&2
            exit 2
            ;;
    esac
done

src_dir=$(cd "$(dirname "$0")/.." && pwd)
build_dir="$src_dir/build"
placebo_dir="$src_dir/subprojects/libplacebo"
placebo_url=https://code.videolan.org/videolan/libplacebo.git
conf_file="${XDG_CONFIG_HOME:-$HOME/.config}/mpv/mpv.conf"

step() {
    printf '\n==> %s\n' "$*"
}

# Build tools and libraries for every feature this build enables.
packages=(
    git meson ninja-build pkg-config python3-docutils vulkan-tools
    libavcodec-dev libavdevice-dev libavfilter-dev libavformat-dev
    libavutil-dev libswresample-dev libswscale-dev libffmpeg-nvenc-dev
    libass-dev libarchive-dev libcdio-dev libcurl4-gnutls-dev libjpeg62-turbo-dev
    liblcms2-dev librubberband-dev libzimg-dev zlib1g-dev libxxhash-dev
    libunwind-dev libshaderc-dev libvulkan-dev libmujs-dev
    libasound2-dev libjack-dev libpipewire-0.3-dev libpulse-dev libsndio-dev
    libsdl2-dev
    libwayland-dev wayland-protocols libxkbcommon-dev libegl-dev
    libx11-dev libxext-dev libxfixes-dev libxpresent-dev libxrandr-dev
    libxss-dev libxv-dev libxinerama-dev
    libdrm-dev libdisplay-info-dev libgbm-dev
    libva-dev
)

luajit_dev() {
    # The -dev package must match the installed runtime's version exactly,
    # which may come from backports rather than the default release.
    local version
    if version=$(dpkg-query -W -f='${Version}' libluajit-5.1-2 2>/dev/null) &&
        [[ -n "$version" ]]; then
        echo "libluajit-5.1-dev=$version"
    else
        echo libluajit-5.1-dev
    fi
}

install_deps() {
    step "Installing build dependencies"
    sudo apt-get install -y "${packages[@]}" "$(luajit_dev)"
}

update_libplacebo() {
    if [[ -d "$placebo_dir/.git" ]]; then
        step "Updating libplacebo"
        git -C "$placebo_dir" fetch --depth 1 origin HEAD
        git -C "$placebo_dir" checkout --detach FETCH_HEAD
    else
        step "Cloning libplacebo"
        git clone --depth 1 "$placebo_url" "$placebo_dir"
    fi
    git -C "$placebo_dir" submodule update --init --depth 1
}

build() {
    if [[ -f "$build_dir/build.ninja" ]]; then
        step "Reconfiguring"
        meson setup --reconfigure "$build_dir" "$src_dir"
    else
        step "Configuring"
        meson setup "$build_dir" "$src_dir"
    fi
    step "Compiling"
    meson compile -C "$build_dir"
}

install_mpv() {
    step "Installing to /usr/local"
    sudo meson install -C "$build_dir" --skip-subprojects
    sudo ldconfig
}

# Prints the name of the first integrated GPU Vulkan reports, if any.
integrated_gpu() {
    vulkaninfo --summary 2>/dev/null | awk -F' = ' '
        /^GPU[0-9]+:/ { type = ""; name = "" }
        $1 ~ /deviceType/ { type = $2 }
        $1 ~ /deviceName/ { name = $2 }
        type ~ /INTEGRATED/ && name != "" { print name; exit }
    '
}

# Appends key=value to mpv.conf unless the key is already set there.
set_default() {
    local key=$1 value=$2 comment=$3
    if [[ -f "$conf_file" ]] && rg -q "^\s*$key\s*=" "$conf_file"; then
        echo "$key: already set in $conf_file, left unchanged"
        return
    fi
    printf '\n# %s\n%s=%s\n' "$comment" "$key" "$value" >>"$conf_file"
    echo "$key: set to $value"
}

configure_mpv() {
    step "Updating $conf_file"
    mkdir -p "$(dirname "$conf_file")"
    set_default hwdec auto \
        "Use hardware decoding when available, software otherwise."
    local gpu
    gpu=$(integrated_gpu)
    if [[ -n "$gpu" ]]; then
        set_default vulkan-device "'$gpu'" \
            "Render on the integrated GPU to save power (list: mpv --vulkan-device=help)."
    else
        echo "vulkan-device: no integrated GPU found, left unchanged"
    fi
}

((skip_deps)) || install_deps
update_libplacebo
build
((skip_install)) || install_mpv
((skip_config)) || configure_mpv

step "Done: $("$build_dir/mpv" --no-config --version | head -n 1)"

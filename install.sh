#!/bin/bash
set -euo pipefail

repo="hbysgx/cat-light"
asset="cat-light-macos-universal.zip"
install_dir="${CAT_LIGHT_INSTALL_DIR:-$HOME/Applications}"
asset_dir="${CAT_LIGHT_ASSET_DIR:-}"
tag="${CAT_LIGHT_VERSION:-}"
launch=true

if [[ "${1:-}" == "--no-launch" ]]; then
    launch=false
    shift
fi
if [[ "$#" != 0 ]]; then
    echo "用法：install.sh [--no-launch]" >&2
    exit 2
fi
if [[ "$(uname -s)" != Darwin || "$(sw_vers -productVersion | cut -d. -f1)" -lt 13 ]]; then
    echo "cat-light 需要 macOS 13 或更新版本。" >&2
    exit 1
fi
if [[ -n "$tag" && ! "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "CAT_LIGHT_VERSION 应为 v1.0.0 这样的 Release 标签。" >&2
    exit 2
fi

mkdir -p "$install_dir"
destination="$install_dir/cat-light.app"
work="$(mktemp -d "$install_dir/.cat-light-install.XXXXXX")"
previous="$work/previous.app"

cleanup() {
    if [[ -e "$previous" && ! -e "$destination" ]]; then
        if ! mv "$previous" "$destination"; then
            echo "原应用保留在：$previous" >&2
            return
        fi
    fi
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ -n "$asset_dir" ]]; then
    cp "$asset_dir/$asset" "$asset_dir/$asset.sha256" "$work/"
elif command -v gh >/dev/null && gh auth status --hostname github.com >/dev/null 2>&1; then
    release_args=(--repo "$repo" --dir "$work" --pattern "$asset" --pattern "$asset.sha256")
    if [[ -n "$tag" ]]; then release_args+=("$tag"); fi
    gh release download "${release_args[@]}"
else
    release_url="https://github.com/$repo/releases/latest/download"
    if [[ -n "$tag" ]]; then release_url="https://github.com/$repo/releases/download/$tag"; fi
    for file in "$asset" "$asset.sha256"; do
        if ! curl --disable -fsSL --retry 2 "$release_url/$file" -o "$work/$file"; then
            echo "下载失败。访问私有仓库请先运行 gh auth login，并确认账号有仓库读取权限。" >&2
            exit 1
        fi
    done
fi

(cd "$work" && shasum -a 256 -c "$asset.sha256")
ditto -x -k "$work/$asset" "$work"
app="$work/cat-light.app"
codesign --verify --deep --strict "$app"
if [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" != "com.example.BLEControl" ||
      "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Contents/Info.plist")" != "cat-light" ]]; then
    echo "安装包不包含预期的 cat-light 应用。" >&2
    exit 1
fi

if [[ -e "$destination" || -L "$destination" ]]; then
    if [[ -L "$destination" || ! -d "$destination" ||
          "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$destination/Contents/Info.plist" 2>/dev/null || true)" != "com.example.BLEControl" ]]; then
        echo "安装位置已有其他文件：$destination" >&2
        exit 1
    fi
    mv "$destination" "$previous"
fi
mv "$app" "$destination"

echo "已安装：$destination"
if "$launch"; then open "$destination"; fi

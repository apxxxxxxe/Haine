#!/usr/bin/env bash
# Linux上でhaine.dllをビルドする (build.ps1のうちcargo buildとDLLのコピーに相当する部分のみ)
#
# 使い方: ./build.sh [--no-copy] [cargo buildへの追加引数...]
# ビルドしたDLLはghost/master/haine.dllへ上書きコピーする
#   --no-copy  コピーせずビルドのみ行う
#
# ターゲットとrustflagsはghost/master/.cargo/config.tomlに従う
# Windows SDK/CRTはcargo-xwinがMicrosoftから取得する (ライセンスへの同意が必要)
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ -z "${HAINE_BUILD_SHELL:-}" ]]; then
  exec nix --extra-experimental-features 'nix-command flakes' \
    develop "$root" --command "$root/build.sh" "$@"
fi

copy=true
if [[ "${1:-}" == "--no-copy" ]]; then
  copy=false
  shift
fi

# RUSTFLAGS系の環境変数は.cargo/config.tomlのrustflagsより優先されるため無効化する
unset RUSTFLAGS CARGO_ENCODED_RUSTFLAGS

cd "$root/ghost/master"

cache="${XDG_CACHE_HOME:-$HOME/.cache}/haine-build"
mkdir -p "$cache"

# 10.0.26100以降ではcargo-xwinがx86のSDKライブラリを見つけられない
export XWIN_ARCH=x86
export XWIN_SDK_VERSION="${XWIN_SDK_VERSION:-10.0.22621}"
# 他プロジェクトのcargo-xwinキャッシュ(x86なし)と混ざらないように分ける
export XWIN_CACHE_DIR="$cache/xwin"

# zstd 1.5.6のcpu.hはclang-clだと32bitでも64bit用アセンブリを使うため、
# clangのVFSオーバーレイでMSVC用の__cpuid経路に差し替える
zstd_manifest="$(cargo metadata --locked --format-version 1 |
  jq -r '[.packages[] | select(.name == "zstd-sys")][0].manifest_path')"
header="$(dirname "$zstd_manifest")/zstd/lib/common/cpu.h"
if grep -q 'pushq' "$header" && grep -qx '#if !defined(__clang__)' "$header"; then
  sed 's/^#if !defined(__clang__)$/#if 1/' "$header" > "$cache/cpu.h"
  jq -n --arg name "$header" --arg ext "$cache/cpu.h" \
    '{version: 0, roots: [{type: "file", name: $name, "external-contents": $ext}]}' \
    > "$cache/vfs.yaml"
  export CL="-Xclang -ivfsoverlay -Xclang \"$cache/vfs.yaml\"${CL:+ $CL}"
else
  echo "warning: zstd-sysのcpu.hが想定と異なるため、差し替えを行いません" >&2
fi

cargo xwin build --release --locked --lib "$@"

dll="$root/ghost/master/target/i686-pc-windows-msvc/release/haine.dll"

# crt-staticが効いていれば、CRTのDLLには依存しない
imports="$(llvm-readobj --coff-imports "$dll")"
if grep -qiE 'Name: (vcruntime|msvcp|ucrtbase|api-ms-win-crt-)' <<< "$imports"; then
  echo "error: CRTが静的リンクされていません: $dll" >&2
  exit 1
fi
echo "ビルド完了: $dll"

if $copy; then
  # リンク先を書き換えないよう、いったん削除してからコピーする
  cp -v --remove-destination --no-preserve=mode "$dll" "$root/ghost/master/haine.dll"
fi

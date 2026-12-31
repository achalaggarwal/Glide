#!/bin/bash
# Build the pinned offline recognizer for both slices of the macOS app.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD/.build/tinyasr"
source_dir="$root/source"
revision=c2e03f26442ab2e4b9e14c3919a85eede2f86d84
mkdir -p "$root/include" "$root/models"
if [[ ! -d "$source_dir/.git" ]]; then
    git init -q "$source_dir"
    git -C "$source_dir" remote add origin https://github.com/dkaraush/tinyasr.git
    git -C "$source_dir" config remote.origin.promisor true
    git -C "$source_dir" config remote.origin.partialclonefilter blob:none
fi
cd "$source_dir"
if [[ "$(git rev-parse --verify HEAD 2>/dev/null || true)" != "$revision" ]]; then
    # Fetch just the code and two required files out of the full model collection.
    git sparse-checkout set --no-cone '/src/' '/include/' '/Cargo.toml' '/LICENSE' '/README.md' \
        '/models/en-ru-uk.tzf.gz' '/models/silero_vad.onnx.gz'
    git fetch --depth=1 --filter=blob:none origin "$revision"
    git checkout --detach "$revision"
fi
git diff --quiet "$revision" -- || { echo "Modified TinyASR sources in $source_dir" >&2; exit 1; }
shasum -a 256 -c - <<'CHECKSUMS'
5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53  models/en-ru-uk.tzf.gz
4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13  models/silero_vad.onnx.gz
CHECKSUMS
for model in en-ru-uk.tzf silero_vad.onnx; do
    gzip -dc "models/$model.gz" > "$root/models/$model"
done

# Homebrew's host-only rustc can otherwise shadow rustup's cross toolchain.
if command -v rustup >/dev/null && toolchain_cargo="$(rustup which cargo 2>/dev/null)"; then
    export PATH="$(dirname "$toolchain_cargo"):$PATH"
fi
for target in aarch64-apple-darwin x86_64-apple-darwin; do
    if ! test -d "$(rustc --print target-libdir --target "$target")"; then
        echo "Missing Rust target. Run rustup target add $target and try again." >&2
        exit 1
    fi
done
export MACOSX_DEPLOYMENT_TARGET=14.0
export CARGO_TARGET_DIR="$root/target"
export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=$HOME=~"$'\x1f'"--remap-path-prefix=$source_dir=tinyasr"
slices=()
for target in aarch64-apple-darwin x86_64-apple-darwin; do
    cargo build --offline --lib --release --features c-api --target "$target"
    slices+=("$CARGO_TARGET_DIR/$target/release/libtinyasr.a")
done
lipo -create "${slices[@]}" -output "$root/libtinyasr.a"
install -m 644 include/tinyasr.h "$root/include/"
echo 'module CTinyASR { header "tinyasr.h" link "tinyasr" export * }' > "$root/include/module.modulemap"

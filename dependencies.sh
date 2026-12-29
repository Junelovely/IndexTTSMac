#!/bin/bash
set -euo pipefail
C="${C:-$HOME/Library/Caches/IndexTTSMacSource}"
mkdir -p "$C"
cd "$C"
archive() {
  local dest=$1 repo=$2 ref=$3 sha=$4
  local blob="$C/$ref.tar.gz"
  if [[ ! -f "$blob" ]]; then
    curl --retry 4 -fLsS "https://codeload.github.com/$repo/tar.gz/$ref" -o "$blob.part"
    mv "$blob.part" "$blob"
  fi
  echo "$sha  $blob" | shasum -a 256 --check || {
    echo "Remove the invalid archive and retry: $blob" >&2
    exit 1
  }
  if [[ ! -f "$dest/.revision-$ref" ]]; then
    mkdir -p "$dest"
    tar -xzf "$blob" --strip-components=1 -C "$dest"
    touch "$dest/.revision-$ref"
  fi
}
archive upstream chenlu-hung/indextts2-mlx a1cd1cd7c52e0930e7cf5c55f4fe910167e2c51e 74f9befc052e6628a8419654f98316f925a627a04600c9ee98b2edda922f66d0
archive mlx-swift ml-explore/mlx-swift 0bb916c67f4b9e5c682cbe02a42c701c93ab5021 880314c369a76f6e0a95a005f52012f3524541863e194e998f0616942f8b2607
archive mlx-swift/Source/Cmlx/mlx ml-explore/mlx ce45c52505c8158ea48d2a54e8caae05efd86bfe cdcdb14c78ce28ef042705a6c88f6cdbf4e4b4f5da6b2281dde64fa6e1c3c23a
archive mlx-swift/Source/Cmlx/mlx-c ml-explore/mlx-c 0726ca922fc902c4c61ef9c27d94132be418e945 fb8412ce060e0584873d3398c8ad0dd3785b03236cec2488023a7f94451d559c
archive swift-numerics apple/swift-numerics 1.1.1 0453ce2f4cb52f0298b15099ef556a0d285cdbeb204b73cd41056e013b30c360
archive swift-argument-parser apple/swift-argument-parser 1.6.1 d2fbb15886115bb2d9bfb63d4c1ddd4080cbb4bfef2651335c5d3b9dd5f3c8ba
sed -i '' -E 's|\.package\(url: "https://github.com/apple/(swift-[a-z-]+)", from: "1.0.0"\)|.package(path: "../\1")|' mlx-swift/Package.swift

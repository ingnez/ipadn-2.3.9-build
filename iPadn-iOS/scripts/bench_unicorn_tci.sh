#!/bin/bash
# F3 decision data: is the Unicorn TCI interpreter slower when built with -Os?
# Builds the same pinned Unicorn commit three ways for the macOS arm64 host
# (same CPU family as iPhone; absolute speed differs, the ratio is what counts):
#   master   Release defaults, the flags master ships (-O3 from CMAKE_C_FLAGS_RELEASE)
#   branch   the flags this branch ships (-Os in CMAKE_C_FLAGS, Release)
#   os       -Os forced through CMAKE_C_FLAGS_RELEASE, so it is the last -O
# prints the -O flags each build really compiled tci.c with, the __TEXT size,
# and ten runs of scripts/bench_unicorn_tci.c per build with the median.
set -euo pipefail

TCI_COMMIT="53471ef9cf480fab094bf13db3e5d2f9e2c30dc5"
RUNS="${RUNS:-10}"
LOOP="${LOOP:-20000000}"
STRAIGHT="${STRAIGHT:-10}"
project_root="$(cd "$(dirname "$0")/.." && pwd)"
work="$project_root/build/unicorn-bench"
rm -rf "$work"; mkdir -p "$work"; cd "$work"

git clone --no-checkout --filter=blob:none https://github.com/Naville/unicorn.git unicorn
git -C unicorn checkout --detach "$TCI_COMMIT"

common=(-DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DUNICORN_ARCH=x86
        -DUNICORN_INTERPRETER=ON -DUNICORN_BUILD_TESTS=OFF -DUNICORN_INSTALL=OFF
        -DCMAKE_EXPORT_COMPILE_COMMANDS=ON -DCMAKE_OSX_ARCHITECTURES=arm64)

build() {
  local name="$1"; shift
  cmake -S unicorn -B "build-$name" "${common[@]}" "$@" > "cmake-$name.log"
  grep -Eq '^UNICORN_INTERPRETER:BOOL=ON$' "build-$name/CMakeCache.txt"
  cmake --build "build-$name" --parallel 4 > "make-$name.log"
  local flags
  flags=$(jq -r '[.[] | select(.file | endswith("tcg/tci.c"))][0].command' "build-$name/compile_commands.json" \
          | tr ' ' '\n' | grep -E '^-O[0-3sz]?$' | tr '\n' ' ' || true)
  echo "flags[$name] tci.c: ${flags:-none}"
  echo "text[$name] $(size -m "build-$name/libunicorn.a" 2>/dev/null | awk '/Section __text:/ {s+=$3} END {print s}') bytes (__text, all objects)"
  echo "archive[$name] $(stat -f %z "build-$name/libunicorn.a") bytes"
  xcrun clang -O2 -I unicorn/include "$project_root/scripts/bench_unicorn_tci.c" \
    "build-$name/libunicorn.a" -lpthread -lm -o "bench-$name"
}

build master
build branch -DCMAKE_C_FLAGS="-Os -ffunction-sections -fdata-sections"
build os -DCMAKE_C_FLAGS_RELEASE="-Os -DNDEBUG" -DCMAKE_C_FLAGS="-ffunction-sections -fdata-sections"

# Warm-up, then interleave the builds so a noisy neighbour hits all of them.
for name in master branch os; do "./bench-$name" 100000 1 > /dev/null; done
for i in $(seq 1 "$RUNS"); do
  for name in master branch os; do
    line=$("./bench-$name" "$LOOP" "$STRAIGHT")
    echo "run[$name] $i $line"
    echo "$line" >> "results-$name.txt"
  done
done

median() { sort -n | awk '{a[NR]=$1} END {if (NR % 2) print a[(NR+1)/2]; else printf "%.1f\n", (a[NR/2]+a[NR/2+1])/2}'; }
for name in master branch os; do
  loop=$(sed -E 's/.*loop_ms=([0-9.]+).*/\1/' "results-$name.txt" | median)
  straight=$(sed -E 's/.*straight_ms=([0-9.]+).*/\1/' "results-$name.txt" | median)
  echo "median[$name] loop_ms=$loop straight_ms=$straight"
done
checksums=$(sed -E 's/.*rax=([0-9a-f]+).*/\1/' results-*.txt | sort -u | wc -l | tr -d ' ')
echo "distinct checksums across builds: $checksums (must be 1)"
[ "$checksums" = "1" ]

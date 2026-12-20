#!/usr/bin/env bash
# Build skript projektu:
#
#   ./build.sh                  přeloží kompilátor shaderů, všechny shadery a všechny příklady do build/
#   ./build.sh run <příklad>    navíc spustí zadaný příklad, např. `./build.sh run 00_smoke_test`
#   ./build.sh clean            smaže vše, co build vytvořil
#
# Shadery píšeme v jazyce NOSL (soubory `examples/<příklad>/shaders/*.nosl`). Kompilátor NOSL z no_gfx z každého
# souboru vyrobí SPIR-V soubory `*.vert.spv`, `*.frag.spv`, případně `*.comp.spv`. Ty si pak příklad vloží do svého
# spustitelného souboru pomocí `#load`, proto se shadery musí překládat před příklady.

# Bash 3.2, který je v macOS, nestačí: kvůli `set -u` by hlásil chybu při rozbalení prázdného pole.
if [ "${BASH_VERSINFO[0]}" -lt 4 ] || { [ "${BASH_VERSINFO[0]}" -eq 4 ] && [ "${BASH_VERSINFO[1]}" -lt 4 ]; }; then
    echo "Error: bash 4.4 or newer is required (on macOS: brew install bash), this is $BASH_VERSION" >&2
    exit 1
fi

set -euo pipefail
shopt -s nullglob

cd "$(dirname "$0")"

no_gfx=third_party/no_gfx
out=build
shader_compiler=$out/nosl
# Knihovna VMA (alokátor paměti pro Vulkan) se na macOS překládá lokálně ze zdrojáku v `third_party/vma`,
# protože no_gfx pro macOS nepřibaluje předpřeloženou verzi.
vma_lib=$no_gfx/gpu/vma/libvma_macosx_ARM64.a

fail() {
    echo "Error: $*" >&2
    exit 1
}

# Vypíše příkaz a spustí ho. Když příkaz selže, `set -e` ukončí celý skript.
run() {
    echo "$*"
    "$@"
}

command=${1:-build}
example_to_run=
case $command in
    build)
        ;;
    run)
        if [ $# -lt 2 ]; then
            fail "Usage: ./build.sh run <example>"
        fi
        example_to_run=$2
        ;;
    clean)
        rm -rf "$out" "$vma_lib"
        rm -f examples/*/shaders/*.spv
        echo "Clean done."
        exit 0
        ;;
    *)
        fail "Unknown command '$command'. Available commands: build, run <example>, clean"
        ;;
esac

# Seznam příkladů: každý podadresář `examples/`, který obsahuje alespoň jeden .odin soubor.
examples=()
for dir in examples/*/; do
    dir=${dir%/}
    odin_files=("$dir"/*.odin)
    if [ ${#odin_files[@]} -gt 0 ]; then
        examples+=("${dir#examples/}")
    fi
done

if [ -n "$example_to_run" ]; then
    found=
    for example in "${examples[@]}"; do
        if [ "$example" = "$example_to_run" ]; then
            found=1
        fi
    done
    if [ -z "$found" ]; then
        fail "Example '$example_to_run' does not exist. Available examples: ${examples[*]}"
    fi
fi

mkdir -p "$out"

# Na macOS bereme z Homebrew Vulkan loader, ovladač KosmicKrisp (balíček mesa), hlavičky Vulkanu pro překlad VMA
# a knihovny glslang pro kompilátor shaderů. Postup instalace je v docs/instalace.md.
extra_linker_flags=()
if [ "$(uname)" = Darwin ]; then
    homebrew=/opt/homebrew
    if [ ! -f "$homebrew/include/vulkan/vulkan.h" ]; then
        fail "Vulkan headers not found in $homebrew/include. Install the packages listed in docs/instalace.md."
    fi
    extra_linker_flags=("-extra-linker-flags:-L$homebrew/lib")

    if [ ! -f "$vma_lib" ]; then
        echo "Building VMA for macOS"
        mkdir -p "$out/vma"
        printf '%s\n' \
            '#define VMA_VULKAN_VERSION 1003000' \
            '#define VMA_STATIC_VULKAN_FUNCTIONS 0' \
            '#define VMA_DYNAMIC_VULKAN_FUNCTIONS 0' \
            '#define VMA_IMPLEMENTATION' \
            '#include "vk_mem_alloc.h"' \
            > "$out/vma/vk_mem_alloc.cpp"
        run clang++ -std=c++17 -O2 -fPIC -stdlib=libc++ -DNDEBUG -w -Ithird_party/vma "-I$homebrew/include" \
            -c "$out/vma/vk_mem_alloc.cpp" -o "$out/vma/vk_mem_alloc.o"
        run ar rcs "$vma_lib" "$out/vma/vk_mem_alloc.o"
    fi
fi

# 1. Kompilátor shaderů NOSL.
run odin build "$no_gfx/gpu_compiler" "-out:$shader_compiler" "${extra_linker_flags[@]}"

# 2. Shadery. Parametr -out udává jen předponu, kompilátor sám přidá `.vert.spv`, `.frag.spv` atd.
for shader in examples/*/shaders/*.nosl; do
    run "$shader_compiler" "$shader" "-out:${shader%.nosl}.spv"
done

# 3. Příklady.
for example in "${examples[@]}"; do
    run odin build "examples/$example" "-out:$out/$example" -debug -vet \
        "${extra_linker_flags[@]}"
done

echo "Build done."

if [ -n "$example_to_run" ]; then
    run "./$out/$example_to_run"
fi

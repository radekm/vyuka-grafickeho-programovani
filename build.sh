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
        if [ ! -f "examples/$example_to_run/main.odin" ]; then
            fail "Example '$example_to_run' does not exist (examples/$example_to_run/main.odin not found)"
        fi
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

mkdir -p "$out"

# Na macOS bereme z Homebrew Vulkan loader, ovladač KosmicKrisp (balíček mesa), hlavičky Vulkanu pro překlad VMA
# a knihovny glslang pro kompilátor shaderů. Postup instalace je v docs/instalace.md.
# Proměnnou předáváme bez uvozovek, aby se na Linuxu prázdná hodnota rozbalila na nic.
extra_linker_flags=
if [ "$(uname)" = Darwin ]; then
    homebrew=/opt/homebrew
    if [ ! -f "$homebrew/include/vulkan/vulkan.h" ]; then
        fail "Vulkan headers not found in $homebrew/include. Install the packages listed in docs/instalace.md."
    fi
    extra_linker_flags=-extra-linker-flags:-L$homebrew/lib

    if [ ! -f "$vma_lib" ]; then
        echo "Building VMA for macOS"
        # Hlavičkový soubor VMA obsahuje i implementaci, kterou zapne makro VMA_IMPLEMENTATION.
        run clang++ -x c++ -std=c++17 -O2 -fPIC -stdlib=libc++ -DNDEBUG -w \
            -DVMA_IMPLEMENTATION -DVMA_VULKAN_VERSION=1003000 \
            -DVMA_STATIC_VULKAN_FUNCTIONS=0 -DVMA_DYNAMIC_VULKAN_FUNCTIONS=0 \
            "-I$homebrew/include" -c third_party/vma/vk_mem_alloc.h -o "$out/vk_mem_alloc.o"
        run ar rcs "$vma_lib" "$out/vk_mem_alloc.o"
    fi
fi

# 1. Kompilátor shaderů NOSL.
run odin build "$no_gfx/gpu_compiler" "-out:$shader_compiler" $extra_linker_flags

# 2. Shadery. Parametr -out udává jen předponu, kompilátor sám přidá `.vert.spv`, `.frag.spv` atd.
for shader in examples/*/shaders/*.nosl; do
    run "$shader_compiler" "$shader" "-out:${shader%.nosl}.spv"
done

# 3. Příklady. Příkladem je každý podadresář `examples/`, který obsahuje `main.odin`.
for main in examples/*/main.odin; do
    example_dir=${main%/main.odin}
    run odin build "$example_dir" "-out:$out/${example_dir#examples/}" -debug -vet $extra_linker_flags
done

echo "Build done."

if [ -n "$example_to_run" ]; then
    run "./$out/$example_to_run"
fi

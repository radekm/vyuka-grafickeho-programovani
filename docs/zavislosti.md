# Závislosti v repozitáři

Kód cizích knihoven, který je zkopírovaný přímo v repozitáři (adresář `third_party/`). Ostatní závislosti
(Odin, SDL3, Vulkan SDK) se instalují zvlášť, viz [instalace.md](instalace.md).

## no_gfx (`third_party/no_gfx/`)

Grafické API, na kterém stojí celá učebnice: <https://github.com/leotmp/no_gfx_api>, licence MIT.

- Verze: commit `007e08ef5917dce7908cc73501794d3fecbb1690` z 12. 12. 2026.
- Zkopírované adresáře: `gpu/` (samotné API, včetně vazeb na knihovnu VMA v `gpu/vma/`) a `gpu_compiler/` (kompilátor
  shaderů NOSL včetně přeložených knihoven glslang pro Linux).
- Vynechané soubory: přeložené knihovny pro Windows (`*.lib`), protože Windows nepoužíváme.
- Lokální úpravy:
  - `gpu_compiler/glslang_odin/glslang.odin`: přidaná větev pro macOS, která linkuje glslang a SPIRV-Tools
    z Homebrew (no_gfx podporuje kompilátor jen na Windows a Linuxu).
  - `gpu_compiler/codegen.odin`: odstraněný cyklus, kvůli kterému se příkazy v bloku `else { ... }` vygenerovaly
    dvakrát, a proto se i dvakrát provedly.
  - `gpu_compiler/codegen.odin`: typy z modulu připojeného pomocí `#import` se deklarují před hlavním souborem a každý
    jen jednou. Bez toho nešlo v hlavním souboru použít strukturu z modulu jako parametr funkce.
  - `gpu_compiler/codegen.odin`, `parser.odin` a `semantics.odin`: proměnné se v GLSL deklarují tam, kde jsou v NOSL,
    a ne na začátku bloku. Každá proměnná bez počáteční hodnoty je díky tomu nulová (dřív jen na nejvyšší úrovni funkce)
    a vnější proměnná stejného jména je vidět až do deklarace vnitřní. Nulují se i globální proměnné a struktury
    s výplní nebo ukazateli. Blok `else` má vlastní proměnné, dřív patřily do okolního bloku.

### Aktualizace

Aktualizace no_gfx vždy jako samostatný pull request:

1. Nahradit `gpu/` a `gpu_compiler/` novou verzí (bez souborů `*.lib`).
2. Znovu provést lokální úpravy uvedené výše.
3. Aktualizovat commit v tomto souboru.
4. Přeložit a vyzkoušet všechny příklady.

## VMA (`third_party/vma/`)

Vulkan Memory Allocator <https://github.com/GPUOpen-LibrariesAndSDKs/VulkanMemoryAllocator>, verze 3.3.0, licence MIT.
Používá ho no_gfx pro správu paměti GPU. no_gfx obsahuje jen vazby pro Odin a přeloženou knihovnu pro Linux.
Na macOS ji build skript přeloží z hlavičkového souboru `vk_mem_alloc.h` do
`third_party/no_gfx/gpu/vma/libvma_macosx_ARM64.a` (soubor není v gitu).

# Instalace a překlad

Příklady potřebují počítač s Vulkanem 1.3 a rozšířením `VK_EXT_shader_object`. Hlavní platformou je macOS na Apple
Silicon, záložní Linux s grafickou kartou NVIDIA, AMD nebo Intel.

## macOS (Apple Silicon)

### 1. Nástroje Xcode

```sh
xcode-select --install
```

Odin je potřebuje k linkování a build skript jimi na macOS překládá knihovnu VMA (`clang++`, `ar`).

### 2. Odin

Stáhněte z [vydání Odinu](https://github.com/odin-lang/Odin/releases) archiv `odin-macos-arm64-dev-2026-12` (nebo
novější), rozbalte ho a přidejte adresář s programem `odin` do `PATH`. Ověření:

```sh
odin version
```

### 3. Knihovny z Homebrew

Všechno ostatní nainstalujeme přes [Homebrew](https://brew.sh/):

```sh
brew install bash sdl3 vulkan-tools mesa vulkan-extensionlayer
```

- `bash`: build skript potřebuje bash 4.4 nebo novější, macOS má v systému jen starý bash 3.2.
- `sdl3`: okno a vstup z klávesnice a myši (`vendor:sdl3`).
- `mesa`: obsahuje ovladač **KosmicKrisp**, který Vulkan překládá na Apple Metal. macOS vlastní ovladač pro Vulkan
  nemá. Jako závislost se stáhne i `glslang`, který potřebuje kompilátor shaderů NOSL.
- `vulkan-extensionlayer`: obsahuje vrstvu `VK_LAYER_KHRONOS_shader_object`, která doplňuje rozšíření
  `VK_EXT_shader_object`. no_gfx ho nutně potřebuje, ale KosmicKrisp ho sám neumí. no_gfx vrstvu zapne automaticky.
- `vulkan-tools`: program `vulkaninfo`, který vypíše, co ovladač umí. Jako závislosti se stáhnou Vulkan loader
  (`libvulkan.1.dylib`, přes který program mluví s ovladačem) a hlavičky Vulkanu (build skript s nimi překládá
  knihovnu VMA).

Doporučené jsou ještě validační vrstvy, které při ladění hlásí chyby v používání Vulkanu:

```sh
brew install vulkan-validationlayers
```

### 4. Nastavení prostředí

Přidejte do `~/.zshrc`:

```sh
export DYLD_FALLBACK_LIBRARY_PATH="/opt/homebrew/lib:/usr/local/lib:/usr/lib"
```

Proměnná přidá `/opt/homebrew/lib` mezi adresáře, kde macOS hledá knihovny, které program
  načítá za běhu jen podle jména: Vulkan loader a knihovny vrstev. Poslední dvě cesty jsou výchozí hodnota, proto
  se musí uvést znovu.

Pak otevřete nový terminál. Kontrola, že ovladač funguje:

```sh
vulkaninfo --summary
```

Ve výpisu by mělo být zařízení s ovladačem KosmicKrisp a `apiVersion` alespoň 1.3. Vulkan loader najde ovladač
sám. Pokud by ve výpisu byl místo KosmicKrisp jiný ovladač (například MoltenVK), vyberte KosmicKrisp ručně:

```sh
export VK_DRIVER_FILES="/opt/homebrew/opt/mesa/share/vulkan/icd.d/kosmickrisp_mesa_icd.aarch64.json"
```

Build skript i příklady počítají s Homebrew ve výchozím umístění `/opt/homebrew`.

## Linux

1. Odin: archiv `odin-linux-amd64-dev-2026-12` z [vydání Odinu](https://github.com/odin-lang/Odin/releases),
   rozbalit a přidat do `PATH`. Odin potřebuje `clang`.
2. Ovladač grafické karty s podporou Vulkanu 1.3 (u NVIDIA proprietární ovladač, u AMD a Intel Mesa).
3. SDL3: z balíčků distribuce (např. `libsdl3-dev`), nebo přeložit ze
   [zdrojáků](https://github.com/libsdl-org/SDL).
4. Doporučeno: Vulkan SDK nebo balíček `vulkan-validationlayers` kvůli validačním vrstvám a `vulkan-tools`
   kvůli programu `vulkaninfo`.

Kompilátor shaderů i knihovna VMA jsou pro Linux už přeložené přímo v repozitáři.

## Překlad a spuštění

Příkazy spouštějte v kořeni repozitáře:

```sh
./build.sh                      # přeloží kompilátor shaderů, shadery a všechny příklady do build/
./build.sh run 00_smoke_test    # přeloží vše a spustí příklad 00_smoke_test
./build.sh clean                # smaže výsledky překladu
```

Při prvním překladu na macOS se navíc přeloží knihovna VMA, takže první build trvá déle.

### Ověření instalace

Spusťte:

```sh
./build.sh run 00_smoke_test
```

Mělo by se otevřít okno s barevným trojúhelníkem (rohy červený, zelený a modrý, barvy uvnitř plynule přecházejí)
na šedém pozadí, které pomalu mění jas. Okno zavřete obvyklým způsobem.

Varování `Vulkan validation layers were not found` znamená, že chybí validační vrstvy. Program poběží, jen
při chybách nedostanete podrobné hlášky. Na macOS je dodává balíček `vulkan-validationlayers`.

### Časté potíže

- **`Vulkan headers not found`**: chybí balíček `vulkan-headers` (macOS, krok 3, normálně se stáhne s `vulkan-tools`).
- **`Cannot load libvulkan.1.dylib`**, **`runtime assertion: did_load`** nebo **`ERROR_LAYER_NOT_PRESENT`**:
  macOS nenašlo knihovnu z Homebrew, není nastavená `DYLD_FALLBACK_LIBRARY_PATH` (krok 4).
- **`missing the following critical Vulkan extensions: VK_EXT_shader_object`**: chybí balíček
  `vulkan-extensionlayer` (krok 3).
- **`library 'SDL3' not found`**: chybí balíček `sdl3`.
- **`gpu.init failed`** s jinou hláškou: ovladač nepodporuje Vulkan 1.3 nebo se nenačetl vůbec. Na macOS
  zkontrolujte, že se používá KosmicKrisp (krok 4). Pomůže výpis `vulkaninfo --summary`.

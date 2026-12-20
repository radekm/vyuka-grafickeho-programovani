# Kapitola 0: Úvod

Tahle učebnice vás naučí programovat grafiku na moderních grafických kartách. Předpokládá, že umíte jazyk Odin
a násobit matice. Nepředpokládá žádnou znalost OpenGL, Vulkanu, DirectX, Metalu ani shaderů. Všechno, co budeme
potřebovat, vysvětlíme od začátku.

V této kapitole ještě nebudeme psát kód. Vysvětlíme si:

1. co je GPU a proč se programuje jinak než CPU,
2. jak GPU zhruba kreslí obrázek,
3. k čemu je grafické API a proč jsou dnešní API tak složitá,
4. proč používáme knihovnu no_gfx,
5. co je potřeba nainstalovat a jak ověřit, že všechno funguje.

## 0.1 GPU není rychlejší CPU

Procesor (CPU) i grafická karta (GPU) jsou čipy, které vykonávají program. Každý je ale postavený pro jiný druh
práce.

![Schéma CPU a GPU](obrazky/00-cpu-gpu.svg)

*Oranžově: řídicí logika, která rozhoduje, co se bude dít dál. Zeleně: výpočetní jednotky (ALU), které skutečně
počítají. Modře: rychlá vyrovnávací paměť (cache).*

**CPU** má několik málo jader (MacBook Air M3 jich má 8). Každé jádro je velmi chytré: velká část čipu se stará
o to, aby jedno vlákno programu běželo co nejrychleji. Jádro odhaduje, kam program skočí (predikce skoků), vykonává
instrukce mimo pořadí, když na sebe nečekají, a velká cache skrývá, jak pomalá je hlavní paměť. CPU je
optimalizované na **latenci**: aby jedna konkrétní úloha skončila co nejdřív.

**GPU** jde na to obráceně. Obsahuje tisíce jednoduchých výpočetních jednotek (GeForce RTX 3060 jich má 3584,
GPU v M3 přibližně tisíc) a jen málo řídicí logiky. Jedno vlákno na GPU běží mnohem pomaleji než na CPU, ale vláken
běží obrovské množství současně. GPU je optimalizované na **propustnost**: aby za sekundu udělalo co nejvíc práce
celkem, i když každá jednotlivá část trvá déle.

### Proč se to grafice hodí

Okno o velikosti 1920 × 1080 pixelů má přes dva miliony pixelů. Má-li se obraz překreslovat 60krát za sekundu, je
to přes 120 milionů pixelů za sekundu, a u každého pixelu se typicky počítá osvětlení, čte se z textur a podobně.
Důležité je, že **pixely na sobě nezávisí**: barvu jednoho pixelu lze spočítat, aniž bychom znali barvu sousedního.
Stejně tak lze nezávisle přepočítat polohu každého z milionu bodů 3D modelu. Taková práce se dá rozdělit mezi tisíce
vláken, a přesně na to je GPU stavěné.

### Jak GPU vlákna doopravdy běží

Řídicí logiky je na GPU málo, a proto ji sdílí víc vláken. Vlákna jsou seskupená do skupin po 32 (NVIDIA tomu říká
*warp*, AMD *wave*, Apple *SIMD-group*) a celá skupina vykonává **tutéž instrukci najednou**, každé vlákno na svých
datech. Z toho plynou dvě věci, které budou později důležité:

- **Větvení je drahé, pokud se vlákna rozejdou.** Když v `if` půlka skupiny půjde jednou větví a půlka druhou,
  GPU vykoná obě větve postupně a vlákna, kterých se větev netýká, mezitím čekají. Když se všechna vlákna skupiny
  rozhodnou stejně, nic se neztrácí.
- **Čekání na paměť se skrývá přepínáním.** Čtení z paměti trvá stovky taktů. Místo velké cache má GPU rozpracovaných
  mnoho skupin vláken najednou. Když jedna skupina čeká na data, GPU okamžitě počítá s jinou. Proto GPU potřebuje
  hodně práce najednou; s několika vlákny by většinu času stálo.

### Program pro GPU: shader

Program, který běží na GPU, se nazývá **shader**. Název je historický (původně šlo jen o výpočet stínování, anglicky
*shading*), dnes se tak říká jakémukoli programu pro GPU. Shader píšeme jako funkci, která zpracuje **jeden** prvek,
třeba jeden pixel nebo jeden bod modelu. GPU ji pak spustí pro všechny prvky paralelně. Shadery se píšou ve
speciálních jazycích; my budeme používat jazyk NOSL, který se naučíme v kapitole 2.

### CPU a GPU pracují souběžně

GPU je samostatné zařízení. Náš program běží na CPU a GPU jen posílá práci:

1. CPU připraví data a uloží je do paměti, kterou vidí GPU.
2. CPU zapíše seznam příkazů (nakresli tohle, spusť tamten výpočet) do **command bufferu**.
3. CPU command buffer odešle do **fronty** GPU a **hned pokračuje** dál, nečeká na výsledek.
4. GPU příkazy z fronty postupně vykonává, typicky o jeden až dva snímky později.

Díky tomu pracují oba čipy zároveň: zatímco GPU kreslí snímek 10, CPU už připravuje snímek 11. Cenou je, že musíme
hlídat, kdo na koho čeká. CPU například nesmí přepsat data, která GPU ještě čte. K tomu slouží **semafory**, které
poznáme v kapitole 1.

Pokud jde o paměť: samostatná grafická karta, jako RTX 3060, má vlastní paměť (12 GB), ke které má velmi rychlý
přístup, a s CPU ji spojuje sběrnice PCI Express. Apple M3 má **sjednocenou paměť** (unified memory), kterou CPU
i GPU sdílí. Rozdíly mezi těmito případy probereme v kapitole 3.

## 0.2 Jak GPU kreslí

Většina grafiky v reálném čase (hry, uživatelská rozhraní, CAD) stojí na **rasterizaci**. Všechno, co se kreslí, je
poskládané z trojúhelníků. Krychle má 12 trojúhelníků, postava ve hře desítky tisíc. Trojúhelník je zadaný třemi
**vrcholy** (anglicky *vertex*, množné číslo *vertices*). GPU s nimi pracuje v několika krocích:

```mermaid
flowchart LR
    A["vrcholy<br/>(data v paměti)"] --> B["vertex shader<br/>(náš program)"]
    B --> C["rasterizace<br/>(pevně v hardwaru)"]
    C --> D["fragment shader<br/>(náš program)"]
    D --> E["obrázek<br/>(textura)"]
    E --> F["okno na<br/>obrazovce"]
```

1. **Vertex shader** se spustí pro každý vrchol a spočítá, kam na obrazovce vrchol padne. Tady se z 3D scény
   a polohy kamery stane 2D obrázek; k tomu slouží matice, které poznáme v kapitolách 4 a 6.
2. **Rasterizace** zjistí, které pixely trojúhelník na obrazovce zakrývá. Tento krok je v hardwaru napevno
   a neprogramujeme ho.
3. **Fragment shader** se spustí pro každý zakrytý pixel a spočítá jeho barvu: třeba podle textury a světel.
4. Výsledné barvy se zapíšou do **textury**, tedy obrázku v paměti GPU. Hotový obrázek se pak zobrazí v okně.

Tohle všechno si vyzkoušíme v kapitole 2 na prvním trojúhelníku. GPU umí kromě kreslení i obecné výpočty, k tomu
slouží **compute shadery** (kapitola 10).

## 0.3 K čemu je grafické API

Náš program nemůže ovládat GPU přímo. Každá grafická karta funguje trochu jinak a podrobnosti výrobci obvykle
nezveřejňují. S hardwarem mluví **ovladač** (driver) od výrobce. **Grafické API** je dohodnuté rozhraní mezi
programem a ovladačem: sada funkcí pro

- alokaci paměti, kterou vidí GPU,
- nahrání shaderů,
- zápis příkazů do command bufferů a jejich odeslání do fronty,
- synchronizaci mezi CPU a GPU,
- zobrazení výsledku v okně.

### Stručná historie

**OpenGL** (1992) a starší **Direct3D** skrývaly téměř všechno. Program jen nastavoval stav („teď kresli touto
texturou") a ovladač za jeho zády odhadoval, co program chce, kdy může začít kreslit, co si musí pohlídat a kdy co
zkopírovat. Pro začátečníka pohodlné, ale ovladače byly obrovské a nevyzpytatelné: program občas záhadně zpomalil,
protože ovladač zrovna musel něco přepočítat.

Proto vznikla **explicitní** API: **Metal** (Apple, 2014), **DirectX 12** (Microsoft, 2015) a **Vulkan** (Khronos,
2016), později **WebGPU** pro prohlížeče. V nich program sám řídí paměť, synchronizaci i to, kdy se co připraví.
Ovladač je tenčí a výkon předvídatelný.

Tato API ale navrhovali pro grafické karty, které byly aktuální kolem roku 2012. Ty měly různá omezení a API musela
pokrýt všechny najednou. Proto se v nich setkáte s pojmy jako *descriptor sety* (jak shaderu zpřístupnit data),
*pipeline state objekty* (předem „zapečená" kombinace shaderů a nastavení), *vertex input layouty* (popis formátu
vrcholů pro speciální hardware), *layouty obrázků* a mnoha druhy bufferů. Jen nakreslit jeden trojúhelník ve Vulkanu
znamená napsat kolem tisíce řádků kódu.

Dnešní grafické karty tato omezení většinou nemají. Shader umí pracovat s obyčejnými 64bitovými **ukazateli** do
paměti GPU, umí sáhnout na libovolnou texturu podle čísla a cache jsou propojené tak, že většina ruční synchronizace
není potřeba. Velká část složitosti dnešních API tak slouží hardwaru, který už se skoro nepoužívá.

## 0.4 Proč no_gfx

V prosinci 2025 vydal Sebastian Aaltonen, zkušený vývojář grafických enginů, článek
[No Graphics API](https://www.sebastianaaltonen.com/blog/no-graphics-api/). Rozebírá v něm, proč jsou současná API
složitá, a navrhuje, jak by mohlo vypadat API stavěné jen pro moderní hardware. Hlavní myšlenky:

- Paměť GPU se alokuje jedinou funkcí podobnou `malloc`. Výsledkem je ukazatel, přes který CPU zapisuje data přímo,
  a odpovídající ukazatel pro GPU.
- Každé kreslení dostane **jeden ukazatel** na data, jejichž strukturu si určí program. Shader si přes něj přečte, co
  potřebuje, a to včetně dalších ukazatelů.
- Vrcholy jsou obyčejné pole struktur v paměti, žádné zvláštní formáty.
- Textury jsou jen čísla (indexy) do jedné velké tabulky.
- Synchronizace se popisuje hrubě: „tahle fáze práce musí skončit, než začne tamta", ne pro každý obrázek zvlášť.

[no_gfx](https://github.com/leotmp/no_gfx_api) je knihovna v Odinu, která tento návrh implementuje nad Vulkanem 1.3.
Jde dokonce ještě dál než článek a pipeline state objekty odstraňuje úplně. Program pak jen řekne, které shadery
chce použít. Následující tabulka ukazuje, co se ze zmíněných konceptů stane (podrobnosti později v učebnici):

| Klasická API (Vulkan, DirectX 12, Metal) | no_gfx |
|---|---|
| buffery, typy paměti, mapování paměti | `gpu.mem_alloc` nebo `gpu.arena_alloc` vrátí dvojici ukazatelů pro CPU a pro GPU |
| descriptor sety, bind groups, push constants | jeden ukazatel na data předaný každému kreslení |
| vertex input layout | shader čte pole struktur přes ukazatel |
| pipeline state objekty | `gpu.cmd_set_shaders` a pár funkcí pro nastavení hloubky, průhlednosti apod. |
| přiřazování textur shaderům | tabulka textur, textura je index do ní |
| bariéry pro každý zdroj a layouty obrázků | `gpu.cmd_barrier(před, po)` mezi fázemi práce |
| fence a binární semafory | semafor jako 64bitové počítadlo |

Pro představu, jak to vypadá v kódu, ukázka z programu `examples/00_smoke_test/main.odin`, který spustíme na konci
kapitoly. Program alokuje paměť pro tři vrcholy trojúhelníku a CPU do ní rovnou zapíše jejich polohy a barvy:

```odin
verts := gpu.arena_alloc(&arena, Vertex, 3)
verts.cpu[0] = {pos = {-0.5, 0.5, 0}, color = {1, 0, 0}}
verts.cpu[1] = {pos = {0, -0.5, 0}, color = {0, 1, 0}}
verts.cpu[2] = {pos = {0.5, 0.5, 0}, color = {0, 0, 1}}
```

`verts.cpu` je obyčejný odinovský slice, do kterého zapisuje CPU. `verts.gpu.ptr` je adresa téže paměti, jak ji vidí
GPU. Tu program uloží do struktury s daty pro vertex shader a ukazatel na tuto strukturu předá kreslení:

```odin
vert_data.cpu.verts = verts.gpu.ptr
...
gpu.cmd_draw_indexed(cmd_buf, vert_data, {}, indices)
```

Shader pak přes ukazatel čte `data.verts[vert_id]`, jako by šlo o obyčejné pole. Celý program včetně otevření okna
a animace má asi 120 řádků.

### Co za to platíme

- no_gfx potřebuje grafickou kartu a ovladač s Vulkanem 1.3 a rozšířením `VK_EXT_shader_object`. Na starších
  počítačích nepoběží.
- Knihovna je mladá a vyvíjí se. Proto ji máme v repozitáři zkopírovanou v konkrétní verzi (viz
  [docs/zavislosti.md](../zavislosti.md)).
- macOS Vulkan nativně nepodporuje. Používáme ovladač KosmicKrisp, který Vulkan překládá na Metal, a vrstvu, která
  doplňuje `VK_EXT_shader_object`. Funguje to, ale je to další vrstva, která může mít chyby.

Pojmy, které se naučíte, nejsou specifické pro no_gfx. Paměť GPU, shadery, command buffery, synchronizace,
rasterizace, textury, transformace i osvětlení jsou ve všech API stejné. Kdo projde tuto učebnici, bude se pak
v Metalu nebo Vulkanu učit hlavně to, jak tytéž věci zapsat složitěji.

## 0.5 Z čeho se program skládá

Mezi naším programem a grafickou kartou je několik vrstev:

```mermaid
flowchart TB
    P["náš program v Odinu"] --> S["SDL3<br/>okno, klávesnice, myš"]
    P --> N["no_gfx<br/>grafické API"]
    N --> L["Vulkan loader<br/>najde a načte ovladač"]
    L --> V["validační vrstvy<br/>(volitelné, hlídají chyby)"]
    V --> D["ovladač<br/>macOS: KosmicKrisp → Metal<br/>Linux: ovladač NVIDIA, AMD nebo Intel"]
    D --> G["GPU"]
```

- **SDL3** otevře okno a předává nám vstup z klávesnice a myši. Okno samotné kreslit neumí, jen ho propojí
  s Vulkanem.
- **no_gfx** volá Vulkan. Jeho funkce budeme volat přes balíček `gpu`.
- **Vulkan loader** je malá knihovna, která v systému najde ovladač a předá mu volání.
- **Validační vrstvy** jsou volitelné. Kontrolují, jestli API používáme správně, a když ne, vypíšou srozumitelnou
  chybu. Při učení se hodí; podrobněji v příloze C.
- **Ovladač** přeloží příkazy pro konkrétní GPU.

Shadery napsané v NOSL překládá kompilátor `gpu_compiler` z no_gfx do formátu **SPIR-V**, což je binární „strojový
kód" shaderů, kterému rozumí každý ovladač Vulkanu. Ovladač si ho při načtení přeloží do instrukcí svého GPU.
O překlad shaderů i programů se stará skript `build.sh`.

## 0.6 Instalace a první spuštění

Postup instalace pro macOS i Linux je v [docs/instalace.md](../instalace.md). Projděte ho a pak v kořeni repozitáře
spusťte:

```sh
./build.sh
build/00_smoke_test
```

Skript `build.sh` přeloží kompilátor shaderů, shadery a všechny příklady do adresáře `build/`. Druhý příkaz spustí
program `00_smoke_test`. Měli byste vidět tohle:

![Okno programu 00_smoke_test](obrazky/00-smoke-test.png)

Trojúhelník má rohy červený, zelený a modrý a barvy uvnitř plynule přecházejí. Šedé pozadí pomalu tmavne
a zesvětluje. Pokud se okno neotevře, podívejte se do části *Časté potíže* v [instalace.md](../instalace.md).

Program `00_smoke_test` zatím berte jako černou skříňku, která ověřuje instalaci. Co přesně dělá, vysvětlí kapitola 1
(okno, smyčka snímků a pozadí) a kapitola 2 (trojúhelník a shadery).

## Pojmy z této kapitoly

| Pojem | Význam |
|---|---|
| GPU | grafický procesor, tisíce jednoduchých výpočetních jednotek optimalizovaných na propustnost |
| shader | program, který běží na GPU, pro každý prvek (vrchol, pixel) zvlášť |
| warp, wave, SIMD-group | skupina (typicky 32) vláken GPU, která vykonává stejnou instrukci zároveň |
| command buffer | seznam příkazů, který CPU připraví a odešle GPU |
| fronta (queue) | kam CPU odesílá command buffery, GPU je z ní postupně vykonává |
| semafor | prostředek, kterým CPU a GPU zjišťují, kam druhá strana došla |
| rasterizace | zjištění, které pixely trojúhelník zakrývá |
| vertex shader | shader, který se spustí pro každý vrchol a určí jeho polohu na obrazovce |
| fragment shader | shader, který se spustí pro každý zakrytý pixel a určí jeho barvu |
| textura | obrázek v paměti GPU |
| ovladač | software od výrobce GPU, který převádí volání API na příkazy pro hardware |
| grafické API | rozhraní mezi programem a ovladačem (OpenGL, Vulkan, DirectX, Metal, no_gfx) |
| SPIR-V | binární formát přeložených shaderů pro Vulkan |
| validační vrstva | volitelná kontrola správného použití Vulkanu |

## Co si vyzkoušet

1. Spusťte `vulkaninfo --summary` a najděte ve výpisu jméno své grafické karty (`deviceName`), ovladač
   (`driverName`) a podporovanou verzi Vulkanu (`apiVersion`).
2. Spočítejte, kolik pixelů za sekundu musí GPU spočítat pro váš displej při 60 snímcích za sekundu. Na macOS
   najdete rozlišení v *Nastavení systému → Displeje*. Pozor, Retina displej má víc pixelů, než udává zvolené
   rozlišení.
3. V souboru `examples/00_smoke_test/main.odin` změňte barvy vrcholů (třetí složka `color` je modrá, každá složka
   je od 0 do 1) a program znovu přeložte (`./build.sh`) a spusťte (`build/00_smoke_test`).
4. Změňte polohy vrcholů (`pos`). Zkuste odhadnout, kde je bod `{0, 0, 0}` a kde jsou okraje okna. Všimněte si, že
   vrchol s `y = -0.5` je **nahoře**. Proč tomu tak je, se dozvíte v kapitole 2.

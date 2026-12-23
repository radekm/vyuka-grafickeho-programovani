# Příloha C: Ladění

Chyba v grafickém programu se většinou neprojeví pádem na špatném řádku. Program běží dál a okno je černé, bliká nebo
kreslí nesmysly. Do shaderu se nedá zastavit debuggerem jako do Odinu a tisíce jeho vláken běží zároveň. Tahle příloha
ukazuje, jak se k příčině dostat.

Nejdřív najděte, co vidíte:

| Co se děje | Kde začít |
|---|---|
| program vypisuje chyby | [C.1](#c1-hlášky-no_gfx-a-validačních-vrstev), a když nevíte, který řádek je způsobil, [C.2](#c2-který-řádek-to-způsobil) |
| okno je prázdné nebo objekt chybí | [C.3](#c3-nic-není-vidět) |
| obraz je vidět, ale špatně | [C.4](#c4-hodnoty-jako-barvy), [C.5](#c5-výpis-ze-shaderu) a [C.7](#c7-záznam-snímku) |
| tvary vybuchují, program padá nebo zamrzne | [C.6](#c6-špatné-ukazatele-a-pády-gpu) |
| bliká to, nebo to nastane jen někdy | [C.8](#c8-chyby-v-synchronizaci) |
| je to pomalé | [C.9](#c9-když-je-program-pomalý) |
| shader se nepřeloží | [A.15](priloha-a-nosl.md#a15-když-překlad-selže) |

A dvě rady, které platí vždycky:

- **Měňte jednu věc naráz.** Nejrychlejší cesta k chybě je půlení: vypněte polovinu programu a podívejte se, jestli
  problém trvá.
- **Vraťte se k poslední verzi, která fungovala.** Malé commity ušetří víc času než všechny nástroje v této příloze.

## C.1 Hlášky no_gfx a validačních vrstev

`gpu.init()` zapíná dvě kontroly. Obě píšou do terminálu, takže program při ladění spouštějte odtud a výpis opravdu
čtěte. Chyba se často ohlásí, i když obraz vypadá v pořádku.

**Kontroly no_gfx** hlídají parametry jeho funkcí. Na začátku je místo ve vašem programu, tady řádek 187:

```
[ERROR] --- [...] [main.odin:187:main()] 'vertex_data' address is stale, has been freed before.
```

| Text hlášky | Příčina |
|---|---|
| `address is nil`, `handle is nil` | něco jste nevytvořili, nebo je to `gpu.null` tam, kde nesmí být |
| `is stale`, `used after it has been freed` | paměť nebo textura už je uvolněná |
| `address is out of range` | ukazatel nebo slice sahá za konec alokace |
| `Swapchain is stale!` | okno změnilo velikost, stačí zavolat `gpu.swapchain_resize` |

Příkaz s chybným parametrem no_gfx přeskočí a program pokračuje. Místo pádu tak třeba jen chybí jeden objekt.

**Validační vrstvy** kontrolují samotná volání Vulkanu. Jejich hlášky jsou dlouhé a místo v nich ukazuje vždy na stejný
řádek v `impl_vk.odin`. Takhle vypadá začátek té, kterou dostanete, když zapomenete na `gpu.cmd_begin_render_pass`:

```
[ERROR] --- [...] [impl_vk.odin:3582:vk_debug_callback()] vkCmdDraw(): This call must be issued inside an active render pass.
The Vulkan spec states: This command must only be called inside of a render pass instance (https://docs.vulkan.org/...)
```

Důležité je, která funkce Vulkanu si stěžuje a co jí vadí. Jména funkcí jsou podobná těm z no_gfx, `vkCmdDraw` patří
ke `gpu.cmd_draw`. Druhý řádek je citace ze specifikace. Starší verze vrstev píšou totéž v jiném pořadí.

> **Čtěte od první chyby.** Za hláškou z příkladu následuje víc než deset dalších, které tvrdí, že není nastavené
> ořezání, hloubka ani míchání. To všechno nastavuje začátek render passu, takže je to jen důsledek té první. Dnešní
> vrstvy každou hlášku vypíšou nejvýš desetkrát. Když tedy přestane chodit, neznamená to, že chyba zmizela.

### Neuvolněná paměť

Při ukončení `gpu.cleanup` vypíše, co zůstalo neuvolněné, i s místem, kde to vzniklo:

```
[ERROR] --- [...] [main.odin:79:main()] There are leaked Texture_Handles present:
"Bloom A", Created at: /.../main.odin(115:31)
```

Potom program schválně zastaví, jako by narazil na breakpoint. V terminálu to vypadá jako pád (`trace trap`, na
Linuxu `Trace/breakpoint trap`). Hledejte proto chybu ve výpisu nad ním, ne v `gpu.cleanup`.

Jméno `Bloom A` je z nepovinného parametru `name`, který mají funkce vytvářející textury, shadery a semafory.
Objeví se i v hláškách validačních vrstev a v záznamu snímku, u větších programů se proto vyplatí. Paměť alokovaná přes
`gpu.mem_alloc` jméno mít nemůže.

### Co kontroly nevidí

Vrstvy ověřují, že jste Vulkan zavolali správně. Nepoznají, že matice má prohozené pořadí nebo že struktura v shaderu
neodpovídá té v Odinu. Protože data předáváme ukazateli, nevidí ani, která paměť se čte. Ukazatele umí kontrolovat
jiný režim, popsaný v části C.6.

## C.2 Který řádek to způsobil

U hlášky validační vrstvy chybí místo ve vašem programu. Zjistí ho debugger `lldb`, který je na macOS součástí nástrojů
Xcode. Zastavíme se ve funkci, která hlášky vypisuje, a podíváme se, odkud byla zavolaná:

```
lldb build/11_offscreen_rendering
(lldb) settings set target.env-vars DYLD_FALLBACK_LIBRARY_PATH=/opt/homebrew/lib:/usr/local/lib:/usr/lib
(lldb) breakpoint set -r vk_debug_callback
(lldb) run
(lldb) p callback_data->pMessage
(lldb) bt
```

`p` ukáže text hlášky, ta se totiž ještě nevypsala. `bt` vypíše seznam volání. Řádky z knihoven přeskočte a najděte
první, který je z vašeho souboru:

```
frame #8: 0x... gpu::_cmd_draw(...) at impl_vk.odin:...
frame #9: 0x... main::main at main.odin:187:9
```

Příkaz `frame select 9` se na něj přepne, `frame variable next_frame` pak vypíše proměnnou a `continue` pokračuje
k další hlášce.

> Druhý řádek je potřeba jen na macOS. Systém z bezpečnostních důvodů maže proměnné začínající na `DYLD_`, když
> spouští vlastní programy, a `/usr/bin/lldb` je jeden z nich. Bez tohoto nastavení by program v debuggeru nenašel
> knihovnu Vulkanu.

Obyčejný pád na CPU najdete stejně, jen bez breakpointu: `run`, počkat na pád, `bt`. `build.sh` překládá příklady
s parametrem `-debug`, takže debugger zná čísla řádků i proměnné.

## C.3 Nic není vidět

Prázdné okno má spoustu možných příčin. Projděte je popořadě, každý krok polovinu z nich vyloučí.

1. **Vypsal program něco?** Pokud ano, začněte částí C.1.
2. **Kreslí se vůbec do okna?** Nastavte `clear_color` na výraznou barvu. Když se neobjeví, chyba je v render passu, ve
   swapchainu, nebo poslední průchod přes celý obraz všechno přepsal.
3. **Vznikají nějaké pixely?** Dejte na první řádek fragment shaderu

   ```
   return vec4(1.0, 0.0, 1.0, 1.0);
   ```

   Objeví se fialové siluety? Pak je geometrie v pořádku a chyba je ve výpočtu barvy, pokračujte částí C.4.
4. **Nezahazuje pixely nějaký test?** Těsně před kreslením vypněte po jednom hloubkový test, zahazování odvrácených
   stran a míchání:

   ```odin
   gpu.cmd_set_depth_state(cmd_buf, {})
   gpu.cmd_set_raster_state(cmd_buf, {cull_mode = .None})
   gpu.cmd_set_blend_state(cmd_buf, {})
   ```

   U hloubky zkontrolujte i to, že se maže na 0 a porovnává pomocí `.Greater` (kapitola 6).
5. **Spouští se vertex shader?** Obejděte data i matice a nakreslete trojúhelník na pevné místo:

   ```
   corner := vert_id % 3;
   out.pos = vec4(-0.5, 0.5, 0.5, 1.0);
   if corner == 1 { out.pos.x = 0.5; }
   if corner == 2 { out.pos.y = -0.5; }
   ```

   Když se objeví, příkaz ke kreslení je v pořádku a špatné jsou vrcholy nebo matice. Když ne, zkontrolujte počet
   indexů a instancí a jestli se příkaz vůbec zavolá.
6. **Kam vrcholy padají?** Vypište `out.pos` (část C.5). Bod je na obrazovce, když je `w` kladné, `x` a `y` leží mezi
   −w a w a `z` mezi 0 a w. Matice zkontrolujte podle [části B.14](priloha-b-linearni-algebra.md#b14-když-to-nevychází).

## C.4 Hodnoty jako barvy

Nejrychlejší způsob, jak se podívat do fragment shaderu, je poslat zkoumanou hodnotu ven místo barvy. Jediný pohled
ukáže její hodnotu ve všech pixelech naráz. Tohle je scéna z kapitoly 8, vždy jen se změněným posledním řádkem:

![Normály, UV, poloha, vzdálenost, znaménko a NaN zobrazené jako barvy](obrazky/c-pohledy.png)

| Obrázek | Hodnota | Kód |
|---|---|---|
| vlevo nahoře | normála, −1 až 1 | `return vec4(normal * 0.5 + 0.5, 1.0);` |
| uprostřed nahoře | UV, opakuje se po 1 | `return vec4(fract(input.uv), 0.0, 1.0);` |
| vpravo nahoře | poloha ve světě, opakuje se po metru | `return vec4(fract(input.world_pos), 1.0);` |
| vlevo dole | vzdálenost od kamery, bílá je 12 m a dál | `return vec4(vec3(distance / 12.0), 1.0);` |
| uprostřed dole | znaménko, červená kladné, zelená záporné | `return vec4(max(value, 0.0), max(-value, 0.0), 0.0, 1.0);` |
| vpravo dole | fialové je NaN | viz níže |

Proměnné `normal`, `distance` a `value` si shader spočítá předtím. Z obrázků se rychle pozná, jestli je hodnota
rozumná. Vodorovná plocha má normálu světle zelenou, ať je kamera kdekoliv. Barvy polohy se s pohybem kamery nesmí
měnit. Kde je UV jednobarevné, přečte se z textury všude tentýž bod.

Na obrazovku se vejdou jen hodnoty od 0 do 1, zbytek se ořízne. Proto je potřeba hodnotu předem posunout, vydělit,
nebo z ní vzít `fract`. V programech s tone mappingem (od kapitoly 11) navíc barvu změní průchody po kreslení scény.
Vypněte je, nebo hodnotu vraťte až z posledního průchodu.

**NaN** vzniká dělením nuly nulou, odmocninou ze záporného čísla nebo normalizací nulového vektoru. Všechno, co se s ním
počítá, je zase NaN, a rozmazání ho roznese po celém obrazu. Na obrazovce bývá černý, takže není poznat od nuly. NOSL
nemá funkci `isnan`, ale NaN je jediná hodnota, která se nerovná sama sobě:

```
if value != value
{
    return vec4(1.0, 0.0, 1.0, 1.0);
}
```

Přepínač mezi takovými pohledy se vyplatí v programu nechat. Stačí číslo režimu ve struktuře `Frame_Data` a klávesa,
která ho mění, stejně jako u režimů v kapitolách.

## C.5 Výpis ze shaderu

Když potřebujete přesné číslo, použijte `printf`. Pravidla zápisu jsou
v [části A.14](priloha-a-nosl.md#a14-výpis-ze-shaderu). Omezte ho na jedno vlákno:

```
if vert_id == 0
{
    printf("clip % % % %", out.pos.x, out.pos.y, out.pos.z, out.pos.w);
}
```

Výpis se musí zapnout, jinak funkce nic nedělá:

```sh
VK_LAYER_PRINTF_ENABLE=1 VK_LAYER_PRINTF_TO_STDOUT=1 build/08_lighting
```

Vertex shader se vybírá číslem vrcholu, compute shader číslem vlákna (`@global_invocation_id`). Ve fragment shaderu
poloha pixelu chybí, použijte UV nebo hodnotu, kterou hledáte, třeba `if value != value`.

Z compute shaderu je často pohodlnější zapsat mezivýsledky do pole, zkopírovat je do paměti `.Readback` a prohlédnout
v Odinu. Tak čte počty viditelných trsů kapitola 15.

## C.6 Špatné ukazatele a pády GPU

no_gfx zkontroluje ukazatel, který předáte do `gpu.cmd_draw`. Ukazatele **uvnitř** struktur, třeba `verts`, už nevidí.
Čtení mimo pole nebo z uvolněné paměti pak skončí různě: nesmyslnými tvary, pádem, zamrznutím, nebo vůbec ničím.

### Kontrola ukazatelů na GPU

Validační vrstvy umí upravit každý shader tak, aby před čtením i zápisem ověřil, že adresa patří do existující alokace.
Zapíná se to proměnnými prostředí:

```sh
VK_LAYER_GPUAV_ENABLE=1 VK_LAYER_GPUAV_SAFE_MODE=1 build/02_first_triangle
```

Takhle dopadne kapitola 2, když `vert_data.cpu.verts` necháte nulové:

```
vkCmdDraw(): Out of bounds: trying to read 20 bytes at [0x0, 0x14) but this range does not belong to any buffer.
This read corresponds to a full OpTypeStruct load (struct "Vertex_"). ...
Nearest above committed device address range is [0x7fdefc9fd000, 0x7fdefc9fd03c) and has buffer: ...
Stage = Vertex. Vertex Index = 0 Instance Index = 0.
...
	Draw Index 0
```

Dozvíte se skoro všechno: vertex shader četl strukturu `Vertex` (kompilátor NOSL přidává ke jménům podtržítko) z adresy
0, tedy z nulového ukazatele, a to hned pro vrchol 0 v prvním kreslení. Adresa těsně za koncem uvedené alokace by
znamenala, že index vyběhl z pole. Dvě varování `validation is adjusting settings` při startu jsou v pořádku.

Druhá proměnná zařídí, že se špatný přístup přeskočí. Bez ní by program na nulovém ukazateli mohl spadnout dřív, než
se hláška vypíše. Kontrola je pomalá, zapínejte ji proto jen při hledání chyby.

Hlídají se celé alokace. Když index vyběhne z pole, které leží v aréně, ale zůstane uvnitř arény, kontrola nic neohlásí.
Podezřelé pole proto na chvíli alokujte samostatně přes `gpu.mem_alloc`.

> Starší verze vrstev 1.3.275 z Ubuntu 24.04 potřebuje
> `VK_LAYER_ENABLES=VK_VALIDATION_FEATURE_ENABLE_GPU_ASSISTED_EXT`.

### Nejčastější příčiny

- Struktura má v Odinu a v NOSL jiné položky, pořadí nebo zarovnání, takže se jako ukazatel přečte něco jiného. Pravidla
  jsou v [části A.8](priloha-a-nosl.md#a8-struktury-ukazatele-a-pole).
- Do struktury se uložila adresa pro CPU (`.cpu`) místo `.gpu.ptr`.
- Paměť se uvolnila nebo přepsala, když ji GPU ještě četlo (část C.8).
- Index je mimo pole. Počet prvků shader sám nezná, musí ho dostat v datech.

### Zamrznutí a `ERROR_DEVICE_LOST`

Když GPU sáhne na nepovolené místo nebo počítá příliš dlouho, systém ho může zastavit a všechna další práce selže.
no_gfx na to přijde až při dalším odeslání:

```
[FATAL] --- [...] [impl_vk.odin:...] Vulkan failure: ERROR_DEVICE_LOST
```

Místo v hlášce nic neznamená, chyba se stala dřív a jinde. Postupujte takto:

1. Zapněte kontrolu ukazatelů.
2. Hledejte nekonečné cykly. Každému cyklu, jehož konec závisí na datech, dejte pevný strop, jako je `max_bounces`
   v kapitole 17.
3. Vynechávejte render passy a výpočty, dokud pád nezmizí.

## C.7 Záznam snímku

Nástroj pro záznam uloží všechny příkazy snímku i s texturami a pamětí. Pak se dá procházet příkaz po příkazu: co je
v tu chvíli nakreslené, co mají v sobě textury, jaké vrcholy vyšly z vertex shaderu.

### Pojmenované úseky

V záznamu velkého programu jsou stovky příkazů bez jména. Rozdělte si je na úseky:

```odin
gpu.cmd_begin_debug_label(cmd_buf, "Bloom", {1, 0.6, 0.2, 1})
// Zmenšení a oba průchody rozmazání.
gpu.cmd_end_debug_label(cmd_buf)
```

Barva je jen pro nástroj, na obraz vliv nemá. Úseky se dají vnořovat. Existuje i `gpu.cmd_scoped_debug_label`, který se
ukončí sám na konci bloku. Používejte ho jen ve vlastním bloku `{ }`, na úrovni těla smyčky by se ukončil až po odeslání
command bufferu.

Textury pojmenuje parametr `name` z části C.1. Předává se jen se zapnutou validací.

### macOS: Xcode

Potřebujete celé Xcode z App Store, samotné nástroje pro příkazovou řádku z [instalace.md](../instalace.md) nestačí.
Záznam vytvoří ovladač KosmicKrisp:

```sh
MTL_CAPTURE_ENABLED=1 MESA_KK_GPU_CAPTURE=1 MESA_KK_GPU_CAPTURE_DIRECTORY=/tmp build/11_offscreen_rendering
open /tmp/11_offscreen_rendering.gputrace
```

- Mesa 26.3 zaznamenává celý běh, od startu po ukončení. Program proto hned po vykreslení toho, co vás zajímá, zase
  zavřete, jinak bude soubor obrovský. Musí skončit normálně, záznam se uzavírá až v `gpu.cleanup`.
- Před dalším záznamem starý soubor smažte (`rm -r /tmp/11_offscreen_rendering.gputrace`), Metal ho nepřepíše.

Uvidíte příkazy Metalu, ne no_gfx, protože Vulkan je tu přeložený. Render pass se jmenuje *render command encoder*
a shadery jsou v jazyce Metalu, vygenerované ovladačem. Orientovat se dá podle pojmenovaných úseků. V levém panelu
vyberte kreslení a prohlédněte si *Attachments* (co je zatím nakreslené) a *Bound Resources* (co příkaz používá).
Tlačítko *Show Dependencies* nakreslí, jak na sebe průchody navazují.

> Novější Mesa se chová jinak: `MESA_KK_GPU_CAPTURE=1` záznam jen povolí a celý běh se zaznamená, až když přidáte
> `MESA_KK_GPU_CAPTURE_IMMEDIATELY=1`. Platný popis je
> v [dokumentaci KosmicKrisp](https://docs.mesa3d.org/drivers/kosmickrisp.html).

### Linux: RenderDoc

[RenderDoc](https://renderdoc.org/) je volně dostupný a zaznamená jediný snímek. Program se v něm spustí na kartě
*Launch Application*, klávesa F12 snímek uloží. Potom:

- *Event Browser* je seznam příkazů i s pojmenovanými úseky,
- *Texture Viewer* ukazuje attachmenty a textury po vybraném příkazu; pravým tlačítkem vyberete pixel a *History*
  vypíše všechna kreslení, která ho změnila,
- *Mesh Viewer* ukazuje vrcholy před vertex shaderem a po něm.

Na co si dát pozor:

- Na Waylandu spusťte program přes X11, tedy s proměnnou `SDL_VIDEO_DRIVER=x11`. Sestavení RenderDocu ve výchozím
  nastavení Wayland nepodporuje.
- `Vulkan failure: ERROR_FEATURE_NOT_PRESENT` při startu znamená, že ovladač neumí opakovat záznam programu, který
  používá ukazatele do paměti GPU (`bufferDeviceAddressCaptureReplay`). RenderDoc pak ukazatele skryje a no_gfx bez nich
  nemůže běžet. Dopadne tak třeba softwarový ovladač lavapipe. Jestli to váš umí, vypíše `vulkaninfo`.
- Hláška o `VK_KHR_portability_enumeration` hned při startu je neškodná, RenderDoc jen toto rozšíření skrývá.
- Vrcholy čteme přes ukazatel, a tak je *Mesh Viewer* jako vstup neukáže. Výstup vertex shaderu vidět je.

## C.8 Chyby v synchronizaci

Když obraz bliká, když se chyba objeví jen občas nebo jen na jednom počítači, bývá na vině pořadí práce. Buď CPU
přepsalo paměť, kterou GPU ještě čte, nebo mezi příkazy chybí bariéra. Validační vrstvy to u dat předaných ukazatelem
spolehlivě neodhalí (kapitola 3). Zkoušejte proto, co chybu odstraní:

| Pokus | Když pomůže |
|---|---|
| `gpu.wait_idle()` hned za `gpu.queue_submit` | snímky si navzájem přepisují data |
| `Frames_In_Flight :: 1` | totéž, zjistíte to změnou jediného řádku |
| `gpu.cmd_barrier(cmd_buf, .All, .All)` mezi všechny průchody a výpočty | chybí bariéra uvnitř snímku |

Pokus není oprava, čekání by program zpomalilo. Jen ukazuje, kde hledat:

- **Snímky si přepisují data:** některá paměť, do které CPU píše, není pro každý snímek v letu zvlášť, nebo se aréna
  vyprázdnila před čekáním na semafor (kapitola 3). Podobně textura společná pro všechny snímky potřebuje bariéru na
  začátku snímku (kapitola 11).
- **Chybí bariéra uvnitř snímku:** odebírejte bariéry `.All` po jedné. Ta, bez níž se chyba vrátí, je na správném místě
  a zbývá jí upřesnit fáze.

Bariéry pro pokusy pište bez hazardů. Hazard bariéru nezesílí, naopak ji omezí jen na vyjmenovaný druh přístupu. Špatně
zvolený hazard je proto další věc, kterou má smysl zkusit vynechat.

Když nepomůže nic z toho, může jít o souběh uvnitř jediného výpočtu, kdy jedno vlákno čte, co jiné právě přepisuje.
Bariéra mezi příkazy ho neopraví, řešením jsou dvě střídající se pole z kapitoly 10.

Opačný závěr neplatí. To, že chyba není vidět, neznamená, že bariéra nechybí. Na jiném GPU se projevit může.

## C.9 Když je program pomalý

**Nejdřív vypněte validaci.** `gpu.init(validation = false)` ušetří práci CPU u každého příkazu. Kontrola ukazatelů
z části C.6 a výpis ze shaderu navíc zpomalují i GPU. Pro měření vypněte také V-Sync parametrem
`present_mode = .Auto_No_VSync` funkce `gpu.swapchain_create_from_sdl`, jinak se FPS zastaví na frekvenci monitoru.

**Porovnávejte milisekundy, ne FPS.** Rozdíl mezi 30 a 32 FPS jsou 2 ms, mezi 200 a 300 FPS jen 1,7 ms.

**Zjistěte, kdo brzdí.** CPU a GPU pracují zároveň, a zrychlovat má smysl jen toho pomalejšího:

- Změřte pomocí `sdl.GetTicksNS`, jak dlouho CPU čeká v `gpu.semaphore_wait` a `gpu.swapchain_acquire_next`. Když tam
  bez V-Sync stráví většinu snímku, čeká na GPU. Když skoro nečeká, brzdí CPU.
- Zmenšete okno. Pokud se program výrazně zrychlí, záleží na počtu pixelů: drahý je fragment shader, průchody přes
  celý obraz nebo překreslování pixelů. Pokud ne, hledejte ve vrcholech, výpočtech nebo na CPU.

no_gfx čas na GPU měřit neumí. Na macOS ho ukáže systém přímo v okně programu, i bez Xcode:

```sh
MTL_HUD_ENABLED=1 build/16_deferred_rendering
```

Panel zobrazuje FPS, čas GPU a spotřebu paměti. Cenu jednotlivých průchodů najdete v záznamu snímku v Xcode, na Linuxu
v RenderDocu. Bez nástrojů ji odhadnete tak, že průchod vypnete a odečtete časy.

**Kdo brzdí, tam zrychlujte:**

| Brzdí | Co zkusit | Kapitola |
|---|---|---|
| CPU | méně příkazů: instancing, nepřímé kreslení | 9 |
| CPU | výběr viditelných objektů přesunout na GPU | 15 |
| vrcholy | úrovně detailu, nekreslit, co je mimo záběr | 15 |
| pixely | neprůhledné věci kreslit odpředu dozadu (GPU Applu to obvykle nepotřebují) | 6 |
| pixely | drahé průchody v menším rozlišení | 11 |
| pixely | mnoho světel: jen ta, která na dlaždici dosáhnou | 16 |

## C.10 Je chyba u mě?

Většinou ano. Ovladače a kompilátory ale chyby také mají a při psaní téhle učebnice jsme na několik narazili. Než
začnete podezřívat je:

1. Spusťte jiný příklad, který dělá totéž. Když funguje, porovnejte ho se svým programem.
2. Spusťte program na jiném počítači nebo s jiným ovladačem. Na Linuxu je po ruce softwarový lavapipe z balíčku
   `mesa-vulkan-drivers`. Když se chyba projeví všude, je nejspíš ve vašem programu. Když jen na jednom ovladači, může
   to být chyba ovladače, ale stejně dobře chybějící bariéra, která jinde neškodí.
3. Zmenšujte program, dokud chyba trvá. Buď ji cestou najdete, nebo vám zbude krátká ukázka, kterou můžete nahlásit.

Známé potíže jsou v [instalace.md](../instalace.md#časté-potíže), chyby kompilátoru NOSL
v [části A.1](priloha-a-nosl.md#a1-chyby-které-kompilátor-neohlásí).

## Přehled proměnných prostředí

Píšou se před jméno programu a platí jen pro to jedno spuštění.

| Proměnná | Co dělá |
|---|---|
| `VK_LAYER_PRINTF_ENABLE=1 VK_LAYER_PRINTF_TO_STDOUT=1` | výpis ze shaderu |
| `VK_LAYER_GPUAV_ENABLE=1 VK_LAYER_GPUAV_SAFE_MODE=1` | kontrola ukazatelů v shaderech |
| `MTL_HUD_ENABLED=1` | macOS: FPS, čas GPU a paměť v okně |
| `MTL_CAPTURE_ENABLED=1 MESA_KK_GPU_CAPTURE=1 MESA_KK_GPU_CAPTURE_DIRECTORY=/tmp` | macOS: záznam pro Xcode |
| `SDL_VIDEO_DRIVER=x11` | Linux: okno přes X11, kvůli RenderDocu |

# Kapitola 1: Okno a barva

V této kapitole napíšeme první vlastní grafický program. Zatím nebude kreslit žádné tvary, jen otevře okno a každý
snímek ho vyplní jednou barvou, která se plynule mění. Vypadá to jednoduše, ale budeme při tom potřebovat skoro
všechno, na čem stojí každý další program v učebnici:

1. otevřít okno (knihovna SDL3),
2. připojit k oknu **swapchain**, tedy sadu obrázků, které se střídají na obrazovce,
3. napsat **smyčku snímků**, která každý snímek připraví a odešle GPU,
4. zapsat do **command bufferu** příkaz, který obrázek vyplní barvou (**render pass**),
5. pomocí **semaforu** hlídat, aby CPU neutíkalo GPU příliš daleko dopředu (**snímky v letu**).

Program najdete v `examples/01_window_and_color/main.odin`. Přeložte a spusťte ho:

```sh
./build.sh
build/01_window_and_color
```

Otevře se okno, jehož barva projde za šest sekund celou duhou. Mezerník animaci pozastaví a znovu spustí, Escape
program ukončí. V titulku okna se jednou za sekundu objeví počet snímků za sekundu (FPS, *frames per second*).

Kód budeme procházet shora dolů ve stejném pořadí, v jakém je napsaný. Doporučuji mít soubor otevřený vedle textu.

## 1.1 Okno

O okno se stará knihovna SDL3. Nejdřív ji inicializujeme a řekneme jí, že budeme potřebovat video (okna). Na konci
programu ji `defer` zase ukončí:

```odin
if !sdl.Init({.VIDEO}) {
    fmt.panicf("SDL_Init failed: %v", sdl.GetError())
}
defer sdl.Quit()
```

Na macOS pak SDL řekneme, kterou knihovnu Vulkanu má použít. Bez toho by si mohla najít jinou než no_gfx a obě
knihovny by spolu nemohly spolupracovat. Na Linuxu tento krok není potřeba, proto je v bloku `when`, který se
přeloží jen pro macOS.

Samotné okno vytvoří `sdl.CreateWindow`:

```odin
window := sdl.CreateWindow("Window and Color", 800, 600, {.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY})
```

Parametry jsou titulek, šířka a výška a příznaky:

- `.VULKAN`: do okna budeme kreslit přes Vulkan (no_gfx je postavené na Vulkanu).
- `.RESIZABLE`: uživatel smí měnit velikost okna. Uvidíme, že s tím je trochu práce.
- `.HIGH_PIXEL_DENSITY`: na displeji s vysokým rozlišením (Retina) chceme kreslit v plném rozlišení.

### Body a pixely

Proč je potřeba `.HIGH_PIXEL_DENSITY`? Retina displej MacBooku má na stejné ploše dvakrát víc pixelů na šířku
i na výšku než starší displeje. Kdyby systém zobrazoval všechno pixel na pixel, bylo by písmo nečitelně malé. macOS
proto měří velikost oken v **bodech** a jeden bod odpovídá na Retina displeji 2 × 2 pixelům. Okno velké 800 × 600
bodů má tedy 1600 × 1200 pixelů.

Bez příznaku `.HIGH_PIXEL_DENSITY` bychom kreslili do obrázku 800 × 600 pixelů a systém by ho pro zobrazení zvětšil,
takže by byl rozmazaný. S příznakem kreslíme do plného rozlišení. Musíme si ale dát pozor, kterou velikost kde
potřebujeme: pro kreslení vždy tu v pixelech, kterou vrací `sdl.GetWindowSizeInPixels`. Funkce `sdl.GetWindowSize`
vrací velikost v bodech. Na Linuxu a Windows bývají obě velikosti stejné, pokud nemáte v systému nastavené zvětšení.

## 1.2 GPU

Dalším krokem je inicializace no_gfx:

```odin
if !gpu.init() {
    panic("gpu.init failed")
}
defer gpu.cleanup()
```

`gpu.init` najde grafickou kartu, ověří, že umí všechno, co no_gfx potřebuje, a připraví si fronty, do kterých budeme
odesílat práci. Má parametr `validation`, který je ve výchozím stavu zapnutý. Pak no_gfx kontroluje, jestli jeho
funkce voláme správně, a pokud jsou nainstalované validační vrstvy Vulkanu, zapne i je. Pokud nainstalované nejsou,
vypíše při startu varování:

```
init was called with validation = true, but Vulkan validation layers were not found ...
```

To nevadí, program poběží, jen se o případných chybách dozvíte méně. Jak validační vrstvy nainstalovat, je
v [docs/instalace.md](../instalace.md).

Všimněte si pořadí `defer`. Odin je vykonává v obráceném pořadí, než v jakém jsou napsané, takže se na konci
programu nejdřív uklidí GPU, pak zavře okno a nakonec se ukončí SDL. To je správně: každá vrstva se uklidí dřív než
ta, na které závisí.

## 1.3 Swapchain

Teď potřebujeme spojit okno s GPU. GPU umí kreslit jen do **textur**, tedy obrázků ve své paměti. Okno textura není,
o jeho obsah se stará systém: skládá okna všech programů do výsledného obrazu a ten posílá monitoru. Potřebujeme
tedy textury, které systém umí zobrazit v našem okně. Těm se dohromady říká **swapchain**.

Proč ne jedna textura? Monitor obraz obnovuje v pravidelných intervalech, typicky 60krát za sekundu (MacBook Air M3
má 60 Hz, herní monitory i 144 Hz a víc). Kdybychom kreslili do stejné textury, kterou monitor právě zobrazuje,
viděl by uživatel napůl starý a napůl nový obrázek. Proto má swapchain textur několik, obvykle dvě nebo tři,
a každá je v jednom z těchto stavů:

![Stavy obrázku swapchainu](obrazky/01-swapchain.svg)

1. **Volný**: nikdo ho nepoužívá. Funkce `gpu.swapchain_acquire_next` nám dá volný obrázek. Pokud žádný volný
   není, čeká, dokud se nějaký neuvolní.
2. **Program do něj kreslí**: zapíšeme příkazy pro GPU, které do něj kreslí.
3. **Čeká ve frontě**: funkcí `gpu.swapchain_present` obrázek předáme systému k zobrazení. Zobrazí se při nejbližším
   obnovení obrazovky.
4. **Na obrazovce**: monitor ho právě ukazuje. Volný bude, až ho vystřídá novější obrázek.

Swapchain vytvoříme jedním řádkem:

```odin
gpu.swapchain_create_from_sdl(window, Frames_In_Flight)
```

Druhý parametr je počet snímků v letu, ke kterému se dostaneme v části 1.7. no_gfx podle něj volí počet obrázků
swapchainu. Funkce má ještě dva nepovinné parametry:

- `format`: v jakém formátu jsou barvy v obrázcích. Výchozí `.SDR` jsou obyčejné barvy, každá složka má 8 bitů.
  sRGB vysvětlí kapitola 5, HDR kapitola 11.
- `present_mode`: kdy se obrázek ve frontě skutečně zobrazí. Výchozí `.Auto_VSync` zapíná **vertikální
  synchronizaci** (V-Sync): obrázek se vymění jen ve chvíli, kdy monitor začíná nový snímek. Fronta pojme jen
  omezený počet obrázků, takže když program kreslí rychleji, než monitor stíhá zobrazovat, `swapchain_acquire_next`
  ho přibrzdí. Program pak běží přesně tolika snímky za sekundu, kolik zvládá monitor, a zbytečně nevytěžuje GPU.
  Jedna výjimka: pokud to ovladač umí, zvolí `.Auto_VSync` variantu, která opožděný snímek zobrazí hned a nečeká na
  další obnovení obrazovky. Když program nestíhá, může být vidět zlom popsaný níže. Režim `.Fifo` čeká vždy.
  Bez V-Sync (`.Auto_No_VSync`) program kreslí, jak nejrychleji umí. Může se pak stát, že se obrázek vymění uprostřed
  obnovování obrazovky a uživatel uvidí vodorovný zlom (anglicky *tearing*).

## 1.4 Smyčka snímků

Grafický program kreslí stále dokola, snímek po snímku, dokud ho uživatel neukončí. Před smyčkou si připravíme
pár proměnných:

```odin
swapchain_size: [2]i32
paused := false
anim_time: f32
last_ticks := sdl.GetTicksNS()
fps_frames := 0
fps_start := last_ticks
next_frame := u64(1)
```

`swapchain_size` je velikost, kterou má swapchain. Proč začíná nulou, vysvětlíme u změny velikosti okna. `anim_time`
je čas animace v sekundách; neměříme ho přímo hodinami, protože při pauze se zastaví. `next_frame` je číslo snímku,
který se chystáme připravit. Číslujeme od jedničky, za chvíli uvidíme proč.

Každá iterace smyčky má tyto kroky:

1. zpracovat události od systému (klávesnice, zavření okna),
2. posunout čas animace,
3. počkat, až bude GPU připravené na další snímek,
4. vzít volný obrázek ze swapchainu,
5. spočítat barvu,
6. zapsat příkazy do command bufferu a odeslat je GPU,
7. předat obrázek k zobrazení.

### Události

Systém posílá programu **události**: stisk klávesy, pohyb myši, žádost o zavření okna a podobně. SDL je ukládá do
fronty a my si je na začátku každého snímku všechny vyzvedneme:

```odin
event: sdl.Event
for sdl.PollEvent(&event) {
    #partial switch event.type {
    case .QUIT, .WINDOW_CLOSE_REQUESTED:
        break main_loop
    case .KEY_DOWN:
        if event.key.key == sdl.K_ESCAPE {
            break main_loop
        }
        if event.key.key == sdl.K_SPACE && !event.key.repeat {
            paused = !paused
        }
    }
}
```

`sdl.PollEvent` vrátí `false`, když je fronta prázdná. Nikdy nečeká, takže smyčka snímků běží dál, i když se nic
neděje. `sdl.Event` je union a podle `event.type` víme, kterou jeho část číst: u kláves je to `event.key`.

Když uživatel klávesu drží, systém po chvíli posílá další události `.KEY_DOWN` s `repeat = true` (jako když držíte
písmeno v textovém editoru). Pauzu chceme přepnout jen jednou za stisk, proto opakované události ignorujeme.

### Čas

```odin
now := sdl.GetTicksNS()
if !paused {
    anim_time += f32(now - last_ticks) / 1e9
}
last_ticks = now
```

`sdl.GetTicksNS` vrací počet nanosekund od startu SDL. Rozdíl oproti minulému snímku přičteme k času animace, pokud
není pauza. Animaci řídíme skutečným časem, ne počtem snímků. Kdybychom barvu posouvali o pevný kousek každý snímek,
běžela by na monitoru se 120 Hz dvakrát rychleji než na monitoru s 60 Hz.

### Minimalizované okno

```odin
pixel_size: [2]i32
sdl.GetWindowSizeInPixels(window, &pixel_size.x, &pixel_size.y)
if .MINIMIZED in sdl.GetWindowFlags(window) || pixel_size.x <= 0 || pixel_size.y <= 0 {
    sdl.Delay(16)
    continue
}
```

Do minimalizovaného okna nebo okna s nulovou velikostí kreslit nejde. Snímek přeskočíme a 16 ms počkáme, aby
smyčka v té době zbytečně nezaměstnávala CPU.

Krok 3 (čekání na GPU) si necháme na část 1.7 a krok 4 (vzít obrázek ze swapchainu) na část 1.8. Nejdřív se
podíváme na to hlavní: jak GPU říct, co má udělat.

## 1.5 Command buffer a render pass

Připomeňme z kapitoly 0, že CPU nevolá GPU přímo. Zapíše příkazy do **command bufferu** a ten odešle do **fronty**.
GPU příkazy vykoná později, zatímco CPU pokračuje.

```odin
cmd_buf := gpu.commands_begin(.Main)
gpu.cmd_begin_render_pass(cmd_buf, {color_attachments = {{texture = swapchain_image, clear_color = color}}})
gpu.cmd_end_render_pass(cmd_buf)
gpu.cmd_add_signal_semaphore(cmd_buf, frame_sem, next_frame)
gpu.queue_submit(.Main, {cmd_buf})
```

`gpu.commands_begin(.Main)` vrátí prázdný command buffer pro hlavní frontu. GPU má několik front: `.Main` umí
všechno, `.Compute` jen výpočty (kapitola 10) a `.Transfer` jen kopírování. Command buffer musíme odeslat do stejné
fronty, pro kterou jsme ho vytvořili. Funkce začínající `gpu.cmd_` do command bufferu zapisují příkazy. Nic
nevykonávají, jen je zapíšou. `gpu.queue_submit` pak command buffer odešle. Odesílá se seznam command bufferů, protože
jich jeden snímek může mít víc. Command buffery nemusíme uvolňovat, no_gfx je po vykonání použije znovu.

### Render pass

Kreslení na GPU probíhá v **render passech**. Render pass říká, do kterých textur se bude kreslit a co se s nimi má
stát na začátku a na konci. Textury, do kterých se kreslí, se nazývají **attachmenty** (přílohy). Barevných může být
víc (využijeme je v kapitole 16), hloubkový nejvýš jeden (kapitola 6). Mezi `gpu.cmd_begin_render_pass`
a `gpu.cmd_end_render_pass` se pak píšou příkazy pro kreslení. My zatím nekreslíme nic.

Popis render passu je struktura `gpu.Render_Pass_Info`. Většinu jejích položek necháváme nulových: no_gfx se drží
zásady, že nula znamená rozumnou výchozí hodnotu (v komentáři v `gpu.odin` se jí říká *ZII, Zero Is
Initialization*). Vyplníme jen jeden barevný attachment typu `gpu.Render_Attachment`:

- `texture`: obrázek ze swapchainu, do kterého kreslíme.
- `load_op`: co udělat s obsahem textury na začátku render passu. Výchozí hodnota `.Clear` ho celý přepíše barvou
  `clear_color`. Další možnosti jsou `.Load` (zachovat, co v textuře bylo) a `.Dont_Care` (je nám to jedno, obsah
  může být libovolný).
- `store_op`: co udělat s výsledkem na konci. Výchozí `.Store` ho uloží do paměti, `.Dont_Care` ho zahodí.
- `clear_color`: barva pro `.Clear`.

Proč takové podrobnosti? GPU v Apple M3 (a v mobilních telefonech) kreslí po **dlaždicích**: obrázek si rozdělí na
malé čtverce, každý vykreslí ve velmi rychlé paměti přímo na čipu a teprve hotový ho zapíše do hlavní paměti.
`load_op` a `store_op` mu říkají, jestli musí na začátku starý obsah dlaždice z hlavní paměti načíst a jestli musí
výsledek na konci zapsat. S `.Clear` nemusí nic načítat, jen vyplní dlaždici barvou. Ušetří se tím přenosy dat, které
jsou na GPU často dražší než samotné počítání. Na grafických kartách, které po dlaždicích nekreslí (třeba NVIDIA),
na tom tolik nezáleží, ale ani tam to není zadarmo.

Náš program tedy každý snímek udělá jen tohle: vyplní celý obrázek swapchainu barvou. Vymazání barvou
(`clear_color`) je nejjednodušší, co GPU umí, a zároveň skoro každý render pass začíná právě jím.

### Barvy

Barva je pole `[4]f32` se složkami **červená, zelená, modrá a alfa** (RGBA). Každá složka je číslo od 0 do 1:
`{0, 0, 0, 1}` je černá, `{1, 1, 1, 1}` bílá, `{1, 0, 0, 1}` červená, `{1, 1, 0, 1}` žlutá (červená a zelená
dohromady). Alfa udává neprůhlednost. Okno je vždy neprůhledné, takže ji zatím necháváme 1; využijeme ji
v kapitole 13. Ve výchozím formátu swapchainu se hodnota 0 až 1 převede na celé číslo 0 až 255 a uloží tak, jak je.
Že to není úplně přesné vyjádření jasu, uvidíme v kapitole 5.

Barvu pozadí počítáme z času animace:

```odin
phase := anim_time / Color_Period * math.TAU
color := [4]f32 {
    0.5 + 0.5 * math.cos(phase),
    0.5 + 0.5 * math.cos(phase - math.TAU / 3),
    0.5 + 0.5 * math.cos(phase - 2 * math.TAU / 3),
    1,
}
```

`phase` je úhel v radiánech, který za `Color_Period` sekund vzroste o celou otáčku (`math.TAU` = 2π). Výraz
`0.5 + 0.5 * cos(x)` se pohybuje mezi 0 a 1. Každá složka má kosinusovku posunutou o třetinu otáčky, takže když je
jedna složka nejvýš, zbylé dvě jsou nízko, a barva postupně prochází celou duhou:

![Složky barvy v čase](obrazky/01-barva-v-case.svg)

## 1.6 Semafory

Teď přichází nejdůležitější část kapitoly. CPU odešle command buffer a hned pokračuje. Jak se dozví, kdy GPU práci
dokončilo? A jak systém pozná, že může obrázek zobrazit, když GPU do něj ještě možná kreslí?

K tomu slouží **semafory**. Semafor v no_gfx je **64bitové počítadlo**, které žije na GPU a jehož hodnota může jen
růst. Vytvoříme ho s počáteční hodnotou 0:

```odin
frame_sem := gpu.semaphore_create(0)
defer gpu.semaphore_destroy(frame_sem)
```

Se semaforem se dělají dvě věci:

- **Signalizace** nastaví semaforu novou hodnotu. Příkaz `gpu.cmd_add_signal_semaphore(cmd_buf, frame_sem, N)` říká:
  „Až GPU dokončí všechny příkazy tohoto command bufferu, nastav semaforu hodnotu N."
- **Čekání** se zastaví, dokud semafor nedosáhne aspoň dané hodnoty. Čekat může CPU (`gpu.semaphore_wait`) nebo GPU
  (`gpu.cmd_add_wait_semaphore`). To se hodí, když pracuje víc front najednou, nám bude stačit čekání na CPU.

Každý snímek dostane číslo a jeho command buffer na konci nastaví semaforu právě toto číslo. Hodnota semaforu je pak
číslo posledního snímku, který GPU dokončilo. Proto snímky číslujeme od jedničky: hodnota 0 znamená „zatím není hotový
žádný snímek".

Stejný semafor dostává i `gpu.swapchain_present`:

```odin
gpu.swapchain_present(.Main, frame_sem, next_frame)
next_frame += 1
```

Říkáme tím: „Zobraz tento obrázek, až semafor dosáhne hodnoty `next_frame`." Na to nečeká CPU, funkce se vrátí hned.
Čeká až GPU, které obrázek k zobrazení předá teprve po dokončení našeho command bufferu.

> Starší grafická API mají pro tyto účely dva různé nástroje: *fence* pro čekání CPU na GPU a *binární semafory* pro
> čekání GPU na GPU, které umí jen dva stavy. Počítadlo (ve Vulkanu se mu říká *timeline semaphore*) zvládne obojí.
> no_gfx proto nabízí jen ten.

## 1.7 Snímky v letu

Teď se můžeme vrátit ke kroku 3 ze smyčky:

```odin
if next_frame > Frames_In_Flight {
    gpu.semaphore_wait(frame_sem, next_frame - Frames_In_Flight)
}
```

S `Frames_In_Flight = 2` to znamená: než začneme připravovat snímek 5, počkáme, až GPU dokončí snímek 3. Než začneme
snímek 6, počkáme na snímek 4, a tak dále. U prvních dvou snímků není na co čekat. CPU tedy smí mít odeslané nejvýš
dva snímky, které GPU ještě nedokončilo. Takovým snímkům se říká **snímky v letu** (anglicky *frames in flight*).

![Snímky v letu](obrazky/01-snimky-v-letu.svg)

Diagram ukazuje situaci, kdy GPU kreslí snímek déle, než ho CPU připravuje. CPU je napřed, ale nejvýš o dva snímky.
Pak musí čekat. Proč tento limit potřebujeme a proč zrovna dva?

- **Kdyby CPU nečekalo vůbec**, utíkalo by GPU dopředu. Command buffery by se hromadily ve frontě a obraz na monitoru
  by se zpožďoval za vstupem od uživatele: stisknete klávesu, ale reakci uvidíte až za několik snímků. V našem
  programu by CPU nakonec přibrzdila funkce `swapchain_acquire_next`, protože by došly volné obrázky. Kolik jich je
  a kdy se uvolní, ale neurčujeme my, a hlavně obrázky nic neříkají o tom, která data už GPU nepotřebuje.
- **S jedním snímkem v letu** by se CPU a GPU střídaly: CPU připraví snímek a čeká, až ho GPU dokončí; GPU pak čeká,
  až CPU připraví další. Každý z nich by polovinu času nic nedělal.
- **Se dvěma** může CPU připravovat další snímek, zatímco GPU kreslí ten předchozí. Oba pracují souběžně a zpoždění je
  nejvýš jeden snímek navíc. Proto se dva nebo tři snímky v letu používají skoro všude.

### Proč nečekáme, až se snímek zobrazí

Možná vás napadne: neměli bychom počkat, až se snímek 3 objeví na obrazovce, a ne jen až ho GPU dokreslí? Nemusíme.
Pomůže, když si uvědomíme, že snímek potřebuje dva druhy věcí a každý z nich hlídá někdo jiný.

**Věci pro kreslení hlídá semafor.** Je to command buffer snímku a od kapitoly 3 i data, která GPU snímek posíláme
(třeba poloha kamery). GPU je potřebuje jen **během kreslení**. Jakmile snímek dokreslí a nastaví semaforu jeho číslo,
už se na ně nikdy nepodívá. Monitor je nepotřebuje vůbec, ten potřebuje jen hotový obrázek. Je tedy jedno, jestli
obrázek snímku 3 zrovna čeká ve frontě, nebo už svítí na monitoru: věci, které GPU ke snímku 3 potřebovalo, jsou
volné.

**Obrázky swapchainu hlídá `swapchain_acquire_next`.** Ta nám dá jen obrázek, který je volný. Nikdy ne takový, který
čeká ve frontě nebo je na obrazovce (vzpomeňte si na diagram stavů v části 1.3). Když volný obrázek není, počká.
Snímek 5 tedy nemůže kreslit přes obrázek, který monitor právě ukazuje.

| Co snímek potřebuje | Kdy se to uvolní | Kdo to hlídá |
|---|---|---|
| command buffer a data snímku | když GPU snímek dokreslí | `gpu.semaphore_wait` |
| obrázek swapchainu | když ho na obrazovce vystřídá novější obrázek | `gpu.swapchain_acquire_next` |

Kdybychom čekali až na zobrazení, CPU by zbytečně stálo: čekalo by na obnovení obrazovky, i když všechno, co
k přípravě dalšího snímku potřebuje, je volné už od chvíle, kdy GPU dokreslilo.

### Co přesně `Frames_In_Flight` určuje

`Frames_In_Flight` neurčuje přímo počet obrázků ani počet command bufferů. Je to **limit**, který jsme si zvolili
sami: kolik snímků smí být současně rozpracovaných, tedy odeslaných z CPU, ale ještě nedokreslených na GPU. Všechno
ostatní se tomuto limitu přizpůsobí:

- **Obrázky swapchainu.** Konstantu předáváme `gpu.swapchain_create_from_sdl` a no_gfx podle ní vytvoří **aspoň**
  tolik obrázků. Může jich být i víc, protože některé ovladače vyžadují určité minimum, třeba tři. Aspoň tolik jich
  být musí, protože každý rozpracovaný snímek kreslí do vlastního obrázku. Kdyby obrázků bylo méně, zastavila by CPU
  dřív funkce `swapchain_acquire_next` než náš semafor a snímků v letu by ve skutečnosti bylo méně.
- **Command buffery.** Ty si spravuje no_gfx. Když chceme nový, použije znovu některý, který GPU už dokončilo,
  a když žádný takový není, vytvoří další. Jejich počet tak odpovídá počtu snímků v letu. (Není to přesně jeden na
  snímek, protože no_gfx sám odesílá malé pomocné command buffery ve `swapchain_acquire_next` a `swapchain_present`.)
- **Data snímku.** Ta zatím nemáme. Od kapitoly 3 si je budeme alokovat sami, a to `Frames_In_Flight` kopií, které se
  budou střídat: snímek N použije kopii číslo `N % Frames_In_Flight`. Když CPU začíná snímek N, semafor zaručuje, že
  snímek N − `Frames_In_Flight`, který používal stejnou kopii, je dokreslený. Data tedy můžeme bez obav přepsat.

Jeden snímek si vystačí s jedním command bufferem, jednou sadou dat a jedním obrázkem. Ale zatímco GPU kreslí
snímek 4, CPU už připravuje snímek 5, a nesmí přitom sahat na nic, co GPU ke snímku 4 ještě používá. Snímek 5 proto
potřebuje vlastní command buffer, vlastní data a vlastní obrázek. Při dvou snímcích v letu tak máme dvě sady a
střídáme je: snímek 4 používá první, snímek 5 druhou, snímek 6 zase první, protože GPU mezitím snímek 4 dokreslilo.
Semafor hlídá, abychom na první sadu nesáhli dřív.

## 1.8 Obrázek ze swapchainu a změna velikosti okna

Zbývá krok 4, vzít volný obrázek ze swapchainu:

```odin
if pixel_size != swapchain_size {
    gpu.swapchain_resize({u32(pixel_size.x), u32(pixel_size.y)})
    swapchain_size = pixel_size
}
swapchain_image := gpu.swapchain_acquire_next()
if swapchain_image == {} {
    gpu.swapchain_resize({u32(pixel_size.x), u32(pixel_size.y)})
    continue
}
```

Obrázky swapchainu mají pevnou velikost. Když uživatel změní velikost okna, musíme swapchain vytvořit znovu s novou
velikostí. To dělá `gpu.swapchain_resize`. Před tím si no_gfx samo počká, až GPU dokončí práci se starými obrázky.
Je to pomalé, proto ji voláme jen tehdy, když se velikost opravdu změnila.

Proč `swapchain_size` začíná nulou? `gpu.swapchain_create_from_sdl` zjistí velikost okna přes `sdl.GetWindowSize`,
tedy v bodech. Na většině systémů si ji Vulkan stejně opraví na skutečnou velikost v pixelech, ale ne všude. Nulová
počáteční hodnota zajistí, že v první iteraci smyčky zavoláme `gpu.swapchain_resize` se správnou velikostí
v pixelech, ať program běží kdekoli.

`gpu.swapchain_acquire_next` vrátí volný obrázek swapchainu jako `gpu.Texture`. Pokud žádný volný není, počká. Někdy
ale vrátí prázdnou texturu: to systém hlásí, že swapchain už neodpovídá oknu. Stává se to hlavně během změny
velikosti, kdy se událost od systému ještě nedostala k nám. Pak swapchain vytvoříme znovu a snímek přeskočíme.

> Swapchain je jediné místo, kde do programu zasahuje okolní systém, a proto je kolem něj víc výjimek než jinde.
> Dobrá zpráva je, že tento kód se v dalších kapitolách už měnit nebude.

## 1.9 Konec programu

Po skončení smyčky zavoláme:

```odin
gpu.wait_idle()
```

Funkce počká, až GPU dokončí všechny odeslané příkazy. Teprve potom smí `defer` uvolnit semafor a swapchain. Kdybychom
je uvolnili dřív, mohlo by GPU ještě pracovat se semaforem, který už neexistuje.

Poslední věc ve smyčce je počítadlo snímků za sekundu, které jednou za sekundu přepíše titulek okna. `fmt.ctprintf`
vytvoří řetězec pro C v dočasném alokátoru Odinu a `free_all(context.temp_allocator)` na začátku každé iterace tuto
paměť zase uvolní.

S V-Sync byste měli v titulku vidět obnovovací frekvenci monitoru, na MacBooku Air tedy kolem 60 FPS. V některých
prostředích (vzdálená plocha, virtuální stroj, softwarový ovladač) V-Sync nefunguje a čísla jsou mnohem vyšší.

## Shrnutí

Každý snímek našeho programu probíhá takto:

```mermaid
sequenceDiagram
    participant CPU as CPU (náš program)
    participant GPU
    participant OS as systém a monitor
    CPU->>CPU: zpracuje události, posune čas
    CPU->>GPU: semaphore_wait: počká na snímek N − 2
    CPU->>OS: swapchain_acquire_next: volný obrázek
    CPU->>GPU: queue_submit: vymaž obrázek barvou, pak semafor = N
    CPU->>OS: swapchain_present: zobraz, až semafor = N
    GPU->>GPU: vymaže obrázek, nastaví semafor na N
    GPU->>OS: obrázek je hotový
    OS->>OS: při obnovení obrazovky ho zobrazí
```

Tato kostra zůstane ve všech dalších programech stejná. Měnit se bude hlavně to, co zapíšeme mezi
`gpu.cmd_begin_render_pass` a `gpu.cmd_end_render_pass`. V kapitole 2 tam nakreslíme první trojúhelník.

## Pojmy z této kapitoly

| Pojem | Význam |
|---|---|
| bod a pixel | velikost okna v bodech nezávisí na hustotě displeje, na Retina displeji je 1 bod = 2 × 2 pixely |
| swapchain | sada obrázků (textur), které se střídají v okně na obrazovce |
| V-Sync | vertikální synchronizace, obrázky se vyměňují jen na začátku obnovení obrazovky |
| tearing | vodorovný zlom v obraze, když se obrázek vymění uprostřed obnovení obrazovky |
| smyčka snímků | hlavní smyčka programu, každá iterace připraví a odešle jeden snímek |
| událost | zpráva od systému (klávesa, myš, zavření okna) |
| command buffer | seznam příkazů pro GPU, který CPU zapíše a odešle do fronty |
| render pass | úsek kreslení do daných textur (attachmentů) s určeným začátkem a koncem |
| attachment | textura, do které render pass kreslí |
| `load_op`, `store_op` | co se stane s obsahem attachmentu na začátku a na konci render passu |
| RGBA | barva jako červená, zelená, modrá a alfa (neprůhlednost), složky od 0 do 1 |
| semafor | 64bitové počítadlo na GPU, GPU ho zvyšuje po dokončení práce, CPU i GPU na něj mohou čekat |
| snímky v letu | snímky, které CPU odeslalo a GPU ještě nedokončilo |

## Co si vyzkoušet

1. Změňte `Color_Period` na 1 a na 30. Pak místo výpočtu z času nastavte barvě pevnou hodnotu, třeba
   `{1, 0.5, 0, 1}`. Jakou barvu čekáte?
2. Vypněte V-Sync: v `gpu.swapchain_create_from_sdl` přidejte parametr `present_mode = .Auto_No_VSync`. Kolik FPS
   ukazuje titulek teď?
3. S vypnutým V-Sync zkuste `Frames_In_Flight` nastavit na 1 a na 3. Mění se FPS? Jak by to vysvětlil diagram
   v části 1.7? (Na tak jednoduchém programu může být rozdíl malý, protože CPU i GPU mají práce velmi málo.)
4. Ať barvu řídí myš: zpracujte událost `.MOUSE_MOTION`. Poloha myši v bodech je v `event.motion.x`
   a `event.motion.y`; vydělte ji šířkou a výškou okna v bodech (`sdl.GetWindowSize`), dostanete čísla od 0 do 1.
   Použijte je třeba jako červenou a zelenou složku.
5. Přidejte klávesy šipka nahoru a dolů (`sdl.K_UP`, `sdl.K_DOWN`), které zrychlí a zpomalí animaci.
6. Zakomentujte čekání na semafor (`gpu.semaphore_wait`). Program poběží dál, protože ho přibrzdí
   `swapchain_acquire_next`. Proč by to ale od kapitoly 3 nestačilo? (Nápověda: část 1.7, bod **Data snímku**.)

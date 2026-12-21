# Kapitola 3: Paměť GPU

V kapitole 2 jsme alokovali paměť funkcí `gpu.mem_alloc`, zapsali do ní vrcholy a už jsme na ni nesáhli. Pro jeden
nehybný trojúhelník to stačí. Skutečný program ale potřebuje víc:

1. velká data, která se nemění (tvary těles, později textury), chceme mít v paměti, ze které GPU čte nejrychleji,
2. data, která se mění každý snímek (polohy objektů, čas), musíme zapisovat tak, abychom nepřepsali nic, co GPU
   ještě čte.

V této kapitole proto poznáme typy paměti GPU, naučíme se kopírovat data na GPU, zjistíme, k čemu jsou bariéry,
a zavedeme **arény**, ve kterých budeme každý snímek alokovat data pro shadery. Nakonec to všechno rozpohybujeme.

Program najdete v `examples/03_gpu_memory/`: kód pro CPU je v `main.odin`, shadery v `shaders/objects.nosl`.
Přeložte a spusťte ho:

```sh
./build.sh
build/03_gpu_memory
```

Otevře se okno s osmi barevnými trojúhelníky rozmístěnými do kruhu. Kruh se pomalu otáčí a trojúhelníky pulzují:
zvětšují se a zmenšují a vlna pulzování obíhá kolem kruhu. Mezerník animaci pozastaví. Klávesa 2 přepne program do
schválně chybného režimu, ve kterém zbude jediný trojúhelník (vpravo na obrázku). Proč, vysvětlíme v části 3.5.
Klávesa 1 vrátí správný režim, Escape program ukončí.

![Správný režim s osmi trojúhelníky a chybný režim s jediným trojúhelníkem](obrazky/03-rezimy.png)

## 3.1 Typy paměti

Z kapitoly 0 víme, že samostatná grafická karta, jako RTX 3060, má vlastní paměť (VRAM) a s procesorem ji spojuje
sběrnice PCI Express. GPU čte ze své VRAM mnohem rychleji než z paměti počítače přes sběrnici. Naproti tomu Apple M3
má sjednocenou paměť, kterou CPU i GPU sdílí.

Program by měl běžet dobře na obou druzích počítačů. no_gfx proto při alokaci rozlišuje tři typy paměti podle toho,
kdo do ní zapisuje a kdo z ní čte. Typ se zadává posledním parametrem `gpu.mem_alloc`:

```odin
verts := gpu.mem_alloc(Vertex, 3)              // .Default
shape := gpu.mem_alloc(Vertex, 3, .GPU)
result := gpu.mem_alloc(u32, 100, .Readback)
```

| Typ | Kdo zapisuje | Kdo čte | `.cpu` | Na samostatné kartě leží |
|---|---|---|---|---|
| `.Default` | CPU | GPU | použitelný | obvykle v části VRAM, kterou vidí i CPU |
| `.GPU` | GPU | GPU | nulový ukazatel | ve VRAM |
| `.Readback` | GPU | CPU | použitelný | v paměti počítače |

![Kde leží paměť jednotlivých typů na samostatné kartě a na Apple M3](obrazky/03-typy-pameti.svg)

**`.Default`** je výchozí typ, který jsme používali v kapitole 2. CPU do něj zapisuje přes `.cpu` a GPU z něj čte.
Na samostatné kartě leží obvykle ve VRAM, a to v její části, do které vidí i CPU: CPU do ní zapisuje přes sběrnici
a GPU z ní čte rychle. Jak velká tato část je, záleží na počítači. Se zapnutou funkcí *Resizable BAR* je to celá VRAM,
bez ní často jen 256 MB. Když v ní dojde místo, no_gfx vezme paměť počítače a GPU pak čte přes sběrnici, tedy
pomaleji. `.Default` se hodí pro data, která CPU připravuje každý snímek a GPU je přečte jednou nebo několikrát.

Z této paměti bychom na CPU neměli číst. Často je totiž nastavená tak, že ji procesor nemá v cache. Zápisy jdou za
sebou a procesor je spojuje do větších bloků, takže jsou rychlé, ale každé čtení musí až do paměti, na samostatné
kartě dokonce přes sběrnici.

**`.GPU`** je paměť, se kterou pracuje GPU nejrychleji, a to na každém počítači. Na samostatné kartě leží ve VRAM
a její velikost není omezená tím, kolik z VRAM vidí CPU. CPU do ní nevidí: slice nebo ukazatel `.cpu` má nulovou
adresu, a kdybychom do něj zapsali, program spadne. Data se do ní dostanou jen tak, že je tam zkopíruje nebo zapíše
GPU. Hodí se pro velká data, která se nemění, a pro data, která počítá samo GPU.

**`.Readback`** je pro opačný směr: GPU do ní zapíše výsledek, třeba nějakého výpočtu, a CPU si ho přečte. Procesor
ji má v cache, takže čtení je rychlé. V této kapitole ji nepoužijeme, ale zkusíte si ji ve cvičení.

Na MacBooku leží všechny tři typy ve stejné fyzické paměti, takže rozdíl v rychlosti skoro nepoznáme. Přesto budeme
psát programy tak, aby na samostatné kartě běžely dobře, tedy data, která se nemění, budeme kopírovat do `.GPU`.

> Paměť `.Default` i `.Readback` je takzvaně *koherentní*. Co CPU zapíše přes `.cpu`, uvidí GPU bez dalších příkazů,
> a naopak. U paměti, která koherentní není, by bylo po zápisu potřeba ještě ruční „spláchnutí" (flush). To my
> dělat nemusíme.

## 3.2 Kopírování do paměti `.GPU`

Tvar trojúhelníku (tři vrcholy) se v našem programu nemění, a proto ho uložíme do paměti `.GPU`:

```odin
shape := gpu.mem_alloc(Vertex, 3, .GPU)
defer gpu.mem_free(shape)
```

Zapsat do ní přímo nemůžeme. Vrcholy proto nejdřív zapíšeme do pomocné paměti `.Default` a odtud je na GPU
zkopírujeme. Pomocné paměti pro přenos dat se anglicky říká **staging buffer**:

```odin
staging := gpu.mem_alloc(Vertex, 3)
staging.cpu[0] = {pos = {0, -1}, brightness = 1}
staging.cpu[1] = {pos = {-0.866, 0.5}, brightness = 0.55}
staging.cpu[2] = {pos = {0.866, 0.5}, brightness = 0.55}
```

Trojúhelník je rovnostranný, jeho střed je v bodě (0, 0) a vrcholy mají od středu vzdálenost 1. Kdybychom ho
nakreslili tak, jak je, byl by skoro přes celé okno. Polohu a velikost mu dá až vertex shader pro každý objekt zvlášť
(část 3.7). Položka `brightness` je jas vrcholu: horní vrchol je světlejší než spodní, aby trojúhelníky nebyly
jednobarevné.

Kopírování je příkaz pro GPU jako každý jiný, a proto ho zapíšeme do command bufferu:

```odin
upload_cmd_buf := gpu.commands_begin(.Main)
gpu.cmd_mem_copy(upload_cmd_buf, shape, staging)
gpu.cmd_barrier(upload_cmd_buf, .Transfer, .Vertex_Shader)
gpu.cmd_add_signal_semaphore(upload_cmd_buf, upload_sem, 1)
gpu.queue_submit(.Main, {upload_cmd_buf})
```

`gpu.cmd_mem_copy(cmd_buf, cíl, zdroj)` zkopíruje celý `staging` do `shape`. Cíl je jako v `core:mem` prvním
parametrem. Pokud by cíl a zdroj měly různý počet prvků, zkopíruje se jich tolik, kolik je v kratším z nich.

Tento command buffer je jiný než ty ve smyčce snímků: nic nekreslí, nemá render pass a odešleme ho jen jednou před
smyčkou. Posíláme ho do hlavní fronty `.Main` stejně jako snímky. no_gfx má i samostatnou frontu `.Transfer` jen pro
kopírování, se kterou může GPU kopírovat souběžně s kreslením. Tu ale zatím nepotřebujeme.

Zbývají dva řádky: bariéra a semafor. Na nich je celá kapitola postavená, a tak si je vysvětlíme podrobně.

## 3.3 Bariéry

### GPU nečeká, až příkaz skončí

V kapitole 0 jsme si řekli, že CPU a GPU pracují souběžně. GPU je ale souběžné i samo v sobě: příkazy z fronty sice
začíná vykonávat v pořadí, ve kterém přišly, ale **nečeká, až předchozí příkaz skončí**. Když má volná vlákna, pustí
se do dalšího příkazu, zatímco předchozí ještě běží. U kreslení je to žádoucí. Dvě kreslení na sobě obvykle nezávisí,
a když se překrývají, GPU je lépe vytížené.

U kopie a kreslení, které po ní následuje, to ale vadí. Vertex shader čte vrcholy z `shape`, a kdyby začal dřív, než
kopie skončí, přečetl by nesmysly.

Problém je ještě o kus hlubší. GPU, podobně jako CPU, má **cache**: rychlé paměti, ve kterých si drží kopie dat, se
kterými zrovna pracuje. Na GPU jich je víc a nejsou spolu automaticky sladěné. Data, která zapsala kopie, mohou chvíli
ležet jen v cache, kterou používá kopírování, a vertex shader by ve své cache mohl mít ještě stará data. I když kopie
skončí, nemusí být její výsledek pro shader hned **viditelný**.

![Bez bariéry může vertex shader začít dřív, než kopie skončí](obrazky/03-bariera.svg)

### Co bariéra dělá

**Bariéra** je příkaz, který GPU řekne: „Než začneš tohle, dokonči tamto a ukaž výsledky." V no_gfx ji zapíšeme
jedním příkazem:

```odin
gpu.cmd_barrier(upload_cmd_buf, .Transfer, .Vertex_Shader)
```

Bariéra rozdělí příkazy ve frontě na ty, které byly odeslané **před ní**, a ty, které přijdou **po ní**, a to i
v pozdějších command bufferech. Parametry říkají, na kterou část práce se čeká:

- druhý parametr (`before`) je **fáze**, kterou musí příkazy před bariérou dokončit, tady `.Transfer`, tedy kopírování,
- třetí parametr (`after`) je fáze, kterou příkazy po bariéře nesmějí začít dřív, tady `.Vertex_Shader`.

Navíc bariéra zajistí, že všechno, co příkazy před ní zapsaly do paměti, bude viditelné pro příkazy po ní.

Fáze (anglicky *stage*) odpovídají krokům grafického řetězce z kapitoly 2 a dalším druhům práce GPU:

| Fáze | Co se v ní děje |
|---|---|
| `.Transfer` | kopírování paměti a textur |
| `.Vertex_Shader` | běh vertex shaderů |
| `.Fragment_Shader` | běh fragment shaderů |
| `.Raster_Color_Out` | zápis barev do obrázku na konci grafického řetězce |
| `.Compute` | běh compute shaderů (kapitola 10) |
| `.Build_BVH` | stavba struktur pro raytracing (kapitola 14) |
| `.All` | všechno |

Proč zadávat fáze tak přesně a nenapsat všude `.All`? Bariéra s `.All` na obou stranách by fungovala také, jen by
GPU zastavila víc, než je potřeba. Naše bariéra třeba dovolí, aby se příkazy po ní pustily do práce, která vrcholy
nečte, ještě před koncem kopie. V malém programu na tom nezáleží, ale je dobré si zvyknout říkat přesně, na co
čekáme.

Poslední, nepovinný parametr `cmd_barrier` jsou takzvané *hazardy*. Upřesňují druh paměti nebo přístupu, kterého se
bariéra týká, třeba hloubkový buffer. Když je nezadáme, bariéra platí pro jakékoli zápisy a čtení paměti. Hazardy
poznáme, až je budeme potřebovat.

> Bariéry jsou nejčastějším zdrojem chyb v grafických programech. Chybějící bariéra se totiž nemusí nijak projevit:
> na jednom GPU program funguje, na jiném občas bliká, na třetím spadne. Pravidlo zní: **kdykoli GPU zapíše data,
> která pak čte jiný příkaz, musí mezi nimi být bariéra.** no_gfx to za nás hlídat neumí, protože neví, která data
> shader čte. Ani validační vrstvy Vulkanu takové chyby spolehlivě neodhalí, protože přístupy shaderů přes
> ukazatele nesledují.

V no_gfx jsou bariéry jednoduché: jedna funkce se dvěma fázemi. Klasická API jako Vulkan nebo DirectX 12 vyžadují
u bariér mnohem víc údajů, třeba stav, ve kterém se nachází každý obrázek. no_gfx tyto podrobnosti řeší za nás.

## 3.4 Kdy smíme uvolnit staging buffer

Po odeslání command bufferu zbývá uvolnit pomocnou paměť `staging`. Nesmíme to ale udělat hned:
`gpu.queue_submit` jen předá command buffer GPU a vrátí se, kopie mohla sotva začít. `gpu.mem_free` naproti tomu
uvolní paměť okamžitě, a kdyby GPU ještě kopírovalo, četlo by z paměti, která už nám nepatří.

Proto command buffer po dokončení zvýší semafor `upload_sem` na hodnotu 1 a CPU na ni počká stejně jako ve smyčce
snímků z kapitoly 1:

```odin
gpu.cmd_add_signal_semaphore(upload_cmd_buf, upload_sem, 1)
gpu.queue_submit(.Main, {upload_cmd_buf})

gpu.semaphore_wait(upload_sem, 1)
gpu.mem_free(staging)
```

Semafor i bariéra hlídají pořadí, ale každý jiné:

- **bariéra** řídí pořadí mezi příkazy **na GPU**: kreslení počká na kopii,
- **semafor** se dá použít mezi **GPU a CPU**: CPU počká, až GPU dokončí command buffer.

Proto potřebujeme obojí. Bariéra neřekne CPU, kdy může uvolnit paměť. A když CPU počká na semafor, ví jen to, že kopie
**skončila**. Že její výsledek vertex shader také **uvidí** a nesáhne do své cache pro stará data, zařídí až bariéra.

Čekat na GPU před začátkem smyčky snímků je jednoduché a pro pár vrcholů úplně stačí. Kdybychom nahrávali stovky
megabajtů dat, mohli bychom CPU nechat mezitím dělat jinou práci a staging buffer uvolnit později.

## 3.5 Data, která se mění každý snímek

Teď ke kreslení. Každý z osmi trojúhelníků má vlastní polohu, barvu a fázi pulzování a poloha se každý snímek mění.
Shader tato data dostane ve struktuře `Object_Data`, pro každé kreslení jinou.

### Chybný způsob: jedna struktura pro všechny

Nejdřív zkusíme to, co by člověka napadlo jako první: alokovat jednu strukturu, před každým kreslením do ní zapsat
data dalšího objektu a předat ji `cmd_draw`. Program to dělá v režimu 2:

```odin
shared_object := gpu.mem_alloc(Object_Data)
...
for i in 0 ..< Object_Count {
    obj := shared_object
    obj.cpu^ = {...data objektu i...}
    gpu.cmd_draw(cmd_buf, obj, gpu.null, 3)
}
```

Na CPU by to byl úplně běžný kód. Výsledkem ale je jediný trojúhelník, a to ten poslední. Kde je chyba?

Připomeňme si, co dělá `gpu.cmd_draw`: nic nekreslí, jen **zapíše příkaz** do command bufferu. Do příkazu se uloží
ukazatel na data, ne data samotná. GPU ten příkaz vykoná až po `gpu.queue_submit`, tedy ve chvíli, kdy CPU už dávno
prošlo celou smyčkou a do struktury zapsalo data posledního objektu. Všech osm kreslení si přečte stejná data,
a tak se osm trojúhelníků nakreslí přes sebe na stejné místo.

![Při sdílené struktuře přečtou všechna kreslení data posledního objektu](obrazky/03-sdilena-pamet.svg)

A to ještě není všechno. Kvůli snímkům v letu může GPU v době, kdy CPU strukturu přepisuje, kreslit předchozí snímek
a číst ji. Pak přečte data jiného objektu, nebo dokonce napůl stará a napůl nová data, a trojúhelník na okamžik
problikne na špatném místě. V našem programu to nejspíš neuvidíte, protože GPU má tak málo práce, že předchozí snímek
dávno dokreslilo. Ve větším programu se takové občasné blikání hledá velmi těžko.

### Správný způsob: nová paměť pro každé kreslení

Řešení je jednoduché: každé kreslení v každém snímku dostane **vlastní** strukturu, kterou už potom nikdo nepřepíše,
dokud ji GPU nepřečte. Alokovat a uvolňovat paměť funkcemi `gpu.mem_alloc` a `gpu.mem_free` několikrát za snímek by
ale bylo pomalé a museli bychom si pamatovat, kdy co uvolnit. K tomu slouží **arény**.

## 3.6 Arény

### Lineární alokátor

**Aréna** je jeden velký kus paměti, ze kterého se alokuje jen posouváním ukazatele. Aréna si pamatuje, kolik bajtů
už rozdala (`offset`). Alokace vrátí adresu `začátek + offset` a `offset` zvětší o velikost alokace. Jednotlivé
alokace se neuvolňují. Místo toho se jednou za čas uvolní celá aréna najednou tím, že se `offset` vrátí na nulu.

![Aréna: alokace jen posouvá offset, uvolnění celé arény ho vrátí na začátek](obrazky/03-arena.svg)

Alokace v aréně je proto skoro zadarmo: pár sčítání, žádné volání ovladače. Kdo zná `context.temp_allocator`
z Odinu, zná i arénu, protože dočasný alokátor funguje stejně. Na začátku každého snímku ho uvolňujeme voláním
`free_all(context.temp_allocator)`.

no_gfx má arénu pro paměť GPU:

```odin
arena := gpu.arena_create(64 * 1024)                   // velikost bloku v bajtech, typ paměti .Default
obj := gpu.arena_alloc(&arena, Object_Data)            // gpu.ptr_t(Object_Data)
verts := gpu.arena_alloc(&arena, Vertex, 100)          // gpu.slice_t(Vertex)
gpu.arena_free_all(&arena)                             // vše najednou uvolní
gpu.arena_destroy(&arena)                              // vrátí paměť arény
```

`gpu.arena_alloc` vrací stejné typy jako `gpu.mem_alloc`, tedy strukturu s adresou pro CPU v `.cpu` a adresou pro GPU
v `.gpu`. Aréna alokuje paměť po blocích. Když se nová alokace do bloku nevejde, aréna si vezme další blok. Pro náš
program stačí blok 64 KiB, jedna struktura `Object_Data` má 48 bajtů.

Pozor na jednu věc: `gpu.arena_free_all` paměť nevynuluje. Po uvolnění v ní zůstávají data z minula. Proto do nově
alokované struktury vždy zapíšeme všechny položky naráz pomocí složeného literálu `obj.cpu^ = {...}`. Položky, které
v literálu neuvedeme, Odin vynuluje.

### Aréna pro každý snímek v letu

Kdy smíme arénu uvolnit? Až když GPU přestane číst všechna data, která jsme do ní pro daný snímek zapsali, tedy až
GPU snímek dokončí. Na to už čekáme kvůli snímkům v letu: před přípravou snímku `N` počkáme, až GPU dokončí snímek
`N − Frames_In_Flight`.

Stačí tedy mít tolik arén, kolik je snímků v letu, a používat je na střídačku. Snímek `N` používá arénu
`N % Frames_In_Flight`, tedy stejnou jako snímek `N − Frames_In_Flight`, na který jsme právě počkali:

```odin
frame_arenas: [Frames_In_Flight]gpu.Arena
for &arena in frame_arenas {
    arena = gpu.arena_create(64 * 1024)
}
defer for &arena in frame_arenas {
    gpu.arena_destroy(&arena)
}
```

A ve smyčce snímků, hned po čekání na semafor:

```odin
if next_frame > Frames_In_Flight {
    gpu.semaphore_wait(frame_sem, next_frame - Frames_In_Flight)
}
frame_arena := &frame_arenas[next_frame % Frames_In_Flight]
gpu.arena_free_all(frame_arena)
```

S `Frames_In_Flight = 2` se dvě arény střídají: liché snímky používají jednu, sudé druhou. Zatímco GPU čte data
snímku 10 z jedné arény, CPU zapisuje data snímku 11 do druhé.

Pořadí je důležité: arénu uvolníme až **po** čekání na semafor. Kdybychom ji uvolnili dřív, mohli bychom přepsat data,
která GPU ještě čte, a byli bychom zpátky u chyby z části 3.5.

### Data objektů z arény

Kreslení objektů pak vypadá takhle:

```odin
for i in 0 ..< Object_Count {
    ...
    obj := gpu.arena_alloc(frame_arena, Object_Data)
    obj.cpu^ = {
        verts = shape.gpu.ptr,
        frame = frame_data.gpu.ptr,
        offset = Orbit_Radius * [2]f32{math.cos(orbit_angle), math.sin(orbit_angle)},
        scale = Object_Scale,
        pulse_phase = angle,
        color = {...},
    }
    gpu.cmd_draw(cmd_buf, obj, gpu.null, 3)
}
```

Oproti chybné verzi se změnil jediný řádek: `obj` není pořád stejná struktura, ale nová z arény. Každé kreslení má
vlastní ukazatel a ten ukazuje na data, která se do konce snímku nezmění.

Všechny objekty sdílí stejný tvar: položka `verts` ukazuje do paměti `.GPU`, kterou jsme naplnili před smyčkou. Data
objektů leží v `.Default`, kam je CPU zapisuje, tvar ve `.GPU`. Jeden ukazatel z paměti jednoho typu klidně vede do
paměti jiného typu. GPU vidí obě.

Fragment shader v tomto programu žádná data nečte, proto mu místo ukazatele předáme `gpu.null`, tedy nulovou adresu.

> Osm volání `cmd_draw` pro osm stejných trojúhelníků není nejrychlejší způsob. GPU umí jedním příkazem nakreslit
> stejný tvar mnohokrát, tomu se říká instancing a probereme ho v kapitole 9. Pro pár objektů jsou samostatná
> kreslení úplně v pořádku.

## 3.7 Animace v čase

### Čas

Čas animace měříme stejně jako v kapitole 1: proměnná `anim_time` roste o dobu, která uplynula od minulého snímku,
a mezerník její růst zastaví. Pohyb tak nezávisí na tom, kolik snímků za sekundu program stihne.

Animaci můžeme spočítat na CPU, nebo na GPU. Program ukazuje obojí: otáčení kruhu počítá CPU, pulzování GPU.

### Animace na CPU

Polohu objektu na kruhu spočítá CPU a pošle ji shaderu v položce `offset`:

```odin
angle := f32(i) / Object_Count * math.TAU
orbit_angle := angle + anim_time * Orbit_Speed
...
offset = Orbit_Radius * [2]f32{math.cos(orbit_angle), math.sin(orbit_angle)},
```

Bod `(cos α, sin α)` leží na kružnici o poloměru 1 kolem počátku, úhel α se měří od kladné osy x. Vynásobením
poloměrem `Orbit_Radius` dostaneme kružnici o poloměru 0,6. Úhel `angle` rozmístí objekty po kruhu rovnoměrně
(po osminách celého kruhu, `math.TAU` je 2π), přičtením `anim_time * Orbit_Speed` se celý kruh otáčí rychlostí
0,5 radiánu za sekundu. Protože v NDC roste y dolů, otáčí se kruh po směru hodinových ručiček.

Kruh v okně ve skutečnosti není kruh, ale elipsa: NDC jsou od −1 do 1 v obou směrech, ale okno je širší než vyšší.
Ze stejného důvodu jsou trojúhelníky roztažené do šířky. Jak to spravit, ukáže kapitola 4.

### Animace na GPU

Pulzování počítá vertex shader. Potřebuje k tomu čas, a ten je pro všechny objekty stejný. Uložíme ho proto do
paměti jen jednou za snímek, do struktury `Frame_Data` alokované ze stejné arény:

```odin
frame_data := gpu.arena_alloc(frame_arena, Frame_Data)
frame_data.cpu.time = anim_time
```

a každý objekt dostane ukazatel `frame` na tuto strukturu. Teď v NOSL:

```
Frame_Data :: struct
{
    time: float,
}

Object_Data :: struct
{
    verts: []Vertex,
    frame: ^Frame_Data,
    offset: vec2,
    scale: float,
    pulse_phase: float,
    color: vec3,
}
```

Položka `frame` je ukazatel `^Frame_Data` na jednu strukturu, na rozdíl od `verts`, což je ukazatel na pole. V Odinu
mají obě položky typ `rawptr`, jak jsme si vysvětlili v kapitole 2.

Vertex shader:

```
vert :: #vertex (vert_id: uint @vert_id, obj: ^Object_Data @data) -> Vert_Output
{
    vertex := obj.verts[vert_id];

    pulse := 1.0 + 0.25 * sin(4.0 * obj.frame.time + obj.pulse_phase);

    out: Vert_Output;
    out.pos = vec4(vertex.pos * (obj.scale * pulse) + obj.offset, 0.0, 1.0);
    out.color = obj.color * vertex.brightness;
    return out;
}
```

`obj.frame.time` přečte čas přes dva ukazatele: z `obj` na strukturu objektu a z `obj.frame` na data snímku. Stejně
jako v Odinu se ukazatele při přístupu k položce dereferencují samy.

`sin` je vestavěná funkce NOSL. Úhel bere v radiánech stejně jako `math.sin` v Odinu. Výraz
`1.0 + 0.25 * sin(...)` kolísá mezi 0,75 a 1,25, takže trojúhelník se zvětšuje a zmenšuje o čtvrtinu. Číslo 4 udává
rychlost: jedna perioda trvá 2π / 4, asi 1,6 sekundy. Fáze `pulse_phase` je u každého objektu rovna jeho úhlu na
kruhu, a proto nepulzují všechny najednou, ale vlna pulzování obíhá kolem kruhu.

Výpočet polohy vrcholu `vertex.pos * (obj.scale * pulse) + obj.offset` nejdřív tvar zmenší z poloměru 1 na 0,12 (a
podle pulzování trochu víc nebo míň) a pak ho posune na místo objektu. Násobení vektoru `vec2` číslem `float`
vynásobí obě složky.

Barvu vrcholu dostaneme jako barvu objektu vynásobenou jasem vrcholu. Fragment shader ji jen vrátí. Žádná data
nepotřebuje, a proto nemá parametr s atributem `@data`:

```
frag :: #fragment (input: Vert_Output) -> vec4 @io(0)
{
    return vec4(input.color, 1.0);
}
```

### CPU, nebo GPU?

Obě animace by šly spočítat na kterékoli straně. Výpočet na GPU proběhne pro každý vrchol znovu, tedy u nás třikrát
pro každý trojúhelník, výpočet na CPU jednou pro objekt. Pro data, která jsou společná celému objektu, je proto CPU
obvykle lepší volba. GPU se hodí na výpočty, které se liší vrchol od vrcholu nebo pixel od pixelu, třeba kdybychom
chtěli, aby se tvar vlnil. Pulzování na GPU tu máme hlavně proto, abychom viděli, jak se shaderu předává čas.

> `anim_time` je typu `f32`, který má asi 7 platných číslic. Po hodině běhu (3 600 sekund) jsou časy rozlišené na
> desetitisíciny sekundy, po několika dnech už jen na setiny a animace by začala cukat. Pro naše příklady to stačí,
> program, který běží dlouho, by čas pro shadery měl držet v menším rozsahu, třeba ho po každé periodě animace
> vynulovat.

## 3.8 Celý snímek

Smyčka snímků oproti kapitole 2 přibrala jen pár řádků. Jeden snímek teď vypadá takto:

1. Zpracovat události a posunout čas animace.
2. Počkat na semafor, až GPU dokončí snímek `N − Frames_In_Flight`.
3. Uvolnit arénu snímku `N % Frames_In_Flight`.
4. Získat obrázek ze swapchainu.
5. Alokovat z arény `Frame_Data` a zapsat čas.
6. Pro každý objekt alokovat z arény `Object_Data`, zapsat data a zapsat `cmd_draw`.
7. Odeslat command buffer, nechat GPU zvýšit semafor na `N` a obrázek zobrazit.

## Shrnutí

```mermaid
flowchart TB
    subgraph start["před smyčkou"]
        A["mem_alloc(.GPU): tvar"] --> B["mem_alloc(.Default): staging,<br/>zápis přes .cpu"]
        B --> C["command buffer:<br/>cmd_mem_copy, cmd_barrier, signál semaforu"]
        C --> D["semaphore_wait, mem_free(staging)"]
    end
    subgraph frame["každý snímek"]
        E["semaphore_wait na snímek N − 2"] --> F["arena_free_all(aréna N % 2)"]
        F --> G["arena_alloc: Frame_Data, Object_Data pro každý objekt"]
        G --> H["cmd_draw s vlastním ukazatelem pro každý objekt"]
    end
    start --> frame
```

- Data, která se nemění, patří do paměti `.GPU`. Dostanou se tam kopií přes staging buffer v paměti `.Default`.
- Když GPU zapíše data, která čte jiný příkaz, musí mezi nimi být bariéra.
- Paměť, ze které GPU ještě čte, nesmíme přepsat ani uvolnit. Kdy GPU skončilo, zjistí CPU ze semaforu.
- Command buffer obsahuje ukazatele, ne data. Data pro každé kreslení musí zůstat beze změny, dokud GPU snímek
  nedokončí.
- Data, která se mění každý snímek, alokujeme z arény. Arén je tolik, kolik je snímků v letu, a arénu uvolníme až
  po čekání na semafor.

## Pojmy z této kapitoly

| Pojem | Význam |
|---|---|
| VRAM | vlastní paměť samostatné grafické karty |
| sjednocená paměť | jedna fyzická paměť, kterou sdílí CPU i GPU (Apple M3) |
| `.Default` | typ paměti, do které zapisuje CPU a ze které čte GPU |
| `.GPU` | typ paměti, se kterou pracuje GPU nejrychleji, CPU do ní nevidí |
| `.Readback` | typ paměti, do které zapisuje GPU a ze které čte CPU |
| koherentní paměť | paměť, ve které jsou zápisy CPU vidět pro GPU (a naopak) bez dalších příkazů |
| staging buffer | pomocná paměť, přes kterou se data kopírují do paměti `.GPU` |
| cache | rychlá paměť, ve které si CPU nebo GPU drží kopie právě používaných dat |
| bariéra | příkaz, po kterém příkazy začnou fázi `after`, až ty předchozí dokončí fázi `before`; jejich zápisy pak vidí |
| fáze (stage) | druh práce GPU: kopírování, vertex shader, fragment shader, … |
| aréna | lineární alokátor: alokuje posunem ukazatele, uvolňuje se jen celý najednou |
| data na snímek | data, která se každý snímek alokují znovu a platí jen pro jeden snímek |

## Co si vyzkoušet

1. Přepněte do chybného režimu (klávesa 2) a pozastavte animaci. Který z osmi trojúhelníků zbyl? Ověřte svou
   odpověď tím, že ve smyčce změníte pořadí objektů na sestupné (`for i := Object_Count - 1; i >= 0; i -= 1`).
2. Zvyšte `Object_Count` na 100 a `Orbit_Speed` na 2. Kolik paměti teď aréna snímku potřebuje? Zkuste také
   `gpu.arena_create(256)`, tedy arénu s blokem pro 5 objektů. Program bude fungovat dál, protože aréna si přidá
   další bloky.
3. Přesuňte pulzování na CPU: spočítejte `pulse` v `main.odin`, předejte shaderu výsledné `scale` a ze struktur
   `Object_Data` na obou stranách odstraňte `frame` a `pulse_phase`. Je potřeba ještě `Frame_Data`?
4. Udělejte z pulzování vlnění: ve vertex shaderu přičtěte k pulzování ještě `0.3 * sin(10.0 * obj.frame.time +
   float(vert_id))`. Každý vrchol teď pulzuje jinak. Proč by tohle na CPU nešlo udělat jen s daty pro celý objekt?
5. Smažte bariéru za kopií. Program pravděpodobně poběží dál beze změny. Proč? (Nápověda: kdy začne první snímek
   vzhledem ke konci kopie?) Přesto je bez bariéry program chybný. Co ze dvou věcí, které bariéra zajišťuje, teď
   nezajišťuje nikdo? Pak ji vraťte zpátky.
6. Použijte pro tvar místo `.GPU` paměť `.Default` a vrcholy do ní zapište přímo, bez staging bufferu a kopírování.
   Poznáte na MacBooku rozdíl?
7. Vyzkoušejte paměť `.Readback`: po nahrání tvaru alokujte `gpu.mem_alloc(Vertex, 3, .Readback)`, v dalším command
   bufferu do ní zkopírujte `shape`, počkejte na semafor (hodnota 2) a vypište vrcholy pomocí `fmt.println`. Shodují
   se s tím, co jste zapsali do stagingu? Je mezi kopií do `shape` a kopií z `shape` potřeba bariéra? Jaké fáze?

# Kapitola 10: Compute shadery

Dosud GPU jen kreslilo. Jeho tisíce vláken ale umí spočítat cokoli, co se dá rozdělit na mnoho nezávislých kousků.
V této kapitole jim svěříme simulaci vody. Naučíme se:

- napsat a spustit **compute shader**,
- rozdělit práci na **skupiny vláken**,
- zapisovat ze shaderu do paměti a do textury,
- držet na GPU stav, který přežívá z jednoho snímku do druhého,
- postavit bariéry mezi výpočty a mezi výpočtem a kreslením.

Program najdete v `examples/10_compute_shaders/`. Přeložte a spusťte ho:

```sh
./build.sh
build/10_compute_shaders
```

Uvidíte bazén, po kterém krouží plovoucí koule. Dělá vlny, které se odrážejí od stěn a skládají se s kruhy od kapek
deště.

![Okno programu](obrazky/10-okno.png)

Kamera, mezerník a Escape fungují stejně jako v kapitole 9. Když je myš zachycená, levé tlačítko hodí do vody kámen tam,
kam se kamera dívá. Klávesa R zapíná a vypíná déšť. Klávesy 1 až 4 přepínají režimy:

| Klávesa | Režim |
|---|---|
| 1 | správná simulace |
| 2 | simulace s jediným polem, chybně (část 10.4) |
| 3 | obsah textury, kterou zapsal compute shader (část 10.6) |
| 4 | rozdělení na skupiny vláken (část 10.2) |

## 10.1 Shader bez trojúhelníků

Vertex shader dostane číslo vrcholu a vrátí jeho polohu. Fragment shader dostane pixel a vrátí jeho barvu. Co se
s výsledkem stane, určuje hardware. **Compute shader** (výpočetní shader) nic takového nemá. Nepatří do řetězce
kreslení, nic nevrací a hardware od něj nic neočekává. Dostane jen svoje pořadové číslo a ukazatel na data. Aby po něm
něco zbylo, musí výsledek **sám zapsat do paměti**.

Takhle vypadá začátek a konec našeho shaderu:

```
simulate :: #compute (id: uvec3 @global_invocation_id, step: ^Step_Data @data)
{
    x := int(id.x);
    z := int(id.y);
    ...
    step.dst[index].height = height + velocity * step.delta_time;
    step.dst[index].velocity = velocity;
}
```

- Místo `#vertex` nebo `#fragment` má direktivu `#compute`.
- `@global_invocation_id` je pořadové číslo vlákna. Má tři složky, protože práce se dá zadat jako řada, mřížka nebo
  kvádr. My máme mřížku, takže používáme `x` a `y`. Typ `uvec3` jsou tři celá čísla bez znaménka.
- Položka `dst` má typ `mut[] Cell`. Ukazatele jsou v NOSL standardně jen pro čtení, zápis povoluje slovo `mut`. Pro
  ukazatel na jednu hodnotu se píše `mut^ T`.

V jednom souboru může být libovolný počet vstupních bodů, i stejného druhu. Kompilátor z každého vyrobí samostatný
soubor pojmenovaný podle funkce, tady `water.simulate.spv`.

## 10.2 Skupiny vláken

Hladina je mřížka 256 × 256 bodů. Pro každý chceme jedno vlákno, dohromady 65 536. Nezadáváme je ale po jednom. Vlákna
compute shaderu se spouštějí po **skupinách** (*workgroup*, *thread group*) a jejich velikost se určí při vytvoření
shaderu:

```odin
simulate_shader := gpu.shader_create_compute(
    #load("shaders/water.simulate.spv", []u32),
    Group_Size,
    Group_Size,
)
```

S `Group_Size` rovným 8 má skupina 8 × 8 = 64 vláken. Výpočet pak spustí příkaz **dispatch**:

```odin
gpu.cmd_set_compute_shader(cmd_buf, simulate_shader)
gpu.cmd_dispatch(cmd_buf, step_data, Grid_Size / Group_Size, Grid_Size / Group_Size)
```

Parametry `cmd_dispatch` jsou **počty skupin, ne vláken**. Na 256 bodů v řadě proto stačí 32 skupin. Zadat tu omylem 256
je velmi častá chyba. Shader by pak běžel i pro body, které neexistují, a zapisoval by za konec pole.

![Rozdělení mřížky na skupiny](obrazky/10-skupiny.svg)

Compute shader se spouští **mimo render pass**, tedy dřív, než zavoláme `gpu.cmd_begin_render_pass`, nebo až po jeho
skončení. Data dostane jedním ukazatelem, stejně jako vertex shader.

### Proč skupiny

GPU nepracuje s vlákny po jednom. Jádro jich zpracovává najednou několik desítek a všechna provádějí stejnou instrukci.
Skupina je balík, který má jistotu, že poběží celý na jednom jádře. Podle toho se vybírá její velikost:

- **64 vláken** je rozumný výchozí počet. S jediným vláknem ve skupině by většina jádra zahálela.
- Pro mřížku se hodí **čtverec** 8 × 8. Sousední body leží blízko sebe v textuře i v paměti a lépe využijí cache.
- Mezi skupinami **není žádné pořadí**. Mohou běžet najednou, popořadě i na přeskáčku a pokaždé jinak.

Kdyby rozměr mřížky nebyl násobkem osmi, zaokrouhlili bychom počet skupin nahoru a vlákna, která vyjdou mimo mřížku, by
v shaderu hned skončila příkazem `return`. My si dělitelnost hlídáme pomocí `#assert`.

Klávesa 4 skupiny ukáže. Každé políčko na hladině je jedna skupina a jas přechází podle polohy vlákna uvnitř ní. Tu
prozradí atribut `@local_invocation_id`. (Vlevo je režim 3, k němu se dostaneme v části 10.6.)

![Obsah textury a skupiny vláken](obrazky/10-textura-skupiny.png)

> Vlákna jedné skupiny si v jiných jazycích mohou předávat data přes společnou rychlou paměť a čekat na sebe navzájem.
> Pro počítání z více vláken najednou zase existují atomické operace. NOSL zatím nic z toho nemá, a tak musí být každé
> vlákno na ostatních nezávislé.

## 10.3 Voda

Pro každý bod hladiny si pamatujeme dvě čísla:

```odin
Cell :: struct {
    height: f32,
    velocity: f32,
}
```

Výška je v metrech nad klidnou hladinou, rychlost říká, jak rychle bod stoupá. Skutečná voda se pohybuje i do stran, ale
pro vlny na hladině stačí jednoduché pravidlo: **každý bod je přitahován k průměrné výšce svých sousedů.** Čím víc se od
ní liší, tím víc zrychluje.

![Zrychlení bodu podle sousedů](obrazky/10-zrychleni.svg)

Vrchol vlny tedy zrychluje dolů. Když se dostane na úroveň sousedů, má už rychlost a pokračuje pod ni, odkud ho sousedé
zase vytáhnou. Sousedy přitom rozkmitá, ti rozkmitají další a vlna se šíří. V shaderu to počítají tři řádky:

```
curvature := (left + right + back + front - 4.0 * height) / (step.cell_size * step.cell_size);
velocity += step.wave_speed * step.wave_speed * curvature * step.delta_time;
velocity *= 1.0 - step.damping * step.delta_time;
```

Nová výška je pak `height + velocity * step.delta_time`. Hodnota `curvature` měří, jak moc je hladina v bodě prohnutá.
Na rovině i na rovném svahu je nulová. `wave_speed` je rychlost vln v metrech za sekundu a `damping` tlumení, díky
kterému se hladina časem uklidní.

> Matematicky je to **vlnová rovnice**, zrychlení = c² · (∂²h/∂x² + ∂²h/∂z²), a `curvature` je odhad druhých derivací
> z rozdílů sousedních hodnot. K pochopení programu ji nepotřebujete.

Bod na kraji mřížky nemá všechny sousedy. Funkce `height_at` proto souřadnice omezí na platný rozsah, takže chybějícího
souseda nahradí bod sám. Vlna se pak od okraje odrazí jako od stěny bazénu.

### Kapky a koule

Ruch na hladině vytváří pole struktur `Push`. Každá má polohu, poloměr a sílu a shader ji přičte k rychlosti okolních
bodů. Kapka a kámen působí v jediném kroku. Koule v každém, vpředu vodu tlačí dolů a vzadu ji nechává stoupat.

Pole připravuje CPU v aréně snímku. Je to tedy obvyklé rozdělení práce: CPU rozhodne o **pár událostech**, GPU
spočítá **tisíce bodů**.

## 10.4 Dvě pole místo jednoho

Nabízí se mít hladinu v jednom poli a každý bod v něm rovnou přepsat. Dělá to režim na klávese 2 a je to chyba. Bod
totiž čte výšky sousedů a s jedním polem záleží na tom, jestli je sousední vlákno už stihlo přepsat. Část sousedů tak
může mít starou výšku a část novou. Dva sousední body se pak nepřitahují stejně silně, i když by měly, a vlnám z ničeho
přibývá energie.

Jak se chyba projeví, závisí na tom, v jakém pořadí GPU vlákna spouští. Na MacBooku s M3 vypadá režim 2 správně.
Softwarový Vulkan, který shadery počítá na CPU, naopak hladinu rozkmitá tak, že během chvíle „vybuchne":

![Režim 2 na softwarovém Vulkanu krátce po startu a o okamžik později](obrazky/10-jedno-pole.png)

Takové situaci se říká **souběh** (*data race*). To, že program na jednom GPU funguje, neznamená, že je správně. Na
jiném GPU nebo s novější verzí ovladače se může rozbít. Bariéra tu nepomůže, protože odděluje příkazy, a tady si
překážejí vlákna **uvnitř jednoho** příkazu.

Řešením jsou dvě pole. Krok z jednoho jen čte a do druhého jen zapisuje. Pak si role vymění:

![Dvě pole se střídají](obrazky/10-dve-pole.svg)

Přehodit stačí ukazatele. V programu je to proměnná `current`, index pole s nejnovějším stavem:

```odin
next := mode == .Single_Buffer ? current : 1 - current
...
src = cells[current].gpu.ptr,
dst = cells[next].gpu.ptr,
...
current = next
```

Anglicky se tomu říká *ping-pong* a potkáte to všude, kde nový stav závisí na sousedech ve starém: u rozmazání obrazu,
simulací ohně nebo šíření tepla.

### Stav, který patří GPU

Pole jsou v paměti `.GPU` a CPU do nich nikdy nesáhne. I klidnou hladinu na začátku zapíše shader, když má v datech
nastavené `reset`. Čerstvě alokovaná paměť by jinak obsahovala náhodná čísla.

Všimněte si, že pole jsou dvě kvůli výpočtu, **ne kvůli snímkům v letu**. Data snímku máme pro každý snímek zvlášť,
protože je CPU přepisuje, zatímco GPU ještě kreslí. Hladinu přepisuje samo GPU a na své frontě si pořadí ohlídá
bariérami. Jedna sada tak stačí.

## 10.5 Pevný krok

V dřívějších kapitolách se animace počítala z času: `sin(time)` je správně, ať snímek trvá jakkoli dlouho. Simulace
takovou zkratku nemá, další stav umí spočítat jen z předchozího. Kdyby délka kroku závisela na snímkové frekvenci,
vypadala by voda na každém počítači jinak.

Krok má proto vždy 1/120 sekundy a mění se jejich **počet**. Čas snímku se přičítá do `pending_time` a simulace z něj
ukousne tolik celých kroků, kolik se vejde:

```odin
step_count := int(pending_time / Step_Time)
pending_time -= f32(step_count) * Step_Time
step_count = min(step_count, Max_Steps_Per_Frame)
```

Při 60 snímcích za sekundu to jsou obvykle dva kroky, při 120 jeden. Zbytek se přenáší do dalšího snímku. Horní mez
chrání před začarovaným kruhem: pomalý snímek by si vyžádal víc kroků, ty by další snímek ještě zpomalily, a tak dál.

Krok navíc nesmí být příliš dlouhý. Informace se v jednom kroku dostane jen k nejbližšímu sousedovi. Kdyby se vlna měla
za tu dobu dostat o moc dál, výpočet by ji nestíhal a začal by kmitat do nekonečna. Pro naši mřížku musí být
`Wave_Speed * Step_Time / Cell_Size` menší než 1/√2 ≈ 0,71. My máme 0,43 a hlídá to `#assert`.

## 10.6 Zápis do textury

K osvětlení potřebujeme normálu, a k té sklon hladiny. Spočítá ho druhý compute shader `build_surface`. Podívá se na oba
sousedy ve směru x a oba ve směru z a rozdíl výšek vydělí jejich vzdáleností. Výsledek zapíše do **textury**:

```
slope := vec2(right - left, front - back) / (2.0 * data.cell_size);
...
texture_store(data.surface, ivec2(x, z), vec4(slope, in_group, 1.0));
```

Proč ne do pole? Protože sklon bude číst fragment shader, a to na libovolném místě mezi body. Z textury ho sampler
rovnou přečte **vyhlazený** lineárním filtrem. Z pole bychom museli načíst čtyři hodnoty a průměrovat je sami.

Texturu pro zápis poznáte podle dvou věcí. Při vytvoření má usage `.Storage`, a protože z ní chceme i číst samplerem,
také `.Sampled`:

```odin
surface_texture := gpu.texture_alloc_and_create(
    {
        type = .D2,
        dimensions = {Grid_Size, Grid_Size, 1},
        format = .RGBA16_Float,
        usage = {.Sampled, .Storage},
    },
)
```

A descriptor heap má pro zápis **zvláštní tabulku**. Naše jediná textura je v obou, pokaždé na indexu 0:

```odin
gpu.descriptor_heap_set_textures(heap, 0, {gpu.texture_view_descriptor(surface_texture, {})})
gpu.descriptor_heap_set_textures_rw(heap, 0, {gpu.texture_rw_view_descriptor(surface_texture, {})})
```

V shaderu mají indexy různé typy, `texture_id` pro čtení a `texture_rw_id` pro zápis. S druhým z nich fungují dvě
funkce:

| Funkce | Co dělá |
|---|---|
| `texture_store(t, ivec2(x, y), hodnota)` | zapíše texel |
| `texture_load(t, ivec2(x, y))` | přečte texel |

Obě pracují s **celočíselnými** souřadnicemi texelu, bez UV, bez filtrování a bez sampleru. Hodnota je vždy `vec4`.

### Formát

`.RGBA8_Unorm` umí jen čísla od 0 do 1, po krocích 1/255. Sklon může být záporný a jemné odstupňování je na odlescích
vidět. Použijeme proto `.RGBA16_Float`, čtyři šestnáctibitová desetinná čísla na texel. Potkáme ho znovu v kapitole 11.
Formáty `_SRGB` se pro zápis z compute shaderu obvykle použít nedají.

Klávesa 3 ukáže, co v textuře je. Červená je sklon ve směru x, zelená ve směru z.

## 10.7 Bariéry

V kapitole 3 jsme si řekli pravidlo: kdykoli GPU zapíše data, která pak čte jiný příkaz, musí mezi nimi být bariéra.
Tady je takových míst několik:

![Bariéry v jednom snímku](obrazky/10-bariery.svg)

**Mezi kroky simulace.** Druhý krok čte to, co zapsal první. Dispatche na sebe samy od sebe nečekají, a tak je po každém
bariéra:

```odin
gpu.cmd_barrier(cmd_buf, .Compute, .Compute)
```

**Mezi výpočtem a kreslením.** Výšky čte vertex shader, texturu fragment shader. Obě fáze musí být uvedené, protože
nové hodnoty budou zaručeně viditelné jen v té, kterou jmenujeme:

```odin
gpu.cmd_barrier(cmd_buf, .Compute, .Vertex_Shader)
gpu.cmd_barrier(cmd_buf, .Compute, .Fragment_Shader)
```

**Mezi snímky.** Předchozí snímek se může ještě kreslit, a tedy číst hladinu i texturu, které chceme přepsat. Pravidlo
z kapitoly 3 platí i naopak: ani **zápis** nesmí předběhnout dřívější čtení. Na začátku snímku proto stojí:

```odin
gpu.cmd_barrier(cmd_buf, .All, .Compute)
```

Bariéra platí i pro dříve odeslané command buffery ve stejné frontě, takže na předchozí snímek opravdu počká.

> Chybějící bariéra se nemusí nijak projevit a validační vrstvy ji tady neodhalí. Platí pro ni totéž co pro souběh
> v části 10.4. Zkusit si to můžete ve cvičení 1.

> no_gfx má i frontu `.Compute`, která může běžet souběžně s kreslením. Využije se u dlouhých výpočtů, které nemusí být
> hotové v tomto snímku. Command buffery z různých front se synchronizují semafory. Nám stačí hlavní fronta.

## 10.8 Kreslení hladiny

### Síť bez vrcholů

Hladina má trojúhelníkovou síť s vrcholem v každém bodě mřížky. Polohu v rovině i UV ale určuje číslo vrcholu a výška už
v paměti je. Pole vrcholů tak vůbec nepotřebujeme, stačí index buffer:

```
grid_pos := vec2(float(vert_id % n), float(vert_id / n)) + 0.5;
pos := (grid_pos - 0.5 * float(n)) * frame.cell_size;

out.world_pos = vec3(pos.x, frame.cells[vert_id].height, pos.y);
```

To je celé propojení simulace s kreslením. Vertex shader dostane ukazatel na totéž pole, do kterého před chvílí
zapisoval compute shader. Data vůbec neopustila GPU.

> V klasických API musí mít buffer předem dané, že bude sloužit jako vertex buffer i jako storage buffer, a pro každé
> použití se připojuje jinak. Pro nás je to pořád jen paměť a ukazatel.

### Koule, o které CPU neví všechno

Koule se houpe na vlnách, ale výšku vody CPU nezná. Mohlo by si ji zkopírovat přes paměť `.Readback`, jenže výsledek by
přišel až o snímek či dva později. Jednodušší je předat vertex shaderu číslo bodu, na kterém objekt plave, a ten si
výšku přečte sám:

```
if obj.float_cell >= 0
{
    world_pos.y += obj.frame.cells[obj.float_cell].height;
}
```

Je to častý způsob uvažování: když výsledek vznikl na GPU a je potřeba na GPU, CPU do toho nemusí vstupovat.

### Barva vody

Povrch s výškou h(x, z) má normálu (−sklon x, 1, −sklon z), stačí ji normalizovat. Voda se pak skládá ze dvou částí:
z vlastní modrozelené barvy a z odrazu oblohy. Směr odrazu známe z Phongova modelu v kapitole 8, jen místo světla
zrcadlíme pohled. Oblohu zatím nahrazuje přechod mezi dvěma barvami a slunce mocnina jako u lesku.

O poměru obou částí rozhoduje úhel pohledu. Když se díváte na vodu shora, vidíte do ní. Když se díváte podél hladiny,
zrcadlí jako sklo. Tomu se říká **Fresnelův jev** a dobře ho vystihuje jednoduchý odhad:

```
reflectance := 0.02 + 0.98 * pow(1.0 - n_dot_v, 5.0);
```

Kolmo se odrážejí 2 % světla, těsně u hladiny skoro všechno. Důkladněji se k němu vrátíme v kapitole 14.

## 10.9 Kdy sáhnout po compute shaderu

Compute shader se hodí, když:

- stejný výpočet probíhá pro **tisíce prvků** a ty na sobě nezávisí,
- výsledek zase potřebuje GPU, takže se nemusí kopírovat zpátky,
- výstupem není obrázek z trojúhelníků.

Nevyplatí se na desítky prvků ani na práci, ve které každý krok čeká na předchozí. Tam je CPU rychlejší a jednodušší.

Kromě simulací se compute shadery používají na částice, zpracování obrazu, animaci postav nebo výběr toho, co se bude
kreslit. K poslednímu z nich se vrátíme v kapitole 15 a spojíme ho s nepřímým kreslením. Příště ale zůstaneme
u obrazu a naučíme se kreslit do vlastní textury místo do okna.

## Shrnutí

- Compute shader nepatří ke kreslení. Dostane číslo vlákna a ukazatel na data a výsledek sám zapíše do paměti.
- `cmd_dispatch` zadává počet **skupin**. Velikost skupiny se určuje při vytvoření shaderu, obvykle má 64 vláken.
- Mezi vlákny jednoho dispatche není žádné pořadí. Vlákno proto nesmí číst, co jiné ve stejném dispatchi zapisuje.
- Když nový stav závisí na sousedech, pomohou dvě pole, která si střídají role.
- Data, která zapisuje i čte jen GPU, stačí mít jednou pro všechny snímky v letu.
- Simulace má pevný krok a na snímek jich připadá různý počet.
- Textura pro zápis potřebuje usage `.Storage` a místo v tabulce pro zápis. V shaderu slouží `texture_store`.
- Bariéra patří mezi dispatche, mezi výpočet a kreslení i před zápis do dat, která ještě čte předchozí snímek.

## Pojmy z této kapitoly

| Pojem | Význam |
|---|---|
| compute shader | shader pro obecné výpočty mimo řetězec kreslení |
| skupina vláken (*workgroup*) | blok vláken, který běží na jednom jádře GPU |
| dispatch | příkaz, který spustí zadaný počet skupin |
| `@global_invocation_id` | pořadí vlákna v celém dispatchi |
| `@local_invocation_id` | pořadí vlákna ve skupině |
| `@workgroup_id` | pořadí skupiny v dispatchi |
| `mut[] T`, `mut^ T` | v NOSL ukazatele, přes které se smí zapisovat |
| souběh (*data race*) | výsledek závisí na tom, které vlákno bylo rychlejší |
| ping-pong | dvě pole nebo textury, které si střídají čtení a zápis |
| `.Storage` | usage textury, do které zapisuje shader |
| Fresnelův jev | povrch odráží víc světla při pohledu podél něj |

## Co si vyzkoušet

1. Smažte bariéru mezi kroky simulace. Změnilo se něco? A když smažete i ostatní bariéry? Proč nestačí vyzkoušet to na
   jednom počítači?
2. Zvyšte `Wave_Speed` na 4. Co řekne překladač? Pak `#assert` zakomentujte a podívejte se, před čím vás chránil.
3. Zjemněte mřížku na 512 × 512 bodů. Co dalšího musíte změnit, aby simulace zůstala stabilní a běžela stejně rychle?
   Kolikrát víc práce teď GPU má?
4. Nastavte `Group_Size` na 1. Simulace funguje dál, ale co ukáže režim 4 a proč?
5. Předejte v obou směrech jen polovinu počtu skupin simulace. Která část hladiny se hýbe a co je ve zbytku? Kdo to tam
   zapsal?
6. Postavte doprostřed bazénu kulatý ostrov. V `simulate` se k sousedovi, který leží uvnitř, chovejte jako ke stěně,
   tedy použijte místo něj vlastní výšku bodu. Body uvnitř nechte v klidu. Jak se vlny kolem ostrova chovají?
7. Přidejte do vody pěnu. V textuře je volná čtvrtá složka: zapište do ní, jak moc je hladina prohnutá, a ve fragment
   shaderu podle ní přimíchejte bílou.
8. Zkontrolujte, že vody nepřibývá. Po stisku klávesy zkopírujte hladinu do paměti `.Readback`, počkejte na dokončení a
   na CPU spočítejte průměrnou výšku. Jakou bariéru musíte dát před kopii? Vychází průměr přesně nula?
9. Napište třetí compute shader, který simuluje tisíc částic: kapky, které vystříknou na místě dopadu kamene a padají
   zpět do vody. Nakreslete je instancingem z kapitoly 9. Proč tentokrát jedno pole stačí?
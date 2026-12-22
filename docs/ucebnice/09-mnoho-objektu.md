# Kapitola 9: Mnoho objektů

Dosud jsme měli ve scéně nanejvýš pár desítek objektů a každý kreslil vlastní příkaz. V této kapitole jich budou
desítky tisíc. Naučíme se:

- nakreslit jednu síť mnohokrát jediným příkazem (**instancing**),
- poskládat instanci ve vertex shaderu z pár čísel místo matice,
- předat GPU **pole** struktur, aniž by se obě strany rozešly,
- nechat GPU, ať si parametry kreslení přečte z paměti (**nepřímé kreslení**).

Program najdete v `examples/09_many_objects/`. Přeložte a spusťte ho:

```sh
./build.sh
build/09_many_objects
```

Uvidíte louku se 160 stromy, 200 kameny a 32 tisíci trsy trávy, které se vlní ve větru.

![Okno programu](obrazky/09-okno.png)

Kamera, mezerník a Escape fungují stejně jako v kapitole 8. Klávesa G mění množství trávy: 2, 8, 32 nebo 128 tisíc trsů.
Klávesy 1 až 3 přepínají způsob kreslení:

| Klávesa | Způsob |
|---|---|
| 1 | jeden příkaz na každou síť, instancing (část 9.2) |
| 2 | nepřímé kreslení (části 9.5 a 9.6) |
| 3 | samostatný příkaz pro každý objekt (část 9.1) |

Obraz je ve všech režimech **stejný**. Liší se jen množství práce, a to ukazuje titulek okna: počet kreslicích příkazů,
čas CPU na přípravu jednoho snímku a počet snímků za sekundu.

## 9.1 Co stojí jeden příkaz

Přepněte na klávesu 3 a sledujte titulek. Louka se kreslí stejně jako scéna v kapitole 8: pro každý objekt zapíšeme
strukturu do arény a zavoláme `gpu.cmd_draw_indexed`. Příkazů je teď přes 32 tisíc.

Jeden příkaz je levný. CPU ověří parametry, zapíše ukazatele na data a přidá pár položek do command bufferu, dohromady
zhruba půl mikrosekundy. Jenže se to sčítá:

| Režim | Trsy trávy | Příkazy | Čas CPU |
|---|---|---|---|
| 1 | 32 000 | 5 | 0,05 ms |
| 3 | 2 000 | 2 521 | 1,4 ms |
| 3 | 32 000 | 32 521 | 20 ms |
| 3 | 128 000 | 128 521 | 86 ms |

Čísla jsou z jednoho počítače s Linuxem a na vašem vyjdou jiná, důležitý je poměr. Při 60 snímcích za sekundu máme na
celý snímek 16,7 ms. S 32 tisíci příkazy je vyčerpá samotné zapisování příkazů, a to CPU ještě nepočítalo nic
užitečného.

Malé příkazy jsou drahé i pro GPU. Každý musí načíst a připravit, a když nakreslí jen 18 trojúhelníků, tisíce jejích
jader nemají co dělat.

> Titulek měří i validaci. Když máte nainstalované validační vrstvy, kontrolují každý příkaz a režim 3 je několikrát
> pomalejší. Hodnoty v tabulce jsou naměřené s vypnutou validací, tedy s `gpu.init(validation = false)`. Vypínejte ji
> jen kvůli měření.

## 9.2 Instancing

Všechny trsy trávy mají stejnou síť. Liší se jen polohou, natočením, velikostí a odstínem. Místo tisíců příkazů
„nakresli trs" proto chceme říct „nakresli trs 32 000krát".

K tomu slouží poslední parametr funkce `gpu.cmd_draw_indexed`, který jsme zatím nevyplňovali:

```odin
gpu.cmd_draw_indexed(cmd_buf, data, frame_data, indices, instance_count)
```

GPU projde celý index buffer tolikrát, kolik je `instance_count`. Jednomu průchodu se říká **instance**. Vertex shader
dostane kromě čísla vrcholu i číslo instance, v NOSL atributem `@instance_id`, a najde si podle něj její data v poli:

```
vertex := draw.verts[vert_id];
instance := draw.instances[instance_id];
```

![Jedna síť a pole instancí](obrazky/09-instancing.svg)

To je celé. Pole instancí je obyčejná paměť GPU a předáváme ho ukazatelem jako vrcholy.

> V klasických API se data instancí popisují jako zvláštní druh vertex bufferu, který se posouvá jednou za instanci. My
> si čteme pole podle indexu, a proto nic takového nepotřebujeme.

### Kde instance leží

Tráva se nehýbe z místa, její data se nemění. Připravíme je jednou před smyčkou a zkopírujeme do paměti `.GPU`, stejně
jako vrcholy. V režimu 1 tak CPU za snímek zapíše jen data snímku a pět malých struktur, ať je trsů 2 tisíce,
nebo 128 tisíc.

Instance všech druhů jsou v jednom poli za sebou: zem, stromy, kameny, tráva. Každá síť dostane ukazatel na začátek své
části. Shader pak indexuje od nuly a o ostatních druzích neví:

```odin
instances = gpu.subslice(instances, group.first).gpu.ptr,
```

Strom má dvě sítě, kmen a korunu, protože mají různou barvu. Obě dostanou ukazatel na **tytéž** instance, takže koruna
vždy sedí na svém kmeni.

### Jen část pole

Klávesa G nic nenahrává ani nepočítá. V paměti je pořád všech 128 tisíc trsů a mění se jen `instance_count`. Protože
jsou v náhodném pořadí, pokryje louku rovnoměrně i jejich začátek:

![2 000 a 128 000 trsů trávy](obrazky/09-trava.png)

Počet příkazů se nezmění, čas CPU také ne. GPU ale pracuje víc, 128 tisíc trsů je 2,3 milionu trojúhelníků. **Instancing
ulehčí hlavně CPU.** Každý vrchol každé instance se pořád musí spočítat.

### Instance není na všechno

Všechny instance jednoho příkazu mají stejnou síť, stejné shadery a stejné nastavení. Cokoli se má lišit, musí být
v datech instance. Hodí se proto na trávu, listí, kameny, cihly nebo částice, ne na deset různých soch.

Instance také nemá být příliš malá. GPU mezi instancemi nesdílí výsledky vertex shaderu a některé GPU neumí zpracovat
instance o několika vrcholech dohromady. Proto je naší instancí celý trs se šesti stébly, a ne jedno stéblo.

## 9.3 Instance bez matice

V kapitole 8 měl každý objekt dvě matice 4×4, celkem 128 bajtů. Pro 128 tisíc trsů by to bylo 16 MB. Většinu čísel
přitom nepotřebujeme, protože tráva i stromy stojí svisle. Stačí šest čísel, 24 bajtů:

```odin
Instance :: struct {
    pos: [3]f32,
    yaw: f32,
    scale: f32,
    tint: f32,
}
```

`yaw` je otočení kolem svislé osy a `tint` říká, kolikrát je instance světlejší než základní barva. Vertex shader udělá
totéž, co by udělala matice `translate(pos) * rotate_y(yaw) * scale(scale)`, jen rozepsané:

```
s := sin(instance.yaw);
c := cos(instance.yaw);
local := vertex.pos * instance.scale;
world_pos := instance.pos + vec3(c * local.x + s * local.z, local.y, c * local.z - s * local.x);
```

Normálu stačí otočit. Měřítko je ve všech osách stejné, takže transponovanou inverzi z kapitoly 8 nepotřebujeme.

Sinus a kosinus se počítají pro každý vrchol znovu. GPU to nevadí. Číst z paměti pětkrát víc dat by bývalo horší. Je to
častá úvaha: **výpočet je na GPU levný, paměť drahá.**

### Vítr

Když už polohu počítá shader, může ji i měnit v čase. CPU předá jediné číslo `time` a o pohyb se nestará:

```
phase := 0.35 * instance.pos.x + 0.2 * instance.pos.z;
wind := 0.6 + sin(1.6 * draw.frame.time - phase) + 0.3 * sin(4.3 * draw.frame.time - 5.0 * phase);
world_pos.x += draw.sway * local.y * local.y * wind;
```

- `phase` závisí na poloze instance, takže se tráva neohýbá najednou, ale krajinou běží vlny.
- Dvě sinusovky s různou rychlostí působí méně pravidelně než jedna. Konstanta 0,6 znamená, že vítr fouká převážně
  jedním směrem.
- Druhá mocnina výšky drží bod u země na místě a špičku vychýlí nejvíc. Stéblo se proto ohne, místo aby se posunulo.
- `sway` je pro každou síť jiné: tráva má 0,6, stromy skoro nic a kameny nulu.

### Osvětlení trávy

Stéblo je plochý list. Musí být vidět z obou stran, a proto v tomto programu vypínáme zahazování zadních stran
(`cull_mode = .None`).

Kdyby měla stébla normálu kolmou na svou plochu, byla by každé jinak světlé a louka by vypadala jako rozsypaná sláma.
Všechny normály v trávě proto míří **nahoru**, jako by patřily zemi pod ní. Není to správně, ale vypadá to lépe. Dojem
hloubky přidává ztmavení u země, kde by si stébla ve skutečnosti stínila. Určuje ho souřadnice v, která je na špičce 0
a u země 1.

## 9.4 Pole struktur

V kapitole 6 jsme si slíbili, že se vrátíme k velikosti struktur. Dokud shaderu předáváme ukazatel na **jednu**
strukturu, stačí, aby seděly polohy položek. V poli musí sedět i **velikost prvku**, protože z ní se počítá, kde leží
prvek číslo i: `začátek + i · velikost`.

Kdybychom přece jen chtěli v instanci matici a barvu, narazili bychom:

![Rozdílná velikost prvku](obrazky/09-velikost-prvku.svg)

Matice `matrix[4, 4]f32` se v Odinu zarovnává na 16 bajtů, a tak Odin zaokrouhlí i velikost celé struktury na násobek
16. NOSL zarovnává `mat4` na 4 bajty a nic nepřidá. Taková chyba je zákeřná: první objekt je v pořádku a každý další je
rozbitý o kousek víc.

Oprava je jednoduchá, doplníme výplň i do struktury v NOSL. V naší `Instance` jsou samé čtyřbajtové hodnoty, a tak vyjde
na obou stranách 24 bajtů. Struktura `Draw` z následující části obsahuje ukazatele. Ty obě strany zarovnávají na
8 bajtů, takže se 60 bajtů položek zaokrouhlí na 64 v Odinu i v NOSL. Aby nás budoucí úprava nezaskočila, hlídá
velikosti překladač Odinu:

```odin
#assert(size_of(Instance) == 24)
#assert(size_of(Draw) == 64)
```

Shader takto zkontrolovat nejde. Když se `#assert` ozve, je potřeba projít obě struktury a pak číslo opravit.

## 9.5 Nepřímé kreslení

Zatím jsme počty indexů a instancí předávali jako parametry funkce. CPU je v okamžiku volání musí znát a zapíše je
přímo do command bufferu. GPU si je ale umí přečíst i z **paměti**, až na příkaz dojde. Tomu se říká **nepřímé
kreslení** (*indirect drawing*). Parametry mají pevně danou strukturu, kterou definuje no_gfx:

```odin
Draw_Indexed_Indirect_Command :: struct
{
    index_count: u32,
    instance_count: u32,
    first_index: u32,
    vertex_offset: i32,
    first_instance: u32,
}
```

- `index_count` a `instance_count` už známe.
- `first_index` říká, kde v index bufferu síť začíná.
- `vertex_offset` se přičte ke každému indexu. Hodí se, když jsou ve společném poli i vrcholy všech sítí. My ho
  necháváme nulový, protože každá síť má vlastní ukazatel `verts`.
- `first_instance` se přičte k `@instance_id`. Také ho necháváme nulový, každé kreslení má vlastní ukazatel na instance.
  Pozor, jiná hodnota by v no_gfx ani nebyla povolená: vyžaduje funkci Vulkanu, kterou no_gfx nezapíná.

Příkaz může používat jen jeden index buffer. Indexy všech sítí proto při nahrávání zkopírujeme za sebe do jednoho pole
a u každé sítě si zapamatujeme, kde začíná a kolik indexů má.

### Příkaz a data pohromadě

Shader potřebuje pro každé kreslení ještě barvu, vítr a ukazatele na data. Přidáme je do stejné struktury hned za
příkaz:

```odin
Draw :: struct {
    using command: gpu.Draw_Indexed_Indirect_Command,
    sway: f32,
    frame: rawptr,
    verts: rawptr,
    instances: rawptr,
    color: [3]f32,
}
```

Prvních 20 bajtů čte hardware, zbytek shader:

![Přímé a nepřímé kreslení](obrazky/09-neprime.svg)

Pole pěti struktur `Draw` naplníme v každém snímku ve všech režimech stejně. V režimu 1 předá CPU parametry funkci
`gpu.cmd_draw_indexed`. Kdyby režim 2 kreslil sítě po jedné, předal by místo nich jen adresu struktury:

```odin
gpu.cmd_draw_indexed_indirect(cmd_buf, draw, frame_data, indices, draw)
```

Ukazatel `draw` je tu dvakrát, pokaždé v jiné roli. Poprvé jako data pro vertex shader, podruhé jako adresa příkazu pro
hardware.

### Bariéra

Pole `Draw` zapisuje CPU před odesláním command bufferu, a tak žádnou bariéru nepotřebuje. Stejně jako u ostatních dat
snímku ho ale máme pro každý snímek v letu zvlášť. Až bude příkazy zapisovat compute shader, budeme potřebovat bariéru
s příznakem `.Draw_Arguments`, protože je GPU čte ještě před vertex shaderem.

## 9.6 Více kreslení jedním příkazem

Příkazy leží v paměti za sebou, a tak je GPU může projít sama. K tomu slouží `gpu.cmd_draw_indexed_indirect_multi`:

```odin
draw_count := gpu.arena_alloc(frame_arena, u32)
draw_count.cpu^ = len(Mesh_Id)
gpu.cmd_draw_indexed_indirect_multi(cmd_buf, draws, frame_data, indices, draws, draw_count)
```

Celá louka je teď jediný příkaz. V paměti je i **počet** kreslení, CPU ho proto také nemusí znát.

Data pro vertex shader jsou společná pro celý příkaz, takže mu předáme rovnou celé pole. Kolikáté kreslení právě
probíhá, prozradí atribut `@draw_id`:

```
vert :: #vertex (vert_id: uint @vert_id, instance_id: uint @instance_id, draw_id: uint @draw_id, draws: []Draw @data)
    -> Vert_Output
{
    draw := draws[draw_id];
    ...
```

Při ostatních způsobech kreslení je `@draw_id` nula a předáváme ukazatel na jedinou strukturu, takže `draws[0]` je opět
ta správná. Všem režimům proto stačí jeden shader.

> NOSL má pro data za příkazem i zkratku, parametr s atributem `@indirect_data`. Funguje ale jen při nepřímém kreslení.

### Kolik kreslení nejvýš

Funkci předáváme počet v paměti, ale ovladač chce předem znát i jeho **horní mez**. no_gfx ji odvodí sám: kolik struktur
se od zadané adresy vejde do konce alokace. Proto pole `Draw` neleží v aréně, jak jsme zvyklí. Aréna má blok 1 MB, vešlo
by se do něj přes 16 tisíc struktur a ovladač KosmicKrisp na Macu prochází na CPU každou z nich, i když je skutečný
počet 5. Pole má tedy vlastní alokaci přesně na míru:

```odin
draws = gpu.mem_alloc(Draw, len(Mesh_Id))
```

### Podpora

Tuto funkci nemusí umět každé GPU. Program se zeptá při startu, odpověď vypíše do terminálu a když je záporná, kreslí
režim 2 cyklem po jednom kreslení:

```odin
multi_draw_supported := .Draw_Indirect_Multi in gpu.features_available()
```

## 9.7 K čemu je to dobré

S pěti sítěmi režim 2 nic nezrychlí. Pět příkazů, nebo jeden, to je jedno. Podstatné je, že parametry kreslení jsou
**obyčejná data v paměti** a nezáleží na tom, kdo je zapsal.

Podívejte se kamerou k obloze. CPU i GPU pracují dál, jako by louka byla vidět: vertex shader spočítá všechny vrcholy
a teprve pak GPU trojúhelníky mimo obraz zahodí. Lepší by bylo vybrat napřed jen instance, které vidět jsou. Vybírat
z desítek tisíc objektů je práce jako stvořená pro GPU. Ta pak ale musí sama určit, kolik se jich nakreslí. Přesně to
nepřímé kreslení umožňuje.

Chybí nám k tomu způsob, jak na GPU spustit obecný výpočet. Naučíme se ho hned v příští kapitole a obojí spojíme
v kapitole 15.

## Shrnutí

- Každý kreslicí příkaz stojí CPU čas. Desítky tisíc příkazů na snímek jsou příliš.
- Instancing nakreslí stejnou síť mnohokrát jedním příkazem. Shader si data instance přečte z pole podle `@instance_id`.
- Data instancí mají být malá. Místo matice často stačí poloha, úhel a měřítko.
- Pohyb, který jde spočítat z času a polohy, patří do vertex shaderu.
- V poli struktur musí v Odinu i v NOSL sedět i velikost prvku.
- Při nepřímém kreslení čte GPU parametry z paměti. Jeden příkaz tak může provést celé pole kreslení a shader je rozliší
  podle `@draw_id`.
- Instancing ani nepřímé kreslení nezmenší práci s vrcholy na GPU. K tomu je potřeba neviditelné objekty vynechat.

## Pojmy z této kapitoly

| Pojem | Význam |
|---|---|
| instancing | nakreslení stejné sítě mnohokrát jedním příkazem |
| instance | jedno opakování sítě s vlastními daty |
| `@instance_id` | pořadí instance v kreslení |
| nepřímé kreslení (*indirect drawing*) | kreslení, jehož parametry čte GPU z paměti |
| `Draw_Indexed_Indirect_Command` | struktura s parametry jednoho nepřímého kreslení |
| `@draw_id` | pořadí kreslení v rámci jednoho nepřímého příkazu |

## Co si vyzkoušet

1. Přepněte na klávesu 3 a klávesou G postupně přidávejte trávu. Kolik mikrosekund stojí jeden příkaz? Zkuste totéž
   s vypnutou validací.
2. Přičtěte ve vertex shaderu k poloze instance `vec3(0.0, 0.05 * float(instance_id), 0.0)`, ale jen pro stromy. (Jak je
   v shaderu poznáte? Můžete přidat položku do `Draw`.) Co z toho vyčtete o pořadí instancí?
3. Přidejte na konec `Instance` v Odinu i v NOSL položku `lean` a stromy podle ní trochu nakloňte. Pak ji v NOSL zase
   smažte a v Odinu nechte. Co se stane s loukou a proč zem zůstala na místě?
4. Obarvěte každé kreslení podle `draw_id`, například `fract(vec3(0.38, 0.62, 0.83) * float(draw_id + 1))`. Porovnejte
   režimy 1 a 2. Proč se liší?
5. Přidejte do scény konvici z kapitoly 7: novou síť, skupinu instancí a barvu. Kolik kreslicích příkazů v režimu 2
   přibude?
6. Zapište do `draw_count` číslo 4. Co zmizí? Co by se mohlo stát, kdybyste do něj zapsali 6, a co tomu brání?
(Nápověda: část 9.6.)
7. Nechte růst trávu jen tam, kde nestojí kameny. Je lepší to zařídit při vytváření instancí, nebo v shaderu?
8. Nechte trávu uhýbat před kamerou. Přidejte do `Frame_Data` její polohu a stébla do vzdálenosti 1,5 metru odkloňte
   směrem od ní. Nezapomeňte, že bod u země má zůstat na místě.
9. Seřaďte trsy trávy při startu podle vzdálenosti od středu louky. Co teď dělá klávesa G?

# Kapitola 16: Deferred rendering

V kapitole 8 jsme slíbili ukázat, co s tím, když lamp není pár, ale stovky. Dosavadní shader prochází pro každý pixel
všechny lampy a většina z nich je přitom tak daleko, že k výsledku nic nepřidá. V této kapitole oddělíme kreslení
objektů od počítání světla a každému pixelu najdeme jen ty lampy, které na něj opravdu svítí. Naučíme se:

- kreslit do **více barevných attachmentů** najednou,
- uložit vlastnosti povrchu do **G-bufferu** a osvětlit ho až potom,
- dát lampám konečný dosah,
- přidělit lampy částem obrazu dvěma způsoby: **krychlemi** a **dlaždicemi**.

Kapitola je nepovinná. Jen se v ní spojí věci, které už umíte: PBR, kreslení do textur, míchání i compute shadery.

Program najdete v `examples/16_deferred_rendering/`. Přeložte a spusťte ho:

```sh
./build.sh
build/16_deferred_rendering
```

![Okno programu](obrazky/16-okno.png)

V noční zahradě svítí 1 024 lamp a slabý měsíc. Kamera, mezerník a Escape fungují stejně jako v předchozích kapitolách.
Ostatní klávesy:

| Klávesa | Co udělá |
|---|---|
| 1 | *forward*: osvětlení se počítá při kreslení objektů jako dosud |
| 2 | *deferred*: osvětlení z G-bufferu, každý pixel projde všechny lampy (část 16.2) |
| 3 | *deferred*, lampy se kreslí jako krychle (část 16.4) |
| 4 | *deferred*, dlaždice se seznamy lamp (část 16.5) |
| V | ukáže obsah G-bufferu, naposledy počet lamp v dlaždicích |
| G | změní počet lamp: 64, 256, 1 024 |

Všechny čtyři způsoby dají **stejný obraz**, až na zaokrouhlení, které nepoznáte. Liší se jen tím, kolik je to stojí
práce. V režimu 1 klávesa V nic neukáže, žádný G-buffer v něm nevzniká.

> Titulek ukazuje počet snímků za sekundu, který kvůli V-Syncu nevyroste nad obnovovací frekvenci monitoru. Rozdíl
> uvidíte, až když GPU přestane stíhat. Kdyby stíhala i s 1 024 lampami, zvětšete okno.

## 16.1 Kolik lamp projde jeden pixel

Dosavadnímu způsobu se říká **forward rendering**. Fragment shader dostane bod povrchu, přečte texturu a hned spočítá
celé osvětlení. Má to dvě slabá místa:

- **Cyklus přes všechny lampy.** S 1 024 lampami se v každém fragmentu 1 024krát ptáme, jestli lampa dosvítí.
- **Práce na zakrytých površích.** Když se nejdřív nakreslí podlaha a pak před ni sloup, osvětlení podlahy jsme
  počítali zbytečně. V naší scéně připadá na jeden pixel obrazu průměrně 1,2 fragmentu, a to je v ní ještě pětina
  pixelů s prázdným nebem. Ve složité scéně to bývá víc.

Druhý problém má i jednodušší řešení. Objekty se nakreslí dvakrát, nejdřív jen do hloubky a podruhé s testem, který
pustí jen viditelný povrch (*depth prepass*). GPU v počítačích Apple navíc umí zakryté fragmenty neprůhledných objektů
vynechat sama, protože si u každé dlaždice nejdřív zjistí, co je vidět. Na Macu proto čekejte hlavní rozdíl u prvního
bodu.

Tady je počet průchodů lampami na jeden pixel, průměr přes celý obraz z počátečního místa kamery:

| Režim | 64 lamp | 256 lamp | 1 024 lamp |
|---|---|---|---|
| 1, forward | 77 | 308 | 1 231 |
| 2, deferred, všechny lampy | 51 | 206 | 823 |
| 3, krychle | 2,6 | 8,2 | 32 |
| 4, dlaždice | 1,3 | 3,9 | 14 |
| *lampy, které na pixel opravdu svítí* | 0,6 | 1,5 | 4,5 |

Číslo u forward renderingu předpokládá GPU, které zakryté fragmenty nevynechává.

## 16.2 G-buffer

**Deferred rendering** (odložené vykreslování) rozdělí práci na dvě části:

![Forward a deferred](obrazky/16-pruchody.svg)

1. Objekty se nakreslí do několika textur, ale místo osvětlené barvy se uloží **vlastnosti povrchu**. Sadě těchto
   textur se říká **G-buffer** (*geometry buffer*).
2. Jediný trojúhelník přes celý obraz spustí pro každý pixel shader, který vlastnosti přečte a spočítá osvětlení.

Druhá část už o objektech nic neví. Každý pixel se osvětlí **právě jednou**, ať přes něj leželo povrchů kolik chtělo.

### Co uložit

Shader z kapitoly 14 potřebuje barvu, kovovost, drsnost, normálu a polohu. Vejdou se do tří textur:

| Textura | Formát | Obsah | Bajty na pixel |
|---|---|---|---|
| `.Color_Metallic` | `.RGBA8_SRGB` | barva, v alfě kovovost | 4 |
| `.Normal_Roughness` | `.RGBA16_Float` | normála ve světě, v alfě drsnost | 8 |
| `.Depth` | `.D32_Float` | hloubka | 4 |

![Barva, normála, drsnost s kovovostí a hloubka](obrazky/16-g-buffer.png)

Barva je v sRGB ze stejného důvodu jako v kapitole 5, osm bitů tak vystačí i pro tmavé odstíny. Převod se netýká alfy,
kovovost se uloží beze změny. Normála potřebuje víc než osm bitů. Na hladké kouli by jinak 256 stupňů bylo na odlescích
vidět. Alfa v G-bufferu nemá s průhledností nic společného, je to jen čtvrté číslo, které máme k dispozici.

Tři textury dohromady zaberou 16 bajtů na pixel, na displeji Retina s oknem 2200 × 1200 asi 42 MB. V prvním průchodu se
zapíšou a ve druhém zase přečtou. Proto se vlastnosti do textur skládají co nejtěsněji. **Každý bajt G-bufferu platíme
za každý pixel.**

> V posledním obrázku jsou vidět i malé tečky lamp. Do hloubky se zapisují až při kreslení jejich koulí (část 16.6),
> osvětlení o nich neví.

### Více attachmentů najednou

Kapitola 1 slíbila, že barevných attachmentů může být víc. Stačí jich do render passu dát víc:

```odin
gpu.cmd_begin_render_pass(
    cmd_buf,
    {
        color_attachments = {{texture = targets[.Color_Metallic]}, {texture = targets[.Normal_Roughness]}},
        depth_attachment = depth_attachment,
    },
)
```

Fragment shader vrátí strukturu a číslo v `@io` určí, do kterého attachmentu položka patří:

```
G_Buffer :: struct
{
    color_metallic: vec4 @io(0),
    normal_roughness: vec4 @io(1),
}
```

Attachmenty mohou mít různé formáty, ale všechny mají stejný počet vzorků na pixel. Test hloubky je společný: fragment
zapíše buď do všech, nebo do žádného. Této technice se říká **MRT** (*multiple render targets*).

### Kam se poděla poloha

Poloha v tabulce chybí. Na tři čísla `f32` bychom potřebovali dalších 12 bajtů, a přitom ji známe. Pixel má souřadnice
x a y v NDC a z hloubkového bufferu dostaneme třetí. Do světa bod vrátí inverze matice `world_to_clip`:

```
pos := frame.clip_to_world * vec4(uv * 2.0 - 1.0, depth, 1.0);
```

Výsledek ještě vydělíme složkou w. Při cestě tam se w dělí proto, aby vznikla perspektiva (kapitola 6), a inverze matice
dělení neodstraní. Vyjde proto bod ve stejných homogenních souřadnicích jako v kapitole 4, tedy vynásobený nějakým w.

Hloubka 0 znamená nekonečno, a v tom místě se žádný objekt nenakreslil. Shader ji pozná a vrátí barvu nebe.

### Osvětlení

Druhý průchod je trojúhelník přes celý obraz z kapitoly 11. Funkce `read_surface` sestaví z textur stejnou strukturu
`Surface`, jakou si forward připraví z interpolovaných hodnot, a dál už je všechno společné. Funkce `global_light`
přidá měsíc a okolní světlo a `lamp_light` jednu lampu.

Textury čteme samplerem s filtrem `.Nearest`. Průměr dvou sousedních hloubek na okraji sloupu by byl bod ve vzduchu
mezi sloupem a pozadím, který ve scéně vůbec není.

Obraz se od režimu 1 liší nejvýš o dva stupně z 255. Způsobuje to zaokrouhlení barvy a normály v G-bufferu.

## 16.3 Lampa s dosahem

Režim 2 pořád prochází všechny lampy. Aby se některé daly vynechat, musíme vědět, kam až svítí. Útlum 1/d² ale nikdy
neklesne na nulu. Každé lampě proto dáme **dosah** (*range*) a útlum násobíme křivkou, která ho na hranici dosahu
hladce dovede k nule:

```
ratio2 := distance2 / (lamp.range * lamp.range);
fade := (1.0 - ratio2 * ratio2) * (1.0 - ratio2 * ratio2);
```

Pro vzdálenost d a dosah r je to (1 − (d/r)⁴)². Čtvrtá mocnina zařídí, že se blízko lampy skoro nic nezmění. V polovině
dosahu křivka ubere 12 %. Druhá mocnina na konci vyhladí přechod do nuly, aby kolem lampy nebyl vidět ostrý kruh.

Fyzikálně správné to není, světlo za hranicí zahazujeme. Dosah proto volíme tam, kde by z lampy stejně zbylo málo.
Program ho nastavuje podle jasu: `color` roste s druhou mocninou `range`, takže na hranici zbývá u všech lamp stejně
málo. Dosah mají od 2 do 4,5 metru.

> Od této chvíle „lampa svítí na povrch" znamená, že vzdálenost povrchu od středu lampy je menší než její dosah.
> Lampa je tedy pro výběr koule, stejně jako strom v kapitole 15.

## 16.4 Lampa jako krychle

Kterých pixelů se lampa týká? Jen těch, přes které je vidět její koule. Na hledání pixelů pokrytých nějakým tělesem
máme celou jednotku GPU, a tou je rasterizace. Kolem každé lampy tedy **nakreslíme krychli** a její fragment shader
přičte příspěvek té jedné lampy. Takovému tělesu se říká **objem světla** (*light volume*).

![Krychle kolem lampy](obrazky/16-krychle.svg)

Všechny krychle nakreslí jediný příkaz, instance je jedna lampa:

```odin
gpu.cmd_draw_indexed(cmd_buf, volume_data, volume_data, meshes[.Cube].indices, u32(lamp_count))
```

Pixel může ležet v dosahu mnoha lamp a jejich světlo se má sečíst. O to se postará míchání z kapitoly 13, tentokrát
s oběma činiteli `.One`: k tomu, co v attachmentu je, se nová hodnota prostě přičte. Na pořadí proto nezáleží. Základem
je měsíc a okolní světlo, které předtím nakreslil trojúhelník přes celý obraz.

Dva detaily:

- **Kreslíme zadní stěny**, `cull_mode = .Cull_CCW`. Když kamera vletí dovnitř krychle, přední stěny jsou za ní a lampa
  by zhasla. Zadní jsou vidět zvenku i zevnitř.
- **Místo v obrazu si počítáme sami.** NOSL ve fragment shaderu neumí říct, který pixel se právě kreslí. Vertex shader
  proto pošle polohu v clip space ještě jednou v obyčejném `@io` a fragment shader ji vydělí w.

Index lampy je celé číslo a interpolovat ho nemá smysl. Parametr `flat` říká, že se má použít hodnota z jednoho vrcholu
trojúhelníku:

```
lamp_index: uint @io(1, flat),
```

### Co je na krychlích drahé

Krychle zakryje i pixely, jejichž povrch je daleko za lampou nebo naopak před ní. Shader v nich poběží, spočítá
vzdálenost a vrátí nulu. S 1 024 lampami proběhne na pixel průměrně 32krát, ale svítí na něj jen 4,5 lampy.

Horší je, že každý fragment **znovu přečte celý G-buffer** a přes míchání znovu přečte a zapíše `.Scene`. Kde se
překrývá 32 krychlí, přečtou se tytéž hodnoty 32krát. Výpočet je levný a paměť drahá, a tak by bylo lepší přečíst povrch
jednou a projít všechny jeho lampy v jednom shaderu. K tomu ale musíme jejich seznam znát předem.

## 16.5 Dlaždice

Seznam pro každý pixel by byl zbytečně velký a sousední pixely by ho měly skoro stejný. Obraz proto rozdělíme na
**dlaždice** 16 × 16 pixelů a seznam vyrobíme pro každou z nich. Říká se tomu *tiled deferred rendering*.

![Lampy a dlaždice](obrazky/16-dlazdice.svg)

Seznamy vyrobí compute shader `cull_lamps`. Každá dlaždice má jedno vlákno a to udělá tři kroky.

**1. Rozsah hloubek.** Vlákno projde hloubky všech 256 pixelů a najde nejbližší a nejvzdálenější povrch. Naše hloubka
je `near / vzdálenost`, takže stačí dělit:

```
nearest := frame.near / largest_depth;
farthest := frame.near / smallest_depth;
```

**2. Boční roviny.** Dlaždice vytíná z prostoru úzký jehlan. Jeho roviny dostaneme stejně jako roviny záběru
v kapitole 15. Tam pro levý okraj obrazu platilo `x >= -w`, pro levý okraj dlaždice platí `x >= left * w`, kde `left` je
jeho souřadnice v NDC. Místo součtu řádků matice tak vyjde:

```
planes[0] = frame.clip_x - left * frame.clip_w;
planes[1] = right * frame.clip_w - frame.clip_x;
```

Pro `left` rovné −1 je to přesně vzorec z minulé kapitoly.

**3. Lampy.** Vlákno projde všechny lampy a do seznamu zapíše ty, jejichž koule zasahuje mezi všechny čtyři roviny
i mezi obě vzdálenosti. Vzdálenost ve směru pohledu je složka w v clip space, stačí tedy jeden skalární součin se
čtvrtým řádkem matice.

Cyklus přes všechny lampy tu máme pořád, ale jednou za 256 pixelů a s mnohem kratším tělem.

### Seznamy v paměti

Trik s prefixovým součtem z kapitoly 15 tentokrát nepotřebujeme. Každá dlaždice má v poli `tiles` pevné místo pro
256 čísel: první je počet lamp, za ním jejich indexy. Vlákna si proto nepřekážejí. Platíme za to pamětí, na okno
2200 × 1200 je to 10,6 MB a většina zůstane prázdná.

Kdyby se do dlaždice mělo vejít víc než 255 lamp, přebytečné zahodíme a dlaždice zůstane tmavší než její sousedé.
Mřížka tmavých čtverců v obrazu je typický příznak této chyby. Stiskněte V, dokud titulek neukáže „Lamps Per Tile":

![Počet lamp v dlaždicích](obrazky/16-lampy-v-dlazdicich.png)

Modrá je žádná lampa, zelená 32, červená 64 a víc. Plná dlaždice by byla bílá.

Všimněte si, kde je červená. U obzoru je v jedné dlaždici blízký sloup i podlaha o desítky metrů dál. Rozsah hloubek je
velký a vejdou se do něj i lampy, které visí mezi nimi a nesvítí na nic. Přesnější variantou jsou *clusters*: prostor
se rozdělí i do hloubky a každý díl má vlastní seznam.

### Použití seznamu

Shader osvětlení najde svou dlaždici a projde její seznam:

```
start := tile_start(frame, input.uv);
count := frame.tiles[start];
for i := uint(1); i <= count; i += 1
{
    result += lamp_light(surface, frame.lamps[frame.tiles[start + i]]);
}
```

G-buffer se přečte jednou a míchat není co. Výsledek je na pixel stejný jako v režimu 2, protože vynechané lampy by
přidaly přesně nulu. Tímhle porovnáním se výběr i ověřuje: přepínejte 2 a 4 se zastavenou animací a hledejte rozdíl.

> Tyto dlaždice jsou náš vlastní výpočet a s dlaždicemi, po kterých kreslí GPU v Macu (kapitola 1), nemají nic
> společného, jen se stejně jmenují.

### Bariéry

| Kde | Bariéra | Proč |
|---|---|---|
| začátek snímku | `.All` → `.All` | textury i seznamy jsou jen jedny a předchozí snímek je může ještě používat |
| po objektech | `.All` → `.All` | G-buffer včetně hloubky čte compute i fragment shader |
| po výběru lamp | `.Compute` → `.Fragment_Shader` | osvětlení čte seznamy |
| po osvětlení | `.All` → `.All` | koule lamp kreslí do `.Scene` a testují hloubku |
| po koulích | `.All` → `.All` | poslední průchod čte `.Scene`, případně hloubku |

Fáze `.All` je nejopatrnější volba. Hloubku zapisuje test hloubky a ten nemá v no_gfx vlastní fázi, takže se
bez ní neobejdeme.

## 16.6 Co do G-bufferu nepatří

Jeden pixel G-bufferu popisuje **jeden povrch** s jedním materiálem. Co se do toho nevejde, kreslí se po osvětlení
klasicky, tedy forward. V programu jsou to koule na místě lamp. Mají jen vlastní světlo a žádný odraz:

```odin
scene_attachment.load_op = .Load
depth_attachment.load_op = .Load
```

`.Load` zachová osvětlený obraz i hloubku objektů. Test hloubky pak funguje, jako by všechno kreslil jediný průchod,
a lampa za sloupem zůstane schovaná.

> Proč se koule nenakreslí už v průchodu s osvětlením? Ten hloubku čte jako texturu, a z attachmentu, do kterého se
> zároveň kreslí, číst nejde.

Stejně by se kreslilo i sklo z kapitoly 13, protože za ním je potřeba vidět další povrch. Lampy pro něj může shader
najít v seznamu dlaždice, jen se při výběru nesmí brát ohled na nejbližší povrch. Sklo je před ním.

### Kde je vyhlazování hran

V obrazu jsou zubaté hrany a MSAA chybí. Není to opomenutí. Na hraně sloupu by resolve zprůměroval normálu sloupu
a normálu podlahy a vyšel by povrch, který neexistuje. Osvětlit by se musel každý vzorek zvlášť a teprve pak průměrovat,
jenže NOSL jednotlivé vzorky číst neumí, a kdyby uměl, G-buffer by byl čtyřikrát větší. Hry s deferred renderingem
proto obvykle používají TAA nebo jiné vyhlazování hotového obrazu.

## 16.7 Kdy se co hodí

| | Forward | Deferred |
|---|---|---|
| Mnoho světel | jen se seznamy | ano |
| Zakryté povrchy | platí se i osvětlení | platí se jen zápis do G-bufferu |
| Průhledné objekty | ano | musí se kreslit forward |
| MSAA | ano | drahé nebo žádné |
| Různé druhy materiálů | každý má svůj shader | všechny se musí vejít do G-bufferu |
| Paměť a její přenosy | málo | G-buffer se zapíše a přečte |

Seznamy lamp s G-bufferem vlastně nesouvisejí. Stejně dobře je může použít i forward shader. Stačí mu hloubka, aby se
seznamy daly vyrobit předem, a tu dodá *depth prepass* z části 16.1. Tomuto spojení se říká **forward+** a zvládne mnoho
světel, sklo i MSAA. Moderní enginy používají oba přístupy a žádný není vždycky lepší. S třemi lampami zůstaňte
u obyčejného forward renderingu.

G-buffer má ještě jednu výhodu. Když už je po ruce normála a hloubka každého pixelu, dají se z nich počítat další
efekty: zatemnění koutů (*screen space ambient occlusion*) nebo odrazy toho, co je zrovna v obrazu.

Naše lampy nevrhají **stíny** a svítí skrz sloupy. Každá by potřebovala šest stínových map a pro tisíc lamp by se jich
v každém snímku muselo nakreslit šest tisíc. V praxi mají stíny jen nejdůležitější světla. Jinou cestou je ptát se
paprskem, jestli je lampa vidět, a to už je raytracing.

## Shrnutí

- Forward rendering počítá osvětlení při kreslení objektů, deferred až z G-bufferu a pro každý pixel jen jednou.
- Fragment shader může zapisovat do více barevných attachmentů, číslo v `@io` určuje který.
- Do G-bufferu se ukládají vlastnosti povrchu co nejúsporněji. Poloha se dopočítá z hloubky.
- Lampa s omezeným dosahem je koule a dá se vynechat všude, kam nedosáhne.
- Krychle kolem lamp vyberou pixely rasterizací a světlo se sčítá mícháním. Povrch se ale čte pro každou lampu znovu.
- Dlaždice mají seznam lamp z compute shaderu. Povrch se přečte jednou.
- Průhledné a zářící objekty se kreslí forward po osvětlení, se zachovanou hloubkou.

## Pojmy z této kapitoly

| Pojem | Význam |
|---|---|
| *forward rendering* | osvětlení se počítá při kreslení objektů |
| *deferred rendering* | nejdřív se uloží vlastnosti povrchů, osvětlení se počítá potom |
| G-buffer | textury s vlastnostmi viditelného povrchu v každém pixelu |
| MRT (*multiple render targets*) | kreslení do více barevných attachmentů najednou |
| *depth prepass* | předběžné nakreslení samotné hloubky |
| dosah (*range*) | vzdálenost, za kterou lampa nesvítí |
| objem světla (*light volume*) | těleso kolem dosahu lampy, které se kreslí místo ní |
| *tiled rendering* | každá dlaždice obrazu má vlastní seznam světel |
| *clusters* | dlaždice rozdělené i podle hloubky |
| *forward+* | forward rendering se seznamy světel pro dlaždice |
| `flat` | hodnota se mezi vrcholy neinterpoluje |

## Co si vyzkoušet

1. Změňte formát `.Normal_Roughness` na `.RGBA8_Unorm`. Hodnoty pak musí být od 0 do 1, normálu proto uložte jako
   `n * 0.5 + 0.5` a při čtení převeďte zpátky. Na kterých objektech je rozdíl vidět?
2. Přidejte do G-bufferu třetí barevný attachment pro světlo, které povrch sám vydává, a nechte zářit některé bedny.
   Osvětlí tím i své okolí?
3. Nastavte v `volume_frag` barvu na `vec4(0.02, 0.02, 0.02, 0.0)`. Uvidíte, kolikrát se který pixel počítal.
   Kde je to nejhorší?
4. Změňte `cull_mode` krychlí na `.Cull_CW` a vleťte do dosahu lampy. Co se stane a proč? Co se stane s `.None`?
5. Zmenšete `Tile_Stride` na 32 a dívejte se k obzoru. Jak chyba vypadá v obrazu a jak v zobrazení počtu lamp?
6. Vynechte ve výběru podmínku na hloubky, aby zůstaly jen boční roviny. Změní se obraz? Jak se změní počty lamp?
7. Vyzkoušejte `Tile_Size` 8 a 64. Které části práce s velikostí dlaždice přibývá a které ubývá?
8. Napište **forward+**: nakreslete objekty nejdřív jen do hloubky, spusťte `cull_lamps` a ve `forward_frag` použijte
   seznamy. Jaký `compare` potřebuje druhý průchod a kde vezme shader místo v obrazu?
9. Uložte normálu do dvou čísel místo tří a ušetřete paměť. Vyhledejte *octahedral normal encoding*. Proč nestačí uložit
   x a y a dopočítat z?
10. Vraťte sklo z kapitoly 13. Kreslete ho po osvětlení, lampy čtěte ze seznamů a upravte výběr, jak radí část 16.6.

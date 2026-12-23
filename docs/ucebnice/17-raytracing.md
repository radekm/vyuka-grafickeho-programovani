# Kapitola 17: Raytracing

Několikrát jsme narazili na věci, které náš způsob kreslení neumí. V kapitole 8 jsme odložili světlo odražené od stěn,
v kapitole 12 stíny bez stínových map a v kapitole 14 koule, které se odrážejí jedna v druhé. Všechny mají společnou
příčinu: shader zná jen povrch, který právě kreslí. V této kapitole mu dáme celou scénu a necháme ho světlo opravdu
sledovat. Naučíme se:

- najít, na co narazí **paprsek**, a urychlit to stromem kvádrů (**BVH**),
- sledovat světlo přes mnoho odrazů (**path tracing**),
- počítat s **náhodnými vzorky** a vybírat je tak, aby jich stačilo méně,
- použít jednotky GPU určené pro raytracing.

Kapitola je nepovinná. Navazuje hlavně na compute shadery (kapitola 10) a PBR (kapitola 14).

Program najdete v `examples/17_raytracing/`. Přeložte a spusťte ho:

```sh
./build.sh
build/17_raytracing
```

![Okno programu po 1 024 vzorcích](obrazky/17-okno.png)

V místnosti svítí jediná lampa. Obraz je po spuštění plný zrnění a postupně se čistí. Jakmile pohnete
kamerou, začne znovu. Kamera a Escape fungují stejně jako v předchozích kapitolách. Ostatní klávesy:

| Klávesa | Co udělá |
|---|---|
| 1 | *path tracing* |
| 2 | totéž bez stínových paprsků (část 17.6) |
| 3 | kolik práce stojí hledání průsečíku (část 17.3) |
| J, K | ubere a přidá nejvyšší počet odrazů (část 17.8) |
| H | hledá průsečíky hardwarově, pokud to GPU umí (část 17.9) |

Titulek ukazuje i počet vzorků, ze kterých je obraz složený. Po 8 192 vzorcích se výpočet zastaví, aby se počítač
zbytečně nehřál.

> Na displeji Retina program kreslí v polovičním rozlišení. Počet paprsků roste s počtem pixelů a s plným rozlišením by
> jich bylo čtyřikrát víc. Kdyby byl pohyb trhaný, zmenšete okno.

## 17.1 Obrácená otázka

Dosud jsme brali jeden trojúhelník po druhém a ptali se, které pixely zakryje. Raytracing to obrací. Vezme pixel, vyšle
z kamery paprsek a ptá se, na který trojúhelník narazí nejdřív:

![Rasterizace a raytracing](obrazky/17-rasterizace-a-paprsky.svg)

Pro to, co vidí kamera, je rasterizace rychlejší. Umí ale jen paprsky, které vycházejí z jednoho místa a tvoří
pravidelnou mřížku. Raytracing se dokáže zeptat **odkudkoliv kamkoliv**, a to přesně potřebujeme: z bodu na podlaze
k lampě, z povrchu koule do místnosti, ze stěny na strop.

Žádný vertex ani fragment shader pro scénu nemáme. Všechno spočítá jeden compute shader, jehož vlákno se stará o jeden
pixel. Rasterizace na konci jen přenese výsledek do okna trojúhelníkem přes celý obraz.

### Celá scéna v jednom poli

Paprsek může po odrazu narazit na cokoliv, takže nejde nejdřív nastavit síť, matici a texturu a pak kreslit. Program
proto při startu převede vrcholy všech objektů do světa a spojí je do jediné sítě. Ke každému trojúhelníku si pamatuje
číslo materiálu a materiály leží ve vlastním poli:

```odin
Triangle :: struct {
    corner: [3]f32,
    edge1: [3]f32,
    edge2: [3]f32,
    material: Material_Id,
}
```

Tady se vyplácí, že no_gfx předává data ukazatelem a textury číslem. Shader dostane pět ukazatelů a dostane se ke
všemu. V API, kde se textury a buffery připojují před každým kreslením, je tohle nejpracnější část.

## 17.2 Paprsek a trojúhelník

Paprsek má počátek a směr. Každý jeho bod se dá zapsat jako `origin + distance * dir`. Směr má délku 1, takže
`distance` je vzdálenost v metrech.

Bod trojúhelníku zase vyjádříme z rohu a dvou hran jako `corner + u * edge1 + v * edge2`. Leží uvnitř, když u ani v není
záporné a jejich součet nepřesahuje 1. Průsečík je místo, kde se oba zápisy rovnají. Jsou to tři rovnice, jedna pro
každou osu, a tři neznámé: `distance`, `u` a `v`. Řešení pomocí vektorových součinů najdete ve funkci `trace` v souboru
`software.nosl`, říká se mu Möllerův–Trumboreho algoritmus.

Čísla u a v se hodí i dál. Jsou to váhy druhého a třetího vrcholu, stejné **barycentrické souřadnice**, kterými
v kapitole 2 interpolovala rasterizace. Tady si normálu a UV interpolujeme sami:

```
normal := normalize(weight_a * a.normal + weight_b * b.normal + weight_c * c.normal);
```

## 17.3 BVH

Scéna má 30 300 trojúhelníků a okno 660 tisíc pixelů. Zkoušet každý trojúhelník znamená 20 miliard testů, a to jen pro
první paprsek každého pixelu. Pomůže stejný trik jako v kapitole 15, obalit skupinu věcí jednoduchým tělesem. Když
paprsek mine kvádr, mine i všechno, co je v něm.

Kvádry navíc poskládáme do stromu. Kořen obaluje celou scénu, jeho dva potomci každý svou část, a tak dál až
k listům s několika trojúhelníky. Této struktuře se říká **BVH** (*bounding volume hierarchy*):

![Strom kvádrů](obrazky/17-bvh.svg)

Uzel má 32 bajtů: dva rohy kvádru, index a počet trojúhelníků. Když je počet nula, jde o vnitřní uzel a index ukazuje na
levého potomka. Pravý leží v poli hned za ním.

### Průchod stromem

Kvádr s hranami podél os je průnik tří vrstev. Pro každou osu spočítáme, v jaké vzdálenosti paprsek do vrstvy vstoupí
a kdy ji opustí. Kvádr zasáhne, když do všech vrstev vstoupí dřív, než kteroukoliv opustí. Dělá to `box_distance`
a stačí jí pár násobení.

Shader začne v kořeni a testuje vždy oba potomky:

- Zasáhl-li jednoho, pokračuje do něj.
- Zasáhl-li oba, jde do **bližšího** a vzdálenější si odloží do zásobníku.
- Když nezasáhl žádného nebo dokončil list, vezme si další uzel ze zásobníku.

Pořadí je důležité. Jakmile najdeme průsečík ve vzdálenosti 3 metry, kvádry, které začínají dál, můžeme přeskočit.
Rekurzi shadery neumějí, a tak je zásobník obyčejné lokální pole. Má 32 míst a program při startu ověří, že strom hlubší
není.

### Kde strom rozříznout

Strom staví na CPU funkce `build_bvh`. Začne jedním listem se všemi trojúhelníky a listy postupně dělí. Kde řezat?
Nabízí se dát na každou stranu polovinu, lepší je ale odhadnout, kolik řez bude stát:

> cena = 1 + (povrch levého kvádru × jeho trojúhelníky + povrch pravého × jeho trojúhelníky) / povrch celého uzlu

Povrch se v ní objevil proto, že náhodný paprsek zasáhne kvádr s pravděpodobností úměrnou jeho povrchu. Velký kvádr má
mít málo trojúhelníků, malý jich může mít hodně. Odhadu se říká **SAH** (*surface area heuristic*). Program v každé ose
vyzkouší 15 řezů a vezme nejlevnější. Když se nevyplatí žádný, uzel zůstane listem.

Tolik uzlů navštíví v průměru paprsek z kamery:

| Strom | Navštívené uzly |
|---|---|
| nejdelší osa, na každou stranu polovina trojúhelníků | 29,6 |
| SAH | 14,3 |

K tomu se SAH otestuje v průměru necelé čtyři trojúhelníky z 30 300. Stiskněte 3 a uvidíte, kde je hledání nejdražší:

![Počet navštívených uzlů](obrazky/17-cena.png)

Modrá znamená málo uzlů, zelená 40, červená 80 a víc. Holá stěna je levná. Nejhorší jsou okraje koulí, kde paprsek jen
těsně míjí spoustu malých trojúhelníků, a okolí objektů, kde protne velký kvádr a nic v něm nenajde.

## 17.4 Sledování světla pozpátku

Kolik světla jde z bodu na povrchu ke kameře? V kapitole 14 jsme sčítali přes světla. Přesná odpověď je součet přes
**všechny směry** nad povrchem:

> světlo z bodu = vlastní světlo + součet přes všechny směry (světlo z toho směru × kolik ho povrch odrazí ke kameře)

Říká se tomu *rendering equation* a platí v ní všechno, co už znáte: odrazivost materiálu i N·L. Potíž je, že světlo z
toho směru přichází z jiného povrchu a pro něj musíme položit stejnou otázku. A pak znovu.

**Path tracing** součet nahradí náhodou. V každém bodě vybere **jediný** náhodný směr a pokračuje jím dál. Vznikne
cesta:

![Jedna cesta světla](obrazky/17-cesta.svg)

Shader postupuje od kamery ke světlu, tedy proti jeho skutečnému směru. Světlo se odráží oběma směry stejně, a pozpátku
nesledujeme zbytečně to, co do kamery nikdy nedorazí. V proměnné `throughput` se drží, jaká část světla se cestou
neztratí. Začíná na 1 a každý odraz ji vynásobí barvou povrchu. Najde-li cesta světlo, přičte ho vynásobené
`throughput`.

Celý path tracer je pak krátký cyklus:

```
path := start_path(frame, id.xy);
for bounce := uint(0); path.alive; bounce += 1
{
    hit := trace(frame, path.origin, path.dir, 1000000.0, false);
    path = shade(frame, path, hit, bounce);
    if dot(path.shadow_light, path.shadow_light) > 0.0
    {
        shadow_hit := trace(frame, path.shadow_origin, path.shadow_dir, path.shadow_distance, true);
        if shadow_hit.distance < 0.0 { path.light += path.shadow_light; }
    }
}
store_sample(frame, id.xy, path.light);
```

Odražené světlo v něm nemá žádnou zvláštní větev. Červený nádech podlahy u levé stěny, světlo na stropě i odraz zlaté
koule v zrcadlové vyjdou samy.

> Nové paprsky začínají desetinu milimetru nad povrchem. Bod průsečíku je zaokrouhlený a může ležet těsně pod ním.
> Paprsek by pak hned narazil do trojúhelníku, ze kterého vychází. Je to stejná potíž jako falešné stíny v kapitole 12.

## 17.5 Náhoda a zrnění

Jedna cesta je velmi špatný odhad. Buď světlo najde, nebo ne. **Průměr** mnoha cest se ale blíží správnému výsledku.
Počítání s náhodnými vzorky se říká metoda **Monte Carlo**.

![1, 16 a 256 vzorků](obrazky/17-vzorky.png)

Vlevo je 1 vzorek na pixel, uprostřed 16 a vpravo 256. Nepřesnost je vidět jako zrnění (*noise*), protože každý pixel má
jiné náhodné cesty. Klesá pomalu: **na poloviční zrnění potřebujeme čtyřnásobek vzorků**.

Každý snímek přidá do pixelu jeden vzorek. V poli `sums` je součet a poslední průchod ho vydělí počtem. Když se změní
kamera, staré vzorky patří k jinému obrazu a začíná se od nuly.

Paprsek míří vždy na náhodné místo **uvnitř pixelu**, ne do jeho středu. Průměr pak zahrne celou jeho plochu a hrany
jsou vyhlazené bez MSAA. Ze stejného důvodu nepotřebujeme mipmapy.

### Kde vzít náhodná čísla

Shader žádnou funkci na náhodná čísla nemá. Vystačíme s funkcí, která důkladně zamíchá bity celého čísla:

```
hash :: (x: uint) -> uint
{
    state := x * 747796405 + 1403630843;
    word := ((state >> ((state >> 28) + 4)) ~ state) * 277803737;
    return (word >> 22) ~ word;
}
```

Operátor `~` je stejně jako v Odinu XOR. Z pixelu a pořadí vzorku vznikne počáteční číslo a každé další dostaneme
zamícháním předchozího. Kdybychom pořadí vzorku vynechali, vyšly by všechny vzorky stejně a průměr by nic nezlepšil.

### Bariéry

| Kde | Bariéra | Proč |
|---|---|---|
| před výpočtem | `.All` → `.Compute` | pole součtů je jen jedno, předchozí snímek ho musí dopsat i dočíst |
| po výpočtu | `.Compute` → `.Fragment_Shader` | poslední průchod součty čte |

## 17.6 Vybírat chytře

Zrnění nezávisí jen na počtu vzorků, ale i na tom, jak je volíme.

### Častěji tam, kde na tom záleží

Světlo, které přichází skoro rovnoběžně s povrchem, k výsledku kvůli N·L téměř nic nepřidá. Hladký kov zase odráží jen
úzký svazek. Posílat paprsky na všechny strany stejně je plýtvání:

![Výběr směrů](obrazky/17-vyber-smeru.svg)

Tomu se v kapitole 14 říkalo *importance sampling*. Aby průměr zůstal správný, platí jednoduché pravidlo: **vzorek
dělíme pravděpodobností, se kterou jsme ho vybrali**. Směr, který volíme dvakrát častěji, započítáme s poloviční vahou.

U rozptýleného světla to vyjde krásně. Povrch odráží `color / π`, násobíme N·L a dělíme pravděpodobností směru, která je
N·L / π. Kosinus i π se vykrátí a zbude jen `color`. U lesku vybíráme natočení zrcátka podle rozdělení D z kapitoly 14
a ze vzorce zase zmizí D.

### Stínový paprsek

Ani dobrý směr obvykle nemíří na lampu. Většina cest proto skončí naprázdno. Kde lampa je, ale víme. Po každém nárazu
tedy vybereme **náhodné místo na lampě** a vyšleme k němu stínový paprsek. Když mu nic nestojí v cestě, její světlo
přičteme. Říká se tomu *next event estimation*. Nahoře je režim 1, dole režim 2 bez stínových paprsků,
vlevo 16 a vpravo 256 vzorků:

![Se stínovými paprsky a bez nich](obrazky/17-stinove-paprsky.png)

Oba režimy se blíží **stejnému obrazu**, liší se jen tím, jak rychle. I tady dělíme pravděpodobností výběru. Čím větší
lampa je, tím menší pravděpodobnost připadá na jedno její místo, a proto se světlo násobí její plochou. Zbytek vzorce
je starý známý útlum 1/d² a N·L pro povrch i pro lampu.

Protože se míří na náhodná místa, část paprsků od okraje stínu lampu vidí a část ne. Vychází z toho **měkký stín**,
který je u paty objektu ostrý a dál se rozmazává. Žádná stínová mapa ani PCF.

Stínový paprsek nepotřebuje nejbližší průsečík. Stačí libovolný, a tak hledání u prvního skončí. K tomu je poslední
parametr funkce `trace`.

### Nepočítat dvakrát

Když lampu přičte stínový paprsek a cesta do ní pak náhodou narazí, započítalo by se její světlo podruhé. Hlídá to
položka `count_emission`:

| Odraz | Kdo najde lampu |
|---|---|
| rozptýlený odraz a drsný lesk | stínový paprsek |
| hladký lesk (drsnost pod 0,25) a sklo | další paprsek cesty |

Hladký povrch má výjimku, protože jeho svazek je úzký. Náhodné místo na lampě by se do něj skoro nikdy nestrefilo, zato
odražený paprsek míří přesně tam, kam má. Existuje i způsob, jak oba postupy spojit a u každého vzorku je zvážit, říká
se mu *multiple importance sampling*.

> Bílé tečky, které v obraze zůstávají nejdéle, jsou světlo, které do koutů dorazilo přes sklo nebo zrcadlo. Stínový
> paprsek ho najít neumí, sklo je pro něj překážka. Cesta na lampu narazí náhodou, vzácně a s velkou vahou.
> Říká se jim *fireflies*, světlušky.

## 17.7 Zrcadlo, barva, nebo sklo

Konvice odráží rozptýleně i zrcadlově. Cesta se ale nesmí rozdvojit, po osmi odrazech by jich bylo 256. Proto si
**náhodně vybere jednu možnost** a její příspěvek vydělí pravděpodobností výběru. Pravděpodobnost odhadujeme z
Fresnelova jevu a barvy, takže kov volí vždycky lesk.

### Sklo

V kapitole 13 bylo sklo jen poloprůhledná barva. Teď světlo na rozhraní zahne. O kolik, určuje poměr **indexů lomu**:
vzduch má 1, sklo 1,5. Sinus úhlu se při vstupu do skla vydělí 1,5 a při výstupu zase vynásobí (Snellův zákon). Vyjde-li
při výstupu víc než 1, paprsek sklo neopustí a celý se odrazí uvnitř. Říká se tomu **úplný odraz**.

Fresnelův jev řekne, jaká část světla se od skla odrazí. My s touto pravděpodobností odrazíme celou cestu, jinak ji
pustíme dovnitř.

Podívejte se pod skleněnou kouli. Soustředila světlo lampy do jasné skvrny, které se říká **kaustika**. Nikde v programu
není, jen vyplynula ze zákona lomu.

## 17.8 Kdy cestu ukončit

Vlevo je obraz bez odrazů, uprostřed s jedním a vpravo s nejvýš osmi:

![0, 1 a 8 odrazů](obrazky/17-odrazy.png)

Bez odrazů zbývá jen přímé světlo jako v kapitole 8. Strop je černý, lampa svítí dolů a nahoru se světlo dostane až
odrazem od podlahy. Sklo potřebuje odrazy dva, jeden na vstup a jeden na výstup, takže je s jedním odrazem pořád tmavé.

Další odrazy přidávají čím dál méně, a pevný limit z obrazu přesto kousek světla ukradne. Místo něj se používá **ruská
ruleta**. Slabou cestu s nějakou pravděpodobností ukončíme, a pokud přežije, její `throughput` tou pravděpodobností
přežití vydělíme. V průměru se nic neztratí. Program ji zapíná od třetího nárazu a limit nechává jako pojistku.
Na pixel tak vyjde průměrně 3,1 paprsku cesty a 1,9 stínového.

## 17.9 Hardwarový raytracing

Novější GPU mají jednotky, které umějí testovat kvádry a trojúhelníky samy, podobně jako mají jednotku na rasterizaci.
Path tracer zůstane stejný, vymění se jen funkce `trace`. BVH v takovém případě staví ovladač a její podobu nezná nikdo
kromě něj.

Podpora je volitelná a program se na ni musí zeptat:

```odin
has_hardware := .Raytracing in gpu.features_available()
```

Titulek ukáže `software only`, když chybí. Nezáleží jen na GPU, umět to musí i **ovladač Vulkanu**. Na Macu proto
klávesa H nemusí fungovat, i když čip jednotky pro raytracing má. Zbytek kapitoly na tom nezávisí.

### Dvě úrovně

BVH má v grafických API dvě úrovně:

- **BLAS** (*bottom level acceleration structure*) je strom nad trojúhelníky jedné sítě.
- **TLAS** (*top level*) je strom nad **instancemi**. Každá odkazuje na BLAS a má svou matici.

Je to stejné rozdělení jako u instancingu. Tisíc stromů potřebuje jediný BLAS, a když se objekt pohne, přestaví se jen
malý TLAS. Naše scéna se nehýbe a trojúhelníky už ve světě má, takže máme jeden BLAS a jednu instanci s jednotkovou
maticí.

Stavba běží na GPU. V no_gfx nejdřív popíšeme velikost, vytvoříme místo pro výsledek i pracovní paměť a pak zapíšeme
příkazy:

```odin
gpu.cmd_build_blas(
    upload_cmd_buf,
    blas,
    blas_scratch,
    {gpu.BVH_Mesh{verts = scene_mesh.verts.gpu.ptr, indices = scene_mesh.indices.gpu.ptr}},
)
gpu.cmd_barrier(upload_cmd_buf, .Build_BVH, .Build_BVH, {.BVHs})
gpu.cmd_build_tlas(upload_cmd_buf, tlas, tlas_scratch, instances)
gpu.cmd_barrier(upload_cmd_buf, .Build_BVH, .Compute, {.BVHs})
```

TLAS čte hotový BLAS a compute shader hotový TLAS, proto dvě bariéry s hazardem `.BVHs`.

### Dotaz v shaderu

Hledání průsečíku, které spustí přímo náš shader, se jmenuje *ray query*. BVH se mu nepředává ukazatelem, ale
číslem v tabulce, stejně jako textura. V NOSL má typ `bvh_id`:

```
query := rayquery_init(desc, scene_bvh);
rayquery_proceed(query);
result := rayquery_result(query);
```

Struktura `Ray_Desc` obsahuje počátek, směr, rozsah vzdáleností a příznaky. Příznak 1 říká, že jsou všechny trojúhelníky
neprůhledné, a 4, že stačí libovolný průsečík. Bez prvního by `rayquery_proceed` u průhledných trojúhelníků vracelo
řízení shaderu, aby rozhodl, jestli průsečík platí. Tak by se řešily třeba díry v plotu z kapitoly 13.

Výsledek obsahuje vzdálenost, barycentrické souřadnice i číslo trojúhelníku. Naše indexy jsou přeskládané podle vlastní
BVH **předtím**, než je dostane ovladač, takže stejné číslo znamená v obou případech stejný trojúhelník.

### Společný kód ve více souborech

Shader s dotazem musí být ve vlastním souboru. Kompilátor NOSL totiž požadavek na raytracing zapíše do všech shaderů ze
stejného souboru a ovladač bez podpory by je mohl odmítnout. Společná část je proto v `path_tracer.nosl` a ostatní
soubory si ji připojí:

```
#import "path_tracer.nosl"
using path_tracer;
```

Bez `using` by se před každé jméno psalo `path_tracer.`. Oba řádky musí být na začátku souboru.

> Program se dvěma nezávislými způsoby hledání se dobře kontroluje. Se stejnými náhodnými čísly dávají oba stejný obraz
> až na pár pixelů, ve kterých jinak vyšlo zaokrouhlení.

## 17.10 Proč tak nevypadají všechny hry

Filmové efekty se dnes počítají skoro výhradně path tracingem a na jeden snímek mají minuty i hodiny. Hra má na snímek
16 ms. Stihne za ně jednotky vzorků na pixel, a jak vypadá jeden, jste viděli. Používají se proto dvě úspory:

- **Kombinace s rasterizací.** Co vidí kamera, se nakreslí klasicky do G-bufferu z kapitoly 16. Paprsky se vyšlou jen na
  to, co rasterizace neumí: na stíny, odrazy nebo odražené světlo.
- **Odstranění zrnění** (*denoising*). Ze sousedních pixelů a předchozích snímků se odhadne, jak by vypadal čistý obraz.
  Často to dělá neuronová síť.

Náš program z předchozích snímků využívá jen to nejjednodušší, průměr při stojící kameře. Pokročilejší metody vzorky při
pohybu nezahodí, ale najdou jejich nové místo v obraze.

## Shrnutí

- Raytracing se pro pixel ptá, na co narazí paprsek. Paprsek může začít kdekoliv, shader proto potřebuje celou scénu.
- BVH je strom kvádrů. Místo desítek tisíc trojúhelníků stačí navštívit desítky uzlů.
- Path tracing sleduje světlo od kamery a po každém nárazu vybere jeden náhodný směr.
- Průměr náhodných vzorků se blíží správnému výsledku. Na poloviční zrnění je potřeba čtyřikrát víc vzorků.
- Vzorky vybíráme častěji tam, kde víc přispívají, a dělíme je pravděpodobností výběru.
- Stínový paprsek hledá lampu přímo. Její světlo se nesmí započítat dvakrát.
- Hardwarový raytracing nahradí jen hledání průsečíků. BLAS obsahuje trojúhelníky, TLAS instance.

## Pojmy z této kapitoly

| Pojem | Význam |
|---|---|
| paprsek (*ray*) | polopřímka s počátkem a směrem |
| BVH (*bounding volume hierarchy*) | strom kvádrů obalujících trojúhelníky |
| SAH (*surface area heuristic*) | odhad ceny řezu podle povrchu kvádrů |
| *path tracing* | sledování světla po náhodných cestách |
| Monte Carlo | odhad výsledku průměrem náhodných vzorků |
| zrnění (*noise*) | nepřesnost způsobená malým počtem vzorků |
| stínový paprsek (*shadow ray*) | zjišťuje, jestli je z bodu vidět světlo |
| *next event estimation* | přičtení světla stínovým paprskem po každém nárazu |
| *importance sampling* | častější výběr vzorků, na kterých víc záleží |
| ruská ruleta (*Russian roulette*) | náhodné ukončení slabých cest, které nezkreslí průměr |
| kaustika (*caustics*) | světlo soustředěné sklem nebo zrcadlem |
| BLAS, TLAS | spodní a horní úroveň BVH v grafických API |
| *ray query* | dotaz na průsečík přímo ze shaderu |
| *denoising* | odstranění zrnění z obrazu s málo vzorky |

## Co si vyzkoušet

1. Vyměňte materiály koulí, nebo přidejte další. Jak vypadá zlato s drsností 0,1 a jak s 0,8?
2. Zmenšete lampu na 0,2 × 0,2 metru a zvyšte její světlo stokrát. Co udělají stíny a kaustika? V kterém režimu je teď
   zrnění horší?
3. Uberte klávesou J odrazy na 1 a pak je po jednom přidávejte. Kdy přestanete rozdíl poznávat? Sledujte zrcadlovou
   kouli a sklo v jejím odrazu.
4. Nahraďte výběr podle kosinu rovnoměrným výběrem směrů. Čím teď musíte dělit? Obraz se musí ustálit na stejném
   výsledku, porovnejte zrnění po 64 vzorcích.
5. Vynechte ve funkci `start_path` pořadí vzorku (`sample_index`) a pak zkuste vynechat souřadnici y. Co uvidíte a proč?
6. Změňte v `build_bvh` cenu tak, aby řez dělil trojúhelníky napůl. Porovnejte režim 3 a počet snímků za sekundu.
7. Dejte kameře **hloubku ostrosti**: počátek paprsku náhodně posuňte v malém kruhu a směr upravte tak, aby všechny
   paprsky pixelu procházely stejným bodem ve vzdálenosti, na kterou je zaostřeno.
8. Odstraňte lampu a nechte svítit oblohu z kapitoly 14. Které kroky ve funkci `shade` se zjednoduší? A co když je v
   obloze malé jasné slunce?
9. Vraťte se ke kapitole 8 a přidejte do ní BVH scény. Stíny slunce i lamp spočítejte ve fragment shaderu jediným
   stínovým paprskem a obejděte se bez stínových map.
10. Pokud máte GPU s podporou raytracingu, dejte každému objektu vlastní BLAS a instanci a nechte konvici otáčet. TLAS
    přestavujte v každém snímku. Které údaje o trojúhelníku musí shader převést do světa?
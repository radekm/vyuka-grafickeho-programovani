# Kapitola 14: Úvod do PBR

Osvětlení z kapitoly 8 vypadá dobře, dokud se nezeptáte, jaké `specular` a `shininess` má zlato. V této kapitole ho
nahradíme výpočtem, který vychází z toho, jak se světlo chová doopravdy. Říká se mu **PBR** (*physically based
rendering*, fyzikálně založené vykreslování). Naučíme se:

- popsat materiál **barvou**, **drsností** a **kovovostí**,
- spočítat odraz světla tak, aby povrch nevracel víc světla, než dostal,
- osvětlit scénu celým **okolím**, bez kterého by kovy byly černé,
- přidat povrchu drobné nerovnosti **normálovou mapou**.

Program najdete v `examples/14_intro_to_pbr/`. Přeložte a spusťte ho:

```sh
./build.sh
build/14_intro_to_pbr
```

![Okno programu](obrazky/14-okno.png)

Vzadu je zlato, před ním červený plast. V obou řadách roste drsnost zleva doprava od 0 do 1. Vpředu je odřená natřená
bedna, tepaná měď, skleněná koule a porcelánová konvice. Kamera, mezerník a Escape fungují stejně jako v předchozích
kapitolách. Ostatní klávesy:

| Klávesa | Co ukáže |
|---|---|
| 1 | celé osvětlení |
| 2 | jen slunce a lampu |
| 3 | jen světlo z okolí (část 14.5) |
| 4 | jen rozptýlené světlo |
| 5 | jen zrcadlové světlo |
| N | zapne a vypne normálové mapy (část 14.6) |

Slunce má stínovou mapu z kapitoly 12, lampa stíny nevrhá. Scéna se kreslí do textury `.RGBA16_Float` se čtyřmi vzorky
na pixel a na obrazovku ji převede tone mapping ACES.

## 14.1 Tři čísla místo ladění

Materiál z kapitoly 8 měl barvu, sílu lesku a ostrost lesku. Čísla na sobě nezávisela a nic neznamenala. Pod jiným
světlem se často musela ladit znovu a snadno z nich vyšel povrch, který svítí víc, než kolik na něj dopadá.

V PBR popisujeme, **co povrch je**, a jak se leskne, z toho vyplyne:

- **Základní barva** (*base color*): u nekovů barva rozptýleného světla, u kovů barva odrazu.
- **Drsnost** (*roughness*): 0 je zrcadlo, 1 úplný mat.
- **Kovovost** (*metallic*): 0 je plast, dřevo, kámen nebo kůže, 1 kov.

![Zlato a plast s rostoucí drsností](obrazky/14-koule.png)

Stejný materiál pak vypadá věrohodně v poledne i v noci. Proto stejná trojice platí ve většině herních enginů,
v Blenderu i ve formátu modelů glTF.

### Kam se světlo poděje

Na povrchu se světlo rozdělí na dvě části:

1. Jedna se **odrazí** hned na povrchu. To je zrcadlové světlo.
2. Zbytek pronikne **dovnitř**. V nekovu se rozptýlí, něco se pohltí a zbytek vyletí zpátky všemi směry. To je
   rozptýlené světlo a má barvu materiálu.

Co se odrazilo, nemohlo proniknout dovnitř. Zrcadlové a rozptýlené světlo si proto konkurují a dohromady nesmí dát víc,
než dopadlo. Tomu se říká **zachování energie**. V kapitole 8 jsme obě složky prostě sečetli, a tak se porušit dalo.

**Kov** světlo, které pronikne dovnitř, celé pohltí. Rozptýlenou složku proto vůbec nemá a všechno, co na něm vidíte,
je odraz. Klávesou 4 se o tom přesvědčíte, zlato i měď zčernají (vlevo je rozptýlené, vpravo zrcadlové světlo):

![Rozptýlené a zrcadlové světlo zvlášť](obrazky/14-slozky.png)

Na oplátku kov odráží mnohem víc a jeho odraz může být barevný. Odlesk na červeném plastu je bílý, na zlatě zlatý.

> Mezi kovem a nekovem skoro nic není, `metallic` má být 0, nebo 1. Hodnoty mezi tím vznikají jen filtrováním textury
> na rozhraní dvou materiálů.

## 14.2 Odkud se bere π

V kapitole 8 jsme slíbili vysvětlit, proč fyzikální vzorec pro matný povrch dělí π.

Na povrch dopadne nějaké množství světla E. Bílý matný povrch ho všechno vrátí, jenže ne do jednoho směru, ale
rovnoměrně do celé polokoule nad sebou. Kamera zachytí jen to, co letí k ní. Označme jas do jednoho směru L. Kolik
světla je to dohromady ve všech směrech? Musíme je sečíst a šikmé směry mají podle Lambertova zákona menší váhu, cos θ.
Součet kosinu přes celou polokouli vyjde přesně **π**, celkem tedy odletí π · L. Má to být E, takže L = E / π.

Barevný povrch část světla pohltí:

```
out.diffuse += received * (1.0 - fresnel) * surface.diffuse_color / PI;
```

V kapitole 8 jsme π vynechali, a barva světla tak ve skutečnosti byla E / π. U samotného rozptýleného světla na tom
nezáleží, jen se jinak nastaví lampy. Teď ale potřebujeme obě složky ve správném poměru, a proto dáváme π tam, kam
patří. Světla jsou díky tomu zhruba třikrát větší čísla: `sun_color` je `{2.5, 2.1, 1.6}` a znamená přímo světlo, které
dopadne na plochu natočenou ke slunci.

Stejné π najdete i v jasu lampy. Lampa s poloměrem r má z dálky plochu kruhu π r². Aby na metr daleko dala světlo
`lamp_color`, musí její povrch svítit

```odin
lamp_emission := lamp_color / (math.PI * lamp_radius * lamp_radius)
```

Kapitola 11 dělila jen r², protože měla barvu lampy už vydělenou π. Obojí je totéž.

## 14.3 Odraz od drobných zrcátek

V kapitole 8 jsme si lesklý povrch představili jako spoustu droboučkých zrcátek. PBR bere tuhle představu vážně.
Zrcátkům se říká **mikroplošky** (*microfacets*). Jsou moc malé na to, abychom je viděli, a drsnost říká, jak moc jsou
rozházené:

![Zrcátka na hladkém a drsném povrchu](obrazky/14-zrcatka.svg)

Zrcátko pošle světlo z lampy do kamery, jen když jeho normála míří podle půlicího vektoru H. Zajímají nás tedy jen
zrcátka natočená podle H a klademe si tři otázky:

- **D** (*distribution*): kolik zrcátek je takhle natočených?
- **G** (*geometry*): kolik z nich není schovaných za sousedy?
- **F** (*Fresnel*): kolik světla každé z nich odrazí?

Dohromady tvoří vzorec, kterému se podle autorů říká **Cookův–Torranceův model**:

```
odraz = D · G · F / (4 · (N·L) · (N·V))
```

Jmenovatel vznikne při přepočtu z plochy zrcátek na plochu povrchu a ze směrů H na směry L. Odvozovat ho nebudeme.
Výsledek se jako vždy násobí dopadajícím světlem a N·L. Funkci, která pro dvojici směrů řekne, jak velkou část světla
povrch pošle z jednoho do druhého, se říká **BRDF**. Ta naše je součet právě uvedeného vzorce a rozptýleného
`diffuse_color / PI`.

### D: rozdělení GGX

Roli `pow(n_dot_h, shininess)` přebírá funkce **GGX**:

```
alpha := pow(max(surface.roughness, 0.05), 2.0);
alpha2 := alpha * alpha;
d_base := n_dot_h * n_dot_h * (alpha2 - 1.0) + 1.0;
distribution := alpha2 / (PI * d_base * d_base);
```

Do vzorce nevstupuje drsnost, ale její druhá mocnina `alpha`. Je to jen dohoda. Díky ní se vzhled mění s drsností zhruba
rovnoměrně, jak je vidět na řadě koulí. S alfou z kapitoly 13 má `alpha` společné jen jméno.

![Porovnání GGX a mocniny](obrazky/14-ggx.svg)

Na grafu má každá dvojice křivek stejně vysoké maximum (`shininess` je 2 / alpha² − 2). GGX má užší vrchol a pak klesá
pomaleji. Kolem jasného odlesku tak zůstane slabá záře, a přesně tak se chovají skutečné materiály.

Podstatné je ale něco jiného: D je **normalizované**. Zrcátka jsou pořád stejná, drsnost je jen jinak natočí. Čím menší
odlesk, tím je proto jasnější. S drsností 1 je maximum D asi 0,3, s drsností 0,5 už 5 a s 0,2 skoro 200. Bez HDR
z kapitoly 11 by to nemělo smysl. Se `specular` a `shininess` jsme jas odlesku museli odhadnout, teď vyjde sám.

> Pro nulovou drsnost by bodové světlo dalo nekonečně malý a nekonečně jasný odlesk. Skutečné lampy mají velikost, a tak
> se to nestane. My drsnost pro slunce a lampu zdola omezíme na 0,05.

### G: zastínění

Na drsném povrchu při šikmém pohledu nebo osvětlení zakrývají zrcátka jedno druhé. Vzorec se jmenuje po B. Smithovi
a patří ke GGX. Obsahuje součin N·L a N·V, který se vykrátí se jmenovatelem Cookova–Torranceova vzorce, a proto se obojí
píše dohromady:

```
masking_l := n_dot_v * sqrt(n_dot_l * n_dot_l * (1.0 - alpha2) + alpha2);
masking_v := n_dot_l * sqrt(n_dot_v * n_dot_v * (1.0 - alpha2) + alpha2);
visibility := 0.5 / (masking_l + masking_v);
```

Zbavíme se tím i dělení nulou při pohledu těsně podél povrchu. Bez G by byly okraje drsných objektů příliš jasné.

### F: Fresnelův jev

U vody v kapitole 10 jsme použili vzorec, podle kterého se při šikmém pohledu odráží víc světla. Platí pro každý povrch:

```
fresnel := surface.reflectance + (1.0 - surface.reflectance) * pow(max(1.0 - v_dot_h, 0.0), 5.0);
```

Je to **Schlickova aproximace**. Hodnotě `reflectance` se obvykle říká **F0** a je to odražená část světla při kolmém
pohledu. Voda má 0,02, plast, sklo, kámen a skoro všechny ostatní nekovy kolem 0,04. Kovy mají F0 velké a pro každou
složku barvy jiné:

![Fresnelův jev pro plast a zlato](obrazky/14-fresnel.svg)

Úhel měříme od normály **zrcátka**, tedy od H, ne od N. Do 45° se nic neděje, při 80° už plast odráží 40 % a u 90°
odráží všechno každý povrch, i matný papír. Podívejte se na knihu proti oknu těsně podél stránky.

Zbytek, `1.0 - fresnel`, pronikne dovnitř a připadne na rozptýlené světlo. To je zachování energie z části 14.1.

### Kovovost

Z barvy a kovovosti zbývá připravit barvu rozptýleného světla a F0:

```
surface.diffuse_color = base_color * (1.0 - metallic);
surface.reflectance = mix(vec3(0.04, 0.04, 0.04), base_color, vec3(metallic, metallic, metallic));
```

Nekov má F0 vždy 0,04 a barva patří rozptýlenému světlu. Kov rozptýlené světlo nemá a barva se stane jeho F0. Díky tomu
obojímu stačí jedna textura barvy. Pro kovy se F0 měří, zlato je zhruba `{1, 0.77, 0.34}` a měď `{0.95, 0.64, 0.54}`.

## 14.4 Světla

Jediná funkce, `add_light`, obsahuje všechno z minulé části a volá se pro každé světlo stejně jako `reflect_light`
v kapitole 8. Slunce má směr a barvu, lampa slábne se čtvercem vzdálenosti, stín násobí příspěvek slunce. Zrcadlové
a rozptýlené světlo si držíme zvlášť ve struktuře `Shading`, kvůli sklu a přepínačům režimů.

Zkuste klávesu 2, aby svítilo jen slunce a lampa (nahoře):

![Jen slunce a lampa, jen okolí](obrazky/14-okoli.png)

Hladké zlato je černé s jedním odleskem slunce a jedním lampy. Chyba to není. Zrcadlo ukazuje, co je kolem, a kolem je
podle tohoto výpočtu tma a dvě světla. Kovy bez okolí nejde nakreslit. Okolní světlo jako konstanta nestačí, zrcadlo
v jednolitě šedém světě je jednolitě šedé.

## 14.5 Světlo z okolí

Ve skutečnosti svítí na povrch celá obloha i země. Místo konstanty `ambient` proto použijeme obrázek celého okolí,
kterému se říká **mapa prostředí** (*environment map*), a celé metodě **image-based lighting**, zkráceně IBL (dolní
polovina předchozího obrázku).

Okolí si uložíme do **krychlové textury** (*cube map*). V kapitole 12 jsme pro lampu měli šest map do šesti směrů
a potřebnou stěnu jsme hledali sami. Krychlová textura je totéž, jen v jediné textuře se šesti vrstvami, a stěnu vybere
GPU. Místo UV jí dáme směr:

```
texture_sample_cube(data.environment, data.linear_sampler, input.direction)
```

Obloha, mraky a země se počítají ve funkci `sky_light` v `environment.nosl`. Hry tu mívají panoramatickou fotografii
v HDR. Pro program je to jedno, okolí je prostě funkce, která pro směr vrátí světlo.

```odin
environment_map = gpu.texture_alloc_and_create(
    {
        type = .Cube,
        dimensions = {size, size, 1},
        layer_count = 6,
        format = .RGBA16_Float,
        usage = {.Color_Attachment, .Sampled},
    },
)
```

Každou stěnu nakreslíme vlastním render passem s trojúhelníkem přes celou plochu. Kam se kreslí, určuje `view`, které
z textury vybere jednu vrstvu jako obyčejnou 2D texturu:

```odin
view = {type = .D2, base_layer = u16(face_index), layer_count = 1},
```

Pořadí stěn (+x, −x, +y, −y, +z, −z) i jejich natočení předepisuje Vulkan, v programu je najdete v poli `faces`.
Všechno se počítá jednou při startu.

> Slunce v mapě chybí schválně. Už ho máme jako směrové světlo, a kdyby bylo i v mapě, započítalo by se dvakrát.
> Zůstala tam jen záře kolem něj.

### Drsný povrch vidí rozmazaně

Dokonalé zrcadlo se podívá do mapy jediným směrem R, který dostaneme zrcadlením pohledu podle normály. Drsný povrch má
zrcátka natočená různě, a tak odráží celý svazek směrů:

![Svazek odražených směrů](obrazky/14-svazek.svg)

Pro každý pixel číst stovky směrů by bylo drahé. Rozmažeme proto okolí **předem** a připravíme si šest verzí pro drsnost
0, 0,2, 0,4, 0,6, 0,8 a 1. Shader vybere dvě nejbližší a smíchá je:

```
level := surface.roughness * float(frame.reflection_count - 1);
sharper := min(int(level), frame.reflection_count - 2);
blend := level - float(sharper);
```

Rozmazání počítá `reflection_frag`. Pro každý texel vybere 1024 natočení zrcátka, pro každé spočítá, odkud by světlo
přišlo, a výsledky zprůměruje. Natočení nevybírá rovnoměrně, ale častěji ta, která jsou podle D běžnější. Žádný vzorek
se tak nepromarní na zrcátko, které tam skoro není. Říká se tomu *importance sampling* a vrátíme se k němu v nepovinné
kapitole 17.

Je v tom jedno zjednodušení. Tvar svazku závisí i na úhlu pohledu a textura by na to musela mít další rozměr. Počítáme
proto, jako by se na povrch díval každý kolmo. U šikmých pohledů má být odraz na drsné podlaze protáhlejší, než nám
vyjde.

> Obvykle se verze ukládají do mip úrovní jedné krychlové textury, protože menší rozlišení rozmazanému obrazu stačí.
> Úroveň pak shader zadá přímo. NOSL takovou funkci zatím nemá, úroveň volí vždy GPU podle velikosti na obrazovce, a tak
> máme šest samostatných textur. Jejich čísla dostane shader v poli `reflections`.

### Kolik se odrazí

Rozmazaná mapa říká, **jaké** světlo ze svazku přichází. Zbývá, **jakou část** povrch odrazí, tedy vliv G a F. Ten
závisí jen na drsnosti, N·V a F0. F0 jde ze součtu vytknout, a tak na všechny materiály stačí malá tabulka se dvěma
čísly:

```
table := texture_sample(frame.reflectance_table, frame.linear_sampler, vec2(surface.n_dot_v, surface.roughness));
reflected_part := surface.reflectance * table.r + table.g;
```

Spočítá ji `reflectance_frag` do textury 64 × 64. Rozdělení výpočtu na rozmazané okolí a tabulku vymyslel Brian Karis
pro Unreal Engine a říká se mu *split sum*. Je to aproximace, ale u hladkého okolí dobrá.

### Rozptýlené světlo z okolí

Matný povrch dostává světlo z celé polokoule. Pro každou normálu proto uložíme průměr okolí vážený kosinem do další malé
krychlové textury, tentokrát 32 × 32, protože se mění jen pozvolna. Čteme ji podle normály, ne podle R:

```
out.diffuse += frame.environment_strength * (1.0 - reflected_part) * surface.diffuse_color * diffuse_light;
```

Dělení π tu chybí, protože průměr je už součet vydělený π. Povrch mířící nahoru dostane modrou oblohu a mířící dolů
hnědou zem. Proto mají stíny v okně modrý nádech.

Co světlo z okolí neumí, je zakrytí. Pod bednou by měla být větší tma, protože nad sebou oblohu nevidí, a koule by se
měly odrážet jedna v druhé. V mapě je jen obloha a země. Částečně pomáhá *ambient occlusion*, úplně to řeší až
raytracing.

### Pozadí

Tutéž texturu ukážeme i na pozadí. Nakreslíme jeden trojúhelník přes celou obrazovku a směr pro každý pixel spočítáme
inverzní maticí kamery. Trojúhelník má hloubku 0, tedy nekonečno. Test `.Greater_Equal` ho pustí jen tam, kde
v hloubkovém bufferu zůstala smazaná nula. Kreslíme ho až po neprůhledných objektech, aby se shader nepočítal pro
zakryté pixely, ale před sklem, skrz které má být vidět.

### Zkouška v bílé peci

Jak poznat, že výpočet energii nepřidává ani neztrácí? Vložte objekty do okolí, které svítí ze všech stran stejně,
a dejte jim bílou barvu. Kdo odrazí všechno, má stejnou barvu jako okolí a **zmizí**. Říká se tomu *white furnace test*.
(Oblohu nahradila konstanta, slunce a lampa nesvítí.)

![Zkouška v bílé peci](obrazky/14-pec.png)

Celá přední řada nekovů splynula s okolím. Vzadu jsou bílé kovy a hladké mizí také, drsné ale tmavnou. S drsností 0,6
vrátí při kolmém pohledu 82 % světla, s drsností 1 jen 31 %. G totiž zakryté světlo prostě zahodí. Ve skutečnosti se
odrazí od dalšího zrcátka a po pár odrazech většinou vyletí ven. Přesnější výpočty to napravují, kapitola se bez toho
obejde.

### Sklo

V kapitole 13 jsme slíbili odrazy na skle. Teď je máme zadarmo. Čiré sklo je nekov, který nic nerozptyluje. Fresnelův
jev říká, co odrazí, a zbytek propustí. S předem vynásobenou alfou je to:

```
return vec4(shading.specular, fresnel);
```

![Skleněná koule](obrazky/14-sklo.png)

Uprostřed je koule skoro neviditelná, u okraje zrcadlí oblohu. Alfa už není vlastnost materiálu, závisí na úhlu pohledu.
Lom světla nepočítáme, koule se chová jako tenká bublina.

## 14.6 Normálové mapy

Spáry v dlažbě, odřený lak ani tepané důlky v síti nejsou. Bedna je pořád krychle ze 12 trojúhelníků. Osvětlení ale tvar
povrchu nezná, zná jen normálu. Když normálu v každém pixelu trochu nakloníme, vypadá povrch hrbolatě:

![Bez normálových map a s nimi](obrazky/14-normaly.png)

Normály uložíme do textury, **normálové mapy** (*normal map*). Složky leží mezi −1 a 1, a tak je převedeme do rozsahu 0
až 1 stejně jako při zobrazení normál v kapitole 7. Rovný povrch (0, 0, 1) má světle modrou barvu (128, 128, 255), proto
jsou všechny normálové mapy modré.

Naše vznikají v programu z výšek povrchu. Kde výška doprava stoupá, naklání se normála doleva. O to se stará
`make_normal_map`:

```odin
normal := linalg.normalize([3]f32{(left - right) / 2, (up - down) / 2, 1})
```

> V textuře nejsou barvy, ale data, a proto musí mít formát `.RGBA8_Unorm` (kapitola 5). Se sRGB by z 128 vyšlo po
> převodu 0,22 místo 0,5 a všechny normály by se naklonily na stejnou stranu. Funkce `common.texture_upload` kvůli tomu
> dostala nepovinný parametr s formátem.

### Tangenty

Normála v mapě je zapsaná vůči **textuře**: x míří tam, kde roste u, y tam, kde roste v, a z kolmo ven z povrchu.
Osvětlení počítáme ve světě. Potřebujeme tedy v každém místě povrchu vědět, kam ve světě tyto osy míří:

![Normálová mapa a její osy](obrazky/14-tangenty.svg)

Osu z máme, je to normála N. Osa x se jmenuje **tangenta** T, osa y **bitangenta** B. Převod je pak stejný jako
v kapitole 4, sečteme osy vynásobené souřadnicemi:

```
normal = normalize(texel.x * tangent + texel.y * bitangent + texel.z * vertex_normal);
```

Tangentu spočítáme na CPU pro každý trojúhelník. Známe jeho strany v prostoru i v UV. Hledáme T a B, pro které platí:

```
strana_b = uv_b.x · T + uv_b.y · B
strana_c = uv_c.x · T + uv_c.y · B
```

Jsou to dvě rovnice o dvou neznámých:

```odin
uv_area := uv_b.x * uv_c.y - uv_c.x * uv_b.y
u_axis := linalg.normalize((edge_b * uv_c.y - edge_c * uv_b.y) / uv_area)
v_axis := linalg.normalize((edge_c * uv_b.x - edge_b * uv_c.x) / uv_area)
```

Vrchol sečte osy všech svých trojúhelníků, stejně jako se to dělá s normálami, a výsledek srovnáme, aby byl na normálu
kolmý.

Bitangentu ukládat nemusíme, je kolmá na obě zbývající osy a najde ji **vektorový součin** `cross(N, T)`
([část B.2](priloha-b-linearni-algebra.md#b2-operace-s-vektory)). Neví se jen, na kterou stranu.
Textura může být na povrchu i zrcadlově obrácená. Ukládáme proto k tangentě čtvrtou složku, 1 nebo −1:

```
bitangent := cross(vertex_normal, tangent) * input.tangent.w;
```

Tangenta leží **v povrchu**, a tak se do světa převádí maticí modelu, ne transponovanou inverzí jako normála.
Interpolace kolmost trochu pokazí, fragment shader ji proto opraví ještě jednou.

> Tangenty jsou ve vlastním poli, `Object_Data` na ně má druhý ukazatel. Struktura `Vertex` v `common/` se nezměnila
> a starší kapitoly o ničem nevědí. V klasických API by to znamenalo přidat další *vertex buffer* a popsat jeho
> rozložení.

> Mapy stažené z internetu mají někdy osu y opačně, zelená míří proti směru v. Hrboly pak vypadají jako důlky, když
> světlo přichází shora nebo zdola. Pomůže zelenou složku obrátit. Mluví se o normálových mapách pro OpenGL a DirectX,
> naše odpovídají druhé z nich.

Normálová mapa je podvod se světlem, tvar se nemění. Obrys zůstane rovný, hrboly nevrhají stíny a při pohledu podél
povrchu iluze zmizí.

### Textura materiálu

Drsnost a kovovost se mohou po povrchu měnit také. Bedna má na laku kovovost 0 a na odřených místech 1, spáry dlažby
jsou drsnější než kámen. Obojí je v jediné textuře, drsnost v zelené a kovovost v modré složce, stejně jako v glTF:

```
material := texture_sample(obj.material_texture, obj.sampler_index, input.uv);
metallic := material.b * obj.metallic;
```

Hodnoty z textur se násobí čísly z `Object_Data`. Objekt bez textur dostane bílou texturu, která při násobení nic
nezmění, a jednobarevnou normálovou mapu s rovným povrchem. Shader tak nemusí nic rozlišovat.

## Shrnutí

- Materiál popisuje základní barva, drsnost a kovovost. Vypadá pak věrohodně pod každým světlem.
- Světlo se na povrchu buď odrazí, nebo pronikne dovnitř. Dohromady ho nesmí odletět víc, než dopadlo.
- Rozptýlené světlo se dělí π, protože se rozloží do celé polokoule.
- Zrcadlové světlo je D · G · F / (4 · (N·L) · (N·V)): kolik zrcátek míří podle H, kolik jich není zakrytých a kolik
  světla odrazí.
- Kovy nemají rozptýlené světlo a jejich barva je F0. Nekovy mají F0 kolem 0,04.
- Kovy potřebují okolí. Předem ho rozmažeme pro několik drsností a odrazivost čteme z tabulky.
- Normálová mapa mění normálu v každém pixelu. Do světa ji převedou tangenta, bitangenta a normála. Textury s daty nesmí
  být v sRGB.

## Pojmy z této kapitoly

| Pojem | Význam |
|---|---|
| PBR (*physically based rendering*) | vykreslování, které vychází z fyzikálního chování světla |
| základní barva (*base color*) | barva rozptýleného světla nekovu nebo odrazu kovu |
| drsnost (*roughness*) | jak moc jsou zrcátka na povrchu rozházená |
| kovovost (*metallic*) | 0 pro nekovy, 1 pro kovy |
| zachování energie | povrch nevrátí víc světla, než dostal |
| BRDF | funkce, která říká, jakou část světla povrch pošle z jednoho směru do druhého |
| mikroplošky (*microfacets*) | myšlená drobná zrcátka, ze kterých se skládá povrch |
| GGX | rozdělení natočení zrcátek |
| Fresnelův jev | šikmo se odráží víc světla než kolmo |
| F0 | odražená část světla při kolmém pohledu |
| krychlová textura (*cube map*) | šest čtvercových stěn, čte se podle směru |
| mapa prostředí (*environment map*) | světlo přicházející z okolí uložené v textuře |
| IBL (*image-based lighting*) | osvětlení mapou prostředí |
| *importance sampling* | častější výběr vzorků, na kterých víc záleží |
| normálová mapa | textura s normálami, napodobuje drobné nerovnosti |
| tangenta, bitangenta | směry, kterými na povrchu roste u a v |

## Co si vyzkoušet

1. Změňte porcelánovou konvici na chromovanou, `plain({0.55, 0.55, 0.55}, 0.1, 1)`. Pak nechte tutéž barvu a nastavte
   kovovost 0. Co všechno se změní?
2. Dejte zlatu rozptýlené světlo: smažte `* (1.0 - metallic)`. Podívejte se na pravou stranu zadní řady. Připomíná ještě
   kov?
3. Zopakujte zkoušku v bílé peci. Ať `sky_light` vrací `vec3(0.5, 0.5, 0.5)`, zlato i plast mají bílou barvu a program
   běží v režimu 3. Pak vynechejte v rozptýleném světle z okolí `(1.0 - reflected_part)`. Které koule teď svítí víc než
   okolí?
4. Nahrávejte všechny textury jako `.RGBA8_SRGB`. Na kterých objektech je chyba vidět nejvíc? Pozor, pokazí se i
   drsnost.
5. V `make_normal_map` obraťte znaménko druhé složky normály. Na kterých hranách bedny je vidět, že je světlo špatně?
6. Snižte `Environment_Samples` na 16 a prohlédněte si drsné zlaté koule. Pak přidejte do `sky_light` malé a velmi jasné
   slunce. Kolik vzorků teď potřebujete a proč?
7. Snižte `Reflection_Count` na 3 (a zkraťte pole velikostí). U které koule je vidět, že se mísí ostrý a rozmazaný
   obraz?
8. Zmenšete drsnost dlažby na pětinu (druhé číslo v jejím materiálu), jako by zmokla. Skutečná mokrá dlažba je také
   tmavší. Proč v ní chybí odraz koulí?
9. Přidejte druhou lampu. Udělejte z lamp pole jako v kapitole 8. Musíte něco měnit v `add_light`?
10. Nechte slunce zapadat. Které textury se musí přepočítat a které ne? Stačilo by přepočítat v každém snímku jen jednu
    stěnu?

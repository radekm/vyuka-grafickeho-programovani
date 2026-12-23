# Kapitola 8: Osvětlení

Dosud jsme jas povrchu jen odhadovali. V této kapitole ho začneme počítat ze světel, která ve scéně opravdu jsou.
Naučíme se:

- spočítat **rozptýlené světlo**, díky kterému je vidět tvar objektů,
- přidat **lesk**, který prozradí, z čeho objekt je,
- převádět normály správně i u natažených objektů,
- osvětlit scénu sluncem, libovolným počtem lamp a okolním světlem.

Program najdete v `examples/08_lighting/`. Přeložte a spusťte ho:

```sh
./build.sh
build/08_lighting
```

Je podvečer, scénu osvětluje nízké slunce a mezi objekty se pohybují tři barevné lampy.

![Okno programu](obrazky/08-okno.png)

Kamera, mezerník a Escape fungují stejně jako v kapitole 7. Klávesa L přepíná, co svítí: slunce i lampy, jen slunce,
jen lampy. Klávesy 1 až 5 přepínají režimy:

| Klávesa | Režim |
|---|---|
| 1 | správné vykreslení |
| 2 | jen rozptýlené a okolní světlo (části 8.2 a 8.6) |
| 3 | jen lesk (část 8.4) |
| 4 | lesk podle Phonga (část 8.4) |
| 5 | normály převedené maticí modelu, chybně (část 8.3) |

## 8.1 Co vlastně počítáme

Barva pixelu je množství světla, které z daného místa povrchu dorazí do kamery. Kdybychom to chtěli vědět přesně,
museli bychom sledovat i světlo, které se cestou odrazilo od podlahy, stěn a dalších objektů. To je drahé, vrátíme se
k tomu v nepovinné kapitole 17. Dnes počítáme jen světlo, které jde **přímo**: ze zdroje na povrch a odtud do kamery.

Pro každý zdroj světla potřebujeme znát tři směry. Všechny začínají v osvětleném bodě a mají délku 1:

- **N** je normála povrchu,
- **L** míří ke zdroji světla (*light*),
- **V** míří ke kameře (*view*).

Ptáme se na dvě věci: kolik světla na povrch dopadne a kolik z něj se odrazí do kamery.

Výpočet proběhne ve **fragment shaderu**, tedy pro každý pixel zvlášť. Ten k tomu musí vědět, kde ve světě jeho bod
leží. Vertex shader polohu ve světě stejně počítá, a tak ji pošleme dál a GPU ji interpoluje:

```
Vert_Output :: struct
{
    pos: vec4 @position,
    uv: vec2 @io(0),
    normal: vec3 @io(1),
    world_pos: vec3 @io(2),
}
```

Směr ke kameře je pak rozdíl dvou bodů. Polohu kamery přidáme do `Frame_Data`, protože je pro celý snímek stejná:

```
surface.normal = normalize(input.normal);
surface.to_camera = normalize(frame.camera_pos - input.world_pos);
```

> Počítáme ve světě, ale stejně dobře by to šlo v prostoru kamery. Důležité je jen to, aby **všechny** vektory byly ve
> stejné soustavě. Smíchat normálu v prostoru modelu se světlem ve světě je častá chyba. Pozná se podle toho, že se
> osvětlení otáčí spolu s objektem.

## 8.2 Rozptýlené světlo

### Šikmá plocha dostane méně

Představte si svazek paprsků, který dopadá na stůl. Když stůl nakloníte, tytéž paprsky se rozloží na větší plochu
a každý její kousek jich dostane méně:

![Svazek světla na různě nakloněných plochách](obrazky/08-lambert.svg)

Osvětlená plocha se zvětší 1/cos θ krát, kde θ je úhel mezi N a L. Na každý bod proto připadne **cos θ** původního
světla. Při 60° je to polovina, při 90° světlo povrch jen míjí a nezbude nic. Tomuto vztahu se říká **Lambertův zákon**.

Kosinus nemusíme počítat funkcí `cos`. Pro dva vektory délky 1 ho dá **skalární součin**:

```
dot(N, L) = N.x · L.x + N.y · L.y + N.z · L.z = cos θ
```

To je důvod, proč v osvětlení pořád něco normalizujeme. S delší normálou by vyšel větší skalární součin a povrch by byl
světlejší, než má být.

Když je zdroj za povrchem, úhel je větší než 90° a kosinus záporný. Záporné světlo neexistuje, a tak výsledek zdola
omezíme nulou:

```
n_dot_l := max(dot(surface.normal, to_light), 0.0);
```

Bez `max` by odvrácená strana světlo z ostatních lamp ubírala.

### Matný povrch

Druhá otázka je, kolik světla se odrazí do kamery. Papír, omítka nebo hlína ho rozptýlí do všech směrů. Takový povrch
vypadá ze všech stran stejně světlý, a proto v tomto výpočtu V vůbec není. Říká se tomu **difuzní** odraz (*diffuse*).

Barva povrchu říká, jaká část dopadajícího světla se odrazí. Červená krychle `{1, 0.2, 0.15}` odrazí všechno červené
světlo, ale jen pětinu zeleného. Výsledek dostaneme násobením po složkách:

```
light * n_dot_l * surface.color
```

Pod čistě modrou lampou by proto červená krychle byla skoro černá. Barva vznikne vždy ze světla **a** povrchu.

> Ve fyzikálně přesném vzorci se ještě dělí π. Tady si můžeme představit, že je π už zahrnuté v barvě světla. Vrátíme
> se k tomu v kapitole 14.

## 8.3 Normály natažených objektů

V kapitole 7 jsme normálu násobili maticí modelu a slíbili opravu pro nerovnoměrné měřítko. Tady je. Zelený objekt
uprostřed scény je koule zploštělá na `{1.3, 0.4, 1.3}`. Přepněte klávesou L na samotné slunce a zkuste klávesu 5:

![Zploštělá koule se správnými normálami (vlevo) a s chybnými (vpravo)](obrazky/08-normaly.png)

Vpravo jsou světlo i lesk na špatném místě a část povrchu je tmavá, i když na ni slunce svítí.

### Co je špatně

Vezměme bod na kružnici s normálou (1, 1). Povrch jde v tomto bodě směrem (1, −1), kolmo k normále. Teď celý tvar
natáhneme ve směru x na dvojnásobek:

![Normála při natažení](obrazky/08-normala-meritko.svg)

Povrch jde nově směrem (2, −1). Když stejně natáhneme i normálu, dostaneme (2, 1). Skalární součin
2 · 2 + (−1) · 1 = 3 není nula, takže normála už na povrch **není kolmá**. Natažením se tvar zploští a normála se má
naopak napřímit. Musíme ji proto ve směru x **zmenšit**, na (1/2, 1): 2 · 1/2 + (−1) · 1 = 0.

### Transponovaná inverze

Měřítko tedy potřebujeme obrátit, ale otočení nechat, jak je. Přesně to dělá **transponovaná inverze** matice modelu.
Transpozice prohodí řádky a sloupce matice, ve vzorcích se značí ᵀ:

```odin
normal_to_world := linalg.transpose(linalg.inverse(object.model))
```

Proč to funguje, je vidět na dvou případech:

- **Otočení:** inverze otáčí zpátky a transpozice otočení také. Dohromady se vyruší a zbude původní otočení.
- **Měřítko:** inverze má na diagonále převrácené hodnoty a transpozice diagonálu nemění. Místo 2 tak máme 1/2.

Obecný důkaz se vejde na dva řádky. Hledáme matici G, aby po transformaci zůstala normála n kolmá na každý směr t,
který leží v povrchu:

```
(G n) · (M t) = (G n)ᵀ M t = nᵀ (Gᵀ M) t
```

Když je Gᵀ M jednotková matice, zbude nᵀ t, a to je nula. Z toho plyne Gᵀ = M⁻¹, a tedy G = (M⁻¹)ᵀ.

Matici spočítáme na CPU jednou pro každý objekt a předáme ji v `Object_Data`. Ve vertex shaderu se změní jediný řádek:

```
world_normal := obj.normal_to_world * vec4(vertex.normal, 0.0);
```

Délka normály po této transformaci nevyjde 1, ale to nevadí, protože ji fragment shader stejně normalizuje. Z výsledku
bereme jen `xyz`. Posun se při transpozici dostal do posledního řádku, takže ovlivní pouze `w`.

> Pokud matice obsahuje jen posun, otočení a stejné měřítko ve všech osách, vyjde po normalizaci totéž jako s maticí
> modelu. Proto byl postup z kapitoly 7 pro jeho scénu správný.

## 8.4 Lesk

Podívejte se na umytý hrnek pod lampou. Kromě barvy na něm uvidíte malý světlý odlesk, a když pohnete hlavou, pohne se
také. Na hladkém povrchu se totiž část světla odrazí jako od zrcadla, jen trochu rozmazaně. Tomu se říká **zrcadlový**
odraz (*specular*).

![Rozptýlené světlo, lesk a obojí dohromady](obrazky/08-slozky.png)

### Půlicí směr

Dokonalé zrcadlo pošle světlo z lampy do kamery jen tehdy, když jeho normála míří přesně doprostřed mezi L a V. Tomuto
směru se říká **půlicí vektor** H (*halfway vector*). Najdeme ho snadno, stačí oba směry sečíst a normalizovat:

```
halfway := normalize(to_light + surface.to_camera);
```

![Směry při výpočtu lesku](obrazky/08-smery.svg)

Skutečný povrch si můžeme představit jako spoustu droboučkých zrcátek, která míří zhruba podél normály, ale každé
trochu jinam. Čím blíž je H k normále N, tím víc zrcátek je natočených správně a tím silnější je odlesk. Blízkost
změříme opět skalárním součinem.

### Ostrost

Samotný kosinus klesá moc pomalu, odlesk by pokryl půlku objektu. Umocníme ho proto na číslo `shininess`:

```
alignment = dot(surface.normal, halfway);
highlight := surface.specular * pow(max(alignment, 0.0), surface.shininess);
```

Číslo 1 zůstane i po umocnění 1, ale všechno menší se rychle blíží nule. Takhle vyjde síla odlesku, když se N a H liší
o 10° (kosinus 0,985):

| `shininess` | 5 | 20 | 80 | 320 |
|---|---|---|---|---|
| zbude | 93 % | 74 % | 29 % | 0,7 % |

Přesně tyto hodnoty mají čtyři koule v pozadí. Jinak jsou úplně stejné:

![Koule s ostrostí 5, 20, 80 a 320](obrazky/08-ostrost.png)

Malá čísla připomínají gumu, velká leštěný kámen. Druhý parametr `specular` je síla lesku.

Všimněte si, že do `highlight` nevstupuje barva povrchu. U plastu, laku nebo keramiky se světlo odrazí hned na povrchu
a odlesk má **barvu lampy**. Barvu povrchu získá jen světlo, které pronikne dovnitř a vrátí se jako rozptýlené. U kovů
je to jinak, k nim se dostaneme v kapitole 14.

### Phong a Blinn–Phong

Právě popsaný výpočet se jmenuje **Blinn–Phong**. Starší verze od Bui Tuong Phonga místo půlicího vektoru zrcadlila
světlo podle normály a výsledek R porovnávala se směrem ke kameře (na obrázku výše vpravo):

```
mirrored := 2.0 * dot(surface.normal, to_light) * surface.normal - to_light;
alignment = dot(mirrored, surface.to_camera);
```

Klávesa 4 ji zapne. Odlesky jsou menší, protože se úhel mezi R a V mění zhruba dvakrát rychleji než úhel mezi N a H.
To by šlo srovnat menším číslem `shininess`. Podstatný rozdíl je v tvaru. Nechte svítit jen lampy, sjeďte s kamerou
nízko nad podlahu a dívejte se proti lampě:

![Odlesk na podlaze: Blinn–Phong (vlevo) a Phong (vpravo)](obrazky/08-phong.png)

Blinn–Phong odlesk protáhne směrem ke kameře, stejně jako to dělá mokrá silnice s odrazem pouličních lamp. Phong
nakreslí kulatou skvrnu. Proto se používá Blinn–Phong a na myšlence půlicího vektoru stojí i fyzikálně založené
osvětlení.

### Celý výpočet pro jedno světlo

Oba odrazy jsou jen části dopadajícího světla, a tak je sečteme a vynásobíme světlem, které na povrch dopadlo:

```
light * n_dot_l * (surface.color + highlight)
```

V programu je z toho funkce `reflect_light`. Je to první funkce v NOSL, kterou jsme si napsali sami. Zapisuje se stejně
jako vstupní bod, jen bez `#vertex` nebo `#fragment`:

```
reflect_light :: (surface: Surface, frame: ^Frame_Data, to_light: vec3, light: vec3) -> vec3
{
    ...
}
```

Strukturu `Surface` používá jen shader, takže k ní v Odinu žádný protějšek není. Vyplníme ji jednou a pak funkci
zavoláme pro každé světlo.

> V jiných textech uvidíte vzorec, ve kterém se lesk činitelem `n_dot_l` nenásobí. Tak zněl původní Phongův model.
> Odlesk se v něm ale může objevit i na straně odvrácené od světla. Náš tvar odpovídá fyzice lépe.

## 8.5 Slunce a lampy

Funkce `reflect_light` potřebuje směr ke světlu a jeho množství. Druhy světel se liší jen v tom, jak je získáme.

### Směrové světlo

Slunce je tak daleko, že jeho paprsky jsou v celé scéně rovnoběžné a stejně silné. Takovému zdroji se říká **směrové
světlo** (*directional light*) a stačí mu směr a barva:

```odin
to_sun = linalg.normalize([3]f32{-0.6, 0.7, 0.4}),
sun_color = active_lights == .Lamps ? 0 : {0.6, 0.52, 0.42},
```

Pozor na znaménko. Ukládáme směr **ke** slunci, protože ho tak potřebuje výpočet. Jinde najdete i opačnou dohodu, směr,
kterým paprsky letí.

### Bodové světlo

Lampa má polohu, a tak směr k ní vychází v každém místě povrchu jinak. Navíc záleží na vzdálenosti:

![Světlo lampy ve vzdálenosti 1, 2 a 3 metry](obrazky/08-vzdalenost.svg)

Ve dvojnásobné vzdálenosti se stejné světlo rozloží na čtyřnásobnou plochu, protože plocha roste do šířky i do výšky.
Množství světla proto klesá s **druhou mocninou vzdálenosti**. Zdroji se říká **bodové světlo** (*point light*):

```
to_light := light.pos - input.world_pos;
distance_squared := dot(to_light, to_light);
result += reflect_light(surface, frame, normalize(to_light), light.color / distance_squared);
```

Druhou mocninu délky dá skalární součin vektoru se sebou samým, odmocninu k ní nepotřebujeme. Barva lampy je tedy
množství světla na ploše vzdálené 1 metr a může být větší než 1. Oranžová lampa má `{2.4, 1.1, 0.3}`.

> Těsně u bodového světla jde množství k nekonečnu. Skutečné lampy mají nějakou velikost, takže se to u nich nestane. My
> si vystačíme s tím, že se lampy k povrchům moc nepřiblíží. Jinak se `distance_squared` zdola omezuje malým číslem.

### Pole světel

Lampy jsou pole v aréně snímku a `Frame_Data` na ně drží ukazatel. K předávání dat tu není potřeba nic nového, proti
vrcholům se liší jen struktura:

```odin
lights := gpu.arena_alloc(frame_arena, Light, len(lamps))
copy(lights.cpu, lamps[:])
```

Shader pole projde cyklem. Ukazatel `[]Light` v NOSL délku nezná, proto ji předáváme zvlášť v `light_count`:

```
for i := uint(0); i < frame.light_count; i += 1
{
    light := frame.lights[i];
    ...
}
```

> V klasických API se pro takové pole vytváří *uniform buffer* nebo *storage buffer* a připojuje se k číslovanému místu.
> Často má v shaderu i pevnou maximální délku. Nám stačí ukazatel a počet.

Příspěvky světel prostě **sčítáme**. Tak se chová i skutečné světlo:

![Jen slunce, jen lampy a obojí dohromady](obrazky/08-svetla.png)

Sčítání je správné jen s lineárními hodnotami (část 5.10). V sRGB by dvě stejně silná světla dala mnohem víc než
dvojnásobek.

Každé světlo se počítá pro každý pixel každého objektu. Se třemi lampami to nic není, se stovkami by to byl problém.
Jedno z řešení je v nepovinné kapitole 16.

### Aby byla lampa vidět

Bodové světlo je jen položka v poli, v obrazu po něm samotném nic není. Na místo každé lampy proto kreslíme malou kouli.
Barvu povrchu má nulovou, takže nic neodráží, a místo toho má v `Object_Data` položku `emission`, světlo, které
**vydává**. Shader jím součet začíná:

```
result := obj.emission;
```

Opačně to neplatí. Koule s `emission` své okolí neosvětluje, o to se stará jen záznam v poli světel.

## 8.6 Okolní světlo

Zbývá světlo, které jsme v části 8.1 zanedbali. Strana odvrácená od všech zdrojů by byla úplně černá, ale ve skutečnosti
na ni svítí obloha a světlo odražené od okolí. Nejhrubší náhrada je konstanta, která přichází ze všech stran stejně:

```
result += frame.ambient * surface.color;
```

Říká se jí **okolní světlo** (*ambient*). Naše je slabé a namodralé jako večerní obloha: `{0.03, 0.04, 0.06}`. Protože
nemá směr, nevytváří žádné stínování. Místa, kam svítí jen okolní světlo, proto vypadají ploše. Je to vidět na
odvrácené straně krychle, když necháte svítit jen slunce.

## 8.7 Co ještě chybí

**Stíny.** Každý bod počítáme samostatně a neptáme se, jestli mezi ním a lampou něco nestojí. Strana odvrácená od světla
je tmavá, ale objekty **nevrhají stín** na podlahu ani na sebe navzájem. Lampy svítí skrz krychli. Proto objekty
vypadají, jako by se nad podlahou vznášely. Stíny přidáme v kapitole 12.

**Příliš silné světlo.** Podlaha pod modrou lampou je 40 centimetrů daleko, a tak dostane 1 / 0,4² = 6,25násobek její
barvy `{0.2, 0.9, 1.6}`. Po vynásobení barvou světlého políčka vyjde zhruba `{0.4, 1.9, 3.1}`. Obrazovka ale umí jen
hodnoty do 1 a zbytek GPU ořízne na `{0.4, 1, 1}`. Místo jasně modré tak vidíme tyrkysovou, a navíc jednolitou skvrnu
bez přechodů. Pomůže HDR a tone mapping v kapitole 11.

## 8.8 Společný kód

Sítě z kapitoly 7 potřebujeme znovu, a tak přibyl soubor `common/meshes.odin`. Obsahuje struktury `Vertex`, `Mesh_Data`
a `Mesh` a funkce `make_floor`, `make_cube`, `make_sphere` a `parse_obj`. Kód je stejný jako minule, jen rozdělený do
funkcí. Síť na GPU zkopíruje `mesh_upload`:

```odin
.Cube = common.mesh_upload(upload_cmd_buf, &staging, common.make_cube()),
```

Bariéru a čekání na dokončení kopie si program dělá sám, protože stejným command bufferem nahrává i textury.

## Shrnutí

- Osvětlení počítáme ve fragment shaderu ze tří směrů délky 1: normály N, směru ke světlu L a směru ke kameře V. Všechny
  musí být ve stejné soustavě.
- Na povrch dopadne `max(dot(N, L), 0)` světla. Matný povrch ho rozptýlí do všech stran a vynásobí svou barvou.
- Lesk podle Blinna a Phonga je `pow(max(dot(N, H), 0), shininess)`, kde H půlí úhel mezi L a V. Má barvu světla.
- Normály se převádějí transponovanou inverzí matice modelu.
- Směrové světlo má jen směr a barvu, bodové světlo slábne s druhou mocninou vzdálenosti.
- Příspěvky světel se sčítají, a to v lineárních hodnotách. Odrazy od okolí nahrazuje konstantní okolní světlo.

## Pojmy z této kapitoly

| Pojem | Význam |
|---|---|
| difuzní odraz (*diffuse*) | světlo rozptýlené do všech směrů, má barvu povrchu |
| zrcadlový odraz, lesk (*specular*) | světlo odražené převážně jedním směrem, vytváří odlesky |
| Lambertův zákon | množství dopadajícího světla je úměrné kosinu úhlu mezi N a L |
| skalární součin (*dot product*) | součet součinů složek, u vektorů délky 1 kosinus jejich úhlu |
| půlicí vektor (*halfway vector*) | směr uprostřed mezi L a V |
| Phong, Blinn–Phong | dva jednoduché modely lesku |
| `shininess` | ostrost lesku, větší číslo znamená menší odlesk |
| transponovaná inverze | matice, která převádí normály |
| směrové světlo (*directional light*) | velmi vzdálený zdroj s rovnoběžnými paprsky |
| bodové světlo (*point light*) | zdroj v jednom bodě, který svítí do všech stran |
| okolní světlo (*ambient*) | náhrada za světlo odražené od okolí |
| `emission` | světlo, které povrch sám vydává |

## Co si vyzkoušet

1. Odstraňte `max` z výpočtu `n_dot_l`. Co se stane s odvrácenými stranami, když svítí slunce i lampy, a proč?
2. Smažte ve fragment shaderu `normalize` u normály. Na kterých objektech je změna vidět nejvíc? (Nápověda: jak dlouhá
   je normála zploštělé koule po vynásobení `normal_to_world`?)
3. Přidejte čtvrtou lampu, která se drží kamery, jako čelovka. Co musíte změnit v shaderu? Kde při pohledu na kouli
   uvidíte odlesk?
4. Udělejte z jedné lampy **reflektor** (*spot light*). Přidejte do `Light` směr a kosinus úhlu kužele a světlo
   vynechte, když je kosinus úhlu mezi směrem reflektoru a `-to_light` menší. Pak okraj změkčete funkcí `smoothstep`.
5. Vylepšete okolní světlo: podle `normal.y` plynule přecházejte mezi barvou země a barvou oblohy. Pomůže funkce
   `mix(a, b, t)`, v NOSL musí mít všechny tři argumenty stejný typ. Porovnejte s konstantou na odvrácené straně
   krychle, když svítí jen slunce.
6. Přesuňte výpočet osvětlení do vertex shaderu a do fragment shaderu pošlete jen výsledek. Dělalo se to tak, když byly
   GPU pomalé (*Gouraudovo stínování*). Co se stane s odlesky na koulích a proč z podlahy zmizí světlo lamp?
7. Bedna má matná prkna a lesklý kovový rám. Rozlište je podle jasu textury: kde je texel tmavý, nastavte větší
   `specular`. Ve hrách se na to používá zvláštní textura.
8. Nahraďte interpolovanou normálu normálou trojúhelníku:
   `normalize(cross(dfdy_fine(input.world_pos), dfdx_fine(input.world_pos)))`. Funkce `dfdx_fine` a `dfdy_fine` vrátí,
   o kolik se hodnota změní mezi sousedními pixely vodorovně a svisle, a `cross` z těchto dvou směrů v povrchu udělá
   vektor kolmý na oba ([část B.2](priloha-b-linearni-algebra.md#b2-operace-s-vektory)). Jak se změní
   koule a proč se nezmění krychle?
9. Spočítejte na papíře normálu bodu (1, 1) kružnice, kterou natáhnete na trojnásobek ve směru y. Ověřte skalárním
   součinem, že je kolmá na povrch.

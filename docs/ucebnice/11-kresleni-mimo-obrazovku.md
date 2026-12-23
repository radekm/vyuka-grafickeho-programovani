# Kapitola 11: Kreslení mimo obrazovku

Až dosud šlo všechno, co jsme nakreslili, rovnou do okna. V této kapitole nakreslíme scénu nejdřív do vlastní textury
a než ji ukážeme, ještě ji upravíme. Naučíme se:

- kreslit do **vlastní textury** a pak z ní číst,
- zpracovat hotový obraz jedním trojúhelníkem přes celou plochu,
- počítat s jasem bez horní meze (**HDR**) a převést ho na barvy obrazovky (**tone mapping**),
- rozmazat obraz a vyrobit z něj **záři** kolem jasných míst,
- vyhladit zubaté hrany pomocí **MSAA**.

Program najdete v `examples/11_offscreen_rendering/`. Přeložte a spusťte ho:

```sh
./build.sh
build/11_offscreen_rendering
```

Uvidíte scénu z kapitoly 8. Lampy v ní teď opravdu září.

![Okno programu](obrazky/11-okno.png)

Kamera, mezerník a Escape fungují stejně jako v předchozích kapitolách. Ostatní klávesy:

| Klávesa | Co dělá |
|---|---|
| 1, 2, 3 | tone mapping: ACES, Reinhard, žádný (část 11.4) |
| J, K | zmenší a zvětší expozici (část 11.4) |
| B | záře: zapnutá, vypnutá, jen rozmazaný obraz (část 11.5) |
| M | zapne a vypne vyhlazování hran (část 11.6) |

## 11.1 Textura místo okna

Render pass kreslí do attachmentů a attachment je obyčejná textura. Obrázek swapchainu je zvláštní jen tím, že ho umí
ukázat okno. Kreslit můžeme i do textury, kterou si vytvoříme sami. Musí mít usage `.Color_Attachment`, a protože z ní
potom budeme číst v shaderu, také `.Sampled`:

```odin
target = gpu.texture_alloc_and_create(
    {
        type = .D2,
        dimensions = dimensions,
        format = .RGBA16_Float,
        usage = {.Color_Attachment, .Sampled},
    },
)
```

Textuře, do které se kreslí, se říká **render target**. Kreslení scény se tím nijak nemění, jen do `color_attachments`
dáme místo obrázku swapchainu tuhle texturu.

K čemu je to dobré? Fragment shader vidí jen svůj pixel. Neví, jakou barvu mají sousedé, protože ti možná ještě nejsou
nakreslení. Když ale scénu nejdřív celou uložíme do textury, další průchod ji může číst na libovolném místě. Úpravám
hotového obrazu se říká **postprocessing**.

Náš snímek má pět průchodů, tedy pět render passů:

![Průchody jednoho snímku](obrazky/11-pruchody.svg)

### Pravidla pro průchody

**Z textury nejde číst, zatímco se do ní kreslí.** Je to stejný problém jako simulace s jediným polem v části 10.4.
Každý průchod proto čte z jedné textury a kreslí do jiné. Rozmazání má dva kroky a střídají se v něm dvě textury,
`.Bloom_A` a `.Bloom_B`.

**Mezi průchody patří bariéra.** První průchod zapisuje barvy, druhý je čte ve fragment shaderu:

```odin
gpu.cmd_end_render_pass(cmd_buf)
gpu.cmd_barrier(cmd_buf, .Raster_Color_Out, .Fragment_Shader)
```

Bariéra je i na začátku snímku. Textury máme jen jednou pro všechny snímky v letu, stejně jako hloubkový buffer
v kapitole 6, a předchozí snímek z nich může ještě číst:

```odin
gpu.cmd_barrier(cmd_buf, .All, .Raster_Color_Out)
```

> Čtvrtý průchod kreslí do `.Bloom_A`, ze které třetí četl. Nechybí tam bariéra ze čtení na zápis? Nechybí. Bariéra
> po třetím průchodu čeká, až zapíše všechny barvy, a k tomu musely nejdřív doběhnout jeho fragment shadery. Všechno
> čtení už má tedy za sebou. Čtvrtý průchod zase zapíše barvu, až když jeho fragment shader skončí, a ten na bariéru
> čeká.

**Velikost se řídí oknem.** Textury proto vytváříme znovu, kdykoli se změní rozměry obrázku swapchainu, a jejich nové
descriptory zapíšeme na stejná místa v tabulce. Do tabulky, kterou GPU právě používá, se sahat nesmí. Postará se o to
`gpu.wait_idle()`, které při této příležitosti voláme už od kapitoly 6.

V programu jsou render targety hodnoty enumu `Target_Id` a v tabulce textur leží hned za texturami scény:

```odin
Target_Id :: enum u32 {
    Scene = len(Texture_Id),
    Bloom_A,
    Bloom_B,
}
```

## 11.2 Trojúhelník přes celý obraz

Průchody 2 až 5 nekreslí žádné objekty. Chtějí jen spustit fragment shader pro každý pixel. K tomu stačí jeden
trojúhelník, který zakryje celou plochu:

![Jeden trojúhelník přes celý obraz](obrazky/11-trojuhelnik.svg)

Trojúhelník je dvakrát větší než obraz a co přečnívá, GPU ořízne. Vrcholy jsou jen tři a vertex shader si je spočítá
z čísla vrcholu, takže nepotřebuje žádná data:

```
fullscreen_vert :: #vertex (vert_id: uint @vert_id) -> Vert_Output
{
    out: Vert_Output;
    out.uv = vec2(0.0, 0.0);
    if vert_id == 1 { out.uv = vec2(0.0, 2.0); }
    if vert_id == 2 { out.uv = vec2(2.0, 0.0); }
    // V NDC je levý horní roh (-1, -1) a osa y míří dolů stejně jako v UV.
    out.pos = vec4(out.uv * 2.0 - 1.0, 0.0, 1.0);
    return out;
}
```

UV se interpoluje a uvnitř obrazu vyjde přesně od 0 do 1. Fragment shader tak rovnou ví, odkud má číst. V programu se
celý průchod vejde na pár řádků:

```odin
gpu.cmd_begin_render_pass(
    cmd_buf,
    {color_attachments = {{texture = targets[.Bloom_A], load_op = .Dont_Care}}},
)
gpu.cmd_set_shaders(cmd_buf, fullscreen_vert_shader, downsample_shader)
gpu.cmd_draw(cmd_buf, gpu.null, downsample_data, 3)
gpu.cmd_end_render_pass(cmd_buf)
```

- `load_op = .Dont_Care` znamená, že nás starý obsah textury nezajímá. Přepíšeme každý pixel, a tak je zbytečné ji
  mazat.
- Hloubkový attachment tu není. Není co s čím porovnávat.
- `gpu.cmd_draw` kreslí bez index bufferu.

Proč ne čtverec ze dvou trojúhelníků? Fungoval by také. GPU ale spouští fragment shader po blocích 2 × 2 pixely, a kde
blok protíná společná úhlopříčka, zpracoval by se dvakrát. Jeden trojúhelník žádnou hranu uvnitř obrazu nemá.

> Stejnou práci by zastal i compute shader, který výsledek zapíše pomocí `texture_store`. V praxi se používá obojí.
> Fragment shader je tady jednodušší: počet skupin nás nezajímá a může kreslit i do obrázku swapchainu.

## 11.3 Jas bez horní meze

V kapitole 8 jsme narazili na podlahu pod modrou lampou. Vyšla tam barva zhruba `{0.4, 1.9, 3.1}`, GPU ji ořízlo na
`{0.4, 1, 1}` a místo modré byla vidět jednolitá tyrkysová skvrna.

Chyba není ve výpočtu. Ve skutečném světě žádná jednička není, slunce svítí statisíckrát víc než svíčka. Mez existuje
až na obrazovce. Potřebujeme tedy hodnoty uložit celé a o převodu rozhodnout později. Obrazu, který to umí, se říká
**HDR** (*high dynamic range*, vysoký dynamický rozsah).

Stačí změnit formát textury:

| Formát | Rozsah | Paměť na texel |
|---|---|---|
| `.RGBA8_Unorm`, `.RGBA8_SRGB` | 0 až 1, 256 stupňů | 4 bajty |
| `.RGBA16_Float` | do 65 504, i záporné, přesnost zhruba 3 číslice | 8 bajtů |
| `.RGBA32_Float` | jako `f32` | 16 bajtů |

Šestnáctibitová desetinná čísla pro obraz bohatě stačí. Jejich přesnost je relativní, takže jemně rozliší i tmavé
odstíny. Hodnoty v textuře jsou **lineární** a převod do sRGB se jich netýká, ten přijde až na konci při zápisu do
obrázku swapchainu.

### Jak jasná je lampa

Teď můžeme lampám dát pravdivý jas. V kapitole 8 jsme koule na jejich místě kreslili s barvou zmenšenou tak, aby se
vešla do jedničky. Přitom víme, že světlo lampy slábne s druhou mocninou vzdálenosti a že `color` je světlo ve
vzdálenosti 1 metr. Povrch koule je od jejího středu jen 6 centimetrů, takže světlo je tam 1 / 0,06² ≈ 278krát
silnější:

```odin
emission = lamp.color / (radius * radius)
```

Oranžová lampa tak má barvu zhruba `{667, 306, 83}`. Do osmibitové textury by se z ní nedostalo nic než bílá.

> Některé obrazovky umí zobrazit víc než běžnou jedničku a swapchain pro ně má formáty `.HDR_Extended_Linear`
> a `.HDR10_ST2084`. I ty mají ale svůj strop, takže tone mapping potřebují také. My zůstaneme u běžného výstupu, který
> funguje všude.

## 11.4 Expozice a tone mapping

Poslední průchod musí hodnoty od nuly do stovek vtěsnat do rozsahu 0 až 1. Dělá to ve dvou krocích.

**Expozice** je jediné číslo, kterým vynásobíme celý obraz. Funguje jako clona a čas u fotoaparátu: určí, co bude
správně osvětlené. Klávesy J a K ji mění po polovinách fotografického stupně, a protože každý stupeň jas zdvojnásobí,
počítá se jako mocnina dvou:

```odin
exposure = math.pow(2, exposure_stops),
```

Podržte J, dokud expozice neklesne k −8. Scéna zmizí ve tmě, ale z bílých lamp se vyloupnou jejich barvy. Informace
v obrazu celou dobu byla, jen ji nebylo vidět:

![Expozice 0 a −8](obrazky/11-expozice.png)

**Tone mapping** je křivka, která každé hodnotě přiřadí jas na obrazovce. Dobrá křivka tmavé tóny skoro nemění a jasné
postupně stlačuje, takže se k jedničce jen blíží:

![Křivky tone mappingu](obrazky/11-krivky.svg)

Program umí tři možnosti:

- **Žádný převod** (klávesa 3). Všechno nad 1 se ořízne jako v kapitole 8.
- **Reinhard** (klávesa 2), nejjednodušší křivka `x / (1 + x)`. Nic neořízne, ale ztmaví i střední tóny: z hodnoty 1
  udělá 0,5. Obraz je pak mdlý.
- **ACES** (klávesa 1), křivka odvozená z filmového standardu. Kontrast je výraznější, podobný filmu. Používáme její
  známou aproximaci od Krzysztofa Narkowicze.

```
color = (color * (2.51 * color + 0.03)) / (color * (2.43 * color + 0.59) + 0.14);
```

Čísla v ní nemají hlubší význam. Jsou zvolená tak, aby křivka měla ten správný tvar.

![Bez převodu, Reinhard a ACES](obrazky/11-tone-mapping.png)

Záře je na obrázku vypnutá. Podívejte se na skvrnu pod modrou lampou. Vlevo je velká plocha úplně stejná, uprostřed a
vpravo jas přechází plynule. Barva je přitom u středu bledší. Křivku totiž počítáme pro červenou, zelenou a modrou
zvlášť a velké hodnoty se u ní srovnají: `{0.4, 1.9, 3.1}` vyjde s ACES jako `{0.54, 0.91, 0.96}`. Velmi jasné barvy tak
blednou k bílé. Není to jen vada, podobně reaguje i filmový materiál.

Křivek existuje víc a žádná není jediná správná. Je to otázka vkusu, podobně jako barevné ladění filmu.

### Pořadí kroků

Scéna → záře → expozice → tone mapping → převod do sRGB. Všechno, co počítá se **světlem**, patří před tone mapping,
dokud jsou hodnoty lineární. Po něm už čísla neříkají, kolik je kde světla, ale jak se mají rozsvítit pixely. Poslední
krok za nás stále dělá obrázek swapchainu ve formátu sRGB (kapitola 5).

## 11.5 Záře

Obrazovka lampu jasnější než bílá neukáže. Oko se ale dá přesvědčit jinak. V čočce fotoaparátu i v oku se malá část
světla rozptýlí do okolí. U běžných ploch si toho nevšimneme, kolem velmi jasného bodu je vidět **záře** (*bloom*).
Když ji nakreslíme, bod působí jasněji.

Vyrobíme ji ve třech krocích: obraz zmenšíme, rozmažeme a trochu ho přimícháme k původnímu.

![Bez záře, rozmazaný obraz a výsledek](obrazky/11-zare.png)

### Rozmazání

Rozmazat obraz znamená nahradit každý texel **váženým průměrem** okolí. Nejbližší texely mají největší váhu
a se vzdáleností klesá. Přirozeně vypadá Gaussova křivka, tedy známý zvon:

```odin
weight = math.exp(-f32(i * i) / (2 * sigma * sigma))
```

Parametr `sigma` určuje šířku zvonu. Dál než čtyři `sigma` jsou váhy zanedbatelné a nečteme je. Součet všech vah musí
být 1, jinak by rozmazání obraz zesvětlilo nebo ztmavilo, a tak je součtem nakonec vydělíme. Váhy spočítá CPU do arény
snímku a shader je dostane jako pole.

Kolik to stojí? V okně vysokém 600 pixelů má zmenšený obraz 150 řádků, `sigma` vyjde 3 a čteme 12 texelů na každou
stranu. Čtverec 25 × 25 by znamenal 625 čtení na jeden texel výsledku. Gaussova křivka má ale šikovnou vlastnost: dá se
rozdělit na dva průchody. První rozmaže obraz jen vodorovně, druhý výsledek jen svisle, a dohromady vyjde totéž co
najednou.

![Rozmazání ve dvou krocích](obrazky/11-rozmazani.svg)

Místo 625 čtení jich stačí 2 × 25 = 50. (Barvy v obrázku jsou pro názornost zesílené, ve skutečnosti skvrna rozetřením
bledne.) Oba průchody mají stejný shader, liší se jen směrem kroku:

```
sum := texture_sample(data.src, data.linear_sampler, input.uv) * data.weights[0];
for i := 1; i <= data.radius; i += 1
{
    offset := float(i) * data.step;
    pair := texture_sample(data.src, data.linear_sampler, input.uv + offset);
    pair += texture_sample(data.src, data.linear_sampler, input.uv - offset);
    sum += pair * data.weights[i];
}
```

U kraje obrazu sahá čtení mimo texturu. Sampler proto používá adresování `.Clamp_To_Edge`, které opakuje krajní texel.
S výchozím `.Repeat` by se záře od levého okraje objevila vpravo.

Šířka rozmazání je zadaná jako zlomek výšky obrazu (`Bloom_Sigma`). Záře pak vypadá stejně velká v malém okně i na
displeji Retina.

### Zmenšení

Rozmazaný obraz nemá žádné detaily, a tak ho nemusíme počítat v plném rozlišení. Textury `.Bloom_A` a `.Bloom_B` mají
čtvrtinovou šířku i výšku, tedy 16krát méně texelů, a navíc v nich stačí čtyřikrát menší `sigma`. Při složení je
lineární filtr zase plynule zvětší.

Při zmenšování nesmíme žádný texel vynechat, jinak by malá lampa při pohybu poblikávala. Je to aliasing z kapitoly 5.
Každý výsledný texel proto potřebuje průměr čtverce 4 × 4. Šestnáct čtení nahradí čtyři: když čteme přesně na rohu mezi
čtyřmi texely, lineární filtr vrátí rovnou jejich průměr.

### Složení

Poslední průchod obě textury smíchá:

```
color := data.exposure * mix(scene, blurred, vec3(s, s, s));
```

Záře se nepřičítá, ale **míchá**. Čtyři procenta světla (`Bloom_Strength`) se rozptýlí a o ta ve scéně ubude, takže
světlo ani nepřibude, ani nezmizí. Rozptyluje se celý obraz, nejen jasná místa. Žádný práh není potřeba: čtyři procenta
z podlahy s jasem 0,3 nejsou vidět, čtyři procenta z lampy s jasem 667 ano. Proto záře funguje dobře až s HDR.

## 11.6 Vyhlazování hran

Stiskněte M a podívejte se zblízka na hranu bedny:

![Bez vyhlazování (vlevo) a se čtyřmi vzorky (vpravo)](obrazky/11-msaa-detail.png)

Víme z kapitoly 2, že trojúhelník obarví pixel, jen když obsahuje jeho **střed**. Pixel je tak buď celý uvnitř, nebo
celý venku, a šikmá hrana má schody. Je to zase aliasing, jen ne uvnitř textury, ale na okraji trojúhelníku.

**MSAA** (*multisample anti-aliasing*) dá každému pixelu několik testovacích bodů, **vzorků**:

![Jeden vzorek a čtyři vzorky na pixel](obrazky/11-msaa.svg)

Každý vzorek má vlastní barvu a vlastní hloubku. Rasterizace a test hloubky probíhají pro každý zvlášť. Fragment shader
ale poběží pro pixel a trojúhelník **jen jednou** a jeho barva se zapíše do všech vzorků, které trojúhelník zakryl.
V tom je celý vtip. Kreslit scénu ve dvojnásobném rozlišení a pak ji zmenšit by vypadalo podobně, ale fragment shader
by běžel čtyřikrát častěji.

Na konci se vzorky každého pixelu zprůměrují do obyčejné textury. Tomu se říká **resolve**.

### MSAA v programu

Barevný i hloubkový attachment dostanou `sample_count = 4`. Oba musí mít stejný počet vzorků:

```odin
msaa_color = gpu.texture_alloc_and_create(
    {
        type = .D2,
        dimensions = swapchain_image.dimensions,
        sample_count = sample_count,
        format = .RGBA16_Float,
        usage = {.Color_Attachment},
    },
)
```

Resolve zařídí render pass sám, stačí mu říct kam:

```odin
scene_attachment.texture = msaa_color
scene_attachment.store_op = .Resolve
scene_attachment.resolve_texture = targets[.Scene]
```

Shadery se nemění a další průchody o ničem nevědí, dostanou hotovou texturu `.Scene`. S `store_op = .Resolve` se uloží
jen průměr a jednotlivé vzorky se zahodí. Na GPU, které kreslí po dlaždicích, to hodně pomůže: všechny vzorky žijí jen
v rychlé paměti na čipu a do hlavní paměti putuje až výsledek. (`.Resolve_And_Store` by uložil i vzorky.)

> Ve Vulkanu, Metalu nebo DirectX 12 je počet vzorků i formát attachmentu součástí **pipeline objektu**. Přepnout
> klávesou M by tam znamenalo mít všechny kombinace shaderů připravené dvakrát. no_gfx pipeline objekty nemá a počet
> vzorků si přečte z textury.

Paměť pro vzorky přesto alokovat musíme a není jí málo. Na displeji Retina má naše okno 2200 × 1200 pixelů a barva se
čtyřmi vzorky potřebuje 84 MB, hloubka dalších 42 MB. Samotná textura `.Scene` má 21 MB.

### Co MSAA nevyřeší

- **Vnitřek trojúhelníku.** Shader běží pořád jednou na pixel, takže zrnění uvnitř textury ani blikající odlesky se
  nezlepší. Na textury máme mipmapy.
- **Hrany velmi jasných věcí.** Podívejte se na spodní řádek obrázku: lampa má zubatý okraj i se čtyřmi vzorky. Když
  lampa zakryje jediný vzorek ze čtyř, průměr je zhruba 667 / 4 ≈ 167, a to je po tone mappingu stále čistá bílá.
  Průměrujeme totiž světlo, ale oko vidí až výsledek tone mappingu. U naší scény zuby většinou schová záře.

Druhý problém se řeší vlastním resolvem, který jasným vzorkům sníží váhu. Musel by ale číst jednotlivé vzorky a to NOSL
zatím neumí. Hry navíc často místo MSAA používají **TAA** (*temporal anti-aliasing*), které průměruje přes několik po
sobě jdoucích snímků. Vyhladí i vnitřky trojúhelníků, ale obraz trochu rozmaže.

## 11.7 Společný kód

Scénu z kapitoly 8 kreslíme znovu, a tak její textury přibyly do balíčku `common` jako soubor `textures.odin`. Funkce
`make_floor_texture`, `make_crate_texture`, `make_teapot_texture` a `make_white_texture` připraví obrázek v paměti CPU
a `texture_upload` ho zkopíruje na GPU i s mipmapami, podobně jako `mesh_upload` síť. Kód je stejný jako v kapitole 8.

Shadery jsou ve dvou souborech. `scene.nosl` kreslí objekty a `post.nosl` obsahuje všechny průchody, které zpracovávají
hotový obraz.

## Shrnutí

- Render pass může kreslit do vlastní textury s usage `.Color_Attachment`. S `.Sampled` ji pak čte další průchod.
- Mezi zápisem a čtením patří bariéra `.Raster_Color_Out` → `.Fragment_Shader`. Do textury, ze které průchod čte, nesmí
  zároveň kreslit.
- Hotový obraz se zpracovává jedním trojúhelníkem přes celou plochu.
- Osvětlení ukládáme do `.RGBA16_Float`, tedy bez horní meze. Na barvy obrazovky ho převede expozice a tone mapping.
- Gaussovo rozmazání se dělí na vodorovný a svislý průchod. Na zmenšeném obrazu je mnohem levnější.
- Záře přimíchá k obrazu malou část jeho rozmazané kopie, ještě před tone mappingem.
- MSAA má několik vzorků na pixel, fragment shader ale běží jednou. Resolve vzorky na konci render passu zprůměruje.

## Pojmy z této kapitoly

| Pojem | Význam |
|---|---|
| render target | textura, do které kreslíme |
| postprocessing | úpravy už nakresleného obrazu |
| HDR (*high dynamic range*) | obraz s hodnotami jasu nad 1 |
| expozice | číslo, kterým se násobí jas celého obrazu před převodem |
| tone mapping | převod neomezeného jasu do rozsahu obrazovky |
| záře (*bloom*) | světlo rozptýlené kolem jasných míst |
| Gaussovo rozmazání | vážený průměr okolí s vahami podle Gaussovy křivky |
| MSAA | vyhlazování hran pomocí více vzorků na pixel |
| vzorek (*sample*) | testovací bod uvnitř pixelu s vlastní barvou a hloubkou |
| resolve | zprůměrování vzorků do obyčejné textury |

## Co si vyzkoušet

1. Změňte formát `.Scene` a `msaa_color` na `.RGBA8_Unorm`. Co se stane se září a co uvidíte místo lamp, když expozici
   snížíte na −8?
2. Zvětšete `Bloom_Sigma` na 0,08. Kolik čtení na texel teď rozmazání potřebuje? Jak by šlo totéž spočítat levněji?
3. Přesuňte v `compose_frag` tone mapping před míchání, tedy použijte křivku zvlášť na scénu a zvlášť na rozmazaný
   obraz. Kam se poděla záře a proč?
4. Přidejte **vinětaci**, ztmavení rohů: vynásobte barvu číslem, které klesá se vzdáleností UV od středu. Patří před
   tone mapping, nebo za něj?
5. Udělejte Reinhardovu křivku, se kterou barvy neblednou. Spočítejte jas `dot(color, vec3(0.2126, 0.7152, 0.0722))`,
   křivku použijte jen na něj a barvu vynásobte poměrem nového a starého jasu. Jak se změní skvrna pod modrou lampou?
   Může některá složka vyjít větší než 1?
6. Kreslete scénu v polovičním rozlišení: `.Scene`, `msaa_color` i hloubce dejte poloviční rozměry. (Pozor na podmínku,
   podle které se textury vytvářejí znovu.) Co se musí změnit ve zmenšovacím průchodu? Proč tuhle možnost nabízí skoro
   každá hra?
7. Nastavte `Msaa_Samples` na 2 a porovnejte hrany. Kolik různých odstínů může mít pixel na hraně dvou ploch s 2, 4 a 8
   vzorky? (Osm vzorků neumí každé GPU, validační vrstvy vás upozorní.)
8. Přepište rozmazání do compute shaderu. Jaké usage musí textury dostat, kam přibudou descriptory a jaké fáze budou
   v bariérách?
9. Přidejte **automatickou expozici**. Compute shader s jediným vláknem projde `.Bloom_A` a uloží průměrný jas do paměti
   `.Readback`. CPU podle něj v některém z dalších snímků expozici plynule upraví. Proč průměrovat raději logaritmus
   jasu než jas samotný, když jedna lampa má hodnotu 667? (NOSL `log2` nemá. Odhad ale jde získat z bitů čísla,
   které vrátí `float_bits_to_int`: v bitech 23 až 30 je exponent zvětšený o 127.)

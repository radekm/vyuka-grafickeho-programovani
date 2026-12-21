# Kapitola 5: Textury

Zatím měl každý trojúhelník barvu buď jednu, nebo plynule přecházející mezi vrcholy. Skutečné povrchy ale mají
detaily: cihly ve zdi, kresbu dřeva, písmena na ceduli. Kdybychom každý detail kreslili vlastními trojúhelníky,
potřebovali bychom jich miliony. Grafika to řeší jinak: na jednoduchý tvar „nalepí" obrázek. Takovému obrázku
v paměti GPU se říká **textura**.

V této kapitole se naučíme texturu vytvořit a naplnit, říct vrcholům, která část obrázku na ně připadá (**UV
souřadnice**), a číst z textury ve fragment shaderu. Uvidíme, proč čtení obstarává zvláštní hardware a co všechno umí:
**filtrování**, **mipmapy** a **adresování**. Nakonec si vysvětlíme, proč se barvy ukládají v **sRGB**, ale počítat se
s nimi musí **lineárně**, a opravíme tím drobnou nepřesnost, kterou jsme si nesli od kapitoly 1.

Program najdete v `examples/05_textures/`: kód pro CPU je v `main.odin`, shadery v `shaders/textured.nosl` a obrázek
krajinky v `assets/landscape.png`. Přeložte a spusťte ho:

```sh
./build.sh
build/05_textures
```

Otevře se okno se dvěma čtverci. Na levém je zvětšený obrázek krajinky (128 × 128 bodů), na pravém černobílá
šachovnice. Šachovnice se pomalu otáčí a střídavě zmenšuje a zvětšuje: textura se na čtverci opakuje jednou až
šedesát čtyřikrát. Když je šachovnice hodně zmenšená, splyne v rovnoměrnou šeď, stejně jako by splynula jemná
šachovnice na papíře, kdybyste se na ni dívali z dálky.

![Okno programu: krajinka a šachovnice](obrazky/05-okno.png)

Klávesy 2 až 5 přepínají na režimy, ve kterých uvidíme, co se stane, když texturu čteme jinak: klávesa 2 zapne
filtrování „nejbližší texel", klávesa 3 vypne mipmapy, klávesa 4 obarví mip úrovně a klávesa 5 vypne převod z sRGB.
Všechny režimy vysvětlíme. Klávesa 1 vrátí správný režim, mezerník pozastaví animaci, Escape program ukončí.

## 5.1 Co je textura

Textura je obrázek: mřížka bodů, kterým se říká **texely** (*texture element*, aby se nepletly s pixely obrazovky).
Naše textury mají 128 × 128 texelů a každý texel čtyři bajty: červenou, zelenou, modrou a alfu (neprůhlednost, tu
zatím nepoužíváme).

Mohli bychom texely uložit do obyčejného pole v paměti GPU a v shaderu je číst ukazatelem, jak jsme to dělali
s vrcholy. GPU má ale pro textury zvláštní hardware, **texturovací jednotky**, a ten umí mnohem víc než přečíst
číslo z adresy:

- **Filtrování**: když bod, který chceme přečíst, leží mezi texely, jednotka sama spočítá vážený průměr sousedních
  texelů. Uvidíme v části 5.7.
- **Mipmapy**: když je textura na obrazovce zmenšená, jednotka čte z předem zmenšené kopie (část 5.8).
- **Adresování**: co vrátit, když čteme mimo obrázek (část 5.9).
- **Převod formátu**: bajty 0–255 převede na čísla od 0 do 1, a když je potřeba, i z sRGB na lineární hodnoty
  (část 5.10).
- **Uspořádání v paměti**: texely nejsou v paměti řádek za řádkem, ale po malých čtvercových dlaždicích. Shader totiž
  čte texely, které jsou blízko sebe v obou směrech, a díky dlaždicím leží blízko sebe i v paměti a vejdou se
  společně do cache.

To všechno dělá specializovaný hardware pro každý pixel, a proto je to skoro zadarmo. Cenou je, že textura není jen kus
paměti. Je to kus paměti plus popis, jak ji číst: rozměry, formát texelů, počet mip úrovní a uspořádání, které zná jen
ovladač. Shader proto nedostane na texturu ukazatel, ale **index do tabulky popisů** (část 5.5).

## 5.2 UV souřadnice

Vrcholy čtverce musí říct, kterou část textury na sebe chtějí. K tomu slouží **UV souřadnice**: bod v rovině
textury. Souřadnice `u` jde zleva doprava, `v` shora dolů, obě od 0 do 1 přes celý obrázek. Levý horní roh textury je
`(0, 0)`, pravý dolní `(1, 1)`. Písmena u a v se používají proto, že x a y už jsou obsazené polohou.

![UV souřadnice v textuře a ve vrcholech čtverce](obrazky/05-uv.svg)

UV souřadnice nezávisí na rozlišení textury. Střed slunce leží na `(0,25; 0,23)`, ať má krajinka 128 × 128, nebo
4096 × 4096 texelů. Texturu tak můžeme vyměnit za podrobnější a vrcholy se nemění.

Osa `v` míří dolů, protože obrázky se ukládají od horního řádku. Náš svět má ale osu y nahoru (kapitola 4), a tak
horní vrcholy čtverce dostanou `v = 0` a dolní `v = 1`:

```odin
Vertex :: struct {
    pos: [2]f32,
    uv: [2]f32,
}
```

```odin
quad_staging.cpu[0] = {pos = {-1, -1}, uv = {0, 1}}
quad_staging.cpu[1] = {pos = {1, -1}, uv = {1, 1}}
quad_staging.cpu[2] = {pos = {1, 1}, uv = {1, 0}}
quad_staging.cpu[3] = {pos = {-1, -1}, uv = {0, 1}}
quad_staging.cpu[4] = {pos = {1, 1}, uv = {1, 0}}
quad_staging.cpu[5] = {pos = {-1, 1}, uv = {0, 0}}
```

Vertex shader předá UV fragment shaderu stejně, jako jsme v kapitole 2 předávali barvu. GPU je mezi vrcholy
interpoluje, takže každý pixel čtverce dostane své UV a podle nich si sáhne do textury.

> Pozor, ne všechna API a programy se na směru osy `v` shodnou. OpenGL tradičně počítá s `v = 0` dole, a programy pro
> něj proto obrázky při načítání převracejí. Vulkan, Metal, DirectX i no_gfx mají `v = 0` nahoře, stejně jako soubory
> s obrázky. Když se textura zobrazí vzhůru nohama, je skoro jistě chyba právě tady.

### Matice pro UV

Šachovnici chceme opakovat a otáčet. Mohli bychom vrcholům pravého čtverce každý snímek měnit UV, ale máme lepší
nástroj z kapitoly 4: matici. UV jsou body v rovině textury, takže je můžeme transformovat stejně jako polohy.
Struktura objektu proto dostane druhou matici, `uv_transform`, a vertex shader UV vrcholu vynásobí:

```
out.uv = (obj.uv_transform * vec3(vertex.uv, 1.0)).xy;
```

Pro krajinku je matice jednotková (v Odinu stačí napsat `1`) a UV zůstanou od 0 do 1. Pro šachovnici ji skládáme
z matic, které už známe:

```odin
checker_uv_transform :=
    translate({0.5, 0.5}) * rotate(anim_time * Checker_Spin_Speed) * scale({checker_repeat, checker_repeat}) *
    translate({-0.5, -0.5})
```

Zprava: posuneme střed čtverce `(0,5; 0,5)` do počátku, zvětšíme, otočíme a posuneme zpátky. Při
`checker_repeat = 4` jdou UV místo od 0 do 1 od −1,5 do 2,5 a textura se na čtverci objeví čtyřikrát v každém
směru. Co se čte pro UV mimo rozsah 0 až 1, rozhoduje adresování (část 5.9). Pozor na jednu věc, která na
první pohled mate: když zvětšíme UV, obrázek se na obrazovce **zmenší**, protože se na stejnou plochu vejde víc
textury. Stejně tak otočení UV otočí obrázek na opačnou stranu. Osa `v` navíc míří dolů, takže kladný úhel otáčí UV po
směru hodinových ručiček a obrázek na obrazovce proti směru.

## 5.3 Obsah textur na CPU

Krajinku načteme ze souboru PNG. Standardní knihovna Odinu na to má balíček `core:image/png`. Soubor do programu
vložíme pomocí `#load`, stejně jako shadery, takže ho program nemusí hledat na disku:

```odin
landscape, landscape_err := png.load_from_bytes(#load("assets/landscape.png"), {.alpha_add_if_missing})
if landscape_err != nil {
    fmt.panicf("Cannot load landscape.png: %v", landscape_err)
}
defer png.destroy(landscape)
```

Volba `.alpha_add_if_missing` přidá alfu, když ji soubor nemá. Náš PNG ukládá jen červenou, zelenou a modrou, ale
texturu chceme se čtyřmi bajty na texel. (Formáty se třemi bajty na texel no_gfx ani nenabízí, protože je GPU
většinou neumějí.) Výsledkem je struktura s rozměry a polem bajtů `pixels`, ve kterém jsou texely řádek po řádku od
horního. Pole bajtů si přetypujeme na slice čtveřic:

```odin
landscape_texels := (cast([^][4]u8)raw_data(landscape.pixels))[:Texture_Size * Texture_Size]
```

Šachovnici vyrobíme přímo v programu. Políčka mají 4 × 4 texely, celá textura tedy 32 × 32 políček:

```odin
white := (x / Checker_Cell_Size + y / Checker_Cell_Size) % 2 == 0
checker_texels[y * Texture_Size + x] = white ? {255, 255, 255, 255} : {0, 0, 0, 255}
```

Třetí sada texelů slouží k zobrazení mip úrovní a vysvětlíme ji v části 5.8.

## 5.4 Textura v paměti GPU

### Vytvoření textury

Texturu vytvoříme funkcí `gpu.texture_alloc_and_create`:

```odin
textures[id] = gpu.texture_alloc_and_create(
    {
        type = .D2,
        dimensions = {Texture_Size, Texture_Size, 1},
        mip_count = source.mip_count,
        format = source.format,
        usage = {.Sampled, .Transfer_Src},
    },
)
```

Položky `Texture_Info`:

- `type`: dvourozměrná textura. Existují i jednorozměrné, trojrozměrné (objem texelů, třeba mlha nebo data
  z tomografu), pole textur a krychlové textury (*cube map*, šest čtverců pro šest stěn krychle, hodí se třeba pro
  oblohu).
- `dimensions`: šířka, výška a hloubka v texelech. U 2D textury je hloubka 1.
- `mip_count`: počet mip úrovní (část 5.8). Nula znamená jednu.
- `format`: formát texelu, tedy kolik má bajtů a jak se z nich počítají čísla pro shader. `.RGBA8_SRGB` jsou čtyři
  bajty a hodnoty barev jsou uložené v sRGB, `.RGBA8_Unorm` čtyři bajty bez převodu. Rozdíl vysvětlíme v části 5.10.
- `usage`: k čemu texturu použijeme. `.Sampled` znamená, že z ní bude shader číst přes sampler. `.Transfer_Src`
  potřebujeme, protože při výpočtu mip úrovní se z textury kopíruje (do ní samé). Kopírovat **do** textury se smí
  vždycky. Další hodnoty poznáme později: do textury s `.Color_Attachment` se dá kreslit jako do obrázku swapchainu
  (kapitola 11) a do textury se `.Storage` může shader zapisovat (kapitola 10).

Jméno funkce napovídá, že dělá dvě věci. Nejdřív zjistí, kolik paměti textura potřebuje
(`gpu.texture_size_and_align`), a alokuje ji v paměti `.GPU` stejně jako `gpu.mem_alloc`. Pak nad touto pamětí
vytvoří texturu (`gpu.texture_create`). Kdo chce, může paměť pro textury spravovat sám, třeba v jedné velké aréně,
a volat jen `gpu.texture_create`. Na konci programu texturu zrušíme funkcí `gpu.texture_free_and_destroy`, která
zruší texturu i uvolní její paměť.

Výsledkem je hodnota typu `gpu.Texture`. Obsahuje rozměry, formát, počet mip úrovní, ukazatel na paměť a **handle**:
číslo, podle kterého no_gfx texturu pozná ve svých tabulkách. Hodnota se dá volně kopírovat, je to jen popis.

Všech šest textur programu popisuje tabulka `texture_sources` indexovaná enumem `Texture_Id`:

```odin
texture_sources := [Texture_Id]Texture_Source {
    .Landscape = {landscape_texels, .RGBA8_SRGB, Mip_Count},
    .Landscape_Unorm = {landscape_texels, .RGBA8_Unorm, Mip_Count},
    .Checker = {checker_texels, .RGBA8_SRGB, Mip_Count},
    .Checker_Unorm = {checker_texels, .RGBA8_Unorm, Mip_Count},
    .Checker_No_Mips = {checker_texels, .RGBA8_SRGB, 1},
    .Mip_Levels = {mip_level_texels[:], .RGBA8_SRGB, Mip_Count},
}
```

Správný režim potřebuje jen první a třetí. Ostatní jsou tu kvůli chybným režimům, ve kterých uvidíme, k čemu jsou
mipmapy a formáty sRGB dobré.

### Nahrání texelů

Texely jsou na CPU a do paměti `.GPU` se dostanou kopií přes staging buffer jako v kapitole 3. Tentokrát máme dat víc
(vrcholy čtverce a šest textur), a tak je všechna dáme do jedné dočasné arény `staging` v paměti `.Default`. Po
nahrání ji zrušíme celou najednou.

Do textury ale nekopírujeme funkcí `gpu.cmd_mem_copy`, protože nevíme, jak má textura texely uspořádané. Kopii, která
texely z řádků přeskládá do dlaždic, umí příkaz `gpu.cmd_copy_to_texture`:

```odin
texels_staging := gpu.arena_alloc(&staging, [4]u8, len(source.texels))
copy(texels_staging.cpu, source.texels)
...
gpu.cmd_copy_to_texture(
    upload_cmd_buf,
    textures[id],
    gpu.subslice(texels_staging, level_start).gpu,
    {mip_level = level},
)
```

Poslední parametr `Texture_Region` říká, kam do textury kopírovat. Výchozí hodnota znamená celou mip úroveň 0, my
jen nastavujeme `mip_level`. Zdrojová data musí ležet řádek za řádkem bez mezer a začínat na adrese dělitelné
velikostí texelu. Aréna ukládá data těsně za sebe a všechny naše velikosti jsou násobky čtyř bajtů, takže to platí.

Do každé textury nahrajeme jen úroveň 0, tedy samotný obrázek. Ostatní mip úrovně dopočítá GPU (část 5.8). Nakonec
bariéra: shadery smějí z textur a vrcholů číst, až kopírování skončí. Čtou z nich vertex i fragment shader, a proto
čekáme na `.All`, všechno, co přijde po bariéře:

```odin
gpu.cmd_barrier(upload_cmd_buf, .Transfer, .All)
```

> V klasickém Vulkanu má každá textura navíc **layout**: stav, ve kterém je připravená na určitý druh přístupu (pro
> kopírování, pro čtení v shaderu, pro kreslení…). Před každou změnou použití je nutné ji přepnout zvláštní bariérou
> a správně uhlídat, ve kterém stavu zrovna je. Na dnešních GPU už to skoro nemá význam, a tak no_gfx drží všechny
> textury v jednom univerzálním layoutu (`GENERAL`). Funkce `gpu.texture_create` ho texturám nastaví sama.

## 5.5 Tabulka textur a tabulka samplerů

### Proč index

Shader potřebuje vědět, kterou texturu číst a jak. Popis textury pro texturovací jednotku (adresa, rozměry, formát,
uspořádání, rozsah mip úrovní) se jmenuje **descriptor**. Je to malý záznam o desítkách bajtů, jehož obsah zná jen
ovladač. Descriptory se ukládají do tabulky a shader dostane jen **index** do ní, obyčejné 32bitové číslo. Tabulku
textur a tabulku samplerů no_gfx nazývá dohromady **descriptor heap**.

![Index v datech objektu vybere descriptor v tabulce](obrazky/05-tabulky.svg)

> V klasických API je tohle nejsložitější část celé knihovny: descriptor sety, jejich layouty, pipeline layouty
> a „bindování" textur před každým kreslením. Přístup, kdy jsou všechny textury v jedné velké tabulce a shader si
> vybírá indexem, se tam nazývá *bindless* a považuje se za pokročilou techniku. V no_gfx (a v článku S. Aaltonena,
> ze kterého no_gfx vychází) je to jediný způsob. Je jednodušší a dnešním GPU vyhovuje.

### Tabulka textur

```odin
heap := gpu.descriptor_heap_create(texture_count = len(Texture_Id), sampler_count = len(Sampler_Id))
defer gpu.descriptor_heap_destroy(heap)

texture_descriptors: [Texture_Id]gpu.Texture_Descriptor
for texture, id in textures {
    texture_descriptors[id] = gpu.texture_view_descriptor(texture, {})
}
gpu.descriptor_heap_set_textures(heap, 0, slice.enumerated_array(&texture_descriptors))
```

Funkce `gpu.texture_view_descriptor` vyrobí descriptor. Druhý parametr, `Texture_View_Info`, popisuje **pohled** na
texturu, třeba jiný formát. Prázdná hodnota znamená celou texturu tak, jak je. (Struktura má i položky pro výběr mip
úrovní a vrstev, ale naše verze no_gfx je u descriptorů ignoruje a pohled má vždy celou texturu.)
`gpu.descriptor_heap_set_textures` zapíše descriptory do tabulky od indexu 0. Pole indexované enumem se v Odinu nedá
přímo převést na slice, proto `slice.enumerated_array`.

Index textury v tabulce je tedy číselná hodnota enumu `Texture_Id`: krajinka má 0, šachovnice 2. Enum jsme proto
deklarovali s typem `u32`, aby měl stejnou velikost jako index v shaderu:

```odin
Texture_Id :: enum u32 {
    Landscape,
    Landscape_Unorm,
    Checker,
    ...
}
```

### Tabulka samplerů

**Sampler** říká, jak z textury číst: jak filtrovat a co dělat mimo rozsah UV. Je to oddělené od textury, protože
stejnou texturu můžeme chtít číst různě (a v našem programu to děláme). Sampler popisuje struktura `Sampler_Info`
a jeho descriptor vyrobí `gpu.sampler_descriptor`:

```odin
samplers := [Sampler_Id]gpu.Sampler_Descriptor {
    .Linear_Repeat = gpu.sampler_descriptor({min_filter = .Linear, mag_filter = .Linear, mip_filter = .Linear}),
    .Nearest_Repeat = gpu.sampler_descriptor({min_filter = .Nearest, mag_filter = .Nearest, mip_filter = .Nearest}),
    .Linear_Clamp = gpu.sampler_descriptor(
        {
            min_filter = .Linear,
            mag_filter = .Linear,
            mip_filter = .Linear,
            address_mode_u = .Clamp_To_Edge,
            address_mode_v = .Clamp_To_Edge,
        },
    ),
    ...
}
gpu.descriptor_heap_set_samplers(heap, 0, slice.enumerated_array(&samplers))
```

Co jednotlivé položky znamenají, probereme v částech 5.7 až 5.9. Samplerů bývá v programu jen pár, textur klidně
tisíce.

### Tabulka v command bufferu

Shader může číst jen z tabulky, kterou command buffer nastavil:

```odin
cmd_buf := gpu.commands_begin(.Main)
gpu.cmd_set_desc_heap(cmd_buf, heap)
```

Tabulku obvykle máme v programu jen jednu a nastavujeme ji na začátku každého command bufferu.

Descriptory jsme do tabulky zapsali ještě předtím, než GPU dokončilo nahrávání texelů. To nevadí: zápis do tabulky
provede CPU hned a texel se z textury čte až při kreslení, které přijde po bariéře. Pozor ale na opačný případ:
descriptor, který právě používá některý snímek v letu, se nesmí přepsat. Je to stejné pravidlo jako u dat snímků
v kapitole 3.

## 5.6 Čtení textury v shaderu

Struktura objektu má v NOSL dvě nové položky:

```
Object_Data :: struct
{
    verts: []Vertex,
    frame: ^Frame_Data,
    model: mat3,
    uv_transform: mat3,
    texture_index: texture_id,
    sampler_index: sampler_id,
}
```

Typy `texture_id` a `sampler_id` jsou 32bitové indexy do tabulky textur a tabulky samplerů. V Odinu jim odpovídají
naše enumy `Texture_Id` a `Sampler_Id` (oba typu `u32`). Struktura má na obou stranách 8 + 8 + 36 + 36 + 4 + 4 = 96
bajtů.

Vertex shader je skoro stejný jako v kapitole 4, jen místo barvy předává UV:

```
Vert_Output :: struct
{
    pos: vec4 @position,
    uv: vec2 @io(0),
}
```

Novinka je ve fragment shaderu:

```
frag :: #fragment (input: Vert_Output, obj: ^Object_Data @data) -> vec4 @io(0)
{
    return texture_sample(obj.texture_index, obj.sampler_index, input.uv);
}
```

Vestavěná funkce `texture_sample(textura, sampler, uv)` přečte z 2D textury barvu v bodě `uv` a vrátí ji jako
`vec4` (červená, zelená, modrá, alfa). Všechno ostatní, výběr texelů, průměrování, mip úrovně i převod formátu,
udělá texturovací jednotka.

Fragment shader potřebuje indexy textury a sampleru, a tak mu předáme stejná data objektu jako vertex shaderu:

```odin
gpu.cmd_draw(cmd_buf, obj, obj, Quad_Vertex_Count)
```

V kapitole 2 jsme měli pro vertex a fragment shader dvě různé struktury. Tady je jednodušší dát všechno do jedné.
Každý shader si z ní přečte, co potřebuje.

## 5.7 Filtrování: zvětšení

UV pixelu skoro nikdy neukazuje přesně na střed texelu. Texel s indexem `i` pokrývá v textuře o šířce `N` úsek od
`i / N` do `(i + 1) / N` a jeho střed je v `(i + 0,5) / N`. Co přečíst pro bod mezi středy, určuje **filtr**:

- `.Nearest` vezme texel, ve kterém bod leží. Je to nejrychlejší, ale na zvětšené textuře jsou vidět čtverečky.
- `.Linear` vezme čtyři texely, jejichž středy bod obklopují, a spočítá jejich vážený průměr. Čím blíž je bod
  ke středu texelu, tím větší má texel váhu. Tomu se říká **bilineární** filtrování: lineární interpolace ve směru u
  a pak ve směru v.

![Filtr Nearest a Linear](obrazky/05-filtrovani.svg)

Sampler má filtry dva. `mag_filter` (*magnification*, zvětšení) se použije, když je texel na obrazovce větší než
pixel, `min_filter` (*minification*, zmenšení), když je menší:

![Při zvětšení texel pokrývá mnoho pixelů, při zmenšení pixel pokrývá mnoho texelů](obrazky/05-zmenseni.svg)

Krajinka v levém čtverci je zvětšená zhruba čtyřikrát (128 texelů na 480 pixelů okna, na displeji Retina
osmkrát), rozhoduje tedy `mag_filter`. Klávesa 2 přepne na samplery s filtrem `.Nearest`. Slunce pak má zubaté
okraje, protože každý texel je vidět jako čtvereček. S `.Linear` jsou okraje hladké, i když trochu rozmazané:
mezi dvěma texely vzniká plynulý přechod, ostřejší než texel být nemůže. Nalevo je výřez se `.Linear`, napravo
s `.Nearest`, oba ještě dvakrát zvětšené:

![Detail slunce s filtrem Linear (vlevo) a Nearest (vpravo)](obrazky/05-filtrovani-detail.png)

`.Nearest` má své použití: pixel art, kde čtverečky vidět chceme, a textury, které neobsahují barvy, ale data
(třeba čísla materiálů), u kterých průměr dvou hodnot nedává smysl.

## 5.8 Zmenšení a mipmapy

### Proč zmenšení nefunguje

Zmenšení je těžší problém. Když šachovnici zmenšíme tak, že na jeden pixel připadne deset texelů, pixel na
obrazovce ve skutečnosti pokrývá deset krát deset texelů. Správná barva pixelu je jejich průměr, u černobílé
šachovnice šedá. Filtr `.Linear` ale zprůměruje jen čtyři texely kolem bodu, kam ukazují UV, a ty jsou buď skoro
všechny bílé, nebo skoro všechny černé. Který případ nastane, záleží na tom, kam přesně UV sousedních pixelů padnou.
Vzniknou z toho falešné vzory, které v textuře nejsou, a při pohybu se hemží a blikají. Tomu se říká **aliasing**.

Klávesa 3 přepne šachovnici na texturu bez mipmap. Na obrázku níže je vlevo správný režim a uprostřed tentýž
okamžik bez mipmap: místo šedé plochy je vidět hrubá šachovnice, která v textuře vůbec není. Pozastavte animaci
mezerníkem a přepínejte klávesami 1 a 3.

![Zmenšená šachovnice s mipmapami, bez mipmap a s obarvenými mip úrovněmi](obrazky/05-mipmapy-rezimy.png)

### Mip úrovně

Průměrovat sto texelů pro každý pixel by bylo pomalé. Proto si průměry spočítáme předem: k textuře uložíme
zmenšené kopie, každou s poloviční šířkou i výškou. Těm se říká **mip úrovně** a celé sadě **mipmapy** (z latinského
*multum in parvo*, mnoho v malém). Úroveň 0 je původní obrázek 128 × 128, úroveň 1 má 64 × 64 texelů a každý z nich
je průměrem čtyř texelů úrovně 0, a tak dál až po úroveň 7 s jediným texelem, průměrnou barvou celého obrázku.

![Mip úrovně krajinky](obrazky/05-mipmapy.svg)

Mip úrovně zaberou dohromady jen třetinu paměti navíc: 1/4 + 1/16 + 1/64 + … = 1/3. Pro čtvercovou texturu o straně
`N` (mocnině dvou) je úrovní `log₂ N + 1`, pro naši 128 × 128 tedy osm. Proto `Mip_Count :: 8`.

U šachovnice s políčky 4 × 4 texely jsou na úrovních 0, 1 a 2 políčka velká 4, 2 a 1 texel. Na úrovni 3 už texel
pokrývá dvě políčka na dvě a je šedý. Tam se šachovnice „rozplyne".

### Jak GPU vybere úroveň

Texturovací jednotka pro každý pixel odhadne, kolik texelů na něj připadá. Fragment shadery totiž neběží po
jednotlivých pixelech, ale vždy po čtveřicích 2 × 2 sousedních pixelů. Jednotka tak vidí UV čtyř sousedů a z rozdílu
jejich UV pozná, o kolik texelů se posune, když se posunete o pixel. Tomu číslu říkejme ρ (ró):

- ρ ≤ 1: texel je větší než pixel, textura je zvětšená. Čte se z úrovně 0 filtrem `mag_filter`.
- ρ > 1: textura je zmenšená. Vybere se úroveň λ = log₂ ρ, na které je texel zhruba stejně velký jako pixel,
  a čte se z ní filtrem `min_filter`. Při ρ = 4 je to úroveň 2, která je čtyřikrát menší.

λ obvykle nevyjde celé, třeba 2,3. Filtr `mip_filter` rozhoduje, co pak: `.Nearest` vezme nejbližší úroveň (2),
`.Linear` přečte úrovně 2 i 3 a výsledky smíchá v poměru 0,7 : 0,3. Lineární filtr ve dvou osách a k tomu mezi
dvěma úrovněmi se nazývá **trilineární** filtrování. Je to nejběžnější nastavení.

Jak to vypadá, ukazuje klávesa 4. Program místo krajinky i šachovnice použije texturu `Mip_Levels`, jejíž úrovně mají
různé barvy: úroveň 0 je červená, 1 oranžová, 2 žlutá, 3 zelená, 4 tyrkysová, 5 modrá, 6 fialová a 7 bílá. Krajinka
je zvětšená, a proto celá červená. Šachovnice při zmenšování postupně projde oranžovou, žlutou až tyrkysovou a díky
`mip_filter = .Linear` jsou přechody plynulé. Na pravém obrázku výše je šachovnice zmenšená zhruba 11krát (λ ≈ 3,5),
proto vidíme směs zelené a tyrkysové.

Zkuste spočítat, při jakém opakování se šachovnice přepne z úrovně 0 na další: čtverec má v okně 1100 × 600 výšku 480
pixelů a textura 128 texelů. Při `checker_repeat` opakováních tedy připadá na pixel ρ = 128 · `checker_repeat` / 480
texelů. Úroveň 0 skončí při ρ = 1, tedy při 3,75 opakování. Na displeji Retina má čtverec dvakrát víc pixelů
a všechny úrovně se posunou o jednu níž.

> Odhad ρ z rozdílu UV funguje dobře, jen když se textura zmenšuje ve všech směrech stejně. Ve 3D se na podlahu
> díváme šikmo a textura je v jednom směru zmenšená mnohem víc než v druhém. Pomůže **anizotropní filtrování**
> (položka `max_anisotropy` sampleru), ke kterému se vrátíme v kapitole 6.

### Výpočet mip úrovní

Úrovně 1 až 7 nemusíme počítat na CPU. Umí to GPU příkazem `gpu.cmd_generate_mipmaps`, který vyrobí každou úroveň
z předchozí: zmenší ji na polovinu a filtrem `.Linear` zprůměruje sousední texely (k tomu je potřeba `.Transfer_Src`
v `usage`). Úroveň 0 už ale musí být v textuře, a proto před tím čekáme bariérou na dokončení kopírování:

```odin
gpu.cmd_barrier(upload_cmd_buf, .Transfer, .Transfer)
for texture, id in textures {
    if id != .Mip_Levels {
        gpu.cmd_generate_mipmaps(upload_cmd_buf, texture)
    }
}
```

Výjimkou je textura `Mip_Levels`. Všechny její úrovně připravíme na CPU, každou jinou barvou, a nahrajeme je
po jedné. Kopie se liší jen v `mip_level` a v tom, kde v poli texelů úroveň začíná:

```odin
for level in 0 ..< level_count {
    level_size := Texture_Size >> level
    gpu.cmd_copy_to_texture(
        upload_cmd_buf,
        textures[id],
        gpu.subslice(texels_staging, level_start).gpu,
        {mip_level = level},
    )
    level_start += int(level_size * level_size)
}
```

> Hry a jiné programy obvykle mip úrovně počítají předem a ukládají je do souboru spolu s texturou (formáty KTX2
> nebo DDS). Jednak mohou použít kvalitnější filtr, než je průměr čtyř texelů, jednak tak textury uloží rovnou
> v komprimovaných formátech, které GPU umí číst přímo (`BC1` až `BC7`, `ASTC`). My zůstaneme u výpočtu na GPU.

## 5.9 Adresování

Co přečíst, když UV leží mimo rozsah 0 až 1, určuje **režim adresování** (*address mode*), zvlášť pro směr u a pro
směr v (položky `address_mode_u` a `address_mode_v` sampleru, třetí `address_mode_w` je pro 3D textury):

- `.Repeat` (výchozí) texturu opakuje: z UV se vezme jen desetinná část, `1,25` se čte jako `0,25`.
- `.Mirrored_Repeat` ji opakuje se zrcadlením, takže na sebe sousední kopie navazují bez švu.
- `.Clamp_To_Edge` omezí UV na rozsah 0 až 1, za okrajem se tedy opakují krajní texely.

![Režimy adresování](obrazky/05-adresovani.svg)

Šachovnici čteme se `.Repeat`, díky tomu se může opakovat. Krajinku čteme s `.Clamp_To_Edge`, a to má dobrý důvod,
i když UV krajinky nikdy rozsah 0 až 1 neopustí. Filtr `.Linear` totiž na okraji čte i texely za ním. Pixel na
samém horním okraji čtverce má UV `v` blízko nule, mezi středem horního řádku textury a horním okrajem. Filtr pak
vezme horní řádek a řádek „nad ním", což je při `.Repeat` spodní řádek textury. Na horním okraji krajinky by se tak
objevila tenká zelenomodrá čára z trávy. S `.Clamp_To_Edge` je řádek nad horním opět horní řádek a okraj je čistý.
Proto program používá čtyři samplery: oba filtry v kombinaci s oběma režimy adresování.

## 5.10 sRGB a lineární barvy

### Jak se ukládají barvy

Bajt má 256 hodnot. Kdyby hodnota bajtu udávala množství světla rovnoměrně (bajt 128 = polovina světla bajtu 255),
plýtvali bychom: oko rozliší mnohem jemnější rozdíly mezi tmavými odstíny než mezi světlými. Mezi tmavými
odstíny by nám chyběly mezistupně a vznikaly by viditelné schody, mezi světlými bychom měli stupně zbytečně jemné.

Obrázky proto ukládají barvy v **sRGB**: hodnota bajtu neodpovídá množství světla přímo, ale přes křivku, která dává
tmavým odstínům víc hodnot. Polovině světla odpovídá bajt 188, a naopak bajt 128 znamená jen asi 22 % světla.
Pro každou složku barvy platí (`L` je lineární hodnota od 0 do 1, `S` hodnota v sRGB od 0 do 1, bajt je `S · 255`):

```
S = 12,92 · L                    pro L ≤ 0,0031308
S = 1,055 · L^(1/2,4) − 0,055    jinak
```

Je to zhruba `S = L^(1/2,2)`, proto se o sRGB často mluví jako o „gamě 2,2".

![Křivka sRGB a stupně šedi rovnoměrně v sRGB a rovnoměrně lineárně](obrazky/05-srgb.svg)

V sRGB jsou téměř všechny obrázky (PNG, JPEG), barvy na webu (`#808080` je bajt 128) i barvy v grafických editorech.
Monitor sRGB také očekává: hodnotu, kterou dostane, sám převede na množství světla.

### Proč počítat lineárně

Ukládat v sRGB je výhodné, ale počítat se s tím nedá. Představte si šachovnici z dálky: polovina plochy svítí naplno
a polovina vůbec, oko tedy vidí polovinu světla. To je lineární hodnota 0,5, v sRGB bajt 188. Kdybychom průměrovali
přímo bajty sRGB, vyšlo by (0 + 255) / 2 = 128, a to je jen 22 % světla. Zmenšená šachovnice by byla moc tmavá.

Stejně je to se vším, co barvy sčítá nebo průměruje: filtrování, mipmapy, míchání průhledných barev (kapitola 13)
a hlavně osvětlení (kapitola 8), kde se světlo od více lamp sčítá. Platí proto pravidlo: **v shaderu pracujeme
s lineárními hodnotami** a do sRGB se převádí jen při čtení z obrázků a při zápisu na obrazovku.

### Převod dělá hardware

Oba převody za nás udělá GPU:

- Textura ve formátu `_SRGB` (`.RGBA8_SRGB`) obsahuje bajty v sRGB. Texturovací jednotka je při čtení převede na
  lineární hodnoty, **ještě před filtrováním**. Shader tak dostane lineární barvy a průměry jsou správně. Stejně se
  chová i `gpu.cmd_generate_mipmaps`: texely převede na lineární hodnoty, zprůměruje a zpátky uloží v sRGB.
- Swapchain ve formátu `.SDR_Linear` má obrázky ve formátu sRGB. Shader do nich zapisuje lineární hodnoty a GPU je při
  zápisu převede do sRGB, které čeká monitor:

```odin
gpu.swapchain_create_from_sdl(window, Frames_In_Flight, .SDR_Linear)
```

![Cesta barvy od souboru PNG k monitoru](obrazky/05-cesta-barvy.svg)

Program pro jistotu kontroluje, že swapchain opravdu dostal formát sRGB. Když ho systém nenabízí, no_gfx tiše
použije jiný formát a barvy by byly špatně. To se ale na běžných systémech nestává.

Zmenšená šachovnice má na snímku obrazovky odstín šedé 187, prakticky přesně 188, které jsme spočítali.

Ve formátu `.RGBA8_Unorm` se bajt jen vydělí 255 a do shaderu jde beze změny. Ten se hodí pro textury, které
neobsahují barvy, ale data (normály v kapitole 8, hloubku, čísla materiálů).

Klávesa 5 ukáže, co se stane, když barevnou texturu omylem vytvoříme ve formátu `.RGBA8_Unorm`. Shader dostane
z bajtu 128 hodnotu 0,5 místo 0,22. Všechny barvy kromě černé a bílé jsou příliš světlé a swapchain je převede do
sRGB ještě jednou. Krajinka vypadá vybledle, jako přes mlhu:

![Správný režim (vlevo) a textury bez převodu z sRGB (vpravo)](obrazky/05-srgb-rezimy.png)

> Šachovnice v režimu 5 vypadá stejně jako ve správném režimu. Černá a bílá jsou totiž v sRGB i lineárně stejné
> (0 a 1), takže je jedno, jestli se průměruje před převodem, nebo po něm: průměr je vždy lineární polovina. U barevné
> krajinky to neplatí.

### Co se dělo v kapitolách 1–4

Swapchain jsme dosud vytvářeli s výchozím formátem `.SDR`. Ten nic nepřevádí: co shader zapíše, dostane monitor,
a ten to považuje za sRGB. Barvy, které jsme psali do kódu, třeba `{0.05, 0.05, 0.08}` pro pozadí, byly tedy hodnoty
v sRGB. Pro pevné barvy je to v pořádku, chyba vzniká až při počítání. Interpolace barev mezi vrcholy v kapitole 2
proto ve skutečnosti probíhala v sRGB a přechody byly v polovině trochu tmavší, než by měly být.

Od této kapitoly zadáváme barvy lineárně. Stejné pozadí jako v kapitole 4 má teď
`clear_color = {0.004, 0.004, 0.007, 1}`: převeďte si ho vzorcem výše a vyjde zhruba `{0.05, 0.05, 0.08}`. Barvy
z editoru nebo z webu (v sRGB) je tedy potřeba před použitím v kódu převést na lineární hodnoty.

## Shrnutí

```mermaid
flowchart LR
    A["PNG / texely na CPU"] -->|"cmd_copy_to_texture<br/>(úroveň 0)"| B["textura v paměti .GPU"]
    B -->|"cmd_generate_mipmaps"| B
    B -->|"descriptor"| C["tabulka textur"]
    C -->|"texture_index"| D["fragment shader<br/>texture_sample(t, s, uv)"]
    E["tabulka samplerů"] -->|"sampler_index"| D
```

- Textura je obrázek v paměti GPU, ze kterého čtou texturovací jednotky. Umí filtrovat, vybírat mip úrovně, adresovat
  a převádět formáty. Texely mají v paměti uspořádané po dlaždicích, proto se do textury kopíruje
  `gpu.cmd_copy_to_texture`.
- UV souřadnice určují bod v textuře: `u` doprava, `v` dolů, od 0 do 1. Vrcholy je nesou a GPU je interpoluje.
  Transformovat je můžeme maticí stejně jako polohy.
- Shader vybírá texturu a sampler indexem do tabulky descriptorů (descriptor heap), kterou nastaví
  `gpu.cmd_set_desc_heap`. V NOSL mají indexy typy `texture_id` a `sampler_id`, čte se funkcí `texture_sample`.
- Sampler určuje filtry (`.Nearest`, `.Linear`) pro zvětšení, zmenšení a mezi mip úrovněmi a režim adresování.
- Bez mipmap zmenšená textura aliasuje. Mip úrovně jsou předem zprůměrované zmenšené kopie, GPU je spočítá příkazem
  `gpu.cmd_generate_mipmaps` a při čtení vybere úroveň podle počtu texelů na pixel.
- Obrázky ukládají barvy v sRGB, počítat se musí lineárně. Barevné textury proto vytváříme ve formátu `_SRGB`
  a swapchain ve formátu `.SDR_Linear`, převody pak dělá hardware.

## Pojmy z této kapitoly

| Pojem | Význam |
|---|---|
| textura | obrázek (případně data) v paměti GPU, ze kterého shader čte přes texturovací jednotku |
| texel | jeden bod textury |
| UV souřadnice | bod v textuře; `u` zleva doprava, `v` shora dolů, od 0 do 1 |
| texturovací jednotka | hardware GPU, který čte z textur, filtruje a převádí formáty |
| descriptor | malý záznam, který texturovací jednotce popisuje texturu nebo sampler |
| descriptor heap | tabulka descriptorů textur a samplerů; shader v ní vybírá indexem |
| bindless | přístup, kdy shader vybírá textury indexem do jedné velké tabulky |
| sampler | nastavení čtení z textury: filtry a režimy adresování |
| filtrování | výpočet hodnoty textury v bodě mezi texely |
| nearest | filtr, který vezme texel, ve kterém bod leží |
| bilineární filtrování | vážený průměr čtyř nejbližších texelů |
| trilineární filtrování | bilineární filtrování ve dvou mip úrovních a smíchání výsledků |
| zvětšení / zmenšení | texel je na obrazovce větší / menší než pixel (`mag_filter` / `min_filter`) |
| aliasing | falešné vzory a blikání, když se obraz vzorkuje příliš řídce |
| mip úroveň, mipmapy | zmenšené kopie textury, každá s poloviční šířkou a výškou |
| režim adresování | co se čte pro UV mimo rozsah 0 až 1 (`.Repeat`, `.Mirrored_Repeat`, `.Clamp_To_Edge`) |
| sRGB | způsob ukládání barev, který dává víc hodnot tmavým odstínům; v něm jsou obrázky a čeká ho monitor |
| lineární hodnota | hodnota úměrná množství světla; s ní se v shaderech počítá |
| formát `_SRGB` / `_Unorm` | texely v sRGB, které se při čtení převedou na lineární hodnoty / bez převodu |

## Co si vyzkoušet

1. Ve vrcholech čtverce prohoďte `v = 0` a `v = 1`. Co se stane s krajinkou a proč? A co když prohodíte `u`?
2. Zobrazte UV jako barvu: ve fragment shaderu vraťte `vec4(fract(input.uv), 0.0, 1.0)`. Funkce `fract` vrátí
   desetinnou část čísla. Kde je na krajince černá, červená, zelená a žlutá? Proč je na pravém čtverci vidět tolik
   barevných čtverců a co znamená jejich počet?
3. Dejte krajince místo jednotkové matice UV matici `scale({3, 3})` (zkuste také posun nebo otočení). Pak jí
   postupně nastavte samplery s režimy `.Repeat`, `.Clamp_To_Edge` a `.Mirrored_Repeat` (pro poslední si přidejte do
   `Sampler_Id` další sampler).
4. Vraťte krajince sampler `.Linear_Repeat` a najděte na jejím horním okraji čáru, o které mluví část 5.9. (Pomůže
   zvětšit okno a pozastavit animaci.)
5. Zvětšete okno na celou obrazovku v režimu 4. Proč se barvy šachovnice změnily, i když je animace pozastavená?
6. Přidejte sampler s `mip_lod_bias = 2` a použijte ho pro šachovnici. Hodnota se přičte k λ. Co se stane? A co
   při `mip_lod_bias = -2`? Kdy by mohlo dávat smysl jedno nebo druhé?
7. Vyzkoušejte častou kombinaci pro pixel art: `mag_filter = .Nearest`, ale `min_filter` a `mip_filter` `.Linear`.
   Jak vypadá krajinka a jak zmenšená šachovnice?
8. Vytvořte swapchain s formátem `.SDR` (smažte kontrolu formátu swapchainu ve smyčce) a v režimu 1 použijte textury
   `Landscape_Unorm` a `Checker_Unorm`. Tak se pracovalo v kapitolách 1–4. Krajinka vypadá správně, protože se sRGB
   jen přenese beze změny. Jak ale vypadá zmenšená šachovnice ve srovnání s režimem 1 se swapchainem `.SDR_Linear`
   a proč? (Nápověda: zkuste odhadnout, jakou šedou vidíte, když na šachovnici v klidu přimhouříte oči.)
9. Načtěte vlastní obrázek PNG jiné velikosti. Spočítejte počet mip úrovní z rozměrů (`log₂` delší strany zaokrouhlený
   dolů plus 1, v Odinu pomůže `core:math/bits` nebo cyklus, který dělí dvěma) a upravte nahrávání tak, aby
   nepředpokládalo rozměry 128 × 128. Pozor, i obdélníkový obrázek musí na obrazovce zůstat obdélníkový.
10. Ve fragment shaderu vynásobte barvu z textury jinou barvou, například `vec4(1.0, 0.5, 0.5, 1.0)`. Krajinka
    zčervená, jako při západu slunce. Takto se textury v hrách často „tónují" barvou z dat objektu. Přidejte barvu do
    `Object_Data` a nastavte každému čtverci jinou.

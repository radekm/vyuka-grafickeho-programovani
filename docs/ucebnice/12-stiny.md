# Kapitola 12: Stíny

V kapitole 8 jsme si přiznali, že lampy svítí skrz krychli. Teď to napravíme. Naučíme se:

- zjistit, jestli na dané místo světlo opravdu dopadne, pomocí **stínové mapy**,
- kreslit scénu z pohledu slunce **ortografickou projekcí**,
- odstranit falešné stíny, které povrch vrhá sám na sebe,
- změkčit okraje stínů filtrováním,
- vrhat stíny i od lampy, která svítí na všechny strany.

Program najdete v `examples/12_shadows/`. Přeložte a spusťte ho:

```sh
./build.sh
build/12_shadows
```

![Okno programu](obrazky/12-okno.png)

Kamera, mezerník a Escape fungují stejně jako v předchozích kapitolách. Ostatní klávesy:

| Klávesa | Co dělá |
|---|---|
| 1 | správné vykreslení |
| 2 | bez posunu podél normály, chybně (část 12.4) |
| 3 | příliš velký posun, chybně (část 12.4) |
| 4 | stínová mapa slunce (část 12.2) |
| F | zapne a vypne filtrování (část 12.5) |
| L | svítí slunce i lampy, jen slunce, jen lampy |

Scéna je stejná jako v kapitole 11. Kreslí se do textury `.RGBA16_Float` se čtyřmi vzorky na pixel a na barvy obrazovky
ji převede tone mapping ACES. Záři a nastavení expozice jsme vynechali, aby byl program kratší.

Stíny neslouží jen pro krásu. Oko z nich pozná, kde objekty stojí. Vlevo se zdá, že krychle může být kdekoli, vpravo je
jasné, že se vznáší nad podlahou:

![Bez stínů a se stíny](obrazky/12-bez-stinu.png)

## 12.1 Co vidí světlo

Bod je ve stínu, když mezi ním a světlem něco stojí. Fragment shader ale zná jen svůj bod, o ostatních objektech neví
nic. Kdyby měl projít všechny trojúhelníky scény a hledat překážku, trvalo by to věčnost.

Pomůže jiný pohled na věc. Představte si, že místo světla dáme kameru. Co kamera **vidí**, na to světlo dopadne. Co je
za něčím schované, je ve stínu. A zjišťovat, co je vidět a co je schované, už umíme od kapitoly 6: řeší to hloubkový
buffer.

Celý postup má dva kroky:

1. Nakreslíme scénu z pohledu světla a necháme si jen hloubku. Této textuře se říká **stínová mapa** (*shadow map*)
   a pro každý směr v ní je, jak daleko je **nejbližší** povrch.
2. Kreslíme scénu z pohledu kamery. Pro každý bod zjistíme, kam do stínové mapy patří a jak daleko je od světla. Když je
   v mapě něco bližšího, bod je ve stínu.

![Porovnání se stínovou mapou](obrazky/12-princip.svg)

Bod A je nejbližší věc, kterou světlo v daném směru vidí, a obě vzdálenosti se shodují. U bodu B mapa uložila horní
stěnu krychle, takže B leží ve stínu.

Metoda se jmenuje **shadow mapping**. Je stará (Lance Williams ji popsal roku 1978) a používá ji většina her dodnes. Má
také svoje nedostatky a skoro celý zbytek kapitoly je o nich.

## 12.2 Pohled slunce

Pro druhou kameru potřebujeme to samé co pro první: matici view a projekci.

**View.** Slunce je příliš daleko, než abychom kameru umístili přímo do něj. Protože jsou jeho paprsky rovnoběžné, stačí
jít od středu scény kousek jeho směrem. Kamera pak musí mířit zpátky. Použijeme strukturu `common.Camera`, jen její úhly
spočítáme ze směru:

```odin
sun_camera := common.Camera {
    pos = to_sun * Sun_Distance,
    yaw = math.atan2(to_sun.x, to_sun.z),
    pitch = -math.asin(to_sun.y),
}
```

**Projekce.** Perspektiva by paprsky rozbíhala z jednoho bodu. Rovnoběžným paprskům odpovídá **ortografická projekce**,
o které byla řeč v části 6.5: vzdálené věci jsou stejně velké jako blízké. Vidět je z ní kvádr. Náš má základnu
16 × 16 metrů a délku 24 metrů:

![Pohled slunce a pohledy lampy](obrazky/12-pohledy.svg)

Matice je jednodušší než perspektivní. Souřadnice x a y jen zmenšíme do rozsahu −1 až 1 (a y převrátíme jako vždy)
a poslední řádek je `0 0 0 1`, takže w zůstane 1 a nic se nedělí:

```odin
sun_projection := matrix[4, 4]f32{
    1 / Sun_Half_Size, 0, 0, 0,
    0, -1 / Sun_Half_Size, 0, 0,
    0, 0, 1 / (2 * Sun_Distance), 1,
    0, 0, 0, 1,
}
```

Třetí řádek počítá hloubku. Bod ve vzdálenosti d má v prostoru kamery z = −d, a tak vyjde `1 − d / 24`. Hloubka je 1
u kamery a 0 na konci kvádru, tedy obrácená, na jakou jsme zvyklí. Na rozdíl od perspektivy ale klesá rovnoměrně.

Klávesa 4 stínovou mapu ukáže. Slunce svítí zleva zepředu, takže scénu uvidíte z této strany:

![Stínová mapa slunce a scéna, ve které svítí jen slunce](obrazky/12-mapa.png)

Čím světlejší, tím blíž slunci. Nejsou v ní žádné stíny. Kdybyste seděli na slunci, neviděli byste jediný.

> Co leží mimo kvádr, o tom mapa nic neví. U naší malé scény stačí, aby se do něj vešly všechny objekty, a podlaha za
> jeho okrajem je prostě osvětlená. Ve velkém světě by jedna mapa potřebovala obří rozlišení. Hry proto používají
> několik map: jednu pro blízké okolí kamery, další pro čím dál větší a hrubší okolí. Říká se tomu *cascaded shadow
> maps*.

## 12.3 Kreslení stínové mapy a čtení z ní

### Průchod jen s hloubkou

Stínová mapa je textura `.D32_Float` jako náš hloubkový buffer, jen z ní budeme i číst, a proto má navíc `.Sampled`:

```odin
usage = {.Depth_Stencil_Attachment, .Sampled},
```

Její velikost nezávisí na okně, pro slunce jsme zvolili 2048 × 2048. Render pass nemá žádný barevný attachment. Hloubku
tentokrát **potřebujeme uložit**, takže nenastavujeme `.Dont_Care`:

```odin
gpu.cmd_begin_render_pass(cmd_buf, {depth_attachment = gpu.Render_Attachment{texture = shadow_maps[i]}})
gpu.cmd_set_shaders(cmd_buf, shadow_vert_shader, shadow_frag_shader)
gpu.cmd_set_depth_state(cmd_buf, {mode = {.Read, .Write}, compare = .Greater})
```

Rozměry obrazu si no_gfx vezme z textury. Vertex shader v `shadow.nosl` jen vynásobí polohu maticí a fragment shader je
prázdný, protože hloubku zapíše GPU samo:

```
frag :: #fragment ()
{
}
```

Právě tím je průchod levný. Žádné textury ani světla, jen vrcholy a hloubka.

> Vulkan dovoluje fragment shader úplně vynechat, `gpu.cmd_set_shaders` ho ale vyžaduje. Před průchody také jednou
> voláme `gpu.cmd_set_blend_state`. Nemá na nic vliv, no_gfx však toto nastavení v průchodu bez barvy vynechá a
> validační vrstvy si na to stěžovaly.

### Bariéry

Mapy zapisuje test hloubky a čte je fragment shader. Zápis hloubky nemá v no_gfx vlastní fázi (kapitola 6), a tak je na
levé straně `.All`:

```odin
gpu.cmd_barrier(cmd_buf, .All, .Fragment_Shader)
```

Hazard `.Depth_Stencil` tu **nepatří**. Zpřístupnil by data jen dalšímu testu hloubky, ne čtení v shaderu. Bez hazardu
platí bariéra pro všechny druhy zápisu i čtení. Na začátku snímku ze stejného důvodu stačí jediná bariéra
`.All` → `.All` pro všechny textury, do kterých kreslíme.

### Porovnání v shaderu

Každý pohled světla popisuje struktura `Shadow_View` s maticí, indexem textury a velikostí texelu. Jejich pole dostane
fragment shader přes ukazatel. Bod převede do mapy stejnými kroky, jaké dělá GPU s vrcholem, jen je tentokrát musíme
napsat sami:

```
clip_pos := view.world_to_clip * vec4(world_pos + offset * normal, 1.0);
ndc := clip_pos.xyz / clip_pos.w;
// Mimo mapu o stínech nic nevíme.
if max(abs(ndc.x), abs(ndc.y)) > 1.0 { return 1.0; }

uv := ndc.xy * 0.5 + 0.5;
```

(K posunu `offset` se hned dostaneme.) NDC sahá od −1 do 1, UV od 0 do 1 a osa y míří v obou dolů, takže stačí násobit
a přičíst. Zbývá přečíst z mapy hloubku na místě `uv` a porovnat ji s `ndc.z`. Na to má GPU zvláštní druh sampleru:

```odin
.Shadow = gpu.sampler_descriptor(
    {address_mode_u = .Clamp_To_Edge, address_mode_v = .Clamp_To_Edge, compare_op = .Greater_Equal},
),
```

Sampler s `compare_op` nevrací obsah textury, ale **výsledek porovnání**: 1, když platí, 0, když ne. V NOSL ho čte
funkce `texture_sample_compare` a hloubku našeho bodu dostane jako třetí složku souřadnic:

```
texture_sample_compare(view.texture_index, view.sampler_index, vec3(sample_uv, ndc.z))
```

Hloubka je obrácená, proto `.Greater_Equal`: bod svítí, když je stejně blízko jako uložený povrch, nebo blíž.

Výsledkem celé funkce `light_visibility` je číslo od 0 do 1. Vynásobíme jím příspěvek slunce, nic jiného se v osvětlení
nemění:

```
sun_visibility := light_visibility(frame, 0, input.world_pos, surface.normal);
result += sun_visibility * reflect_light(surface, frame.to_sun, frame.sun_color);
```

Okolní světlo stínem neprochází, takže stín není úplně černý. A kde je slunce zakryté, tam dál svítí lampy. Stín tedy
není tmavá barva nakreslená na podlaze, ale **chybějící světlo** jednoho zdroje.

## 12.4 Povrch, který stíní sám sebe

Stiskněte 2 a vypněte klávesou F filtrování. Všechno osvětlené pokryjí proužky (vlevo):

![Bez posunu, správný posun a příliš velký posun](obrazky/12-posun.png)

Říká se tomu *shadow acne*, stínové akné. Bod na podlaze porovnáváme s hloubkou, která patří téže podlaze, a měla by
vyjít rovnost. Jenže mapa je složená z texelů a každý si pamatuje **jedinou** hloubku, tu ve svém středu. Na šikmém
povrchu je proto část texelu blíž a část dál:

![Proč povrch stíní sám sebe](obrazky/12-akne.svg)

Všude, kde je skutečný povrch dál než uložená hodnota, vyjde stín.

### Posun podél normály

Bod před porovnáním o kousek zvedneme nad povrch, ve směru normály. Pak leží nad všemi schody. O kolik? Schody jsou tím
vyšší, čím větší je texel, takže posun zadáváme v texelech:

```
offset := frame.shadow_offset * view.texel_world_size * w;
```

Texel sluneční mapy pokryje 16 m / 2048 ≈ 8 milimetrů. Používáme 2,5 texelu, tedy asi 2 centimetry. Jeden texel by
nestačil, protože filtr z další části čte i sousedy. Složka w je u slunce 1, k čemu slouží u lamp, uvidíme za chvíli.

### Moc také škodí

Klávesa 3 nastaví posun na 40 texelů, asi 30 centimetrů (na obrázku vpravo). Proužky nejsou, ale stíny se zmenšily a
posunuly: krychli chybí okraj stínu a pod konvicí prosvítá světlo. Bod jsme zvedli tak vysoko, že se na světlo dostal
přes okraj překážky. Když se kvůli tomu stín oddělí od nohou postavy a ta vypadá, že letí, říká se tomu *peter panning*.

Posun má být co nejmenší, ale ne menší než chyba, kterou opravuje. Dokonalá hodnota neexistuje. Podívejte se zblízka na
podstavu konvice, když svítí jen slunce: i se správným posunem na ní najdete pár světlých teček. Posun tam bod
vynese ze stínu konvice. Větší mapa má menší texely, stačí jí menší posun a tečky zmizí.

> Druhá běžná možnost je posunout hloubku už při kreslení stínové mapy. Říká se tomu *depth bias* a GPU to umí samo,
> položka `bias_slope` v `gpu.Depth_State` přidává tím víc, čím je povrch šikmější. Vyzkoušíte si to ve cvičení 3. Často
> se používá obojí najednou.

## 12.5 Měkčí okraj

Vypněte filtrování a přibližte se k okraji stínu. Uvidíte schody (vlevo), jeden na každý texel mapy:

![Okraj stínu bez filtrování a s ním](obrazky/12-filtr-detail.png)

Vypadá to jako zvětšená textura z kapitoly 5. Tam pomohl lineární filtr, který sousední texely zprůměroval. Tady ale
průměrovat **hloubky** nedává smysl. Průměr hloubky krychle a podlahy za ní je místo ve vzduchu, kde nic není,
a porovnání s ním vrátí zase jen 0, nebo 1. Pořadí musí být opačné, nejdřív porovnat a teprve výsledky zprůměrovat:

![Nejdřív porovnat, pak průměrovat](obrazky/12-filtr.svg)

Této metodě se říká **PCF** (*percentage-closer filtering*). Shader přečte čtverec 3 × 3 texelů:

```
for y := -radius; y <= radius; y += 1
{
    for x := -radius; x <= radius; x += 1
    {
        sample_uv := uv + vec2(float(x), float(y)) * view.texel_uv_size;
        sum += texture_sample_compare(view.texture_index, view.sampler_index, vec3(sample_uv, ndc.z));
    }
}
side := float(2 * radius + 1);
return sum / (side * side);
```

Kousek práce přitom udělá sampler. Má lineární filtr, a tak při každém čtení sám porovná čtyři sousední texely a vrátí
vážený průměr **výsledků**. Díky tomu okraj nemá jen deset odstínů, ale plynulý přechod. Vidět je to i vlevo na obrázku,
kde filtr 3 × 3 vypnutý je, a přesto schody nejsou úplně ostré.

> Jak přesně sampler výsledky u formátu `.D32_Float` zprůměruje, nechává Vulkan na ovladači. Okraje se tak mohou na
> různých GPU nepatrně lišit.

Ve skutečnosti je okraj stínu tím měkčí, čím dál je překážka od místa, kam stín dopadá. Slunce totiž není bod, ale
kotouč. Náš filtr má všude stejnou šířku, takže je to jen přibližná náhrada.

## 12.6 Stíny lamp

Lampa má oproti slunci dvě zvláštnosti. Její paprsky se rozbíhají z jednoho bodu, takže potřebuje **perspektivu**.
A svítí na všechny strany, zatímco kamera vidí jen před sebe. Řešení je přímočaré: kamer dáme šest, na každou stranu
jednu. Když má každá čtvercový obraz a zorný úhel 90°, dohromady pokryjí celé okolí beze zbytku (obrázek v části 12.2).

![Scéna osvětlená jen lampami](obrazky/12-lampy.png)

Každá kamera je jeden `Shadow_View` se svou mapou 512 × 512. Kód stínové mapy se nezmění, jen dostane jinou matici:

```odin
shadow_views[view_id] = {
    world_to_clip = lamp_projection * common.camera_view(face_camera),
    texel_world_size = 2 * Lamp_Tan_Half_Fov / Lamp_Map_Size,
    ...
}
```

Fragment shader musí navíc vybrat, do které ze šesti map se podívat. Rozhodne směr od lampy k bodu. Složka, která má
největší absolutní hodnotu, určí osu a její znaménko stranu. To dělá funkce `lamp_face`:

```
view_id := light.first_shadow_view + lamp_face(-to_light);
visibility := light_visibility(frame, view_id, input.world_pos, surface.normal);
```

Tři podrobnosti:

- **Velikost texelu.** Pohled se do dálky rozšiřuje a texely s ním. Ve vzdálenosti 1 metr pokryje texel 4 milimetry, ve
  vzdálenosti 3 metry 12. Přesně tuto vzdálenost má perspektiva ve složce w, a tak jí posun v části 12.4 násobíme.
- **Hrany mezi pohledy.** Filtr u okraje mapy potřebuje sousední texely, ale ty jsou už v jiné mapě. Zorný úhel je proto
  o něco větší než 90° a pohledy se o několik texelů překrývají.
- **Koule v místě lampy.** Lampa je uvnitř ní a nesmí si světlo zastínit. Koule má poloměr 6 centimetrů a blízká rovina
  je ve vzdálenosti 10, takže se do vlastních map nedostane. (Zahodilo by ji i vynechávání odvrácených stěn, protože ji
  vidíme zevnitř.) Do map ostatních světel se dostane, a tak na podlaze najdete i malé tmavé skvrny. To jsou stíny
  kuliček.

> Na šest pohledů z jednoho bodu má GPU zvláštní druh textury, **krychlovou texturu** (*cube map*). Šest čtverců je v ní
> pohromadě, čte se rovnou směrem a stranu si vybere hardware, který umí i filtrovat přes hrany. Naše řešení je
> o pár řádků delší, ale stačí mu všechno, co už známe, a slunce i lampy obslouží jedna funkce.

### Kolik to stojí

Za každý snímek kreslíme scénu dvacetkrát: jednou pro slunce, 3 × 6krát pro lampy a jednou pro kameru. Map je devatenáct
a zaberou 17 MB pro slunce a 19 MB pro lampy. Každý pixel navíc udělá pro každé světlo devět čtení. U dvanácti objektů
to nevadí, ale je jasné, proč ve hrách většina lamp stíny nevrhá. Běžné úspory:

- Do mapy kreslit jen objekty, které její pohled vidí. Ostatní teď GPU ořízne až po vertex shaderu.
- Mapu světla, kolem kterého se nic nehýbe, nakreslit jednou a nechat si ji.
- Vzdáleným a slabým lampám dát menší mapy nebo stíny vypnout.

Úplně jiný přístup je vyslat od bodu ke světlu paprsek a zeptat se, jestli něco zasáhl. Odpadnou texely, posuny i mapy,
potřebuje to ale raytracing z nepovinné kapitoly 17.

## Shrnutí

- Stínová mapa je hloubka scény nakreslené z pohledu světla. Bod je ve stínu, když v ní je něco bližšího než on.
- Slunce má ortografickou projekci, lampa šest perspektivních pohledů.
- Průchod pro stínovou mapu má jen hloubkový attachment. Před čtením patří bariéra `.All` → `.Fragment_Shader`, bez
  hazardu `.Depth_Stencil`.
- Sampler s `compare_op` vrací výsledek porovnání, v NOSL ho čte `texture_sample_compare`.
- Texely mapy mají jedinou hloubku, a tak by si šikmé povrchy stínily samy. Pomůže malý posun podél normály. Příliš
  velký posun stíny utrhne od objektů.
- Okraj stínu změkčíme průměrováním výsledků porovnání (PCF), nikdy ne průměrováním hloubek.
- Stín jen ubere světlo jednoho zdroje, ostatní svítí dál.

## Pojmy z této kapitoly

| Pojem | Význam |
|---|---|
| stínová mapa (*shadow map*) | hloubka scény z pohledu světla |
| shadow mapping | metoda stínů založená na stínové mapě |
| ortografická projekce | projekce bez perspektivy, velikost nezávisí na vzdálenosti |
| *shadow acne* | falešné proužky na povrchu, který stíní sám sebe |
| posun podél normály (*normal offset*) | zvednutí bodu nad povrch před porovnáním |
| *depth bias* | posun hloubky při kreslení stínové mapy |
| *peter panning* | stín oddělený od objektu kvůli příliš velkému posunu |
| porovnávací sampler | sampler, který místo obsahu textury vrací výsledek porovnání |
| PCF | průměrování výsledků porovnání v okolí bodu |
| krychlová textura (*cube map*) | textura ze šesti čtverců, která se čte směrem |

## Co si vyzkoušet

1. Zmenšete `Sun_Half_Size` na 2. Stíny jsou jemnější, ale něco jim chybí. Proč? Pak zkuste 50 (a `Sun_Distance`
   zvětšete na 80) a podívejte se na stín konvice zblízka.
2. Zvětšete filtr na 9 × 9, stačí `shadow_filter_radius = 4`. Na podlaze se objeví slabý vzorek. Odkud se vzal a kterou
   konstantu je potřeba upravit?
3. V režimu 2 nahraďte posun podél normály hardwarovým: do `Depth_State` stínových průchodů přidejte `bias_slope = -3`.
   Proč musí být číslo záporné?
4. V režimu 2 kreslete do stínových map jen **odvrácené** stěny:
   `gpu.cmd_set_raster_state(cmd_buf, {cull_mode = .Cull_CCW})`. Proužky zmizí. Proč? Jaké objekty by takhle stín nevrhaly?
5. Nechte slunce obíhat: počítejte `to_sun` z `anim_time`. Sledujte okraje stínů, když je slunce nízko. Co se stane,
   když zapadne pod obzor, a co by měl program udělat?
6. Obarvěte povrch podle toho, kterou ze šesti map první lampy používá. Kde na podlaze leží hranice a jak se mění
   s výškou lampy?
7. Zkuste místo `texture_sample_compare` přečíst hloubku obyčejným `texture_sample` se samplerem `.Nearest` a porovnat
   ji v shaderu sami. Vypněte filtrování. V čem se okraje liší?
8. Udělejte z oranžové lampy reflektor (cvičení 4 v kapitole 8). Kolik stínových map bude potřebovat a jaký zorný úhel
   jim dáte?
9. Lampa má dosah: ve vzdálenosti 10 metrů z jejího světla zbude jen setina. Vynechte při kreslení map lamp objekty,
   které jsou od lampy dál. O kolik kreslení ušetříte v naší scéně a o kolik by to bylo na louce z kapitoly 9?

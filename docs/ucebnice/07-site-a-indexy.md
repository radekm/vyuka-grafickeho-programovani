# Kapitola 7: Sítě a indexy

V kapitole 6 měla krychle 36 vrcholů, i když má jen 8 rohů. U krychle na tom nezáleží, ale u modelu s milionem
trojúhelníků ano. V této kapitole se naučíme:

- sdílet vrcholy mezi trojúhelníky pomocí **index bufferu**,
- poznat, které vrcholy sdílet nejde,
- vytvořit výpočtem kouli,
- načíst hotový model ze souboru **OBJ**.

Program najdete v `examples/07_meshes/`. Přeložte a spusťte ho:

```sh
./build.sh
build/07_meshes
```

Uvidíte otáčející se krychli, konvici na podstavci a nad nimi čtyři koule, každou z jiného počtu trojúhelníků.

![Okno programu](obrazky/07-okno.png)

Kamera se ovládá stejně jako v kapitole 6: W, A, S, D, Q, E, šipky, nebo myš po kliknutí do okna. Mezerník pozastaví
animaci a Escape uvolní myš, případně ukončí program. Klávesy 1 až 4 přepínají režimy:

| Klávesa | Režim |
|---|---|
| 1 | správné vykreslení |
| 2 | každý trojúhelník má jinou barvu (část 7.3) |
| 3 | krychle jen s osmi vrcholy, chybně (část 7.2) |
| 4 | normály převedené na barvy (část 7.2) |

## 7.1 Index buffer

Tvaru složenému z trojúhelníků se říká **síť** (*mesh*). Stěna krychle má dva trojúhelníky a ty mají dva společné
rohy. Zatím jsme je do paměti zapisovali dvakrát. Místo toho uložíme každý vrchol jednou a vedle vrcholů přidáme druhé
pole, které říká, **v jakém pořadí** se z nich trojúhelníky skládají:

![Stěna bez indexů a s indexy](obrazky/07-indexy.svg)

Druhému poli se říká **index buffer**. Je to obyčejné pole celých čísel. Každá tři čísla tvoří jeden trojúhelník
a každé číslo je pořadí vrcholu v poli vrcholů.

V programu má síť dvě podoby, jednu pro paměť CPU a druhou pro paměť GPU:

```odin
Mesh_Data :: struct {
    verts: [dynamic]Vertex,
    indices: [dynamic]u32,
}

Mesh :: struct {
    verts: gpu.slice_t(Vertex),
    indices: gpu.slice_t(u32),
}
```

Sítě nejdřív poskládáme v dynamických polích a pak je přes staging zkopírujeme na GPU, přesně jako tvar v kapitole 3.
Podlaha má čtyři vrcholy a šest indexů:

```odin
append(&mesh.verts, Vertex{{-h, 0, h}, {0, 1, 0}, {0, h}})
append(&mesh.verts, Vertex{{h, 0, h}, {0, 1, 0}, {h, h}})
append(&mesh.verts, Vertex{{h, 0, -h}, {0, 1, 0}, {h, 0}})
append(&mesh.verts, Vertex{{-h, 0, -h}, {0, 1, 0}, {0, 0}})
append(&mesh.indices, 0, 1, 2, 0, 2, 3)
```

Orientaci trojúhelníku určuje pořadí **indexů**, na pořadí vrcholů v paměti nezáleží.

### Kreslení

Místo `gpu.cmd_draw` zavoláme `gpu.cmd_draw_indexed` a předáme mu indexy:

```odin
gpu.cmd_draw_indexed(cmd_buf, obj, obj, mesh.indices)
```

Počet vrcholů se nezadává, plyne z délky pole indexů. Ve vertex shaderu se nemění vůbec nic:

```
vertex := obj.verts[vert_id];
```

(V souboru je místo `vert_id` proměnná `vertex_index`. Má stejnou hodnotu, jen v režimu 2 ji shader počítá jinak,
jak uvidíme v části 7.3.)

Změnil se jen význam `@vert_id`. Dosud to bylo pořadí 0, 1, 2, 3, … Při kreslení s indexy je to **hodnota z index
bufferu**, tedy rovnou číslo vrcholu.

> V klasických API se před kreslením musí nastavit *vertex buffer* a popsat rozložení vrcholu v paměti. My dáváme
> shaderu ukazatel a vrchol si přečte sám. Index buffer ale i v no_gfx čte přímo hardware. Má pro to dobrý důvod,
> vysvětlíme ho vzápětí.

### Kolik ušetříme

Program při startu vypíše velikosti všech sítí. Vrchol má 32 bajtů (poloha, normála a UV), index 4 bajty:

| Síť | Trojúhelníky | Vrcholy | Bez indexů | S indexy |
|---|---|---|---|---|
| krychle | 12 | 24 | 1 152 B | 912 B |
| koule 8 × 4 | 48 | 45 | 4 608 B | 2 016 B |
| koule 64 × 32 | 3 968 | 2 145 | 380 928 B | 116 256 B |
| konvice | 3 152 | 1 960 | 302 592 B | 100 544 B |

U krychle je úspora malá, u větších sítí trojnásobná. Uvnitř hladké sítě se totiž v každém vrcholu potká zhruba šest
trojúhelníků. Vrchol se tak uloží jednou místo šestkrát a za každý z šesti výskytů zaplatíme jen 4 bajty za index.

### Méně práce pro vertex shader

Druhá výhoda je důležitější než paměť. GPU si pamatuje výsledky vertex shaderu pro několik desítek naposledy
zpracovaných vrcholů. Když v index bufferu brzy narazí na stejné číslo, shader znovu nespustí a použije hotový
výsledek. Smí to udělat proto, že stejný index znamená stejný vrchol.

Bez indexů GPU nemá jak poznat, že vrcholy 0 a 3 jsou totožné, a shader běží pro každý roh každého trojúhelníku. Proto
indexy čte hardware sám: musí znát číslo vrcholu dřív, než se rozhodne, jestli shader vůbec spustí.

Paměť je krátká, a tak záleží na pořadí trojúhelníků. Sousední trojúhelníky mají být v index bufferu blízko sebe. Naše
mřížky to splňují přirozeně. Velké modely se před použitím přerovnávají, umí to například knihovna meshoptimizer.

### 16 nebo 32 bitů

Indexy mohou být typu `u32` nebo `u16`, `gpu.cmd_draw_indexed` pozná typ podle slicu. Šestnáctibitové zaberou polovinu,
ale dosáhnou jen na prvních 65 536 vrcholů. My používáme všude `u32`. Je to jednodušší a v režimu 2 čte index buffer
i shader, který šestnáctibitový typ nemá.

### Bariéra pro indexy

V kapitole 3 jsme po nahrání tvaru čekali bariérou `.Transfer` → `.Vertex_Shader`, protože vrcholy čte vertex shader.
Index buffer čte GPU ještě **před** vertex shaderem. Bariéra se `.Vertex_Shader` zdrží až shadery, čtení indexů
proběhne dřív a mohlo by sáhnout na data, která ještě nejsou zkopírovaná. Samostatnou fázi pro indexy no_gfx nemá, a tak
použijeme `.All`:

```odin
gpu.cmd_barrier(upload_cmd_buf, .Transfer, .All)
```

Tady nám validační vrstvy výjimečně pomůžou. Přístupy přes ukazatele nevidí, ale o index bufferu vědí. Při špatné
bariéře v jednom command bufferu ohlásí `SYNC-HAZARD-READ-AFTER-WRITE` u příkazu `vkCmdDrawIndexed`.

## 7.2 Co je stejný vrchol

### Krychle má 24 vrcholů

Krychle má osm rohů. Proč tedy ukládáme 24 vrcholů, a ne osm? Vrchol není jen bod v prostoru, jsou to **všechna jeho
data**. Podívejme se, co v této kapitole obsahuje:

```odin
Vertex :: struct {
    pos: [3]f32,
    normal: [3]f32,
    uv: [2]f32,
}
```

Místo položky `brightness` z kapitoly 6 je tu **normála**: vektor délky 1, který míří kolmo ven z povrchu. V krychli je
to směr `out`, kterým jsme stěny popisovali už minule. Roh krychle patří třem stěnám a každá míří jinam. Na stejném
místě tak potřebujeme tři vrcholy s různými normálami a obvykle i s různými UV:

![Roh krychle](obrazky/07-roh.svg)

Sdílet se dají jen vrcholy, které mají stejné **všechno**. V krychli to platí uvnitř stěny, proto 6 × 4 = 24.

Klávesa 3 ukáže, co se stane, když rohy přesto sloučíme do osmi vrcholů:

![Krychle s 24 vrcholy (vlevo) a s osmi (vpravo)](obrazky/07-krychle.png)

Každý roh má jedinou normálu, průměr tří směrů. Interpolace ji po stěně plynule mění, a tak jas přechází, jako by
krychle byla oblá. S jediným UV na roh vyjde textura správně jen na dvou protilehlých stěnách. Na zbylých čtyřech mají
všechny rohy stejné u nebo stejné v, vždy 0 nebo 1. Čte se tam proto jen tmavý okraj bedny a stěna je celá tmavá.

### Hladké a ostré hrany

Na kouli je to naopak. Normála tam míří od středu ven, a protože sousední trojúhelníky sdílejí vrcholy, sdílejí
i normály. Jas pak přechází plynule a hrany mezi trojúhelníky nejsou vidět. Klávesa 4 zobrazí normály jako barvy:

![Normály jako barvy](obrazky/07-normaly.png)

Všimněte si první koule. Má jen 48 trojúhelníků, uvnitř přesto vypadá hladce. Prozradí ji jen **obrys**, protože tam
normály nepomohou. Platí tedy:

- **společné vrcholy, společná normála** → hladký povrch,
- **zdvojené vrcholy, různé normály** → ostrá hrana.

Zobrazení normál si zapamatujte, je to užitečná pomůcka při hledání chyb. Složky normály leží mezi −1 a 1, barva mezi
0 a 1, a tak je v shaderu převedeme:

```
return vec4(normal * 0.5 + vec3(0.5, 0.5, 0.5), 1.0);
```

Plocha mířící nahoru je proto zelená, doprava načervenalá a směrem k ose z namodralá.

### Normála v shaderu

Normála se otáčí spolu s objektem, a tak ji ve vertex shaderu vynásobíme maticí modelu. Je to směr, proto má w = 0
a posun se jí netýká:

```
world_normal := obj.model * vec4(vertex.normal, 0.0);
out.normal = world_normal.xyz;
```

Ve fragment shaderu ji ještě **normalizujeme**:

```
normal := normalize(input.normal);
```

Důvody jsou dva. Měřítko v matici modelu normálu prodlouží nebo zkrátí. A interpolace mezi dvěma různými směry vede
„po tětivě", takže hodnota uprostřed vyjde kratší než 1.

> Násobení normály maticí modelu funguje, dokud je měřítko ve všech osách stejné. Naše objekty to splňují. Protáhnout
> kouli do elipsoidu by takhle nešlo, normály by mířily špatně. Opravu si ukážeme v kapitole 8.

Osvětlení zatím neumíme, a tak jas jen odhadujeme podle směru plochy:

```
brightness := 0.55 + 0.4 * normal.y + 0.15 * normal.x;
```

Co míří nahoru, je nejsvětlejší, co dolů, nejtmavší, a malý příspěvek osy x odliší boční stěny. Proti kapitole 6 je to
pokrok: když se krychle otočí, její stěny jas změní. Skutečné světlo přijde v příští kapitole.

## 7.3 Trojúhelníky pod lupou

Klávesa 2 nakreslí každý trojúhelník jinou barvou. Je na tom krásně vidět, z čeho jsou tvary složené:

![Konvice a trojúhelníky, ze kterých se skládá](obrazky/07-trojuhelniky.png)

Jak ale shader zjistí, ke kterému trojúhelníku vrchol patří? Při kreslení s indexy to nejde. Vrchol je společný více
trojúhelníkům a shader pro něj často běží jen jednou. V tomto režimu proto index buffer **nepředáme GPU, ale
shaderu**. Zavoláme obyčejné `gpu.cmd_draw` pro tolik vrcholů, kolik je indexů:

```odin
gpu.cmd_draw(cmd_buf, obj, obj, u32(gpu.slice_len(mesh.indices)))
```

a shader udělá sám to, co jinak dělá hardware:

```
vertex_index = obj.indices[vert_id];
triangle_id := vert_id / 3;
out.triangle_color = fract(vec3(0.38, 0.62, 0.83) * float(triangle_id + 1));
```

Hodnota `vert_id` je teď zase pořadí 0, 1, 2, 3, … Každá tři po sobě jdoucí čísla patří jednomu trojúhelníku, a tak
jeho číslo dostaneme celočíselným dělením třemi. Barvu z něj vyrobíme tak, že ho vynásobíme třemi různými čísly
a necháme jen desetinné části. Všechny tři rohy dostanou stejnou barvu a interpolace mezi nimi ji nezmění.

Index buffer se shaderu předává stejně jako vrcholy, ukazatelem v `Object_Data`. V NOSL má typ `[]uint`. Pro běžné
kreslení se tento způsob nehodí: přijdeme o opakované použití hotových vrcholů a shader běží třikrát pro každý
trojúhelník. Ukazuje ale, že na indexech nic tajemného není.

## 7.4 Koule

GPU umí jen trojúhelníky, takže kouli musíme něčím nahradit. Rozdělíme ji jako zeměkouli poledníky a rovnoběžkami.
Vznikne mřížka, kterou si můžeme představit rozvinutou do obdélníku:

![Rozvinutá mřížka koule](obrazky/07-koule.svg)

Bod na povrchu určují dva úhly: `theta` od severního pólu (0 až π) a `phi` kolem osy y (0 až 2π). Z nich dostaneme směr
od středu:

```
x = sin(theta) · sin(phi)
y = cos(theta)
z = sin(theta) · cos(phi)
```

Výška je kosinus úhlu od pólu. Rovnoběžka v této výšce má poloměr `sin(theta)` a po ní obcházíme úhlem `phi`, od osy
z k ose x. Tento směr má délku 1 a míří kolmo z povrchu, je to tedy rovnou **normála**. Poloha je poloviční, protože
chceme kouli o průměru 1:

```odin
append(&mesh.verts, Vertex{0.5 * normal, normal, {u, v}})
```

UV jsou prostě souřadnice v rozvinuté mřížce: `u = phi / 2π`, `v = theta / π`.

### Indexy mřížky

Vrcholy ukládáme po řadách. V řadě jich je `segments + 1`, takže vrchol o řadu níž má index o `segments + 1` větší.
Políčko pak má čtyři rohy a dva trojúhelníky:

```odin
top_left := u32(ring * row_length + segment)
top_right := top_left + 1
bottom_left := top_left + u32(row_length)
bottom_right := bottom_left + 1
```

Stejným postupem se vytváří každý tvar, který jde rozvinout do mřížky: válec, kužel, terén z výškové mapy nebo třeba
prstenec ve cvičení 6.

### Šev a póly

Proč `segments + 1`, když se mřížka stočí a poslední sloupec leží přesně na prvním? Kvůli UV. První sloupec má `u = 0`,
poslední `u = 1`. Kdyby byly společné, poslední dílek by šel z `u = 7/8` do `u = 0` a vešla by se do něj pozpátku skoro
celá textura. Znovu platí, že jiné UV znamená jiný vrchol. Místu, kde se vrcholy takto zdvojují, se říká **šev**
(*seam*).

U pólů se celá řada vrcholů sejde v jednom bodě a z políčka zbude jen jeden trojúhelník. Druhý by měl nulovou plochu.
Takové trojúhelníky (*degenerate triangles*) nevadí, GPU z nich nic nenakreslí, ale vynecháme je.

### Kolik trojúhelníků stačí

Čtyři koule mají 8, 16, 32 a 64 dílků. Zdálky poznáte první dvě, zblízka i třetí. Každé zdvojnásobení dílků přitom
znamená čtyřikrát víc trojúhelníků. Hry proto mívají model v několika podrobnostech a vybírají podle vzdálenosti. Říká
se tomu *level of detail*, zkratka **LOD**, a je to stejná myšlenka jako u mipmap.

## 7.5 Model ze souboru

Složitější tvary výpočtem nevytváříme, kreslí je lidé v programech, jako je Blender. Do našeho programu je dostaneme
přes soubor. Vybrali jsme formát **OBJ**: je textový, umí ho exportovat skoro každý 3D program a parser je krátký.
Neumí toho moc, například žádné animace. Ve skutečných projektech se dnes používá hlavně formát glTF.

### Formát OBJ

Každý řádek začíná klíčovým slovem. Nás zajímají čtyři:

```
# Jeden čtverec
v 0 0 0
v 1 0 0
v 1 1 0
v 0 1 0
vt 0 0
vt 1 0
vt 1 1
vt 0 1
vn 0 0 1
f 1/1/1 2/2/1 3/3/1 4/4/1
```

- `v` je poloha, `vt` jsou UV a `vn` normála,
- `f` (*face*) je mnohoúhelník. Každý roh je trojice `poloha/uv/normála` a čísla jsou pořadí v příslušném seznamu.

Ostatní řádky, třeba materiály nebo názvy částí, přeskočíme.

Formát má tři zvláštnosti, na které je potřeba myslet:

1. Číslování začíná **od 1**. Záporná čísla se počítají od konce, −1 je poslední dosud načtená položka.
2. Ve `vt` je `v = 0` **dole**, u nás je nahoře. Proto při čtení počítáme `1 - v`.
3. Mnohoúhelník může mít víc než tři rohy.

Vrcholy v OBJ obíhají proti směru hodinových ručiček, stejně jako u nás.

### Tři indexy místo jednoho

OBJ má pro každý roh tři indexy, protože polohy, UV a normály ukládá zvlášť. GPU ale umí jen **jeden** index na roh. Pro
každou trojici, kterou v souboru potkáme poprvé, proto vytvoříme vrchol. Když se zopakuje, použijeme ten hotový:

![Od trojic k vrcholům](obrazky/07-obj.svg)

Na hledání se přesně hodí `map` s klíčem složeným ze tří čísel:

```odin
vertex_index, found := vertex_lookup[key]
if !found {
    vertex_index = u32(len(mesh.verts))
    vertex_lookup[key] = vertex_index
    append(&mesh.verts, Vertex{positions[key[0]], normals[key[2]], uvs[key[1]]})
}
```

Naše konvice má v souboru 1 631 poloh, 1 788 UV a 1 634 normál. Vrcholů z nich vznikne 1 960, protože na švech a ostrých
hranách se jedna poloha spojuje s více UV nebo normálami.

### Mnohoúhelníky

Konvice je většinou ze čtyřúhelníků. Mnohoúhelník rozdělíme na **vějíř** (*triangle fan*) trojúhelníků, které mají
společný první roh:

![Vějíř trojúhelníků](obrazky/07-vejir.svg)

Stačí si pamatovat první a předchozí roh. Od třetího rohu dál přidáme pokaždé jeden trojúhelník:

```odin
if corner_count == 0 {
    first = vertex_index
} else if corner_count >= 2 {
    append(&mesh.indices, first, previous, vertex_index)
}
previous = vertex_index
```

Funguje to jen pro **konvexní** mnohoúhelníky, tedy bez prohlubní. Kdo si není jistý, nechá mnohoúhelníky rozdělit
3D program už při exportu.

### Parser v Odinu

Celý parser je funkce `parse_obj` v `main.odin`. Prochází text iterátory z `core:strings`, které vracejí podřetězce
původního textu a nic nealokují:

- `split_lines_iterator` po řádcích,
- `fields_iterator` po slovech oddělených mezerami,
- `split_iterator` po částech oddělených zadaným řetězcem, u nás lomítkem.

Soubor vkládáme do programu při překladu, stejně jako obrázek v kapitole 5:

```odin
mesh_data[.Teapot] = parse_obj(#load("assets/teapot.obj", string))
```

Modely jsou tedy součástí programu a chybný soubor je chyba programátora. Parser proto na každou chybu reaguje panikou
s číslem řádku. Kdyby soubory vybíral uživatel, vracel by místo toho chybu. Model bez UV nebo normál parser odmítne, při
exportu je potřeba obojí zapnout.

### Jedna textura pro celý model

Konvice je jediná síť s jedinou texturou, přesto má na těle vzor, a na víčku a uchu ne. Rozhodují o tom UV v souboru.
Tělo používá dolní polovinu textury, všechno ostatní horní, která je jednobarevná. Textuře, ve které má každá část
modelu svoje místo, se říká **atlas**. Celý model pak jde nakreslit jedním příkazem.

## 7.6 Společný kód

Matice z kapitoly 6 a létající kameru budeme potřebovat ve všech dalších kapitolách. Abychom je pořád nekopírovali,
přesunuli jsme je do balíčku `common`:

- `common/transforms.odin` obsahuje `translate`, `scale`, `rotate_x`, `rotate_y` a `perspective` beze změny,
- `common/camera.odin` strukturu `Camera` a funkce `camera_update` a `camera_view`.

```odin
common.camera_update(&camera, window, delta_time)
...
world_to_clip = common.perspective(Fov_Y, aspect, Near) * common.camera_view(camera),
```

Jediná změna je ve čtení myši. Místo událostí `.MOUSE_MOTION` se ptáme funkce `sdl.GetRelativeMouseState`, o kolik se
myš posunula od minulého volání. Celý pohyb kamery je tak na jednom místě a smyčka událostí o něm neví.

## Shrnutí

- Síť tvoří vrcholy a index buffer. Každé tři indexy jsou jeden trojúhelník a `gpu.cmd_draw_indexed` předá vertex
  shaderu jako `@vert_id` hodnotu indexu.
- Indexy šetří paměť a hlavně práci: výsledek vertex shaderu se dá použít pro více trojúhelníků.
- Index buffer čte GPU před vertex shaderem, bariéra po jeho nahrání proto musí končit fází `.All`.
- Sdílet jde jen vrchol, který má stejnou polohu, normálu i UV. Krychle jich potřebuje 24.
- Společné normály dají hladký povrch, zdvojené vrcholy s různými normálami ostrou hranu.
- Koule je stočená mřížka. Na švu se vrcholy zdvojují kvůli UV.
- OBJ má pro každý roh tři indexy. Každá nová trojice je nový vrchol.

## Pojmy z této kapitoly

| Pojem | Význam |
|---|---|
| síť (*mesh*) | tvar složený z trojúhelníků |
| index buffer | pole čísel vrcholů, každá tři tvoří trojúhelník |
| normála | vektor délky 1 kolmý na povrch, míří ven |
| šev (*seam*) | místo, kde se vrcholy zdvojují, protože se tam stýkají různá UV |
| degenerovaný trojúhelník | trojúhelník s nulovou plochou |
| vějíř (*triangle fan*) | trojúhelníky se společným prvním rohem |
| LOD | několik různě podrobných verzí modelu pro různé vzdálenosti |
| OBJ | jednoduchý textový formát 3D modelů |
| atlas | textura, ve které má každá část modelu svoje místo |

## Co si vyzkoušet

1. Prohoďte v podlaze indexy na `0, 2, 1, 0, 3, 2`. Co se stane a proč? Odkud podlahu uvidíte?
2. Smažte v parseru převrácení v (`1 - value.y`). Co se stane s konvicí? Vysvětlete to pomocí UV jejích částí.
3. Použijte v parseru jako klíč jen polohu: před hledáním nastavte `key[1]` a `key[2]` na 0, ale při vytváření vrcholu
   použijte původní indexy. Kolik vrcholů konvice má? Najděte místo, kde je chyba vidět.
4. Udělejte z koule s osmi dílky „diskokouli" s ostrými hranami. Kolik vrcholů bude potřeba? (Nápověda: normálu
   trojúhelníku s rohy a, b, c dá `linalg.normalize(linalg.cross(b - a, c - a))`. Funkce `cross` počítá **vektorový
   součin**, tedy vektor kolmý na oba zadané, viz [část B.2](priloha-b-linearni-algebra.md#b2-operace-s-vektory).)
5. Přidejte do režimu 2 hrany trojúhelníků. Rohům s `vert_id % 3` rovným 0, 1 a 2 dejte hodnoty `(1, 0, 0)`,
   `(0, 1, 0)` a `(0, 0, 1)` a předejte je do fragment shaderu. Která složka je u které hrany nulová? Proč to nejde
   při kreslení s index bufferem?
6. Vytvořte prstenec (*torus*). Je to také mřížka, jen stočená v obou směrech. Kolik má švů a má póly?
7. Vytvořte kouli s 512 dílky a 256 pásy a převeďte její indexy na `u16`. Kolik má vrcholů? Co uvidíte a proč?
8. Spočítejte normály modelu, který je v souboru nemá: sečtěte pro každou polohu výsledky `linalg.cross(b - a, c - a)`
   všech trojúhelníků, které ji používají, a součet normalizujte. Porovnejte v režimu 4 s normálami ze souboru. Kde se
   liší a proč?
9. Exportujte z Blenderu (nebo stáhněte) vlastní model OBJ s UV a normálami a postavte ho na podstavec. Bude možná
   potřeba změnit měřítko nebo ho otočit.

# Příloha B: Tahák lineární algebry pro grafiku

Kapitoly odvozují matematiku tam, kde je poprvé potřeba. Tady jsou hotové vzorce pohromadě, seřazené podle toho, co
zrovna chcete udělat. Proč fungují, najdete v kapitole uvedené v závorce.

Ukázky jsou v Odinu a potřebují `core:math`, `core:math/linalg` a matice z `common/transforms.odin`. Shaderové ukázky
jsou označené. Náhradu za funkce, které v NOSL chybí, najdete v příloze A v
[části A.13](priloha-a-nosl.md#a13-co-chybí-a-čím-to-nahradit).

- [B.1 Dohody](#b1-dohody)
- [B.2 Operace s vektory](#b2-operace-s-vektory)
- [B.3 Recepty s vektory](#b3-recepty-s-vektory)
- [B.4 Jak číst matici](#b4-jak-číst-matici)
- [B.5 Základní transformace](#b5-základní-transformace)
- [B.6 Skládání](#b6-skládání)
- [B.7 Inverze](#b7-inverze)
- [B.8 Co se čím převádí](#b8-co-se-čím-převádí)
- [B.9 Kamera](#b9-kamera)
- [B.10 Projekce](#b10-projekce)
- [B.11 Ze světa na obrazovku a zpátky](#b11-ze-světa-na-obrazovku-a-zpátky)
- [B.12 Roviny a paprsky](#b12-roviny-a-paprsky)
- [B.13 Knihovna core:math/linalg](#b13-knihovna-coremathlinalg)
- [B.14 Když to nevychází](#b14-když-to-nevychází)

## B.1 Dohody

Stejný vzorec může být v jiné knize s opačným znaménkem nebo v opačném pořadí. Téměř vždy za to může jiná dohoda. Naše
jsou tyto:

| Co | Jak to máme |
|---|---|
| vektory | sloupcové, matice stojí nalevo: `M * v` |
| uložení matic | po sloupcích, v Odinu i v NOSL |
| svět | pravotočivý, x doprava, y nahoru, z k nám, v metrech |
| úhly | v radiánech, `math.PI / 180 * stupně` |
| kladné otočení | proti směru hodinových ručiček, když osa otáčení míří k nám |
| přední strana trojúhelníku | vrcholy obíhají proti směru hodinových ručiček |
| směry N, L, V | začínají v bodě povrchu, míří od něj a mají délku 1 |
| hloubka | 1 v blízké rovině, 0 v nekonečnu |

Bod prochází těmito soustavami:

| Soustava | Osy a rozsah | Jak se do ní dostat |
|---|---|---|
| souřadnice modelu | podle autora modelu | |
| svět | x doprava, y nahoru, z k nám | `model * bod` |
| prostor kamery | kamera v počátku, dívá se proti ose z | `view * bod` |
| clip space | před dělením, u perspektivy je w vzdálenost ve směru pohledu | `projection * bod` |
| NDC | x a y od −1 do 1, **y dolů**, hloubka 0 až 1 | dělení složkou w |
| UV obrazu | od 0 do 1, počátek vlevo nahoře, y dolů | `ndc.xy * 0.5 + 0.5` |
| pixely | od 0 do rozměrů okna, y dolů | `uv * rozměry` |

Matice pojmenováváme podle toho, odkud a kam převádějí. Ve správném součinu na sebe jména navazují, čteno zprava:

```odin
model_to_clip := world_to_clip * model_to_world
```

## B.2 Operace s vektory

| Operace | Odin | NOSL | Výsledek |
|---|---|---|---|
| součet, rozdíl, násobek číslem | `a + b`, `a - b`, `2 * a` | stejně | vektor |
| součin po složkách | `a * b` | `a * b` | vektor, třeba světlo krát barva povrchu |
| skalární součin | `linalg.dot(a, b)` | `dot(a, b)` | číslo |
| vektorový součin | `linalg.cross(a, b)` | `cross(a, b)` | vektor kolmý na oba |
| délka | `linalg.length(a)` | `length(a)` | číslo |
| druhá mocnina délky | `linalg.length2(a)` | `dot(a, a)` | číslo, bez odmocniny |
| normalizace | `linalg.normalize(a)` | `normalize(a)` | stejný směr, délka 1 |

Normalizace nulového vektoru dá v Odinu nulový vektor, v NOSL nemá určený výsledek.

![Skalární a vektorový součin](obrazky/b-souciny.svg)

### Skalární součin

`dot(a, b)` je součet součinů odpovídajících složek a zároveň `|a| · |b| · cos θ`, kde θ je úhel mezi vektory. Pro
vektory délky 1 zbude jen kosinus:

| Úhel | 0° | 30° | 45° | 60° | 90° | 120° | 180° |
|---|---|---|---|---|---|---|---|
| `dot` | 1 | 0,866 | 0,707 | 0,5 | 0 | −0,5 | −1 |

Hodí se na tři otázky:

- **Míří vektory stejně?** Kladný výsledek znamená úhel pod 90°, nula kolmost, záporný opačné strany. Pro samotné
  znaménko nemusí mít vektory délku 1.
- **Jak moc?** To je kosinus v osvětlení (kapitola 8).
- **Jak daleko sahá `a` ve směru `b`?** Když má `b` délku 1, je `dot(a, b)` délka stínu, který `a` na směr `b` vrhne.
  Na opačné straně vychází záporně.

### Vektorový součin

`cross(a, b)` je kolmý na `a` i `b`. Stranu určí pravá ruka: palec je `a`, ukazovák `b` a prostředník ukáže výsledek.
Při pohledu z místa, kam výsledek míří, vede kratší cesta od `a` k `b` proti směru hodinových ručiček.

- Délka je `|a| · |b| · sin θ`, tedy plocha rovnoběžníku se stranami `a` a `b`. Pro rovnoběžné vektory vyjde nula.
- Na pořadí záleží: `cross(b, a) = -cross(a, b)`.
- Osy světa: `cross(x, y) = z`, `cross(y, z) = x`, `cross(z, x) = y`.

### Úhly

| Potřebuji | Výraz |
|---|---|
| bod na jednotkové kružnici | `{math.cos(angle), math.sin(angle)}` |
| úhel vektoru (x, y) od osy x | `math.atan2(y, x)` |
| úhel mezi vektory délky 1 | `math.acos(clamp(linalg.dot(a, b), -1, 1))` |
| polovinu výšky toho, co je vidět ve vzdálenosti `d` | `d * math.tan(fov_y / 2)` |

Úhel často vůbec nepotřebujete. Jestli bod leží v kuželu reflektoru, poznáte porovnáním kosinů:
`dot(direction, spot_direction) > cos_half_angle`. Kosinus s rostoucím úhlem **klesá**, proto je tam „větší než".

## B.3 Recepty s vektory

| Potřebuji | Výraz |
|---|---|
| směr z bodu `a` do bodu `b` | `linalg.normalize(b - a)` |
| vzdálenost bodů | `linalg.length(b - a)` |
| bod mezi `a` a `b`, `t` od 0 do 1 | `a + t * (b - a)` |
| složku `v` ve směru `n` | `linalg.dot(v, n) * n` |
| složku `v` kolmou na `n` | `v - linalg.dot(v, n) * n` |
| odraz letícího paprsku `d` od povrchu | `d - 2 * linalg.dot(d, n) * n` |
| odraz směru `l`, který míří od povrchu | `2 * linalg.dot(l, n) * n - l` |
| půlicí vektor (kapitola 8) | `linalg.normalize(l + v)` |
| normálu trojúhelníku `a`, `b`, `c` | `linalg.normalize(linalg.cross(b - a, c - a))` |
| plochu trojúhelníku | `linalg.length(linalg.cross(b - a, c - a)) / 2` |

Směr `n` má všude délku 1. První odraz je pro `d`, které letí **k** povrchu, druhý pro směr, který míří **od** něj.
Když je prohodíte, vyjde přesně opačný směr:

![Rozklad vektoru a odraz](obrazky/b-odraz.svg)

**Nejbližší bod úsečky** od `a` do `b` k bodu `p`. Bez `clamp` by vyšel nejbližší bod celé přímky:

```odin
ab := b - a
t := clamp(linalg.dot(p - a, ab) / linalg.dot(ab, ab), 0, 1)
nearest := a + t * ab
```

**Lom** paprsku `d`, který letí proti normále `n` (kapitola 17). `ratio` je index lomu prostředí, odkud paprsek
přichází, dělený indexem prostředí za povrchem:

```odin
cos_in := -linalg.dot(d, n)
sin2_out := ratio * ratio * (1 - cos_in * cos_in)
if sin2_out < 1 {
    refracted = ratio * d + (ratio * cos_in - math.sqrt(1 - sin2_out)) * n
}
```

Jinak nastal úplný odraz a paprsek dál neprojde.

**Dva směry kolmé na `n`**, když nezáleží na natočení kolem něj, třeba pro náhodné směry kolem normály (shader,
kapitola 17):

```
helper := vec3(1.0, 0.0, 0.0) if abs(n.x) < 0.9 else vec3(0.0, 1.0, 0.0);
tangent := normalize(cross(helper, n));
bitangent := cross(n, tangent);
world_direction := local.x * tangent + local.y * bitangent + local.z * n;
```

Pomocný vektor nesmí být s `n` rovnoběžný, jinak by vektorový součin vyšel nulový.

## B.4 Jak číst matici

Sloupce matice říkají, kam se dostanou osy a počátek (kapitola 4). Z matice modelu tak přečtete rovnou celé umístění
objektu:

![Sloupce matice modelu](obrazky/b-matice.svg)

| Potřebuji | Odin | NOSL |
|---|---|---|
| prvek v řádku `r` a sloupci `c` | `m[r, c]` | |
| sloupec `c` | `m[c]` | `m * vec4(...)` s jedničkou na místě `c` |
| řádek `r` | `linalg.transpose(m)[r]` | `vec4(...) * m` s jedničkou na místě `r` |
| polohu objektu | `model[3].xyz` | `(model * vec4(0.0, 0.0, 0.0, 1.0)).xyz` |
| směr osy x objektu | `linalg.normalize(model[0].xyz)` | |
| měřítko v ose x objektu | `linalg.length(model[0].xyz)` | |
| část bez posunu | `(matrix[3, 3]f32)(m)` | `mat3(m)` |
| jednotkovou matici | `m: matrix[4, 4]f32 = 1` | |

Pozor na dvojí indexování v Odinu: `m[r, c]` má napřed řádek, ale `m[c][r]` napřed sloupec.

Platí to i obráceně. Znáte-li osy a polohu, matici z nich rovnou složíte. Tato natočí objekt osou z k bodu `target`:

```odin
z := linalg.normalize(target - pos)
x := linalg.normalize(linalg.cross([3]f32{0, 1, 0}, z))
y := linalg.cross(z, x)
model := matrix[4, 4]f32{
    x.x, y.x, z.x, pos.x,
    x.y, y.y, z.y, pos.y,
    x.z, y.z, z.z, pos.z,
    0, 0, 0, 1,
}
```

Selže jen pro cíl přímo nad objektem nebo pod ním. Osa z je pak rovnoběžná se svislým směrem a x vyjde nulové.

## B.5 Základní transformace

Matice jsou vypsané v kapitolách 4 (2D) a 6 (3D).

| Transformace | Odin | Inverze |
|---|---|---|
| posun | `translate(t)` | `translate(-t)` |
| měřítko | `scale(s)` | `scale(1 / s)` |
| otočení kolem x: od y k z | `rotate_x(angle)` | `rotate_x(-angle)` |
| otočení kolem y: od z k x | `rotate_y(angle)` | `rotate_y(-angle)` |
| otočení kolem z: od x k y | `linalg.matrix4_rotate(angle, [3]f32{0, 0, 1})` | totéž s `-angle` |
| otočení kolem libovolné osy | `linalg.matrix4_rotate(angle, axis)` | totéž s `-angle` |

Měřítko i otočení mají střed v počátku. Pro jiný střed posuňte `pivot` do počátku a pak zpátky, třeba u dveří na pantu:

```odin
translate(pivot) * rotate_y(angle) * translate(-pivot)
```

### Kvaterniony

Kvaternion je otočení uložené ve čtyřech číslech. Kapitoly ho nepotřebují, hodí se hlavně na plynulý přechod mezi dvěma
natočeními. Prostý průměr dvou matic otočení by objekt cestou zdeformoval.

```odin
from := linalg.quaternion_angle_axis(f32(0), [3]f32{0, 1, 0})
to := linalg.quaternion_angle_axis(f32(math.PI / 2), [3]f32{1, 0, 0})
rotation := linalg.matrix4_from_quaternion(linalg.quaternion_slerp(from, to, t))
```

Skládají se jako matice, `a * b` otočí nejdřív podle `b`.

## B.6 Skládání

Součin se čte zprava doleva, transformace nejvíc vpravo se provede první.

| Potřebuji | Součin |
|---|---|
| umístit objekt | `translate(pos) * rotation * scale(size)` |
| objekt připojený k rodiči | `parent * local` |
| zdědit od rodiče jen polohu | `translate(parent[3].xyz) * local` |
| posunout nebo otočit podle os **světa** | `change * model` |
| posunout nebo otočit podle **vlastních** os objektu | `model * change` |
| ze souřadnic objektu A do souřadnic objektu B | `linalg.inverse(b_to_world) * a_to_world` |

`model * translate({0, 0, 1})` tedy popojede objektem dopředu tam, kam je natočený, ale `translate({0, 0, 1}) * model`
vždy podél osy z světa. Je-li v `model` i měřítko, posun podle vlastních os se jím vynásobí. A změna `rotate_y(...)`
**nalevo** otáčí celým objektem kolem počátku světa, ne kolem jeho středu.

## B.7 Inverze

| Matice | Inverze |
|---|---|
| součin `a * b` | `inverse(b) * inverse(a)`, opačné pořadí |
| jen otočení | `linalg.transpose(m)` |
| posun a otočení, `translate(t) * r` | `linalg.transpose(r) * translate(-t)` |
| cokoliv jiného | `linalg.inverse(m)` |

- Inverze neexistuje, když matice něco zploští, třeba měřítkem 0. Naše verze Odinu pak vrátí samé nuly. Objekt se
  proto neschovává měřítkem 0, ale tím, že ho nenakreslíte.
- NOSL inverzi nemá, počítejte ji na CPU.
- Inverze projekce funguje, ale výsledek je potřeba vydělit složkou w (část B.11).

**Zrcadlení** poznáte podle determinantu. Když je `linalg.determinant((matrix[3, 3]f32)(model))` záporný, matice objekt
převrací, typicky lichým počtem záporných měřítek. Vrcholy pak obíhají opačně a GPU zahodí přední strany místo zadních.
Pro takový objekt prohoďte `cull_mode`.

## B.8 Co se čím převádí

M je libovolná matice složená z posunů, otočení a měřítek, `it` její transponovaná inverze
`linalg.transpose(linalg.inverse(M))`:

| Co | Jak | Poznámka |
|---|---|---|
| bod | `M * (x, y, z, 1)` | |
| posun, rychlost, hrana | `M * (x, y, z, 0)` | |
| směr délky 1, tangenta | `M * (x, y, z, 0)` a normalizovat | |
| normála | `it * (x, y, z, 0)`, vzít `xyz` a normalizovat | kapitola 8 |
| rovina (n, w) | `it * (n, w)` a vydělit délkou nové n | část B.12 |
| paprsek | počátek jako bod, směr jako posun | bez normalizace zůstanou vzdálenosti podél paprsku stejné |
| koule | střed jako bod, poloměr krát největší měřítko | |
| kvádr s hranami podél os | viz níže | |

Pokud je v M jen posun, otočení a **stejné** měřítko ve všech osách, stačí i na normálu samotná M.

Kvádr se otočením natočí, a tak potřebujeme nový, který ho obalí. Zadáme ho středem a polovinou rozměrů:

```odin
new_half := linalg.abs(m[0].xyz) * half.x + linalg.abs(m[1].xyz) * half.y + linalg.abs(m[2].xyz) * half.z
```

Střed se převede jako bod. Opakovaným převáděním kvádr zbytečně roste, vycházejte proto vždy z původního.

## B.9 Kamera

| Potřebuji | Výraz |
|---|---|
| matici view z úhlů | `rotate_x(-pitch) * rotate_y(-yaw) * translate(-pos)` |
| matici view z bodu, na který se kamera dívá | `linalg.matrix4_look_at(pos, target, [3]f32{0, 1, 0})` |
| úhly ze směru pohledu `dir` délky 1 | `yaw = math.atan2(-dir.x, -dir.z)`, `pitch = math.asin(dir.y)` |
| umístění kamery ve světě | `camera_to_world := linalg.inverse(view)` |
| směr doprava, nahoru | `camera_to_world[0].xyz`, `camera_to_world[1].xyz` |
| směr pohledu | `-camera_to_world[2].xyz` |
| polohu kamery | `camera_to_world[3].xyz` |

- Směr pohledu má minus, protože se kamera dívá **proti** své ose z.
- Obdélník, který je ke kameře vždy natočený čelem (částice v kapitole 13), má rohy `center + x * right + y * up`.
- Bod v prostoru kamery má vzdálenost ve směru pohledu `-z`. Skutečná vzdálenost je délka celého vektoru a směrem
  k okraji obrazu je větší.
- `matrix4_look_at` nefunguje při pohledu přesně nahoru nebo dolů, stejně jako matice z části B.4.

## B.10 Projekce

Matice jsou rozepsané po řádcích. Všechny převracejí osu y a mají obrácenou hloubku, u perspektivy je
`f = 1 / math.tan(fov_y / 2)`:

| Projekce | Řádek x | Řádek y | Řádek z | Řádek w |
|---|---|---|---|---|
| perspektiva do nekonečna, `common.perspective` | `f / aspect, 0, 0, 0` | `0, -f, 0, 0` | `0, 0, 0, near` | `0, 0, -1, 0` |
| perspektiva se vzdálenou rovinou | `f / aspect, 0, 0, 0` | `0, -f, 0, 0` | `0, 0, near / (far - near), near * far / (far - near)` | `0, 0, -1, 0` |
| ortografická, vidí `2 * half_width` × `2 * half_height` | `1 / half_width, 0, 0, 0` | `0, -1 / half_height, 0, 0` | `0, 0, 1 / (far - near), far / (far - near)` | `0, 0, 0, 1` |

Pro bod ve vzdálenosti `d` ve směru pohledu:

| Potřebuji | Výraz |
|---|---|
| hloubku (perspektiva do nekonečna) | `near / d` |
| vzdálenost z hloubky | `near / depth` |
| výšku předmětu na obrazovce v pixelech | `height * f * screen_height / (2 * d)` |
| kolik metrů pokrývá jeden pixel | `2 * d / (f * screen_height)` |

Příklad: zorný úhel 60° má `f ≈ 1,732`, takže metr vysoký předmět v 10 metrech zabere na obrazovce vysoké 1080 pixelů
zhruba 94 pixelů.

## B.11 Ze světa na obrazovku a zpátky

**Bod ze světa na pixel**, třeba pro jmenovku nad postavou nebo čtení ze stínové mapy (kapitola 12):

```odin
clip := world_to_clip * [4]f32{p.x, p.y, p.z, 1}
if clip.w > 0 {
    ndc := clip.xyz / clip.w
    uv := ndc.xy * 0.5 + 0.5
    pixel = uv * screen_size
}
```

Podmínka je důležitá. Bod za kamerou má w záporné a po dělení by se objevil převrácený na opačné straně obrazu. Pro
ortografickou projekci je w vždy 1. V obraze bod leží, když jsou x i y v NDC mezi −1 a 1.

**Pixel a hloubka zpátky do světa** (shader, kapitola 16). `clip_to_world` je inverze matice `world_to_clip`:

```
pos := frame.clip_to_world * vec4(uv * 2.0 - 1.0, depth, 1.0);
world_pos := pos.xyz / pos.w;
```

Střed pixelu s celočíselnými souřadnicemi `id.xy` má `uv = (vec2(id.xy) + 0.5) / screen_size`.

**Paprsek pod kurzorem myši.** Vezmeme bod blízké roviny, hloubku tedy zadáme 1:

```odin
ndc := mouse / window_size * 2 - 1
near_point := clip_to_world * [4]f32{ndc.x, ndc.y, 1, 1}
ray_dir := linalg.normalize(near_point.xyz / near_point.w - camera.pos)
```

SDL hlásí polohu myši v bodech, ne v pixelech, a proto je `window_size` velikost z `sdl.GetWindowSize`. Který objekt je
pod myší, zjistíte průsečíkem paprsku s koulemi nebo kvádry kolem objektů.

## B.12 Roviny a paprsky

### Rovina

Rovinu popisují čtyři čísla, normála `n` délky 1 a číslo `w` (kapitola 15):

| Potřebuji | Výraz |
|---|---|
| rovinu z bodu `p` a normály | `w = -linalg.dot(n, p)` |
| vzdálenost bodu, na straně normály kladnou | `linalg.dot(n, p) + w` |
| nejbližší bod roviny | `p - (linalg.dot(n, p) + w) * n` |
| jestli koule leží celá za rovinou | `linalg.dot(n, center) + w < -radius` |
| roviny záběru | řádky matice `world_to_clip`, kapitola 15 |

### Paprsek

Bod paprsku je `origin + t * dir`. Směr má délku 1, takže `t` je vzdálenost. Záporné `t` znamená průsečík za počátkem,
tedy žádný.

**S rovinou.** Když je jmenovatel nula, letí paprsek podél roviny:

```odin
t := -(linalg.dot(n, origin) + w) / linalg.dot(n, dir)
```

Pro podlahu ve výšce 0 z toho zbude `t = -origin.y / dir.y`.

**S koulí:**

```odin
to_origin := origin - center
b := linalg.dot(to_origin, dir)
discriminant := b * b - (linalg.dot(to_origin, to_origin) - radius * radius)
if discriminant >= 0 {
    t_enter = -b - math.sqrt(discriminant)
    t_leave = -b + math.sqrt(discriminant)
}
```

Je-li `t_enter` záporné a `t_leave` kladné, začíná paprsek uvnitř koule.

**S kvádrem a trojúhelníkem:** funkce `box_distance` a `trace` v `examples/17_raytracing/shaders/software.nosl`.

### Váhy v trojúhelníku

Bod `p` v rovině trojúhelníku `a`, `b`, `c` je vážený průměr vrcholů. Váhy (barycentrické souřadnice, kapitola 2) jsou:

```odin
n := linalg.cross(b - a, c - a)
weight_b := linalg.dot(linalg.cross(p - a, c - a), n) / linalg.dot(n, n)
weight_c := linalg.dot(linalg.cross(b - a, p - a), n) / linalg.dot(n, n)
weight_a := 1 - weight_b - weight_c
```

Bod leží uvnitř, když žádná není záporná. Stejnými vahami spočítáte normálu, UV nebo barvu v bodě `p`.

## B.13 Knihovna core:math/linalg

Funkce `matrix4_translate`, `matrix4_scale`, `matrix4_rotate` a `matrix4_look_at` dávají stejné matice jako náš kód.
U dalších je dobré vědět:

| Funkce | Poznámka |
|---|---|
| `matrix4_perspective`, `matrix4_infinite_perspective`, `matrix_ortho3d` | **nepoužívat**: počítají s hloubkou od −1 do 1 a s osou y nahoru, jako OpenGL |
| `inverse_transpose` | rovnou matice na normály |
| `reflect(d, n)` | pro směr k povrchu, první odraz z části B.3 |
| `refract(d, n, ratio)` | při úplném odrazu vrátí NaN, podmínku z části B.3 je potřeba zkontrolovat předem |
| `lerp(a, b, t)` | `t` musí mít stejný typ jako `a`, pro vektory tedy vektor |
| `projection(v, n)` | složka `v` ve směru `n`, nemá nic společného s maticí projekce |

## B.14 Když to nevychází

| Co vidíte | Obvyklá příčina | Kde |
|---|---|---|
| objekt krouží kolem počátku místo otáčení na místě | `rotate * translate` místo `translate * rotate` | B.6 |
| objekt se při otáčení kosí | nestejné měřítko až po otočení | kapitola 4 |
| obraz se natahuje se šířkou okna | chybějící nebo převrácený poměr stran | B.10 |
| objekty jsou „naruby", vidíte jejich vnitřek | opačné pořadí vrcholů nebo zrcadlící matice | B.7 |
| všechno zmizí | kamera se dívá opačně (před ní je záporné z), nebo v projekci chybí převrácení osy y | B.9, B.10 |
| vrcholy létají do nesmyslných míst | matice není ve struktuře na začátku a každá strana ji hledá jinde | kapitola 6 |
| osvětlení se otáčí s objektem | vektory z různých soustav | kapitola 8 |
| osvětlení se mění, když se objekt posune | normála převedená s w = 1 místo 0 | B.8 |
| plochy jsou moc světlé, nebo se jas mění s velikostí | chybějící normalizace | B.2 |
| světlo přichází z opačné strany | směr od světla místo ke světlu, prohozené parametry `cross` | B.1 |
| předmět za kamerou se objeví na obrazovce | chybí kontrola `w > 0` | B.11 |
| černé nebo blikající pixely | NaN: normalizace nulového vektoru, `acos` mimo −1 až 1, odmocnina ze záporného čísla | B.2 |

Matici, které nevěříte, vypište pomocí `fmt.printfln("%#v", m)`. Odin ji vypíše po řádcích, jako na papíře. Pak ji
vyzkoušejte na bodech, u kterých výsledek znáte:

- počátek modelu `(0, 0, 0, 1)` musí skončit v poloze objektu,
- poloha kamery po vynásobení maticí view v počátku,
- bod `(0, 0, -near, 1)` v prostoru kamery má po projekci a dělení hloubku 1 a leží uprostřed obrazu.

Když sedí každá matice zvlášť, zbývá jediné podezření, jejich pořadí.

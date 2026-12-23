# Příloha A: Referenční příručka NOSL

Kapitoly zavádějí jazyk NOSL postupně, podle toho, co je zrovna potřeba. Tady je celý na jednom místě: co umí, co neumí
a na čem se dá spálit. Není to text ke čtení od začátku do konce, kromě části A.1. Tu si přečtěte dřív, než začnete psát
vlastní shadery.

NOSL nemá specifikaci. Příručka proto popisuje chování kompilátoru z `third_party/no_gfx/gpu_compiler/`, tedy verze
zapsané v [zavislosti.md](../zavislosti.md), a novější verze se může lišit. Kompilátor překládá NOSL do GLSL a teprve
ten do SPIR-V, což vysvětluje několik jeho zvláštností.

- [A.1 Chyby, které kompilátor neohlásí](#a1-chyby-které-kompilátor-neohlásí)
- [A.2 Soubor a překlad](#a2-soubor-a-překlad)
- [A.3 Typy](#a3-typy)
- [A.4 Proměnné](#a4-proměnné)
- [A.5 Operátory](#a5-operátory)
- [A.6 Vektory a matice](#a6-vektory-a-matice)
- [A.7 Podmínky a cykly](#a7-podmínky-a-cykly)
- [A.8 Struktury, ukazatele a pole](#a8-struktury-ukazatele-a-pole)
- [A.9 Funkce](#a9-funkce)
- [A.10 Vstupní body a atributy](#a10-vstupní-body-a-atributy)
- [A.11 Specializační konstanty](#a11-specializační-konstanty)
- [A.12 Vestavěné funkce](#a12-vestavěné-funkce)
- [A.13 Co chybí a čím to nahradit](#a13-co-chybí-a-čím-to-nahradit)
- [A.14 Výpis ze shaderu](#a14-výpis-ze-shaderu)
- [A.15 Když překlad selže](#a15-když-překlad-selže)

## A.1 Chyby, které kompilátor neohlásí

Následující shadery se přeloží bez hlášky, ale dělají něco jiného, než byste čekali.

**Vlastní funkce se jménem vestavěné funkce se nezavolá.** Když si napíšete vlastní `max`, volání `max(a, b)` stejně
použije tu vestavěnou.

**Parametr ve struktuře umí jen `@io`.** Atributy `@vert_id`, `@instance_id` a další musí být přímo u parametrů
vstupního bodu. Položka vstupní struktury s takovým atributem je vždy nulová. Stejně tak je ve fragment shaderu nulová
položka s `@position`.

**Funkce nemusí skončit příkazem `return`.** Kompilátor hlídá jen to, že ve funkci aspoň jeden je. Když se k němu
program nedostane, výsledek je cokoliv.

**Nic nekontroluje meze polí** ani to, že struktury v shaderu a v Odinu mají stejné rozložení (část A.3).

**Bitové posuny mají jinou prioritu než v Odinu.** `1 + 2 << 3` je v NOSL 24, v Odinu 17 (část A.5).

## A.2 Soubor a překlad

Soubor `.nosl` obsahuje v libovolném pořadí struktury, globální proměnné, funkce a vstupní body. Funkci i strukturu jde
použít dřív, než je v souboru deklarovaná.

Z každého vstupního bodu vznikne soubor `<shader>.<vstupní bod>.spv`, třeba `scene.vert.spv`. Shadery překládá
`build.sh`, ručně to jde takhle:

```sh
build/nosl examples/02_first_triangle/shaders/triangle.nosl -out:/tmp/triangle.spv -print-glsl
```

Přepínač `-print-glsl` vypíše vygenerovaný GLSL. Cesta ke vstupu i k výstupu musí obsahovat adresář, pro soubor
v aktuálním adresáři pište `./triangle.nosl`.

### Moduly

Společný kód může být ve vlastním souboru. Připojuje se na začátku souboru, před vším ostatním:

```
#import "path_tracer.nosl"
using path_tracer;
```

- Cesta je relativní k souboru, ve kterém `#import` stojí.
- Bez `using` se před funkce a globální proměnné píše jméno modulu, `path_tracer.start_path(...)`. Typy takhle napsat
  nejdou, pro ně je `using` nutné.
- Jméno modulu je jméno souboru bez přípony. Jiné se zadá před cestou: `#import tracer "path_tracer.nosl"`.
- Připojení se nedědí. Když modul A připojí B, soubor, který připojil A, jména z B nevidí.
- Při shodě jmen má přednost jméno z vlastního souboru.
- Vstupní body z připojeného modulu se nepřekládají.

### Zápis

- Komentáře jsou `//` a `/* */`. Blokové se mohou vnořovat.
- Příkazy končí středníkem. Za položkami struktury a mezi parametry jsou čárky.
- Jména mohou obsahovat jen písmena bez diakritiky, číslice a podtržítko.

| Literál | Příklad | Poznámka |
|---|---|---|
| celé číslo | `42`, `0xFF` | dvojkový zápis `0b101` ani podtržítka (`1_000`) nefungují |
| desetinné číslo | `0.5`, `1.0e3` | musí začínat číslicí (`.5` nejde) a obsahovat tečku, znaménko v exponentu (`1.0e-3`) nejde |
| pravdivostní hodnota | `true`, `false` | |
| řetězec | `"x = %"` | jen jako první argument `printf` |

## A.3 Typy

| NOSL | Odin | Velikost |
|---|---|---|
| `float` | `f32` | 4 B |
| `int`, `uint` | `i32`, `u32` | 4 B |
| `bool` | `b32` | 4 B |
| `vec2`, `vec3`, `vec4` | `[2]f32`, `[3]f32`, `[4]f32` | 8, 12, 16 B |
| `ivec2` až `ivec4`, `uvec2` až `uvec4` | `[2]i32` …, `[2]u32` … | 8, 12, 16 B |
| `bvec2` až `bvec4` | `[2]b32` … | 8, 12, 16 B |
| `mat2`, `mat3`, `mat4` | `matrix[2, 2]f32`, `matrix[3, 3]f32`, `matrix[4, 4]f32` | 16, 36, 64 B |
| `mat3x4` (3 sloupce, 4 řádky) | `matrix[4, 3]f32` (4 řádky, 3 sloupce) | 48 B |
| `texture_id`, `texture_rw_id`, `sampler_id`, `bvh_id` | `u32` nebo enum s typem `u32` | 4 B |
| `^T`, `[]T`, `mut^ T`, `mut[] T` | `rawptr` | 8 B |
| `[N]T` | | jen pro lokální proměnné, viz část A.8 |
| `Ray_Query` | | jen lokální proměnná, viz část A.12 |

Obdélníkové matice jsou všechny od `mat2x3` po `mat4x3`. **NOSL píše nejdřív počet sloupců, Odin počet řádků.** Typy s
8, 16 nebo 64 bity NOSL nemá, stejně tak enumy a vlastní jména typů. Hodnotu enumu z Odinu shader dostane jako `uint`.

### Rozložení v paměti

Čísla, vektory i matice zarovnává NOSL na 4 bajty, ukazatele na 8 bajtů. Velikost struktury se zaokrouhlí nahoru na její
největší zarovnání. Odin dělá totéž, liší se jen některé matice:

| Matice | Zarovnání v NOSL | Zarovnání v Odinu |
|---|---|---|
| `mat3` | 4 B | 4 B |
| `mat2` | 4 B | 8 B |
| `mat4`, `mat3x4` | 4 B | 16 B |

Ve sdílených strukturách proto dávejte matice na začátek (kapitola 6) a u polí struktur srovnejte i velikost prvku
(kapitola 9).

### Převody

Sám od sebe se převádí jen literál: celé číslo se přizpůsobí typu `int`, `uint`, `float`, `texture_id`, `sampler_id` i
`bvh_id`, desetinné jen typu `float`. Ostatní převody se zapisují jako volání typu, `float(i)`, nebo slovem
`cast(float) i`.

| Převod | Výsledek |
|---|---|
| mezi `int`, `uint` a `float` | z desetinného čísla se zahodí desetinná část, `int(-2.7)` je −2 |
| `bool` na číslo | 1 nebo 0 |
| číslo na `bool` | nejde, pište `x != 0` |
| vektor na jiný typ složek | po složkách, `vec2(id.xy)`; počet složek musí být stejný |
| číslo na vektor | všechny složky stejné, `vec3(0.5)` |
| matice na menší | levý horní roh, `mat3(world_to_clip)` |
| index textury na číslo a zpět | nejde, jen k němu jde přičíst číslo: `data.textures + layer` |

Proměnná deklarovaná literálem `3` je `int`, literálem `3.0` je `float`. Číslo bez znaménka je potřeba napsat
výslovně: `uint(3)`.

## A.4 Proměnné

```
a := 1.0;                  // typ podle hodnoty
b: vec3 = position;        // zadaný typ
c: Hit;                    // bez hodnoty, všechny položky jsou nulové
```

- Konstanty (`Pi :: 3.14`) NOSL nemá. Nahradí je globální proměnná `Pi: float = 3.14159265;`.
- **Globální proměnná** je pro každé vlákno zvlášť. Funkce ji mohou měnit, ale vlákna si přes ni nic nepředají.
- Proměnná platí od své deklarace do konce bloku. Ve vnořeném bloku ji může zakrýt jiná se stejným jménem, jako v Odinu
  tedy jde napsat i `x := x`.

## A.5 Operátory

Od nejvyšší priority:

| Operátory | Poznámka |
|---|---|
| `x.y`, `x[i]`, `f(x)` | |
| `-x`, `+x`, `!x`, `cast(T) x` | `-` jde na čísla a na `vec2` až `vec4`, ne na `ivec` a matice |
| `*`, `/`, `%` | `%` jen pro celá čísla |
| `+`, `-` | |
| `<<`, `>>` | jen celá čísla |
| `<`, `>`, `<=`, `>=` | |
| `==`, `!=` | |
| `&` | jen celá čísla |
| `~` | bitové XOR, jen celá čísla |
| `\|` | jen celá čísla |
| `&&` | jen `bool` |
| `\|\|` | jen `bool` |
| `a if podmínka else b` | |

Priority jsou jako v jazyce C, ne jako v Odinu. Posuny a bitové operace proto raději závorkujte, `(flags & 1) == 1`.

- Přiřazení jsou `=`, `+=`, `-=`, `*=` a `/=`. Na `++`, `--`, `%=`, `|=` nebo `<<=` kompilátor spadne.
- Obě strany musí mít stejný typ, jen literál se přizpůsobí. `1.0 * 2` je chyba, `x * 2` pro `x: float` ne.
- Dělení celých čísel zahodí zbytek, `-7 / 2` je −3. Dělení nulou a `%` se záporným číslem nemají určený výsledek.
- Podmíněný výraz chce na obou stranách stejný typ. Pro vektory tedy `color if visible else vec3(0.0)`.
- Bitová negace (v Odinu `~x`) chybí, nahradí ji `x ~ 0xFFFFFFFF`.

## A.6 Vektory a matice

### Vektory

```
a := vec3(1.0, 2.0, 3.0);
b := vec4(a, 1.0);         // skládání z menších vektorů
c := vec3(0.0);            // všechny složky stejné
d := a.zyx;                // swizzle: jména xyzw nebo rgba, nesmí se míchat
b.xy = vec2(5.0, 6.0);     // zápis do vybraných složek
```

- Aritmetika pracuje po složkách. Číslo se s vektorem kombinuje přímo: `a * 2.0`, `1.0 / a`, `a + 1.0`.
- Menší vektor se z většího vybírá swizzlem, `vec2(a)` nejde.
- Vektory `bvec` nejde vytvořit výčtem složek, vznikají jen porovnáním.
- Porovnání dvou vektorů dá `bvec` se složkou pro každé porovnání. Do podmínky ho převede `all` nebo `any`:

```
if all(uv >= vec2(0.0)) && all(uv <= vec2(1.0)) { ... }
```

- Složku nejde vybrat proměnnou (`a[i]`). Pomůže `if`, nebo skalární součin s vektorem, který má na vybraném místě 1.

### Matice

Matice jsou uložené po sloupcích a násobí se jimi sloupcový vektor zprava (kapitola 4):

```
clip_pos := camera.world_to_clip * vec4(world_pos, 1.0);
normal := mat3(object.normal_to_world) * vertex.normal;
```

| Zápis | Význam |
|---|---|
| `m * v` | násobení, vektor má tolik složek, kolik má matice sloupců |
| `v * m` | totéž co `transpose(m) * v` |
| `a + b`, `a - b` | součet a rozdíl po složkách |
| `mat4(c0, c1, c2, c3)` | matice ze čtyř sloupců `vec4`, jiné matice takhle vytvořit nejdou |
| `mat3(m)` | levý horní roh větší matice |
| `transpose(m)` | prohození řádků a sloupců |

**Násobení dvou matic nefunguje.** Kompilátor si myslí, že výsledkem je vektor. Matice skládejte na CPU, nebo násobte
vektor postupně: `a * (b * v)`. Matici nejde ani násobit číslem nebo indexovat. První sloupec získáte jako
`m * vec4(1.0, 0.0, 0.0, 0.0)`, první řádek jako `vec4(1.0, 0.0, 0.0, 0.0) * m`.

## A.7 Podmínky a cykly

```
if distance < 0.0
{
    ...
}
else if distance < 1.0
{
    ...
}
else
{
    ...
}

for i := 0; i < 10; i += 1 { ... }
for i := uint(0); i < data.light_count; i += 1 { ... }
for ; distance < 10.0; { ... }     // jen podmínka, oba středníky jsou povinné
for { ... }                        // nekonečný cyklus, ukončí ho break nebo return
```

- Podmínka musí být `bool`. Složené závorky jsou povinné i kolem jediného příkazu.
- `break` a `continue` fungují jako v Odinu, jen bez návěští.
- `discard;` zahodí fragment (kapitola 13). Smí být jen ve fragment shaderu.
- `switch`, `for x in ...`, `do`, `defer` a `when` NOSL nemá.

## A.8 Struktury, ukazatele a pole

```
Light :: struct
{
    pos: vec3,
    color: vec3,
}

Frame_Data :: struct
{
    camera: ^Camera,       // ukazatel na jednu hodnotu, jen pro čtení
    lights: []Light,       // ukazatel na pole, jen pro čtení
    light_count: uint,
    sums: mut[] vec3,      // pole, do kterého se smí zapisovat
}
```

**Struktura** musí mít aspoň jednu položku. Literál (`Light{...}`) neexistuje, deklarujte proměnnou a položky vyplňte.
Přiřazení strukturu kopíruje.

**Ukazatel** `^T` je na jednu strukturu, `[]T` na začátek pole neznámé délky. K položkám se přistupuje rovnou:
`frame.camera.pos`, `frame.lights[i].color`.

- Zapisovat jde jen přes `mut^ T` a `mut[] T`. Rozhoduje poslední ukazatel na cestě: `frame.sums[i] = color;` je v
  pořádku, i když je `frame` typu `^Frame_Data`.
- `p^` NOSL nezná. Když chcete přečíst nebo zapsat celou strukturu, nebo ukazujete na jediné číslo, deklarujte ukazatel
  jako `[]T` a pište `p[0]`.
- `mut[] T` nejde předat tam, kde se čeká `[]T`.
- Adresu proměnné získat nejde, ukazatele přicházejí jen z CPU. Nejde je ani porovnávat a posouvat, takže nulový
  ukazatel musí shaderu oznámit zvláštní položka typu `bool`.
- Ukazatel na ukazatel (`[]^T`) nefunguje. Vložte mezi ně strukturu s ukazatelem.

**Pole pevné velikosti** `[N]T` jde použít jen pro lokální proměnnou, třeba zásobník v kapitole 17:

```
stack: [32]uint;
stack[0] = root;
```

Délka musí být číselný literál. Jako položka struktury, parametr funkce, globální proměnná nebo vícerozměrné pole
nefunguje. Na pevný počet hodnot ve struktuře použijte vektor, nebo ukazatel `[]T`.

## A.9 Funkce

```
attenuation :: (distance: float, range: float) -> float
{
    x := clamp(1.0 - distance / range, 0.0, 1.0);
    return x * x;
}
```

- Každý parametr má vlastní typ, `(a, b: float)` nejde. Výsledek je nejvýš jeden, víc hodnot vraťte ve struktuře.
- Parametry se kopírují. Funkce je smí měnit, ale volající změnu neuvidí.
- Rekurze, přetěžování a výchozí hodnoty parametrů nejsou.
- Ukazatel ze struktury nejde předat přímo, nejdřív ho uložte do proměnné:

```
lights := frame.lights;
light := sum_lights(lights, frame.light_count, pos);
```

- Každá funkce se překládá pro **všechny** vstupní body v souboru, i když ji nevolají. Funkce s `discard` nebo
  `dfdx_fine` proto nesmí být v souboru s vertex nebo compute shaderem. Napište ten kód přímo do fragment shaderu, tam
  nevadí.

## A.10 Vstupní body a atributy

Druh shaderu určuje direktiva `#vertex`, `#fragment` nebo `#compute`:

```
Vert_Output :: struct
{
    pos: vec4 @position,
    uv: vec2 @io(0),
    material_index: uint @io(1, flat),
}

vert :: #vertex (vert_id: uint @vert_id, data: ^Object_Data @data) -> Vert_Output { ... }

frag :: #fragment (input: Vert_Output, data: ^Object_Data @data) -> vec4 @io(0) { ... }

simulate :: #compute (id: uvec3 @global_invocation_id, step: ^Step_Data @data) { ... }
```

| Atribut | Shader | Typ | Význam |
|---|---|---|---|
| `@data` | všechny | `^T`, `[]T`, `mut^ T`, `mut[] T` | ukazatel předaný příkazem kreslení nebo výpočtu |
| `@vert_id` | vertex | `uint` | číslo vrcholu; při kreslení s indexy hodnota z index bufferu plus `vertex_offset` |
| `@instance_id` | vertex | `uint` | číslo instance (kapitola 9) |
| `@draw_id` | vertex | `uint` | kolikáté kreslení v nepřímém příkazu to je, jinak 0 (kapitola 9) |
| `@indirect_data` | vertex | `^T` | prvek pole příkazů pro toto kreslení; používáme místo něj `@draw_id` |
| `@position` | výstup vertex | `vec4` | poloha v clip space |
| `@io(N)` | vertex, fragment | čísla, vektory, matice | hodnota z vertex do fragment shaderu; na výstupu fragment shaderu barevný attachment číslo N |
| `@global_invocation_id` | compute | `uvec3` | číslo vlákna v celém výpočtu (kapitola 10) |
| `@workgroup_id` | compute | `uvec3` | číslo skupiny |
| `@local_invocation_id` | compute | `uvec3` | číslo vlákna uvnitř skupiny |
| `@group_size` | compute | `uvec3` | velikost skupiny zadaná při vytvoření shaderu |

- Vertex shader musí vracet strukturu. Na samotný `vec4 @position` kompilátor spadne.
- Fragment shader vrací jednu hodnotu s `@io(N)`, strukturu s více položkami `@io` (kapitola 16), nebo nic, když se
  zapisuje jen hloubka (kapitola 12).
- Compute shader nic nevrací, výsledky zapisuje přes `mut` ukazatel nebo do textury.
- Matice v `@io(N)` zabere tolik čísel, kolik má sloupců. Typ `bool` přes `@io` poslat nejde.

Za číslem v `@io` může být způsob interpolace:

| Zápis | Význam |
|---|---|
| `@io(0)` | interpolace s ohledem na perspektivu |
| `@io(0, flat)` | bez interpolace, platí hodnota z jednoho vrcholu trojúhelníku; povinné pro celá čísla |
| `@io(0, no_perspective)` | interpolace přímo na obrazovce, bez ohledu na perspektivu |
| `@io(0, centroid)` | při MSAA se hodnota počítá uvnitř trojúhelníku i u pixelů na jeho okraji |

## A.11 Specializační konstanty

Specializační konstanta je globální hodnota, kterou program zadá při vytvoření shaderu. Ovladač ji zná už při překladu,
a tak může třeba celou nepoužitou větev `if` vynechat. V kapitolách ji nepotřebujeme.

```
Sample_Count: uint = 16 @spec(0);
Use_Shadows: bool = true @spec(1);
```

```odin
shader := gpu.shader_create(code, .Fragment, spec_constants = {{0, u32(64)}, {1, b32(false)}})
```

První číslo je číslo konstanty, druhé hodnota typu `f32`, `i32`, `u32` nebo `b32`. Když ji program nezadá, platí hodnota
ze shaderu. Tu uveďte vždy, jinak je konstanta nulová a kompilátor bez hlášky ignoruje i hodnotu z programu. Délku pole
konstanta určit nemůže.

## A.12 Vestavěné funkce

### Matematika

`T` je `float`, `vec2`, `vec3` nebo `vec4`, u vektorů se počítá po složkách. Všechny parametry i výsledek mají stejný
typ, pokud není uvedeno jinak.

| Funkce | Význam |
|---|---|
| `sin(x)`, `cos(x)`, `tan(x)` | úhel v radiánech |
| `acos(x)` | |
| `atan(y, x)` | úhel vektoru (x, y), obdoba `math.atan2`; **první je y** |
| `tanh(x)` | |
| `pow(x, y)` | x na y; pro záporné x nemá určený výsledek |
| `sqrt(x)`, `abs(x)` | |
| `fract(x)` | vzdálenost od nejbližšího menšího celého čísla, `fract(-0.25)` je 0,75 |
| `min(a, b)` | i pro `int` a `ivec`, ale ne pro `uint` |
| `max(a, b)` | i pro `uint` a `uvec`, ale ne pro `int` |
| `clamp(x, low, high)` | omezení do rozsahu, i pro všechny celočíselné typy |
| `mix(a, b, t)` | lineární přechod, `a + (b - a) * t` |
| `smoothstep(low, high, x)` | plynulý přechod od 0 k 1; `low` a `high` mohou být čísla, i když je `x` vektor |

### Geometrie a matice

| Funkce | Význam |
|---|---|
| `dot(a, b)` | skalární součin, výsledek `float` |
| `cross(a, b)` | vektorový součin, jen `vec3` |
| `length(v)` | délka vektoru |
| `normalize(v)` | vektor délky 1; pro nulový vektor nemá určený výsledek |
| `transpose(m)` | pro všechny matice z čísel `float` |

### Ostatní

| Funkce | Význam |
|---|---|
| `all(b)`, `any(b)` | platí všechny složky `bvec`, platí aspoň jedna |
| `not(b)` | negace složek `bvec` |
| `float_bits_to_int(x)` | bity čísla `float` jako **`uint`** |
| `dfdx_fine(x)`, `dfdy_fine(x)` | o kolik se `x` liší mezi sousedními pixely vodorovně a svisle, jen ve fragment shaderu |
| `dfdx_coarse(x)`, `dfdy_coarse(x)` | totéž, jen hruběji: jedna hodnota pro čtveřici 2 × 2 pixely |

### Textury

`t` je `texture_id`, `s` je `sampler_id`. Souřadnice `uv` jsou od 0 do 1 (kapitola 5).

| Funkce | Výsledek | Význam |
|---|---|---|
| `texture_sample(t, s, uv)` | `vec4` | obyčejná 2D textura |
| `texture_sample_compare(t, s, vec3(uv, depth))` | `float` | porovnání se stínovou mapou (kapitola 12) |
| `texture_sample_cube(t, s, direction)` | `vec4` | krychlová textura, čte se podle směru (kapitola 14) |
| `texture_sample_array(t, s, vec3(uv, layer))` | `vec4` | pole 2D textur |
| `texture_sample_cube_array(t, s, vec4(direction, layer))` | `vec4` | pole krychlových textur |
| `texture_sample_3d(t, s, uvw)` | `vec4` | prostorová textura |
| `texture_size(t, s, mip)` | `ivec2` | rozměry mip úrovně 2D textury; na sampleru nezáleží |

Mip úroveň volí GPU samo a jen ve fragment shaderu. Ve vertex a compute shaderu se čte vždy nejpodrobnější.
Funkce `texture_sample_cube_compare` a `texture_sample_array_compare` kompilátor zná, ale kvůli chybě je nepřeloží.

Textury pro zápis mají typ `texture_rw_id`, čtou se bez sampleru a po celých pixelech (kapitola 10):

| Funkce | Výsledek | Význam |
|---|---|---|
| `texture_load(t, ivec2(x, y))` | `vec4` | přečte pixel |
| `texture_store(t, ivec2(x, y), color)` | | zapíše pixel |
| `texture_size(t)` | `ivec2` | rozměry v pixelech |

### Raytracing

Potřebuje GPU s podporou raytracingu. Shader s těmito funkcemi patří do vlastního souboru (kapitola 17).

```
desc: Ray_Desc;
desc.flags = 1;            // všechny trojúhelníky jsou neprůhledné
desc.cull_mask = 255;
desc.t_max = 1000.0;
desc.origin = origin;
desc.dir = direction;

query := rayquery_init(desc, data.scene_bvh);
rayquery_proceed(query);
result := rayquery_result(query);
if result.kind != 0 { ... }
```

| Položka `Ray_Desc` | Typ | Význam |
|---|---|---|
| `flags` | `uint` | součet příznaků, 1 = vše je neprůhledné, 4 = stačí libovolný průsečík |
| `cull_mask` | `uint` | se kterými skupinami instancí se paprsek protíná, 255 = se všemi |
| `t_min`, `t_max` | `float` | rozsah vzdáleností podél paprsku |
| `origin`, `dir` | `vec3` | počátek a směr |

| Položka `Ray_Result` | Typ | Význam |
|---|---|---|
| `kind` | `uint` | 0 = paprsek nic nezasáhl |
| `t` | `float` | vzdálenost průsečíku |
| `instance_idx`, `primitive_idx` | `uint` | číslo instance a trojúhelníku |
| `barycentrics` | `vec2` | váhy druhého a třetího vrcholu |
| `front_face` | `bool` | zasažená je lícová strana |
| `object_to_world`, `world_to_object` | `mat4x3` | transformace zasažené instance |

- `rayquery_init` musí být přímo v deklaraci proměnné, pozdější přiřazení se nepřeloží.
- Příznak 1 vždy nastavte. Průsečíky s průhlednými trojúhelníky by musel shader potvrzovat funkcí `rayquery_accept`, a
  tu kompilátor zná, ale nepřeloží.

## A.13 Co chybí a čím to nahradit

Pro `float`, pokud není uvedeno jinak:

| Chybí | Náhrada |
|---|---|
| `floor(x)` | `x - fract(x)` |
| `ceil(x)` | `x + fract(-x)` |
| `round(x)` | `floor` z hodnoty `x + 0.5` |
| zbytek po dělení `mod(x, y)` | `y * fract(x / y)` |
| `sign(x)` | `1.0 if x > 0.0 else -1.0 if x < 0.0 else 0.0` |
| `step(edge, x)` | `1.0 if x >= edge else 0.0` |
| `saturate(x)` | `clamp(x, 0.0, 1.0)` |
| `exp(x)` | `pow(2.7182818, x)` |
| `asin(x)` | `1.5707963 - acos(x)` |
| `atan(x)` s jedním parametrem | `atan(x, 1.0)` |
| `distance(a, b)` | `length(a - b)` |
| `reflect(d, n)` | `d - 2.0 * dot(d, n) * n` |
| `fwidth(x)` | `abs(dfdx_fine(x)) + abs(dfdy_fine(x))` |
| `mix(a, b, t)` a `clamp` s vektory a číslem | `mix(a, b, vec3(t))`, `clamp(v, vec3(0.0), vec3(1.0))` |
| `min` pro `uint`, `max` a `abs` pro `int` | `a if a < b else b` a podobně |
| `inverse(m)` a násobení matic | spočítat na CPU |
| `switch` | `if` a `else if` |
| enum | čísla `uint` a komentář s odkazem na enum v Odinu |

Přímou náhradu nemají `log` a `log2`, čtení zadané mip úrovně, čtení jednotlivých vzorků MSAA, poloha pixelu ve fragment
shaderu (kapitola 16 ji počítá z clip space), atomické operace, paměť sdílená skupinou vláken a čekání vláken na sebe
(kapitola 10).

## A.14 Výpis ze shaderu

Funkce `printf` vypíše hodnoty přímo ze shaderu:

```
printf("pixel % %, distance %", id.x, id.y, hit.distance);
```

Každá hodnota má v textu jeden znak `%` bez písmene. Vypsat jde `int`, `uint` a `float`, u vektorů jednotlivé složky.
Aspoň jedna hodnota je povinná, literál (`printf("%", 1)`) nestačí a samotné procento vypsat nejde.

Výpis obstarávají validační vrstvy a musí se zapnout:

```sh
VK_LAYER_PRINTF_ENABLE=1 VK_LAYER_PRINTF_TO_STDOUT=1 build/10_compute_shaders
```

> Takhle se jmenují proměnné v dnešních verzích validačních vrstev. Starší verze 1.3.275 z Ubuntu 24.04 potřebuje
> `VK_LAYER_ENABLES=VK_VALIDATION_FEATURE_ENABLE_DEBUG_PRINTF_EXT DEBUG_PRINTF_TO_STDOUT=1`.

Shader běží pro statisíce vláken a místo na výpis je omezené. Vypisujte proto jen z jednoho, třeba v podmínce
`if id.x == 100 && id.y == 100`.

## A.15 Když překlad selže

Chyby mají místo v souboru a ukázku řádku, většina je srozumitelná. Horší jsou tyhle:

| Hlášení | Obvyklá příčina |
|---|---|
| `Segmentation fault` | `++`, `--`, `%=`, `\|=` nebo jiný neznámý operátor, `&x` |
| `Can't access array element` a pak `Segmentation fault` | indexování vektoru nebo matice, `v[i]` |
| `Not implemented!` | vertex shader vrací `vec4 @position` místo struktury |
| `Type not supported for printf` | vektor, `bool` nebo literál v `printf` |
| `Incompatible types: 'uint' and 'bool'` | chybějící závorky, `flags & 1 == 1` |
| `Incompatible types: 'uvec2' and 'uvec2'` | bitová operace s vektory, umí ji jen čísla |
| `Incompatible types: 'mat4' and 'vec4'` | násobení dvou matic |
| `No matching overload found` | jiné typy argumentů, často číslo místo vektoru |
| `Ambiguous call` | samé celočíselné literály, `max(1, 2)` |

Když hlášení zní `GLSL parsing failed. This is a bug, please report.`, prošel shader kontrolou NOSL, ale neprošel
překladem GLSL. Pod hlášením je původní chyba a celý vygenerovaný GLSL. Vlastní jména v něm mají na konci podtržítko.
Příčinou bývá:

| Text v hlášení | Příčina |
|---|---|
| `argument cannot drop memory qualifier` | ukazatel ze struktury předaný přímo funkci (část A.9) |
| `must be qualified as flat` | celé číslo v `@io` bez `flat` |
| `'discard' : not supported in this stage`, `'dFdxFine'` | pomocná funkce jen pro fragment shader v souboru s jiným shaderem (část A.9) |
| `cannot convert from ... matrix of float` | násobení dvou matic |
| `'%' : wrong operand types` | zbytek po dělení desetinných čísel |
| `':' : wrong operand types` | podmíněný výraz s vektorem a číslem |
| `can't use with reference types` | porovnání ukazatelů |
| `unexpected IDENTIFIER` | pole pevné velikosti jinde než v lokální proměnné, ukazatel na ukazatel, číslo `0b101` |

Pokud v tabulkách příčinu nenajdete, zmenšujte shader, dokud chyba nezmizí. Opravy kompilátoru, které už v repozitáři
máme, jsou popsané v [zavislosti.md](../zavislosti.md).

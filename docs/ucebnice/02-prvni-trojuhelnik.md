# Kapitola 2: První trojúhelník a první shadery

V kapitole 1 jsme postavili kostru programu: okno, swapchain, smyčku snímků a render pass, který obrázek vyplní
barvou. Teď do render passu poprvé něco nakreslíme, a to trojúhelník. Trojúhelník je základní tvar, ze kterého
GPU skládá všechno ostatní, takže až ho zvládneme, máme v ruce princip veškerého kreslení.

K tomu potřebujeme dvě nové věci:

1. **shadery**, tedy malé programy, které běží na GPU. Napíšeme dva: **vertex shader**, který určí, kam na obrazovce
   padnou vrcholy trojúhelníku, a **fragment shader**, který spočítá barvu každého pixelu,
2. **data pro shadery** v paměti GPU: polohy a barvy vrcholů a pár dalších hodnot. Shader je dostane přes ukazatel.

Shadery budeme psát v jazyce **NOSL**, který vznikl spolu s no_gfx. V této kapitole se naučíme jeho základy.

Program najdete v `examples/02_first_triangle/`: kód pro CPU je v `main.odin`, shadery v `shaders/triangle.nosl`.
Přeložte a spusťte ho:

```sh
./build.sh
build/02_first_triangle
```

Otevře se okno s trojúhelníkem, jehož vrcholy jsou červený, zelený a modrý a barvy mezi nimi plynule přecházejí.
Klávesy 1, 2 a 3 přepínají, co kreslí fragment shader: interpolované barvy, vrstevnice a jednu barvu. Proč
vypadají právě takhle, vysvětlíme v části 2.6. Escape program ukončí.

![Tři režimy programu: interpolované barvy, vrstevnice, jedna barva](obrazky/02-rezimy.png)

## 2.1 Shader: program pro tisíce vláken

Připomeňme si z kapitoly 0, že GPU má tisíce jednoduchých vláken a že program pro GPU se nazývá **shader**. Shader
píšeme jako funkci, která zpracuje **jeden** prvek. GPU ji pak spustí pro mnoho prvků najednou, každé vlákno pro
jiný prvek.

Při kreslení trojúhelníků jsou to dva druhy prvků, a proto i dva shadery:

- **Vertex shader** dostane jeden vrchol a vrátí, kam na obrazovce tento vrchol padne. Pro trojúhelník běží třikrát.
- **Fragment shader** dostane jeden pixel trojúhelníku a vrátí jeho barvu. Náš trojúhelník pokrývá asi čtvrtinu
  okna. V okně 800 × 600 bodů na Retina displeji (1600 × 1200 pixelů) to je kolem 470 tisíc pixelů, a tedy
  470 tisíc spuštění fragment shaderu v každém snímku.

> Slovo *fragment* je přesnější než *pixel*. Fragment je kousek trojúhelníku o velikosti jednoho pixelu, který se
> teprve může stát pixelem obrázku. Když se třeba dva trojúhelníky překrývají, vzniknou na stejném místě dva
> fragmenty, ale výsledný pixel je jen jeden. Zatím kreslíme jediný trojúhelník, takže mezi fragmentem a pixelem
> nemusíme rozlišovat.

### Proč zvláštní jazyk

GPU nerozumí instrukcím procesoru, pro který překládá Odin. Každý výrobce GPU má navíc vlastní instrukční sadu,
kterou obvykle ani nezveřejňuje. Shader proto nejdřív přeložíme do **SPIR-V**. To je binární mezikód, kterému rozumí
každý ovladač Vulkanu. Ovladač pak za běhu programu přeloží SPIR-V do instrukcí konkrétního GPU.

Jazyk, ve kterém shader píšeme, si můžeme vybrat, pokud ho umíme přeložit do SPIR-V. My používáme NOSL, protože je
navržený přesně pro způsob, jakým no_gfx předává shaderům data: přes ukazatele. Kdo zná Odin, přečte ho skoro hned.

## 2.2 Cesta trojúhelníku od dat k pixelům

Než se pustíme do kódu, podívejme se na celou cestu, kterou trojúhelník urazí. Říká se jí **grafický řetězec**
(anglicky *graphics pipeline*):

![Cesta trojúhelníku od dat k pixelům](obrazky/02-graficky-retezec.svg)

1. **Data v paměti.** Náš program zapíše do paměti GPU tři vrcholy. Každý vrchol má polohu a barvu.
2. **Vertex shader** se spustí pro každý vrchol. Přečte si jeho data a vrátí polohu na obrazovce a hodnoty, které
   chce předat dál, u nás barvu.
3. **Rasterizace.** Z poloh tří vrcholů GPU zjistí, které pixely trojúhelník pokrývá. Tuto část neprogramujeme,
   GPU na ni má specializovaný hardware.
4. **Fragment shader** se spustí pro každý pokrytý pixel a vrátí jeho barvu.
5. Barva se zapíše do **attachmentu** render passu, u nás do obrázku swapchainu.

Vertex shader tedy rozhoduje **kde**, fragment shader **jakou barvou**. Postupně projdeme všechny kroky, ale nejdřív
musíme vědět, v jakých souřadnicích vertex shader polohu vrací.

## 2.3 Souřadnice NDC

Vertex shader nevrací polohu v pixelech. Vrací ji v **normalizovaných souřadnicích zařízení** (anglicky *normalized
device coordinates*, zkratka **NDC**). V nich má viditelná oblast v ose x i y rozsah od −1 do 1, ať je okno
jakkoli velké:

![Normalizované souřadnice zařízení](obrazky/02-ndc.svg)

- Bod (−1, −1) je levý horní roh, bod (1, 1) pravý dolní roh a (0, 0) je střed okna.
- Osa x roste doprava, osa y **dolů**. Pozor, v matematice jsme zvyklí na osu y nahoru. Ve Vulkanu míří dolů, stejně
  jako řádky obrázku, které se také číslují shora. Jiná API (OpenGL, Direct3D, Metal) to mají opačně, proto se
  v návodech z internetu občas setkáte s převrácenou osou y.
- Co je mimo rozsah −1 až 1, GPU ořízne a nekreslí. Trojúhelník, který z okna částečně vyčnívá, se nakreslí jen
  zčásti.

GPU pak NDC roztáhne na celou plochu, do které se kreslí: −1 v ose x odpovídá levému okraji, 1 pravému, a stejně
v ose y. Protože okno 800 × 600 je širší než vysoké, je jednotka v ose x delší než v ose y a trojúhelník je o něco
širší, než by měl být. Když okno roztáhnete, trojúhelník se roztáhne s ním. Jak to opravit, aby měl tvary vždy
správný poměr stran, ukážeme v kapitole 4.

Náš trojúhelník má vrcholy (0, −0,7) nahoře uprostřed, (−0,7; 0,7) vlevo dole a (0,7; 0,7) vpravo dole.

## 2.4 Jazyk NOSL

Otevřete soubor `examples/02_first_triangle/shaders/triangle.nosl`. Na první pohled vypadá jako Odin: struktury se
deklarují stejně, funkce také, jen se nepíše `proc`. Celý soubor obsahuje tři druhy věcí:

- **struktury** (`Vertex`, `Vert_Data`, `Vert_Output`, `Frag_Data`),
- **vstupní body** (anglicky *entry points*), tedy funkce, které GPU spouští: `vert` a `frag`,
- komentáře, stejně jako v Odinu uvozené `//`.

Než projdeme oba shadery, shrneme si, čím se NOSL od Odinu liší a co nového přináší.

### Syntaxe

Proměnné se deklarují jako v Odinu, ale **příkazy končí středníkem**:

```
vertex := data.verts[vert_id];
out: Vert_Output;
```

Proměnná deklarovaná bez počáteční hodnoty (`out: Vert_Output;`) je vynulovaná, stejně jako v Odinu. Podmínky
a cykly se píšou bez závorek kolem podmínky, cyklus `for` má podobu jako v jazyce C:

```
if lines.r < 0.08 || lines.g < 0.08
{
    return vec4(0.0, 0.0, 0.0, 1.0);
}

sum := 0.0;
for i := 0; i < 4; i += 1
{
    sum += float(i);
}
```

Operátory jsou obvyklé: `+ - * / %`, porovnání, logické `&& || !` a složené přiřazení `+= -= *= /=`. Operátory
`++` a `--` NOSL nemá. Pozor, kompilátor na `i++` neohlásí chybu, ale spadne (*segmentation fault*).

### Typy

| NOSL | Odin | Význam |
|---|---|---|
| `float` | `f32` | 32bitové desetinné číslo |
| `int`, `uint` | `i32`, `u32` | 32bitové celé číslo se znaménkem a bez znaménka |
| `bool` | `b32` | pravdivostní hodnota, v NOSL zabírá 4 bajty (odinovský `bool` jen 1) |
| `vec2`, `vec3`, `vec4` | `[2]f32`, `[3]f32`, `[4]f32` | vektor 2, 3 nebo 4 čísel `float` |
| `ivec2` … `ivec4`, `uvec2` … `uvec4` | `[2]i32` …, `[2]u32` … | vektory celých čísel |
| `mat2`, `mat3`, `mat4` | `matrix[2, 2]f32` … | matice, budeme je potřebovat od kapitoly 4 |
| `^T` | `^T` | ukazatel na `T` do paměti GPU |
| `[]T` | `[^]T` | ukazatel na pole prvků `T` neznámé délky v paměti GPU (viz část 2.5) |

Na GPU se počítá hlavně s 32bitovými čísly. Barvy, polohy i směry jsou desetinná čísla, a proto jsou nejčastějšími
typy `float` a vektory `vec2` až `vec4`.

### Vektory

S vektory se v shaderech pracuje neustále, a proto pro ně NOSL nabízí několik zkratek.

**Vytvoření.** Vektor se vytvoří zápisem typu jako funkce. Složky se dají skládat z menších vektorů:

```
a := vec3(1.0, 0.5, 0.0);        // tři čísla
b := vec4(a, 1.0);               // vec3 a jedno číslo = vec4
c := vec4(vertex.pos, 0.0, 1.0); // vec2 a dvě čísla = vec4
```

**Složky.** Ke složkám se přistupuje přes `.x .y .z .w`. Stejné složky mají i jména `.r .g .b .a`, která se hodí
pro barvy. Můžete vybrat i víc složek najednou, v libovolném pořadí, a dostanete menší vektor. Tomu se říká
**swizzle**:

```
p := vec4(1.0, 2.0, 3.0, 4.0);
p.x      // 1.0
p.xy     // vec2(1.0, 2.0)
p.zyx    // vec3(3.0, 2.0, 1.0)
p.rgb    // vec3(1.0, 2.0, 3.0), totéž co p.xyz
```

**Aritmetika** pracuje po složkách. Součet dvou vektorů sečte odpovídající složky, násobení vektoru číslem vynásobí
každou složku:

```
vec3(1.0, 2.0, 3.0) * 10.0                 // vec3(10.0, 20.0, 30.0)
vec3(1.0, 2.0, 3.0) + vec3(0.5, 0.5, 0.5)  // vec3(1.5, 2.5, 3.5)
```

Stejně fungují i vestavěné funkce. Například `fract(x)` vrátí desetinnou část čísla (`fract(2.3)` je `0.3`)
a u vektoru ji vrátí pro každou složku zvlášť. Dalšími funkcemi jsou třeba `sin`, `cos`, `sqrt`, `abs`, `min`, `max`,
`clamp` (omezení do rozsahu) nebo `mix` (lineární přechod mezi dvěma hodnotami). Postupně je poznáme a úplný seznam
je v [příloze A](priloha-a-nosl.md).

### Přísné typy

NOSL hlídá typy stejně přísně jako Odin. Literál `2` nebo `0.5` je **netypovaný** a přizpůsobí se tomu, s čím ho
použijete. Dvě proměnné různých typů ale spolu automaticky nezkombinujete:

```
i := 3;            // int
x := 2.0;          // float
y := x * 2;        // v pořádku, literál 2 se stane floatem
z := x * i;        // chyba: float a int
w := x * float(i); // v pořádku, převod je explicitní
u := 1.0 * 2;      // chyba: ani dva literály různého druhu spolu nejdou zkombinovat, pište 1.0 * 2.0
```

Převod se zapisuje jako volání typu, `float(i)`, stejně jako v Odinu.

### Vstupní body a atributy

Vstupní bod je funkce označená **direktivou** `#vertex` nebo `#fragment` (později přibude `#compute`). Tím
kompilátor ví, že jde o shader, a ne o obyčejnou pomocnou funkci.

Parametry vstupních bodů, jejich návratové hodnoty a položky výstupních struktur nesou **atributy** začínající `@`.
Atribut říká, odkud hodnota pochází nebo kam putuje. V této kapitole poznáme čtyři:

| Atribut | Význam |
|---|---|
| `@vert_id` | parametr vertex shaderu: číslo vrcholu, pro který shader běží |
| `@data` | parametr: ukazatel na data, která shaderu předal program |
| `@position` | výstup vertex shaderu: poloha vrcholu pro rasterizaci |
| `@io(N)` | hodnota předávaná z vertex shaderu do fragment shaderu, nebo výstup fragment shaderu do attachmentu |

## 2.5 Vertex shader

Teď už rozumíme všemu, co ve vertex shaderu je:

```
Vertex :: struct
{
    pos: vec2,
    color: vec3,
}

Vert_Data :: struct
{
    verts: []Vertex,
}

Vert_Output :: struct
{
    pos: vec4 @position,
    color: vec3 @io(0),
}

vert :: #vertex (vert_id: uint @vert_id, data: ^Vert_Data @data) -> Vert_Output
{
    vertex := data.verts[vert_id];

    out: Vert_Output;
    out.pos = vec4(vertex.pos, 0.0, 1.0);
    out.color = vertex.color;
    return out;
}
```

### Vstupy

Shader má dva parametry:

- `vert_id: uint @vert_id` je číslo vrcholu. Kreslíme tři vrcholy, takže GPU spustí shader třikrát, s `vert_id`
  rovným 0, 1 a 2. Všechna tři spuštění běží souběžně a nic o sobě nevědí.
- `data: ^Vert_Data @data` je ukazatel na data, která program předal kreslení (ukážeme v části 2.8). Jaká data
  to jsou, určuje struktura `Vert_Data`, kterou si napíšeme sami. no_gfx o ní nic neví, jen předá ukazatel.

K položce struktury přes ukazatel se přistupuje tečkou, bez explicitní dereference, stejně jako v Odinu:
`data.verts`. Ukazatel `^T` dovoluje data jen číst. Kdyby do nich shader měl zapisovat, musel by být typu `mut^ T`;
to budeme potřebovat až u compute shaderů.

### Pole bez délky

Položka `verts: []Vertex` vypadá jako odinovský slice, ale slice to není. Odpovídá odinovskému multi-pointeru
`[^]Vertex`: je to **jen ukazatel** na první prvek pole v paměti GPU, který se dá indexovat. Délku pole nezná,
a proto ani nekontroluje meze. `data.verts[vert_id]` přečte prvek na adrese
`verts + vert_id * velikost(Vertex)`, ať tam je cokoli. Kdybychom kreslili víc vrcholů, než kolik jich v poli je,
shader by četl paměť za koncem pole a dostali bychom nesmysly. Zda je index v mezích, musí pohlídat náš program.

První řádek shaderu si vrchol zkopíruje do proměnné, aby se k němu dál psalo kratší jméno:

```
vertex := data.verts[vert_id];
```

### Výstup

Vertex shader vrací strukturu `Vert_Output`. Na jejím jménu ani na jménech položek nezáleží, důležité jsou atributy:

- `pos: vec4 @position` je poloha vrcholu. Podle ní GPU v dalším kroku zjistí, které pixely trojúhelník pokrývá.
  Bez ní by kreslení nemělo smysl, a proto ji musí mít každý vertex shader.
- `color: vec3 @io(0)` je hodnota, kterou vertex shader posílá fragment shaderu. Číslo v závorce je číslo „přihrádky",
  kterou hodnota putuje. Když přidáme další hodnoty, dostanou `@io(1)`, `@io(2)` a tak dále.

Poloha je `vec4`, i když kreslíme ve 2D. Složky x a y jsou souřadnice NDC z části 2.3. Složka z je hloubka, podle
které se v 3D rozhoduje, co je vpředu a co vzadu; zatím ji necháváme 0. Poslední složka w je pomocná a souvisí
s perspektivou. Pro 2D ji nastavíme na 1. Obě vysvětlíme v kapitole 6.

```
out.pos = vec4(vertex.pos, 0.0, 1.0);
out.color = vertex.color;
```

Náš vertex shader tedy polohu nijak nemění, jen ji doplní na `vec4`. Vrcholy už máme v paměti rovnou v NDC. Až budeme
chtít tvary posouvat, otáčet nebo zvětšovat, bude to práce právě pro vertex shader (kapitola 4).

## 2.6 Rasterizace a interpolace

Po vertex shaderu zná GPU polohy všech tří vrcholů a pustí se do **rasterizace**. Pro každý pixel zjistí, jestli jeho
**střed** leží uvnitř trojúhelníku. Pokud ano, vznikne fragment a pro něj se spustí fragment shader:

![Rasterizace a interpolace](obrazky/02-rasterizace.svg)

Fragment shader ale potřebuje víc než jen vědět, že pixel patří trojúhelníku. Potřebuje hodnoty, které vertex shader
vrátil v `@io`, u nás barvu. Jenže vertex shader vrátil barvu jen pro tři vrcholy, kdežto pixelů jsou statisíce.
GPU proto hodnoty **interpoluje**: každému fragmentu spočítá vážený průměr hodnot ze tří vrcholů.

Váhy závisí na tom, jak blízko je pixel ke kterému vrcholu. Spojíme-li pixel s vrcholy, rozdělí se trojúhelník na tři
menší. **Váha vrcholu je podíl plochy malého trojúhelníku, který leží naproti tomuto vrcholu**, na ploše celého
trojúhelníku. V obrázku vpravo má červený vrchol váhu odpovídající ploše červeného trojúhelníku dole. Čím blíž je
pixel k vrcholu, tím větší je protější trojúhelník, a tedy i váha. Váhy jsou vždy nezáporné a jejich součet je 1:

- pixel přesně ve vrcholu má váhu 1 pro tento vrchol a 0 pro ostatní,
- pixel uprostřed hrany má váhy ½ a ½ pro vrcholy na jejích koncích a 0 pro protější vrchol,
- pixel v těžišti má všechny tři váhy rovné ⅓.

Interpolovaná barva je pak `váha₀ · barva₀ + váha₁ · barva₁ + váha₂ · barva₂`. Takhle GPU interpoluje každou
hodnotu s atributem `@io`, ať je to barva, nebo cokoli jiného. Polohu `@position` fragment shader nedostane, tu
potřebovala jen rasterizace.

> Těmto vahám se říká **barycentrické souřadnice**. Na GPU je interpolace o něco složitější: ve 3D bere ohled na
> perspektivu, aby se třeba textura na šikmé podlaze nedeformovala. Ve 2D, kde je w vždy 1, je to přesně vážený
> průměr, jak jsme ho popsali.

## 2.7 Fragment shader

```
Frag_Data :: struct
{
    mode: uint,
    solid_color: vec3,
}

frag :: #fragment (input: Vert_Output, data: ^Frag_Data @data) -> vec4 @io(0)
{
    if data.mode == 1
    {
        lines := fract(input.color * 10.0);
        if lines.r < 0.08 || lines.g < 0.08 || lines.b < 0.08
        {
            return vec4(0.0, 0.0, 0.0, 1.0);
        }
    }
    else if data.mode == 2
    {
        return vec4(data.solid_color, 1.0);
    }

    return vec4(input.color, 1.0);
}
```

### Vstupy a výstup

Parametr `input: Vert_Output` je vstup z rasterizace. Je to stejná struktura, kterou vrací vertex shader, ale
v položkách s `@io` jsou interpolované hodnoty pro tento fragment. Díky tomu, že oba shadery sdílejí jednu
strukturu, nemůže se stát, že by si vertex shader a fragment shader přihrádky `@io` očíslovaly různě.

Druhý parametr `data: ^Frag_Data @data` je ukazatel na data fragment shaderu. Fragment shader má vlastní data,
oddělená od dat vertex shaderu. Program pro ně předává zvláštní ukazatel.

Návratová hodnota `vec4 @io(0)` je barva fragmentu, která se zapíše do barevného attachmentu číslo 0. Render pass
jich může mít víc, pak by fragment shader vracel strukturu s `@io(0)`, `@io(1)` a tak dále (kapitola 16). Barva je
RGBA jako v kapitole 1, takže interpolovanou barvu `vec3` doplníme alfou 1.

### Tři režimy

Jaký režim kreslit, říká položka `data.mode`:

- **0: interpolované barvy.** Shader vrátí `input.color`. Vidíme, jak GPU barvy vrcholů mezi sebou plynule
  interpoluje: v rozích čistá červená, zelená a modrá, uprostřed jejich směs.
- **1: vrstevnice.** Barvy vrcholů jsou čistá červená (1, 0, 0), zelená (0, 1, 0) a modrá (0, 0, 1). Interpolovaná
  barva je proto rovnou trojice vah: složka r je váha červeného vrcholu, g zeleného a b modrého. Shader každou váhu
  vynásobí deseti a vezme desetinnou část. Ta je blízko nuly, když je váha blízko 0; 0,1; 0,2; … ; 1. Na takových
  místech vrátí černou. Vzniknou tři soustavy čar a každá je rovnoběžná s jednou hranou trojúhelníku, s pravidelnými
  rozestupy.

  Vezměme třeba váhu červeného (horního) vrcholu. Ve vrcholu je 1, na protější spodní hraně 0 a její čáry jsou
  vodorovné. Když jdeme vodorovně podél čáry, váha se nemění: na celé prostřední čáře je 0,5. Když jdeme svisle napříč
  čarami, mění se rovnoměrně, stejný kus cesty znamená vždy stejnou změnu. Plyne to z toho, že váha je plocha
  trojúhelníku, který má za základnu spodní hranu a třetí vrchol v pixelu. Základna je pořád stejná, takže plocha závisí
  jen na výšce pixelu nad ní. Takové změně říkáme **lineární**. Pro zbylé dva vrcholy platí totéž vůči jejich protějším
  hranám.
- **2: jedna barva.** Shader vrátí `data.solid_color`, tedy stejnou hodnotu pro všechny fragmenty. Ta nepochází
  z vrcholů, ale přímo z dat fragment shaderu.

Možná vás zarazí `if` ve fragment shaderu, když jsme v kapitole 0 říkali, že větvení je na GPU drahé. Drahé je, když
se vlákna jedné skupiny rozejdou do různých větví. Hodnota `data.mode` je ale při jednom kreslení pro všechny
fragmenty stejná, takže všechna vlákna jdou stejnou větví a `if` nic nestojí. Podmínka vrstevnic se naopak mezi
sousedními pixely liší, ale obě její větve jsou tak krátké, že na tom nezáleží.

## 2.8 Data pro shadery

Přesuňme se do `main.odin`. Shadery čtou data přes ukazatele, a tak musíme data nejdřív připravit v paměti, kterou
GPU vidí.

### Struktury na obou stranách

Program potřebuje stejné struktury jako shader, tentokrát v Odinu:

```odin
Vertex :: struct {
    pos: [2]f32,
    color: [3]f32,
}

Vert_Data :: struct {
    verts: rawptr,
}

Frag_Data :: struct {
    mode: Mode,
    solid_color: [3]f32,
}
```

Shader i program se musí shodnout na tom, kde ve struktuře která položka leží, jinak by shader četl data ze
špatných míst. Nic to za nás nekontroluje, a proto platí jednoduché pravidlo: **položky musí být ve stejném pořadí
a se stejnými velikostmi**. Typy si odpovídají podle tabulky z části 2.4: `vec2` je `[2]f32`, `uint` je `u32`
a `[]Vertex` je multi-pointer `[^]Vertex`.

V Odinu ale položku `verts` deklarujeme jako `rawptr`, ne jako `[^]Vertex`. Je v ní totiž adresa, jak ji vidí GPU,
a ta na CPU obecně neukazuje na naše vrcholy (proč, uvidíme za chvíli u `gpu.mem_alloc`). Kdyby měla typ
`[^]Vertex`, svádělo by to k tomu ji v programu indexovat. Typ `rawptr` dává najevo, že jde jen o hodnotu, kterou
předáváme GPU. Na rozložení struktury to nic nemění, oba typy zabírají 8 bajtů. Ze stejného důvodu by i ukazatel
`^T` z NOSL byl ve struktuře v Odinu `rawptr`.

NOSL ukládá položky struktur stejně jako Odin: každá položka je zarovnaná podle velikosti čísel, ze kterých se skládá.
`vec3` tedy zabírá 12 bajtů a začíná na adrese dělitelné 4, přesně jako `[3]f32`. Ukazatele a pole zabírají 8 bajtů.

Pozor na dvě výjimky:

- `bool` zabírá v NOSL 4 bajty, v Odinu jen 1. Ve sdílených strukturách proto v Odinu používejte `b32`.
- Matice `mat2` a `mat4` zarovnává NOSL na 4 bajty, ale Odin zarovnává `matrix[2, 2]f32` na 8 a `matrix[4, 4]f32` na
  16 bajtů. Odin tak může před matici vložit výplň, o které shader neví. Matice `mat3` tento problém nemá. Vrátíme se
  k tomu v kapitole 6, kde budeme `mat4` potřebovat.

> V jiných shaderových jazycích to tak být nemusí. Třeba v GLSL se dodnes používají pravidla, podle kterých `vec3`
> zabírá ve struktuře 16 bajtů, a program pak musí do struktur vkládat výplň. Kdybyste někdy četli cizí shadery,
> mějte to na paměti.

Položka `mode` je v Odinu enum s typem `u32`:

```odin
Mode :: enum u32 {
    Interpolated_Colors = 0,
    Contour_Lines = 1,
    Solid_Color = 2,
}
```

Shader o tomto enumu nic neví a porovnává `mode` s čísly. Hodnoty enumu proto píšeme explicitně, aby bylo vidět, že
se musí shodovat s čísly v shaderu.

### Paměť pro vrcholy

```odin
verts := gpu.mem_alloc(Vertex, 3)
defer gpu.mem_free(verts)
verts.cpu[0] = {pos = {0, -0.7}, color = {1, 0, 0}}
verts.cpu[1] = {pos = {-0.7, 0.7}, color = {0, 1, 0}}
verts.cpu[2] = {pos = {0.7, 0.7}, color = {0, 0, 1}}
```

`gpu.mem_alloc(Vertex, 3)` alokuje paměť pro tři vrcholy a vrátí strukturu `gpu.slice_t(Vertex)` se dvěma pohledy
na tutéž paměť:

- `verts.cpu` je obyčejný odinovský slice `[]Vertex`. Přes něj do paměti zapisuje náš program.
- `verts.gpu.ptr` je adresa stejné paměti, jak ji vidí GPU. Tu předáme shaderu.

Proč dvě adresy? CPU a GPU mají každé vlastní převod adres na fyzickou paměť, takže stejný bajt může mít pro každé
z nich jinou adresu. no_gfx nám dá obě.

Paměť s výchozím typem (`gpu.Memory.Default`) je přístupná z CPU i z GPU, a proto do ní můžeme rovnou zapisovat.
Na MacBooku sdílejí CPU a GPU jednu fyzickou paměť, takže je to stejně rychlé jako jakákoli jiná paměť. Na počítači
se samostatnou grafickou kartou je to složitější. Jaké další typy paměti existují, kde leží a kdy který použít,
probereme v kapitole 3. Pro tři vrcholy na tom nezáleží.

Vrcholy zapíšeme jednou před smyčkou snímků a pak už je neměníme.

### Data vertex shaderu

```odin
vert_data := gpu.mem_alloc(Vert_Data)
defer gpu.mem_free(vert_data)
vert_data.cpu.verts = verts.gpu.ptr
```

`gpu.mem_alloc(Vert_Data)` bez počtu alokuje jedinou strukturu a vrátí `gpu.ptr_t(Vert_Data)`. Ten má opět dvě
části: `vert_data.cpu` je odinovský ukazatel `^Vert_Data` a `vert_data.gpu` adresa pro GPU. Do struktury uložíme
adresu pole vrcholů. Shader pak dostane ukazatel na `Vert_Data` a přes něj najde i vrcholy.

Na tomto postupu stojí celé no_gfx: shader dostane jeden ukazatel a všechno ostatní si najde přes něj. Struktura
dat může obsahovat čísla, vektory, matice i další ukazatele, a tak shaderu můžeme předat libovolně složitá data.

### Data fragment shaderu

```odin
frag_datas: [Mode]gpu.ptr_t(Frag_Data)
for &frag_data, mode in frag_datas {
    frag_data = gpu.mem_alloc(Frag_Data)
    frag_data.cpu^ = {mode = mode, solid_color = {1, 0.6, 0.1}}
}
defer for frag_data in frag_datas {
    gpu.mem_free(frag_data)
}
```

Pro každý režim alokujeme jednu strukturu `Frag_Data` a uložíme je do pole indexovaného enumem `Mode`. Když uživatel
stiskne klávesu, nic v paměti GPU nepřepisujeme, jen při kreslení předáme jiný ukazatel.

Proč ne jedna struktura, ve které bychom při stisku klávesy přepsali `mode`? Vzpomeňte si na snímky v letu
z kapitoly 1. Když CPU připravuje snímek N, GPU možná ještě kreslí snímek N − 1 a čte přitom jeho data. Kdybychom
data přepsali, mohl by starší snímek dostat napůl nová data. U jednoho čísla by se nic hrozného nestalo, ale u větších
dat by to vedlo k těžko hledaným chybám. Ukazatel předaný kreslení se naproti tomu zapíše přímo do command bufferu,
takže každý snímek má vlastní. Jak správně měnit data každý snímek, ukáže kapitola 3.

`defer for` uvolní všechny struktury na konci programu, po `gpu.wait_idle()`. Pořadí `defer` zajistí, že se paměť
uvolní dřív než celé no_gfx v `gpu.cleanup()`.

## 2.9 Shadery v programu

### Od NOSL k SPIR-V

Shadery překládá `build.sh` ještě před překladem programů v Odinu. Pro náš shader spustí:

```sh
build/nosl examples/02_first_triangle/shaders/triangle.nosl -out:examples/02_first_triangle/shaders/triangle.spv
```

`build/nosl` je kompilátor NOSL z no_gfx (build skript ho přeloží jako první). Z každého vstupního bodu v souboru
vyrobí samostatný soubor SPIR-V a pojmenuje ho podle jména vstupního bodu: z `vert` vznikne `triangle.vert.spv`
a z `frag` vznikne `triangle.frag.spv`. Proto se vstupní body jmenují právě takhle.

Uvnitř kompilátor NOSL nejdřív přeloží shader do staršího jazyka **GLSL** a ten pak knihovna glslang přeloží do
SPIR-V. Pokud vás zajímá, jak takový GLSL vypadá, přidejte k příkazu přepínač `-print-glsl`. Uvidíte, kolik kódu
navíc by bylo potřeba napsat bez NOSL.

Když shader obsahuje chybu, kompilátor ji ohlásí s číslem řádku a sloupce a build skončí. Kdybychom třeba ve vertex
shaderu zapomněli polohu doplnit na `vec4` a napsali `out.pos = vertex.pos;`, dostaneme:

```
examples/02_first_triangle/shaders/triangle.nosl(30:13): Error: Incompatible types: 'vec4' and 'vec2'
	out.pos = vertex.pos;
	        ^
```

### Načtení shaderů

```odin
vert_shader := gpu.shader_create(#load("shaders/triangle.vert.spv", []u32), .Vertex)
defer gpu.shader_destroy(vert_shader)
frag_shader := gpu.shader_create(#load("shaders/triangle.frag.spv", []u32), .Fragment)
defer gpu.shader_destroy(frag_shader)
```

Direktiva Odinu `#load` vloží obsah souboru přímo do spustitelného souboru při překladu, jako pole čísel `u32`
(SPIR-V se skládá z 32bitových slov). Program pak nemusí za běhu hledat soubory se shadery. Má to jeden důsledek:
po změně shaderu je potřeba přeložit znovu i program. `./build.sh` dělá obojí.

`gpu.shader_create` předá SPIR-V ovladači, ten ho přeloží do instrukcí GPU a vrátí shader, který můžeme použít při
kreslení. Druhý parametr říká, jestli jde o vertex, nebo fragment shader.

### Kreslení

Uvnitř render passu přibyly dva řádky:

```odin
gpu.cmd_set_shaders(cmd_buf, vert_shader, frag_shader)
gpu.cmd_draw(cmd_buf, vert_data, frag_datas[mode], 3)
```

`gpu.cmd_set_shaders` určí, které shadery použijí všechna následující kreslení. Shadery se dají mezi kresleními
měnit, takže jeden render pass může kreslit různé věci různými shadery.

`gpu.cmd_draw` je samotné kreslení. Parametry jsou:

- ukazatel na data vertex shaderu, který shader dostane v parametru s `@data`,
- ukazatel na data fragment shaderu, opět pro parametr s `@data`,
- počet vrcholů, tedy kolikrát se spustí vertex shader.

Funkce chce ukazatele typu `gpu.gpuptr`, ale můžeme jí předat přímo `vert_data` typu `gpu.ptr_t(Vert_Data)`, protože
ten obsahuje `using gpu: gpuptr`. Pokud shader žádná data nepotřebuje, předá se prázdný ukazatel `{}`.

GPU skládá trojúhelníky z vrcholů postupně: vrcholy 0, 1, 2 tvoří první trojúhelník, 3, 4, 5 druhý a tak dále. Se
třemi vrcholy tedy kreslíme jeden trojúhelník. Tomuto způsobu se říká *triangle list* a je výchozí. Kdybychom chtěli
jiný, nastavili bychom ho funkcí `gpu.cmd_set_raster_state`.

> **Co tu chybí oproti jiným API.** Ve Vulkanu, Metalu nebo DirectX 12 by bylo potřeba předem vytvořit *pipeline
> objekt*, ve kterém jsou shadery „zapečené" dohromady se všemi nastaveními, a popsat v něm formát vrcholů (*vertex
> input layout*), aby je hardware uměl načíst. Data shaderu by se předávala přes *descriptor sety* nebo zvláštní
> *vertex buffery*. V no_gfx shader čte vrcholy sám přes ukazatel jako obyčejné pole a nastavení se mění jednotlivými
> příkazy, kdykoli je potřeba.

## 2.10 Orientace trojúhelníku

Zbývá jedna věc, kterou je dobré znát dřív, než se vám trojúhelník záhadně ztratí. Záleží na tom, v jakém pořadí
vrcholy zadáme:

![Orientace trojúhelníku](obrazky/02-orientace.svg)

Když vrcholy na obrazovce obíhají **proti směru hodinových ručiček**, díváme se na **přední stranu** trojúhelníku.
Když **po směru**, díváme se na **zadní stranu** a GPU takový trojúhelník ve výchozím nastavení vůbec nenakreslí.
Tomu se říká **odstraňování odvrácených stran** (anglicky *back-face culling*).

Proč by to někdo chtěl? Ve 3D se tělesa skládají z trojúhelníků, které tvoří uzavřený povrch, třeba krychle. Když
krychli otočíme, trojúhelníky na odvrácené straně se na obrazovce „převrátí" a jejich vrcholy začnou obíhat opačně.
Tyto trojúhelníky stejně nejsou vidět, protože je zakrývá přední strana. GPU je díky orientaci pozná a zahodí ještě
před rasterizací, čímž ušetří zhruba polovinu práce. Využijeme to v kapitole 6.

Náš trojúhelník má vrcholy v pořadí horní, levý dolní, pravý dolní, tedy proti směru hodinových ručiček, jak je
vidíme na obrazovce. Když dva vrcholy prohodíte, trojúhelník zmizí. Odstraňování odvrácených stran se dá vypnout:

```odin
gpu.cmd_set_raster_state(cmd_buf, {cull_mode = .None})
```

Výchozí nastavení (`cull_mode = .Cull_CW`, tedy zahazovat trojúhelníky obíhající po směru hodinových ručiček) platí
od začátku každého render passu. Stejně tak se na začátku render passu nastaví i další výchozí hodnoty, třeba že se
kreslí do celé plochy attachmentu.

## Shrnutí

Kreslení trojúhelníku v no_gfx probíhá takto:

```mermaid
flowchart TB
    subgraph start["před smyčkou (CPU)"]
        A["shader_create: SPIR-V → shader"] --> B["mem_alloc: paměť pro vrcholy a data,<br/>zápis přes .cpu"]
    end
    subgraph frame["každý snímek (zápis do command bufferu)"]
        C["cmd_set_shaders"] --> D["cmd_draw(vert_data, frag_data, 3)"]
    end
    subgraph gpu["GPU"]
        E["vertex shader ×3:<br/>data.verts[vert_id] → @position, @io"] --> F["rasterizace a interpolace @io"]
        F --> G["fragment shader pro každý pixel:<br/>→ barva do @io(0)"]
    end
    start --> frame --> gpu
```

Kostra programu z kapitoly 1 se nezměnila. Přibyly shadery, data v paměti GPU a dva příkazy uvnitř render passu.

## Pojmy z této kapitoly

| Pojem | Význam |
|---|---|
| shader | program pro GPU, píše se jako funkce pro jeden prvek a GPU ji spouští pro mnoho prvků souběžně |
| vertex shader | shader, který běží pro každý vrchol a vrací jeho polohu a hodnoty pro fragment shader |
| fragment shader | shader, který běží pro každý fragment (pixel) trojúhelníku a vrací jeho barvu |
| fragment | kousek trojúhelníku o velikosti jednoho pixelu |
| grafický řetězec | posloupnost kroků od vrcholů k pixelům: vertex shader, rasterizace, fragment shader |
| rasterizace | zjištění, které pixely trojúhelník pokrývá |
| NDC | normalizované souřadnice zařízení, viditelná oblast je −1 až 1 v x i y, y roste dolů |
| interpolace | výpočet hodnot pro každý fragment jako váženého průměru hodnot ze tří vrcholů |
| barycentrické souřadnice | váhy vrcholů pro daný bod trojúhelníku, nezáporné a se součtem 1 |
| NOSL | jazyk shaderů z no_gfx, podobný Odinu, data dostává přes ukazatele |
| SPIR-V | binární mezikód shaderů, který ovladač Vulkanu přeloží pro konkrétní GPU |
| vstupní bod | funkce v shaderu, kterou spouští GPU, v NOSL označená `#vertex`, `#fragment` nebo `#compute` |
| atribut | značka `@…` u parametru nebo výstupu shaderu, která říká, odkud hodnota pochází nebo kam jde |
| swizzle | výběr složek vektoru, třeba `v.xy` nebo `c.rgb` |
| orientace trojúhelníku | zda vrcholy na obrazovce obíhají proti směru, nebo po směru hodinových ručiček |
| back-face culling | odstraňování odvrácených stran: GPU nekreslí trojúhelníky, na které se díváme zezadu |

## Co si vyzkoušet

Po každé změně shaderu i programu stačí znovu spustit `./build.sh`.

1. Změňte barvy vrcholů v `main.odin`, třeba na žlutou, azurovou a purpurovou. Jak teď vypadá režim vrstevnic a proč?
   (Nápověda: vrstevnice kreslí váhy podle složek interpolované barvy.)
2. Posuňte jeden vrchol mimo rozsah −1 až 1, třeba na (0, −1,5). Co se stane s částí trojúhelníku mimo okno?
3. Roztáhněte okno do šířky a do výšky. Co se děje s trojúhelníkem? Ve kterém poměru stran okna je rovnostranný?
4. Prohoďte v `main.odin` vrcholy 1 a 2. Trojúhelník zmizí. Pak před `gpu.cmd_draw` přidejte
   `gpu.cmd_set_raster_state(cmd_buf, {cull_mode = .None})` a ověřte, že se zase objeví.
5. Ve struktuře `Vert_Output` změňte `@io(0)` na `@io(0, flat)`. Tím interpolaci vypnete a celý trojúhelník dostane
   hodnotu z jednoho vrcholu. Ze kterého? Zkuste vrcholy v poli zrotovat (0 → 1 → 2 → 0) a pozorujte, co se změní.
6. Ve vertex shaderu vynásobte polohu: `out.pos = vec4(vertex.pos * 0.5, 0.0, 1.0);`. Pak zkuste
   `vertex.pos.yx` místo `vertex.pos`. Co dělají tyto úpravy s trojúhelníkem a proč na pořadí vrcholů v druhém
   případě záleží? (Nápověda: část 2.10.)
7. Přidejte čtvrtý režim na klávese 4, ve kterém fragment shader vrátí barvu převedenou na odstíny šedi: průměr
   složek r, g a b ve všech třech složkách. Nezapomeňte rozšířit enum `Mode` i `Mode_Names`.
8. Nakreslete dva trojúhelníky: alokujte šest vrcholů, doplňte souřadnice druhého trojúhelníku (pozor na orientaci)
   a v `gpu.cmd_draw` kreslete 6 vrcholů.
9. Udělejte schválně chybu v shaderu (například vynásobte `float` a `int`) a přečtěte si hlášení kompilátoru. Pak
   spusťte kompilátor ručně s `-print-glsl` a podívejte se, jak vypadá vygenerovaný GLSL.

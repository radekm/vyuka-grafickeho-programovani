# Kapitola 4: 2D transformace

V kapitole 3 jsme tvar trojúhelníku umisťovali do okna vzorcem `vertex.pos * scale + offset`: zmenšit a posunout.
To stačilo na kruh trojúhelníků, ale mělo to dvě vady. Trojúhelníky se neuměly otáčet a kruh v okně byl ve
skutečnosti elipsa, protože okno je širší než vyšší.

V této kapitole proto zavedeme nástroj, který grafika používá na všechno, co se týká polohy: **matice**. Jedna
matice 3×3 umí tvar posunout, otočit i zvětšit, matice se dají skládat a jednou maticí opravíme i poměr stran okna.
Poznáme body a vektory, souřadnicové soustavy, tři základní transformace a homogenní souřadnice a naučíme se matice
předávat shaderu.

Program najdete v `examples/04_2d_transformations/`: kód pro CPU je v `main.odin`, shadery v `shaders/scene.nosl`.
Přeložte a spusťte ho:

```sh
./build.sh
build/04_2d_transformations
```

Otevře se okno s malou sluneční soustavou. Žluté slunce uprostřed se pomalu otáčí, modrá planeta obíhá kolem slunce
po šedé dráze a otáčí se kolem své osy a kolem planety obíhá šedý měsíc. Všechna tělesa jsou čtverce. Jejich horní
hrana je světlejší, aby bylo vidět, jak jsou natočené. Zkuste měnit velikost okna: kruhová dráha zůstane kruhová
a celá soustava se vždy vejde.

Klávesa 2 vypne korekci poměru stran (prostřední obrázek): z dráhy je elipsa a ze čtverců kosodélníky. Klávesa 3
prohodí pořadí dvou matic u oběžné dráhy planety (vpravo): planeta přestane obíhat a jen se točí na místě. Obě chyby
vysvětlíme. Klávesa 1 vrátí správný režim, mezerník pozastaví animaci, Escape program ukončí.

![Správný režim, režim bez korekce poměru stran a režim s prohozenými maticemi](obrazky/04-rezimy.png)

## 4.1 Body a vektory

V grafice pracujeme se dvěma druhy dvojic čísel, které se zapisují stejně, ale znamenají něco jiného:

- **bod** je poloha, třeba vrchol čtverce nebo střed planety,
- **vektor** je posun nebo směr, šipka, která neříká kde, ale kam a jak daleko.

Rozdíl je vidět na tom, co s nimi dává smysl dělat. Bod plus vektor je bod (posuneme polohu). Bod minus bod je
vektor (šipka z jednoho bodu do druhého). Vektory můžeme sčítat a násobit číslem, třeba vektor dvakrát delší. Sečíst
dva body ale smysl nedává: co by byl součet Prahy a Brna?

V Odinu pro obojí používáme pole `[2]f32`, se kterými Odin umí počítat po složkách: `a + b` sečte odpovídající
složky, `2 * a` vynásobí obě složky. V programu to využíváme při stavbě prstence:

```odin
outer0 := [2]f32{math.cos(a0), math.sin(a0)}
inner0 := (1 - Ring_Width) * outer0
```

V NOSL tomu odpovídá typ `vec2`, se kterým jsme se setkali už v kapitole 2. Rozdíl mezi bodem a vektorem si zatím jen
zapamatujte. Brzy uvidíme, že ho matice umí rozlišit.

## 4.2 Souřadnicové soustavy

Čtverec, ze kterého jsou všechna tělesa, zapíšeme jen jednou: vrcholy od −1 do 1 kolem počátku. To jsou **souřadnice
modelu** (anglicky *model space* nebo *local space*): souřadnice, ve kterých je tvar navržený, bez ohledu na to, kde
bude ve scéně.

Tělesa pak rozmístíme ve **světě** (*world space*). To je souřadnicová soustava celé scény: slunce je v počátku,
planeta ve vzdálenosti 0,6 od něj a tak dále. Jednotky si volíme sami, tady má dráha planety poloměr 0,6 „jednotky
světa". Osa y ve světě míří **nahoru**, jak jsme zvyklí z matematiky.

Nakonec musí každý vrchol skončit v **NDC**, protože právě ty čeká GPU na výstupu vertex shaderu (kapitola 2): od −1 do
1 v obou osách a osa y dolů.

![Model → svět → NDC](obrazky/04-soustavy.svg)

**Transformace** je předpis, který bod z jedné soustavy převede do jiné. Program jich má dva druhy:

- **model** převádí ze souřadnic modelu do světa. Pro každé těleso je jiná: slunce je velké a v počátku, planeta malá
  a na oběžné dráze.
- **world_to_ndc** převádí ze světa do NDC. Je stejná pro celý snímek a stará se o převrácení osy y a o poměr stran
  okna (část 4.8).

Obě budou matice 3×3. Jak takové matice vypadají, si teď odvodíme.

## 4.3 Tři základní transformace

Skoro všechno, co s tělesy ve 2D děláme, se dá složit ze tří transformací: změny měřítka, otočení a posunu.

![Změna měřítka, otočení a posun čtverce](obrazky/04-zakladni-transformace.svg)

### Změna měřítka

Změna měřítka vynásobí každou složku bodu číslem: `(x, y) → (sx · x, sy · y)`. Když jsou obě čísla stejná, tvar se
zvětší nebo zmenší a zůstane podobný (čtverec zůstane čtvercem). Když se liší, tvar se roztáhne v jedné ose. Záporné
číslo tvar převrátí jako zrcadlo.

Zapsáno maticí 2×2 a bodem jako sloupcem:

```
┌        ┐ ┌   ┐   ┌        ┐
│ sx   0 │ │ x │   │ sx · x │
│  0  sy │ │ y │ = │ sy · y │
└        ┘ └   ┘   └        ┘
```

Bod píšeme jako **sloupcový vektor** a matici nalevo od něj. Tuto dohodu dodržuje Odin, NOSL i většina literatury.

### Otočení

U otočení není vzorec tak zřejmý, odvodíme si ho. Pomůže nám jedno pozorování o maticích. Každý vektor `(x, y)` se dá
napsat jako `x · (1, 0) + y · (0, 1)`. Vynásobíme-li ho maticí, dostaneme

```
M · (x, y) = x · (první sloupec M) + y · (druhý sloupec M)
```

protože první sloupec je právě `M · (1, 0)` a druhý `M · (0, 1)`. Zkuste si to roznásobit. Plyne z toho užitečné
pravidlo: **sloupce matice jsou obrazy základních vektorů** `(1, 0)` a `(0, 1)`. Matici transformace tedy sestavíme
tak, že si rozmyslíme, kam se posunou tyto dva vektory.

Otočení o úhel α proti směru hodinových ručiček posune vektor `(1, 0)` po jednotkové kružnici do bodu
`(cos α, sin α)`. Vektor `(0, 1)` je o čtvrt otáčky dál, a skončí proto v `(−sin α, cos α)`:

![Otočení základních vektorů o úhel α](obrazky/04-otoceni.svg)

Tyto dva vektory jsou sloupce matice otočení:

```
       ┌               ┐
       │ cos α  −sin α │
R(α) = │ sin α   cos α │
       └               ┘
```

Ověřme si to na otočení o 90°: cos 90° = 0, sin 90° = 1, takže `R · (1, 0) = (0, 1)`. Šipka doprava se otočila nahoru,
tedy opravdu proti směru hodinových ručiček. To platí ale jen tehdy, když osa y míří nahoru. V NDC, kde míří dolů,
by se stejná matice otáčela po směru hodinových ručiček. I proto ve světě používáme osu y nahoru.

Důležité je, že takto otáčíme **kolem počátku**. Bod, který leží v počátku, zůstane na místě, a čím dál je bod od
počátku, tím delší oblouk opíše. Změna měřítka také probíhá vzhledem k počátku. Proto jsou tvary v souřadnicích
modelu kolem bodu (0, 0): otočí se kolem svého středu.

### Posun

Posun o vektor `(tx, ty)` přičte k bodu konstantu: `(x, y) → (x + tx, y + ty)`. A tady matice 2×2 narazí. Každá
matice 2×2 převede bod (0, 0) zase na (0, 0), protože `M · (0, 0) = (0, 0)`, ať jsou v matici jakákoli čísla. Posun
ale počátek posunout musí.

Mohli bychom posun držet zvlášť, jako jsme to dělali v kapitole 3 s `offset`. Pak by ale každá transformace byla
dvojice „matice a vektor" a skládání by bylo zbytečně složité. Grafika místo toho používá jednoduchý trik.

## 4.4 Homogenní souřadnice

Přidáme každému bodu třetí složku, která je vždy 1: bod `(x, y)` zapíšeme jako `(x, y, 1)`. Takovým souřadnicím se
říká **homogenní souřadnice**. Matice je teď 3×3 a posun se vejde do jejího posledního sloupce:

![Posun maticí 3×3 v homogenních souřadnicích](obrazky/04-homogenni.svg)

Roznásobte si to: první řádek dá `1 · x + 0 · y + tx · 1 = x + tx`. Jednička ve třetí složce bodu „vytáhne" z matice
posun a přičte ho. Poslední řádek matice je `0 0 1`, takže třetí složka výsledku je zase 1 a výsledek je opět bod.

Měřítko a otočení zapíšeme jako 3×3 tak, že matici 2×2 dáme do levého horního rohu a doplníme ji jako jednotkovou
matici:

```
            ┌            ┐            ┌                  ┐            ┌          ┐
            │ sx   0   0 │            │ cos α  −sin α  0 │            │ 1  0  tx │
S(sx, sy) = │  0  sy   0 │     R(α) = │ sin α   cos α  0 │   T(t) =   │ 0  1  ty │
            │  0   0   1 │            │   0       0    1 │            │ 0  0   1 │
            └            ┘            └                  ┘            └          ┘
```

A teď se vraťme k rozdílu mezi bodem a vektorem. **Vektor** (směr) zapíšeme s třetí složkou **0**: `(x, y, 0)`.
Při násobení maticí posunu se pak posun vynásobí nulou a nepřičte se. To přesně odpovídá tomu, co od směru čekáme:
když šipku posuneme, míří pořád stejně. Otočení a měřítko na vektor působí normálně. Pravidla z části 4.1 navíc
sedí i na třetí složku: bod − bod dá `1 − 1 = 0`, tedy vektor, bod + vektor dá `1 + 0 = 1`, tedy bod.

> Transformace, které se dají zapsat takovou maticí 3×3 s posledním řádkem `0 0 1`, se nazývají **afinní**. Zachovávají
> rovnoběžnost: rovnoběžné úsečky zůstanou rovnoběžné. Celé jméno „homogenní souřadnice" dává smysl až ve 3D, kde
> poslední složka nebude vždy 1 a pomůže nám s perspektivou (kapitola 6).

## 4.5 Skládání transformací

### Součin matic

Chceme čtverec nejdřív zmenšit (S), pak otočit (R) a nakonec posunout (T). Postupně:

```
p' = T · (R · (S · p))
```

Násobení matic je asociativní, a tak můžeme závorky přesunout:

```
p' = (T · R · S) · p
```

Celou posloupnost transformací tedy vyjadřuje **jediná matice** `M = T · R · S`. Spočítáme ji jednou za snímek pro
celé těleso na CPU a GPU pak pro každý vrchol provede jen jedno násobení matice vektorem, ať se matice skládala
z kolika transformací chtěla.

Součin se **čte zprava doleva**: transformace nejvíc vpravo se na bod použije první. `T · R · S` znamená
„zmenši, pak otoč, pak posuň".

### Na pořadí záleží

Násobení matic není komutativní, `A · B` je obecně něco jiného než `B · A`. Na transformacích je to dobře vidět:

![T · R a R · T dávají různé výsledky](obrazky/04-poradi.svg)

Vlevo `T · R`: čtverec se nejdřív otočí kolem svého středu (který je v počátku) a pak se posune. Vpravo `R · T`:
čtverec se nejdřív posune a pak se otočí kolem **počátku**, takže opíše oblouk a skončí úplně jinde.

Zkuste si to na jednom bodu. Vezměme bod `(1, 0)`, otočení R o 90° a posun T o `(2, 0)`:

```
T · R:  (1, 0)  → otočit → (0, 1)  → posunout → (2, 1)
R · T:  (1, 0)  → posunout → (3, 0)  → otočit → (0, 3)
```

Pro umístění jednoho tělesa proto obvykle platí pořadí **`T · R · S`**: zmenšit a otočit, dokud je těleso ještě
v počátku, a teprve pak ho posunout na místo. Proč měřítko před otočením? Kdybychom čtverec nejdřív otočili a pak
roztáhli jen v jedné ose, roztáhl by se šikmo a vznikl by kosodélník. Přesně to vidíte v režimu 2 programu, kde
nerovnoměrné měřítko přidá až převod do NDC, tedy po otočení.

### Hierarchie: měsíc obíhá planetu, která obíhá slunce

Někdy ale pořadí `R · T` chceme. Oběžná dráha planety je přesně obrázek vpravo: posunout planetu ze slunce o poloměr
dráhy a pak ji otočit kolem slunce (počátku) o úhel, který roste s časem:

```odin
orbit_angle := anim_time * Planet_Orbit_Speed
planet_frame = rotate(orbit_angle) * translate({Planet_Orbit_Radius, 0})
```

Matice `planet_frame` popisuje **soustavu planety**: její počátek je ve středu planety a její osy se otáčejí spolu
s oběžnou dráhou. Cokoli, co v této soustavě umístíme, poletí s planetou. Samotná planeta je čtverec, který se v této
soustavě otáčí kolem své osy a je zmenšený:

```odin
planet_frame * rotate(anim_time * Planet_Spin_Speed) * scale(Planet_Size)
```

Měsíc obíhá planetu stejně, jako planeta obíhá slunce. Mohli bychom ho celý umístit do soustavy planety:

```odin
planet_frame * rotate(anim_time * Moon_Orbit_Speed) * translate({Moon_Orbit_Radius, 0}) * scale(Moon_Size)
```

Čteno zprava: zmenšit čtverec na měsíc, posunout ho o poloměr jeho dráhy, otočit kolem počátku (budoucího středu
planety) a celé to přenést do soustavy planety. Jenže osy soustavy planety se otáčejí s její oběžnou dráhou. Úhel
`anim_time * Moon_Orbit_Speed` by se tak neměřil od osy x světa, ale od spojnice slunce–planeta, která se sama
otáčí. Vůči světu by měsíc obíhal rychlostí `Moon_Orbit_Speed + Planet_Orbit_Speed` a jeho oběh by nebyl nezávislý
na oběhu planety.

Chceme, aby měsíc od planety převzal jen **polohu**. Tu z `planet_frame` snadno vytáhneme: střed planety je počátek
její soustavy, tedy bod `(0, 0, 1)` v homogenních souřadnicích, a vynásobením maticí dostaneme jeho polohu ve světě.
Měsíc pak posuneme jen tam:

```odin
planet_pos := (planet_frame * [3]f32{0, 0, 1}).xy
translate(planet_pos) * rotate(anim_time * Moon_Orbit_Speed) * translate({Moon_Orbit_Radius, 0}) * scale(Moon_Size)
```

Všimněte si, že měsíc nemá žádné vlastní otáčení kolem osy, jeho natočení určuje jen úhel oběhu. K planetě proto míří
pořád stejnou stranou, stejně jako skutečný Měsíc k Zemi.

Tělesa tak tvoří strom, ve kterém každé těleso dědí transformaci svého rodiče, buď celou, nebo jen její část:

```mermaid
flowchart TB
    W["svět"] --> SUN["slunce: R(otáčení) · S"]
    W --> PF["soustava planety: R(oběh) · T(0,6; 0)"]
    PF --> P["planeta: R(otáčení) · S"]
    PF -. "jen poloha" .-> M["měsíc: T(poloha planety) · R(oběh) · T(0,2; 0) · S"]
```

Takové hierarchii se říká **graf scény** (*scene graph*) a stejně se staví třeba postavy z kostí: ruka je v soustavě
předloktí, předloktí v soustavě paže a tak dále. Dědit jen polohu se hodí často, třeba jmenovka nad postavou má jít
s postavou, ale nemá se s ní otáčet.

V režimu 3 program schválně prohodí pořadí u oběžné dráhy:

```odin
planet_frame = translate({Planet_Orbit_Radius, 0}) * rotate(orbit_angle)
```

Teď se planeta nejdřív otočí kolem svého středu a pak posune na pevné místo (0,6; 0). Neobíhá, jen se točí rychleji.
Měsíc kolem ní obíhá dál, protože převzal její polohu.

## 4.6 Matice v Odinu

Odin má matice přímo v jazyce. Typ `matrix[3, 3]f32` je matice 3×3 čísel `f32` a operátor `*` mezi dvěma maticemi
spočítá jejich součin, mezi maticí a polem `[3]f32` součin matice a vektoru.

Matici zapisujeme literálem **po řádcích**, tak jak bychom ji psali na papír. Funkce pro tři základní transformace
jsou proto skoro opsané vzorce:

```odin
translate :: proc(t: [2]f32) -> matrix[3, 3]f32 {
    return {
        1, 0, t.x,
        0, 1, t.y,
        0, 0, 1,
    }
}

rotate :: proc(angle: f32) -> matrix[3, 3]f32 {
    c := math.cos(angle)
    s := math.sin(angle)
    return {
        c, -s, 0,
        s, c, 0,
        0, 0, 1,
    }
}

scale :: proc(s: [2]f32) -> matrix[3, 3]f32 {
    return {
        s.x, 0, 0,
        0, s.y, 0,
        0, 0, 1,
    }
}
```

V paměti je ale Odin ukládá **po sloupcích** (anglicky *column-major*): nejdřív první sloupec, pak druhý, pak třetí.
Matice posunu leží v paměti jako `1, 0, 0, 0, 1, 0, tx, ty, 1`. Za chvíli uvidíme, proč je to důležité.

Funkce `scale` bere vektor, ale v programu ji voláme i s jedním číslem, například `scale(Planet_Orbit_Radius)`. Odin
totiž konstantu převede na pole, ve kterém mají všechny složky stejnou hodnotu, a dostaneme tak rovnoměrné měřítko.

> Knihovna `core:math/linalg` obsahuje spoustu funkcí pro matice a vektory, většinou ale pro 3D. Naše tři funkce jsou
> tak krátké, že je snazší napsat si je sami, a hlavně v nich vidíme, co matice obsahují.

> Pozor při čtení jiných textů: některé knihy a hlavně starší materiály k DirectX píšou body jako **řádkové** vektory
> a matici dávají napravo, `p · M`. Matice jsou pak transponované a součiny se čtou zleva doprava. Výsledek je stejný,
> jen zapsaný obráceně.

## 4.7 Matice v shaderu

### Typ `mat3`

NOSL má pro matice typy `mat2`, `mat3`, `mat4` (a obdélníkové jako `mat3x4`). Matici světa i matici modelu předáme ve
strukturách stejně jako dřív čísla a vektory:

```
Frame_Data :: struct
{
    world_to_ndc: mat3,
}

Object_Data :: struct
{
    verts: []Vertex,
    frame: ^Frame_Data,
    model: mat3,
    color: vec3,
}
```

V Odinu mají tyto položky typ `matrix[3, 3]f32`. Aby to fungovalo, musí obě strany matici ukládat stejně, a to
platí: `mat3` v NOSL zabírá 9 čísel `float` po sloupcích, tedy 36 bajtů, přesně jako `matrix[3, 3]f32` v Odinu.
Struktura `Object_Data` má na obou stranách 8 + 8 + 36 + 12 = 64 bajtů a matici můžeme přiřadit rovnou:
`model = body.model`. U `mat2` a `mat4` by to tak přímočaré nebylo, protože je Odin zarovnává jinak než NOSL
(kapitola 2, část 2.8).

> V klasických API by to tak jednoduché nebylo. Ve Vulkanu i OpenGL se data pro shadery často ukládají podle pravidel
> zvaných std140, podle kterých je každý sloupec `mat3` zarovnaný na 16 bajtů. Na CPU pak bylo nutné matici rozložit
> do tří vektorů po čtyřech číslech. NOSL ukládá sloupce matice těsně za sebou, stejně jako Odin.

### Vertex shader

```
vert :: #vertex (vert_id: uint @vert_id, obj: ^Object_Data @data) -> Vert_Output
{
    vertex := obj.verts[vert_id];

    world_pos := obj.model * vec3(vertex.pos, 1.0);
    ndc_pos := obj.frame.world_to_ndc * world_pos;

    out: Vert_Output;
    out.pos = vec4(ndc_pos.xy, 0.0, 1.0);
    out.color = obj.color * vertex.brightness;
    return out;
}
```

Projdeme to řádek po řádku:

- `vec3(vertex.pos, 1.0)` vyrobí z bodu `vec2` homogenní souřadnice. Konstruktor vektoru v NOSL může dostat menší
  vektory i čísla, jen jejich složek musí být dohromady správný počet.
- `obj.model * ...` je součin matice a vektoru, stejně jako v Odinu. Výsledek `world_pos` je bod ve světě, typu
  `vec3`, a jeho třetí složka je zase 1.
- `obj.frame.world_to_ndc * world_pos` převede bod ze světa do NDC.
- `ndc_pos.xy` vybere z vektoru složky x a y. Swizzle známe z kapitoly 2. Funguje i v Odinu pro pole jako `[3]f32`,
  v programu tak z výsledku násobení maticí získáme `planet_pos`.
- `vec4(ndc_pos.xy, 0.0, 1.0)` je poloha vrcholu pro GPU, jako od kapitoly 2. Třetí a čtvrtou složku zatím
  nepotřebujeme, význam dostanou v kapitole 6.

Proč matice nevynásobíme na CPU a nepošleme shaderu jen jednu, `world_to_ndc * model`? Šlo by to a pro GPU by to bylo
o jedno násobení na vrchol levnější. Takto je ale převod do NDC na jednom místě pro celý snímek. Kdybychom chtěli
přidat kameru, která se po světě posouvá, změníme jen `world_to_ndc` a objektů se to nedotkne. Stejné rozdělení
použijeme ve 3D.

> NOSL v naší verzi neumí vynásobit matici maticí: výraz `a * b` se dvěma maticemi `mat3` přeloží s chybou, protože
> kompilátor si myslí, že výsledkem je vektor. Matice proto vždy skládáme na CPU a v shaderu jen násobíme vektory.
> Tak bychom to ostatně dělali i bez té chyby, matice se nemění vrchol od vrcholu.

## 4.8 Ze světa do NDC

### Převrácení osy y

Ve světě míří osa y nahoru, v NDC dolů. Převod je změna měřítka se záporným číslem v ose y, `S(1, −1)`, tedy
zrcadlení podle osy x. Na obrazovce se díky tomu svět ukáže tak, jak ho kreslíme na papír: kladné y nahoře.

Mohli bychom osu y nechat mířit dolů i ve světě a převrácení si ušetřit. Pak by ale kladný úhel v matici `R(α)`
otáčel po směru hodinových ručiček a všechny vzorce z matematiky by platily „obráceně". Je jednodušší převrátit osu
jen na jednom místě.

S orientací trojúhelníků (kapitola 2) převrácení nic nepokazí. Ta se posuzuje podle toho, jak vrcholy obíhají **na
obrazovce**. Trojúhelník, jehož vrcholy obíhají ve světě s osou y nahoru proti směru hodinových ručiček, je obíhá
proti směru i na obrazovce. Vrcholy čtverce i prstence proto zapisujeme proti směru hodinových ručiček v obvyklém
matematickém smyslu.

### Poměr stran okna

Okno má 800 × 600 pixelů, ale NDC jsou v obou osách od −1 do 1. Jednotka NDC je proto vodorovně 400 pixelů, svisle
jen 300. Všechno se tak roztáhne do šířky v poměru stran okna, `aspect = 800 / 600 = 4/3`. To je chyba z kapitoly 3
a z režimu 2.

Spravíme ji tak, že ve vodorovné ose zmenšíme měřítko v poměru `1 / aspect`. Pak je jednotka světa v obou osách
stejně velká a ve světě je vidět oblast od −4/3 do 4/3 vodorovně a od −1 do 1 svisle:

![Převod ze světa do NDC: zmenšení v ose x podle poměru stran a převrácení osy y](obrazky/04-svet-do-ndc.svg)

Když je okno naopak vyšší než širší (`aspect < 1`), zmenšit musíme svislou osu, a to v poměru `aspect`. Tak je vždy
vidět aspoň kruh o poloměru `View_Radius` kolem počátku, ať má okno jakýkoli tvar, a sluneční soustava se vejde:

```odin
aspect := f32(pixel_size.x) / f32(pixel_size.y)
view_scale := [2]f32{1, 1}
if mode != .No_Aspect_Correction {
    if aspect >= 1 {
        view_scale.x = 1 / aspect
    } else {
        view_scale.y = aspect
    }
}
frame_data := gpu.arena_alloc(frame_arena, Frame_Data)
frame_data.cpu.world_to_ndc = scale({view_scale.x / View_Radius, -view_scale.y / View_Radius})
```

Celý převod ze světa do NDC je tedy jediná matice měřítka: korekce poměru stran, převrácení osy y a dělení
`View_Radius`, které z kruhu o poloměru `View_Radius` udělá kruh o poloměru 1. Počítáme ho každý snímek, a tak
se při změně velikosti okna hned přizpůsobí.

Poměr stran počítáme z velikosti okna v pixelech, ze které vychází i velikost swapchainu. Na Macu s Retina displejem
je v pixelech dvakrát víc než v bodech, poměr je ale stejný.

V režimu 2 je `view_scale` `{1, 1}`: svět se roztáhne do šířky, z dráhy je elipsa a z otočených čtverců kosodélníky.
Nerovnoměrné měřítko tu přichází až po otočení, přesně v pořadí, kterému jsme se v části 4.5 chtěli vyhnout.

## 4.9 Scéna v programu

### Tvary

Program potřebuje dva tvary: čtverec (dva trojúhelníky, 6 vrcholů) a prstenec pro dráhu planety. Oba mají střed
v počátku a sahají od −1 do 1 v obou osách. Oba leží v jedné alokaci paměti `.GPU`, čtverec na začátku, prstenec za
ním. Nahrajeme je tam přes staging buffer stejně jako v kapitole 3. Ukazatele na jednotlivé tvary dostaneme funkcí
`gpu.subslice`, která z alokace vybere část prvků podobně jako `s[start:end]` u slice v Odinu:

```odin
shapes := gpu.mem_alloc(Vertex, Square_Vertex_Count + Ring_Vertex_Count, .GPU)
square := gpu.subslice(shapes, 0, Square_Vertex_Count)
ring := gpu.subslice(shapes, Square_Vertex_Count)
```

Prstenec se skládá z `Ring_Segments` dílů. Každý díl je čtyřúhelník mezi úhly `a0` a `a1`, mezi vnější kružnicí
o poloměru 1 a vnitřní o poloměru `1 - Ring_Width`, a je složený ze dvou trojúhelníků. Body na kružnici počítáme
stejně jako polohu na kruhu v kapitole 3:

```odin
for i in 0 ..< Ring_Segments {
    a0 := f32(i) / Ring_Segments * math.TAU
    a1 := f32(i + 1) / Ring_Segments * math.TAU
    outer0 := [2]f32{math.cos(a0), math.sin(a0)}
    outer1 := [2]f32{math.cos(a1), math.sin(a1)}
    inner0 := (1 - Ring_Width) * outer0
    inner1 := (1 - Ring_Width) * outer1
    v := staging.cpu[Square_Vertex_Count + i * 6:]
    v[0] = {pos = inner0, brightness = 1}
    v[1] = {pos = outer0, brightness = 1}
    v[2] = {pos = outer1, brightness = 1}
    v[3] = {pos = inner0, brightness = 1}
    v[4] = {pos = outer1, brightness = 1}
    v[5] = {pos = inner1, brightness = 1}
}
```

Dráhu planety pak nakreslíme jako prstenec zvětšený maticí `scale(Planet_Orbit_Radius)`. Měřítko zmenší i šířku
prstence, z 0,012 na 0,0072 jednotky světa. Pro tenkou čáru to nevadí, ale ukazuje to, že měřítko působí na celý tvar.

### Tělesa

Každé těleso je v programu trojice tvar, matice modelu a barva. Tělesa dáme do pole a nakreslíme je v jedné smyčce:

```odin
bodies := [?]Body {
    {ring, scale(Planet_Orbit_Radius), {0.3, 0.3, 0.35}},
    {square, rotate(anim_time * Sun_Spin_Speed) * scale(Sun_Size), {1, 0.8, 0.2}},
    {square, planet_frame * rotate(anim_time * Planet_Spin_Speed) * scale(Planet_Size), {0.2, 0.5, 1}},
    {
        square,
        translate(planet_pos) * rotate(anim_time * Moon_Orbit_Speed) * translate({Moon_Orbit_Radius, 0}) *
        scale(Moon_Size),
        {0.8, 0.8, 0.8},
    },
}

for body in bodies {
    obj := gpu.arena_alloc(frame_arena, Object_Data)
    obj.cpu^ = {
        verts = body.shape.gpu.ptr,
        frame = frame_data.gpu.ptr,
        model = body.model,
        color = body.color,
    }
    gpu.cmd_draw(cmd_buf, obj, gpu.null, u32(gpu.slice_len(body.shape)))
}
```

Slunce v počátku nepotřebuje posun, stačí mu otočení a měřítko. Počet vrcholů pro `cmd_draw` vezmeme z délky tvaru,
čtverec jich má 6, prstenec 384.

Tělesa se kreslí v pořadí, v jakém jsou v poli, a pozdější překreslí dřívější. Proto je dráha první: planeta leží na
ní, ne pod ní. Kdyby se dvě tělesa překrývala, nakreslil by se nahoře to, které je v poli dál. Ve 3D tohle pořadí
přestane stačit a pomůže nám hloubkový buffer (kapitola 6).

## Shrnutí

```mermaid
flowchart LR
    A["vrchol v souřadnicích modelu<br/>(x, y, 1)"] -->|"model = T · R · S<br/>(složí CPU)"| B["bod ve světě"]
    B -->|"world_to_ndc<br/>(poměr stran, převrácení y)"| C["bod v NDC"]
```

- Bod je poloha, vektor je směr nebo posun. V homogenních souřadnicích má bod třetí složku 1, vektor 0.
- Sloupce matice jsou obrazy základních vektorů. Z toho se dá odvodit matice otočení.
- Posun, otočení i měřítko zapíšeme maticí 3×3. Posun je v posledním sloupci.
- Transformace se skládají součinem matic, který se čte zprava doleva. Na pořadí záleží. Těleso obvykle umístíme
  maticí `T · R · S`.
- Hierarchii těles (měsíc kolem planety kolem slunce) postavíme tak, že matici potomka vynásobíme maticí rodiče,
  případně jen posunem na polohu rodiče.
- Odin ukládá `matrix[3, 3]f32` po sloupcích stejně jako NOSL `mat3`, takže matici můžeme rovnou předat shaderu.
- Matice skládáme na CPU. Vertex shader jen násobí vrchol maticí modelu a pak maticí převodu do NDC.
- Převod do NDC opraví poměr stran okna a převrátí osu y.

## Pojmy z této kapitoly

| Pojem | Význam |
|---|---|
| bod | poloha; v homogenních souřadnicích má třetí složku 1 |
| vektor | směr nebo posun; v homogenních souřadnicích má třetí složku 0 |
| souřadnice modelu | souřadnice, ve kterých je navržený tvar, obvykle se středem v počátku |
| souřadnice světa | souřadnice celé scény, do kterých tělesa rozmisťujeme |
| transformace | předpis, který převádí body z jedné souřadnicové soustavy do jiné |
| změna měřítka | násobení složek bodu čísly; záporné číslo tvar zrcadlí |
| otočení | otočení kolem počátku o úhel; kladný úhel otáčí proti směru hodinových ručiček (osa y nahoru) |
| posun | přičtení vektoru k bodu |
| homogenní souřadnice | souřadnice s jednou složkou navíc, díky které se i posun dá zapsat maticí |
| afinní transformace | transformace zapsatelná maticí 3×3 s posledním řádkem `0 0 1` |
| matice modelu | matice, která převádí těleso ze souřadnic modelu do světa |
| graf scény | strom těles, ve kterém každé dědí transformaci svého rodiče |
| column-major | uložení matice v paměti po sloupcích |
| poměr stran | šířka okna dělená výškou |

## Co si vyzkoušet

1. Spočítejte ručně, kde skončí pravý horní vrchol planety (bod `(1, 1)` v souřadnicích modelu) v čase 0, kdy jsou
   všechny úhly nulové, nejdřív ve světě a pak v NDC pro okno 800 × 600. Výsledek ověřte v Odinu: vypište
   `model * [3]f32{1, 1, 1}` pomocí `fmt.println`. (Ve světě vyjde `(0,68; 0,08)`.)
2. Dejte slunci nerovnoměrné měřítko `scale({1.5, 0.5})` a pak u něj prohoďte pořadí na
   `scale({1.5, 0.5}) * rotate(...)`. Co se se sluncem děje při otáčení a proč?
3. Umístěte měsíc do celé soustavy planety: místo `translate(planet_pos)` napište `planet_frame`. Jak rychle teď
   měsíc obíhá vůči světu a jak vůči spojnici slunce–planeta? (Skutečný Měsíc oběhne Zemi vůči hvězdám za 27,3 dne,
   ale od úplňku do úplňku, tedy vůči Slunci, to trvá 29,5 dne. Proč?)
4. Postavte matici měsíce z celé matice planety (včetně jejího otáčení a zmenšení) místo z `translate(planet_pos)`.
   Kde měsíc skončí a jak rychle obíhá? Jaký poloměr dráhy a jakou velikost byste museli zadat, aby vypadal jako
   předtím?
5. V `world_to_ndc` odstraňte převrácení osy y (smažte znaménko minus). Proč všechno zmizí? Nápověda: kapitola 2,
   orientace trojúhelníků. Pak přidejte `gpu.cmd_set_raster_state(cmd_buf, {cull_mode = .None})` a podívejte se, kam
   se teď otáčí slunce.
6. Přidejte druhou planetu na vzdálenější dráze, s vlastní barvou, rychlostí a dráhou. Pro dráhu použijte stejný
   prstenec s jiným měřítkem.
7. Přidejte kameru: šipkami posouvejte bod `camera_pos` a kolečkem myši (událost `.MOUSE_WHEEL`) měňte přiblížení
   `zoom`. Kamera, která se posune doprava, vypadá stejně, jako kdyby se celý svět posunul doleva, a proto do převodu
   do NDC přidejte **opačnou** transformaci: `world_to_ndc = scale(...) * scale(zoom) * translate(-camera_pos)`.
   Proč je posun kamery v matici se záporným znaménkem a v jakém pořadí musí být matice?
8. Nakreslete dráhu i pro měsíc. Prstenec s poloměrem 1 zmenšený na 0,2 by byl moc tenký (proč?). Vygenerujte proto
   do paměti `.GPU` druhý prstenec s větší relativní šířkou.

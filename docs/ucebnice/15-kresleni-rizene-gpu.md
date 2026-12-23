# Kapitola 15: Kreslení řízené GPU

V kapitole 9 jsme nakreslili louku pěti příkazy. V kapitole 10 jsme se naučili počítat na GPU. Teď obojí spojíme:
compute shader vybere, co má smysl kreslit, a sám zapíše počty instancí do kreslicích příkazů. CPU se nedozví, kolik
trávy je vidět, a ani to vědět nepotřebuje. Naučíme se:

- poznat, jestli je objekt v **záběru** kamery (*frustum culling*),
- sestavit na GPU **seznam** viditelných instancí, i když ho zapisují tisíce vláken najednou,
- kreslit vzdálené objekty jednodušší sítí (**úrovně detailu**),
- přečíst si na CPU, co GPU spočítalo.

Program najdete v `examples/15_gpu_driven_rendering/`. Přeložte a spusťte ho:

```sh
./build.sh
build/15_gpu_driven_rendering
```

![Okno programu](obrazky/15-okno.png)

Louka má stranu 200 metrů, roste na ní 1 500 stromů, leží 3 000 kamenů a trávy je 256 tisíc trsů. Kamera, mezerník
a Escape fungují stejně jako v předchozích kapitolách. Ostatní klávesy:

| Klávesa | Co udělá |
|---|---|
| 1 | vybírá podle záběru i vzdálenosti |
| 2 | vybírá jen podle záběru (části 15.2 a 15.3) |
| 3 | kreslí všechno |
| C | zmrazí výběr, kamera se dál pohybuje (část 15.6) |
| L | obarví úrovně detailu (část 15.4) |
| G | změní množství trávy: 64 tisíc, 256 tisíc nebo milion trsů |

## 15.1 Práce, kterou nikdo neuvidí

Instancing ušetřil čas CPU, ale GPU pořád počítá každý vrchol každé instance. Většina z nich přitom leží za kamerou,
mimo okraj obrazu, nebo tak daleko, že celý trs zabere jediný pixel. Tady je počet trojúhelníků pro milion trsů
z počátečního místa kamery:

| Režim | Trojúhelníky |
|---|---|
| 3, všechno | 19,25 milionu |
| 2, jen co je v záběru | 9,57 milionu |
| 1, záběr a úrovně detailu | 0,46 milionu |

Obraz je přitom v režimech 2 a 3 **stejný** a v režimu 1 skoro stejný.

Vybírat by mohlo i CPU. Muselo by ale v každém snímku projít milion instancí a seznam těch viditelných poslat na GPU.
Data jsou už v paměti GPU a každá instance se posuzuje nezávisle na ostatních. To je přesně práce pro compute shader
a tomuto uspořádání se říká **kreslení řízené GPU** (*GPU-driven rendering*). CPU zapíše v každém režimu a pro každé
množství trávy stejný počet příkazů, což uvidíte v titulku na čase CPU.

> Titulek ukazuje i počet snímků za sekundu. Ten ale nevyroste nad obnovovací frekvenci monitoru, protože čekáme na
> V-Sync. Rozdíl mezi režimy proto poznáte, až když GPU přestane stíhat. Zkuste milion trsů a přepínejte 1 a 3.

## 15.2 Je to v záběru?

Kamera vidí prostor ve tvaru jehlanu, který začíná blízkou rovinou. Jmenuje se **záběr** (*view frustum*). Ohraničuje
ho pět rovin: levá, pravá, dolní, horní a blízká. Vzdálenou nemáme, naše projekce sahá do nekonečna (kapitola 6).

### Rovina jako čtyři čísla

Rovinu popíšeme normálou n s délkou 1 a číslem w. Vzdálenost bodu od ní je pak `dot(n, bod) + w`. Vychází se
znaménkem: na straně, kam normála míří, je kladná, na druhé záporná. Naše normály míří **dovnitř** záběru, takže bod
uvnitř má všech pět vzdáleností kladných.

### Odkud roviny vzít

Nemusíme je skládat z úhlů kamery, jsou schované v matici `world_to_clip`. Bod je vidět, když má v NDC souřadnice x a y
mezi −1 a 1 a hloubku nejvýš 1, tedy leží za blízkou rovinou. NDC vzniknou z clip space dělením w. Když nerovnosti
naopak w vynásobíme (před kamerou je kladné), dostaneme podmínky pro clip space:

```
-w <= x <= w
-w <= y <= w
z <= w
```

Souřadnice x vznikne jako skalární součin prvního řádku matice s bodem (px, py, pz, 1) a w jako součin čtvrtého řádku
s tímtéž bodem. Nerovnost `-w <= x` se dá přepsat na `w + x >= 0`, a tedy:

```
dot(řádek 4 + řádek 1, bod) >= 0
```

To je rovnice roviny. První tři složky součtu jsou normála, čtvrtá je w. Zbývající nerovnosti dají ostatní roviny:

```odin
rows := linalg.transpose(cull_world_to_clip)
for plane, i in ([5][4]f32 {
        rows[3] + rows[0],
        rows[3] - rows[0],
        rows[3] + rows[1],
        rows[3] - rows[1],
        rows[3] - rows[2],
    }) {
    planes.cpu[i] = plane / linalg.length(plane.xyz)
}
```

Odin indexuje matici po sloupcích, a proto ji nejdřív transponujeme. Dělení délkou normály je nutné, jinak by výsledek
nebyl v metrech. Protože matice převádí ze světa, jsou i roviny ve světě a instance nemusíme nikam převádět.

### Koule místo sítě

Zkoušet všechny vrcholy by nic neušetřilo. Každou instanci proto uzavřeme do **obalové koule** (*bounding sphere*)
a zkoušíme jen ji. Když je střed za rovinou dál, než je poloměr, je celá koule venku:

![Koule a roviny záběru](obrazky/15-roviny.svg)

V shaderu je to krátký cyklus:

```
radius := group.radius * instance.scale + group.margin;
for i := 0; i < 5; i += 1
{
    if dot(view.planes[i].xyz, center) + view.planes[i].w < -radius
    {
        return -1;
    }
}
```

Výšku středu a poloměr pro měřítko 1 spočítá CPU jednou při startu z vrcholů sítí. Na otočení kolem svislé osy
nezáleží, koule má střed na ní. Kvádr by se musel otáčet spolu s instancí.

Položka `margin` je rezerva na vítr. Vertex shader posouvá špičky trávy až o 34 centimetrů a koule spočítaná z klidné
sítě by na to nestačila. U kraje obrazu by pak stébla mizela, i když jejich špičky mají být ještě vidět. **Výběr musí
počítat se vším, co s vrcholy udělá vertex shader.**

Zkouška smí chybovat jen jedním směrem. Koule je větší než strom a poblíž rohu záběru může být venku, a přesto neležet
celá za žádnou z rovin. Takovou instanci nakreslíme zbytečně a nic se nestane. Vynechat něco viditelného nesmíme nikdy.

## 15.3 Seznam, který píší tisíce vláken

Víme, které instance chceme. Teď z nich potřebujeme udělat souvislý seznam bez mezer, protože kreslení umí jen
„instance 0 až N − 1". Na CPU je to `append` v cyklu. Na GPU běží vlákna najednou a žádné neví, kolik instancí před ním
vybrala ostatní. Kam má tedy zapsat tu svoji?

Pomůže nám práci rozdělit na tři průchody:

![Tři průchody výběru](obrazky/15-pruchody.svg)

1. **Počty** (`count_visible`). Pole instancí je rozdělené na kousky po 512. Každý kousek dostane jedno vlákno, projde
   ho a zapíše, **kolik** instancí vybralo. Které to jsou, zatím neukládá.
2. **Součty** (`sum_chunks`). Jediné vlákno projde počty a každý nahradí součtem všech předchozích. To je přesně místo,
   na kterém má kousek v seznamu začít. Celkový součet je počet instancí ke kreslení.
3. **Zápis** (`write_visible`). Vlákna projdou své kousky znovu a tentokrát zapisují. Každé začne na svém místě a zapíše
   přesně tolik čísel, kolik v prvním průchodu napočítalo.

Součtu všech předchozích prvků se říká **prefixový součet** (*prefix sum*, *scan*) a na GPU ho potkáte pořád: při
třídění, stavbě stromů nebo rozdělování paměti. Úseky jednotlivých vláken se nepřekrývají, a tak nevzniká souběh
z kapitoly 10.

Druhý průchod vypadá takto:

```
totals: [3]uint;
for i := uint(0); i < group.chunk_count; i += 1
{
    for lod := 0; lod < 3; lod += 1
    {
        count := group.chunks[3 * i + uint(lod)];
        group.chunks[3 * i + uint(lod)] = totals[lod];
        totals[lod] += count;
    }
}
```

Lokální proměnná `totals` je pole pevné velikosti, zapisuje se jako v Odinu. Jsou v ní tři součty, jeden pro každou
úroveň detailu, a stejně jako každá proměnná bez hodnoty začíná vynulovaná.

### Proč počítat totéž dvakrát

První a třetí průchod volají stejnou funkci `select_instance`. Mohli bychom si výsledek zapamatovat, jenže zápis
a čtení milionu hodnot nejspíš nestojí méně než pár násobení. Podmínka je jen jedna: oba průchody musí rozhodnout
**stejně**. Proto dostanou tatáž data a používají tutéž funkci.

### Jak velký kousek

Jedno vlákno, které sčítá milion čísel, by bylo pomalé, tisíce ostatních by na něj čekaly. Kousky proto musí být
dost velké, aby jich nebylo moc. Když jsou ale obrovské, má první a třetí průchod málo vláken a každé pracuje dlouho.
S kousky po 512 jich na milion trsů vyjde 1 954. Hodnota je odhad, zkuste si ji změnit ve cvičení. Když ani to nestačí,
sčítají se součty ve více patrech stejným způsobem.

> Častější řešení je **atomický čítač**: všechna vlákna zvyšují jedno společné číslo a hardware zařídí, že každé dostane
> jinou hodnotu. Stačí jediný průchod. NOSL atomické operace nemá, a tak je nepoužijeme. Prefixový součet má i výhodu,
> zachová **pořadí** instancí. S čítačem se pořadí může v každém snímku změnit, a kde dva trojúhelníky leží stejně
> hluboko, může obraz blikat.

### Kreslení ze seznamu

V seznamu nejsou celé instance, ale jejich **čísla**. Místo 24 bajtů tak zapisujeme 4. Vertex shader udělá o jeden krok
víc než v kapitole 9:

```
instance := draw.instances[draw.visible[instance_id]];
```

Zbytek je stejný. Struktura `Draw` začíná pěti čísly, která čte hardware, a za nimi jsou data pro shader. CPU vyplní
všechno kromě `instance_count`. Ten doplní druhý průchod do všech kreslení, která patří k dané skupině a úrovni detailu:

```
if group.draws[i].group_index == group.group_index
{
    group.draws[i].instance_count = totals[group.draws[i].lod];
}
```

Kmen a koruna stromu jsou dvě kreslení se stejným seznamem a dostanou stejný počet. Když vyjde nula, hardware kreslení
přeskočí. Celou scénu pak nakreslí jediný příkaz `gpu.cmd_draw_indexed_indirect_multi`.

Pole kreslení má stejně jako v kapitole 9 vlastní alokaci přesně na míru. Skupiny instancí jsou čtyři (zem, stromy,
kameny, tráva), každá má vlastní strukturu `Cull_Group` a v každém průchodu jeden dispatch.

> Příkaz `gpu.cmd_dispatch` spouští celé skupiny po 64 vláknech. Kousků obvykle není násobek 64, a tak vlákna navíc
> hned na začátku skončí: `if id.x >= group.chunk_count { return; }`.

## 15.4 Úrovně detailu

Trs trávy ve vzdálenosti 60 metrů má na obrazovce pár pixelů, a přesto ho kreslíme 18 trojúhelníky. Některé z nich
nezakryjí střed žádného pixelu, takže se spočítají úplně zbytečně. Každou síť proto připravíme ve třech **úrovních
detailu** (*level of detail*, LOD):

| Síť | Úroveň 0 | Úroveň 1 | Úroveň 2 |
|---|---|---|---|
| strom | 116 trojúhelníků | 60 | 36 |
| kámen | 360 | 80 | 24 |
| tráva | 18 | 4 | 2 |

Klávesa L je obarví: červená je úroveň 0, žlutá 1, modrá 2.

![Úrovně detailu](obrazky/15-urovne.png)

Vzdálený trs má méně stébel, ale **širších**. Kdyby zůstala stejně úzká, louka by v dálce prořídla a změnila barvu.
Za hranicí 80 metrů se tráva nekreslí vůbec a zbyde jen zem. Její barva je proto vybraná tak, aby se trávě podobala.

Úroveň vybírá stejná funkce, která zkouší záběr:

```
distance := length(center - view.camera_pos) / instance.scale;
for lod := 0; lod < 3; lod += 1
{
    if distance < group.lod_distances[lod]
    {
        return lod;
    }
}
return -1;
```

Vzdálenost dělíme měřítkem, protože dvakrát větší strom je ve dvojnásobné vzdálenosti na obrazovce stejně velký.

Každá úroveň má vlastní seznam a vlastní kreslení, protože kreslení může mít jen jednu síť. Seznamy leží v paměti za
sebou a v každém je místo pro všechny instance skupiny. Kolik jich která úroveň dostane, totiž dopředu nevíme.
Na milion trsů je to 3 · 4 MB, což za jednoduchost stojí.

Pomalu couvejte od stromu a sledujte ho. V jednu chvíli **přeskočí** na jinou síť (*LOD popping*). Čím menší objekt na
obrazovce je, tím hůř je to vidět, a tak jde hlavně o volbu vzdáleností. Hry přechod často ještě schovají tím, že obě
úrovně chvíli prolínají.

## 15.5 Kdo na koho čeká

Průchody na sebe navazují a výsledky čte pokaždé někdo jiný. Bariéry proto musíme postavit pečlivě:

| Kde | Bariéra | Proč |
|---|---|---|
| začátek snímku | `.All` → `.Compute` | předchozí snímek ještě může číst seznamy, které přepíšeme |
| mezi průchody | `.Compute` → `.Compute` | další průchod čte, co zapsal minulý |
| před kreslením | `.Compute` → `.All`, `{.Draw_Arguments}` | hardware čte `instance_count` |
| před kreslením | `.Compute` → `.Vertex_Shader` | vertex shader čte `visible` |
| před kopií | `.Compute` → `.Transfer` | kopírujeme výsledky pro CPU |

Hazard `.Draw_Arguments` slíbila kapitola 9. Parametry kreslení nečte žádný shader, ale jednotka, která kreslení
spouští, a ta má vlastní cestu k paměti. Pozor, bariéra s hazardem platí **jen** pro to, co hazard jmenuje. Seznamy
proto potřebují druhou, bez něj.

Dispatche různých skupin mezi sebou bariéru nemají. Zapisují do různých míst, a tak mohou běžet najednou.

Seznamy a součty zapisuje i čte jen GPU, stačí tedy jedna sada v paměti `.GPU`, stejně jako u hladiny v kapitole 10.
Pole `Draw` naproti tomu plní CPU, a proto ho máme pro každý snímek v letu zvlášť.

### Co se vlastně nakreslilo

CPU to neví, a přesto to chceme vypsat do titulku. Od toho je paměť `.Readback` z kapitoly 3. Na konci výběru do ní
zkopírujeme pole kreslení i s počty:

```odin
gpu.cmd_mem_copy(cmd_buf, results, draws)
```

Hned po odeslání tam ale výsledek není, GPU ještě ani nezačalo. Čekat na něj nebudeme, tím bychom přišli o to, že CPU
a GPU pracují současně. Přečteme si ho, až na stejnou paměť přijde řada příště. Na snímek, který ji použil naposledy,
tou dobou už stejně čekáme na semaforu. Číslo v titulku je tak o dva snímky staré, a to vůbec nevadí.

Kdyby naopak **CPU** muselo podle výsledku něco rozhodnout ještě v tomto snímku, byl by to problém. Kreslení řízené GPU
funguje právě proto, že výsledek potřebuje zase jen GPU.

## 15.6 Jak ověřit něco, co není vidět

Když výběr funguje, nepoznáte to. Když vynechá příliš málo, také ne, jen se plýtvá. Pomohou tři zkoušky.

**Zmrazit výběr.** Stiskněte C a odleťte s kamerou nahoru a dozadu. Program dál vybírá podle místa, kde jste klávesu
stiskli:

![Zmrazený výběr při pohledu shora](obrazky/15-zmrazeny.png)

Klín se stromy a trávou je záběr zmrazené kamery, barvy jsou úrovně detailu. Všimněte si, že u okrajů stromy mírně
přečnívají, to dělá obalová koule.

**Porovnat s celkem.** Zastavte vítr mezerníkem a přepínejte 2 a 3. Nesmí se změnit ani jeden pixel. Kdyby u kraje
obrazu něco mizelo, je špatně poloměr koule, rezerva nebo některá rovina.

**Číst čísla.** Podívejte se do nebe. Počet trojúhelníků klesne skoro na nulu a zbyde jen zem. Její koule má poloměr
141 metrů a stojíte uvnitř, takže ji výběr nevynechá, ať se díváte kamkoli.

## 15.7 Kam dál

Náš výběr zná jen okraje obrazu a vzdálenost. Velké enginy pokračují třemi směry:

- **Zakryté objekty** (*occlusion culling*). Trs za stromem je v záběru, ale vidět není. Z hloubkového bufferu
  se vyrobí zmenšené verze, ve kterých si každý pixel pamatuje nejvzdálenější hloubku ze své oblasti. Compute shader pak
  porovná obalovou kouli s jediným pixelem vhodné velikosti. Na naší otevřené louce by se ušetřilo málo, ve městě nebo
  uvnitř budovy většina scény.
- **Kousky sítě** (*meshlets*, *clusters*). Místo celých objektů se vybírají skupiny zhruba sta trojúhelníků. Ze sochy
  se tak nekreslí strana odvrácená od kamery a každá část může mít jinou úroveň detailu.
- **Hrubé síto.** Kdyby byly instance seřazené podle polohy, měl by i celý kousek svou obalovou kouli a pět set trsů by
  se dalo vyřadit jedinou zkouškou.

Se stíny je potřeba opatrnost. Strom za zády kamery vidět není, ale jeho **stín** být může. Stínová mapa proto potřebuje
vlastní výběr podle záběru světla. Postup je stejný, jen s jinou maticí.

A kdy kreslení řízené GPU nepotřebujete? Když máte pár stovek objektů. Vybrat je na CPU je jednoduchý cyklus,
seznam sestaví `append` a žádné průchody ani bariéry nejsou potřeba. Vzorec pro roviny platí i tam.

## Shrnutí

- GPU vybere, co nakreslí, a počty instancí si sama zapíše do příkazů nepřímého kreslení. CPU práce nepřibývá s počtem
  instancí.
- Pět rovin záběru se získá součty a rozdíly řádků matice `world_to_clip`.
- Instanci nahradí obalová koule. Musí zahrnout i to, o kolik vrcholy posune vertex shader.
- Souvislý seznam vznikne ve třech průchodech: spočítat, sečíst, zapsat. Každé vlákno zapisuje do vlastního úseku.
- Vzdálené objekty se kreslí jednodušší sítí. Úroveň detailu má vlastní seznam a vlastní kreslení.
- Parametry kreslení potřebují bariéru s hazardem `.Draw_Arguments`, ostatní data samostatnou bariéru bez něj.
- Výsledky z paměti `.Readback` čteme se zpožděním, abychom na GPU nečekali.

## Pojmy z této kapitoly

| Pojem | Význam |
|---|---|
| kreslení řízené GPU (*GPU-driven rendering*) | GPU samo rozhoduje, co a kolikrát se nakreslí |
| záběr (*view frustum*) | část prostoru, kterou kamera vidí |
| *frustum culling* | vynechání objektů mimo záběr |
| obalová koule (*bounding sphere*) | koule, do které se objekt celý vejde |
| prefixový součet (*prefix sum*) | pro každý prvek součet všech předchozích |
| atomický čítač | číslo, které smí bezpečně zvyšovat víc vláken najednou |
| úroveň detailu (LOD) | jedna z několika různě podrobných verzí sítě |
| *LOD popping* | viditelné přeskočení mezi úrovněmi |
| *occlusion culling* | vynechání objektů zakrytých jinými |
| *meshlet* | malá skupina trojúhelníků, která se vybírá samostatně |

## Co si vyzkoušet

1. Nastavte `margin` na nulu, dejte trávě `sway` 3 a otáčejte kamerou v režimu 2. Co se děje u kraje obrazu?
2. Zmenšete v `select_instance` poloměr na polovinu. Najděte chybu nejdřív bez klávesy C a pak s ní. Kde je vidět lépe?
3. Vynechte dělení `linalg.length(plane.xyz)`. Které instance zmizí nebo přebývají a proč?
4. Změňte `Chunk_Size` na 16 a pak na 65 536. Mění se obraz? A počet snímků za sekundu s milionem trsů? Který průchod
   v obou případech brzdí?
5. Zkraťte vzdálenosti v `lod_distances` na třetinu. Kolik trojúhelníků ušetříte a od které chvíle vám přeskakování
   vadí?
6. Nechte trávu u hranice 80 metrů postupně zmenšovat, aby nekončila naráz. Stačí na to vertex shader. Jaká data mu
   musíte přidat?
7. Zpracujte viditelné instance až na CPU: v každém snímku je vyberte cyklem v Odinu a seznam zapište do arény. Kolik
   milisekund to trvá pro 64 tisíc a pro milion trsů?
8. Seřaďte trsy při startu podle políček 10 × 10 metrů a pro každý kousek spočítejte obalovou kouli. V `count_visible`
   a `write_visible` pak přeskočte celý kousek, když je venku. Co se stane s klávesou G a jak to napravíte?
9. Přidejte stíny z kapitoly 12. Výběr pro stínovou mapu spusťte podruhé s rovinami slunce. Které z dat ve
   `Cull_Group` musí být zvlášť a která mohou být společná?

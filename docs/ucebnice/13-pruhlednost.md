# Kapitola 13: Průhlednost

Zatím každý objekt zakryl všechno za sebou. V této kapitole přidáme věci, skrz které je vidět. Naučíme se:

- **míchat** barvu fragmentu s tím, co už je v obraze,
- proč na **pořadí kreslení** najednou záleží a jak objekty seřadit,
- používat **předem vynásobenou alfu**, se kterou jde jedním nastavením kreslit sklo, kouř i oheň,
- kreslit **částice**,
- vyřezat do trojúhelníku díry podle textury, třeba pro plot nebo listí.

Program najdete v `examples/13_transparency/`. Přeložte a spusťte ho:

```sh
./build.sh
build/13_transparency
```

![Okno programu](obrazky/13-okno.png)

Kolem ohně krouží tři barevná skla, vpravo stojí skleněná koule a vzadu drátěný plot. Kamera, mezerník a Escape fungují
stejně jako v předchozích kapitolách. Ostatní klávesy:

| Klávesa | Co dělá |
|---|---|
| 1 | správné vykreslení |
| 2 | průhledné objekty v libovolném pořadí, chybně (část 13.2) |
| 3 | navíc zapisují hloubku, chybně (část 13.2) |
| F | plot: alpha test, alpha to coverage, míchání (část 13.6) |

Slunce má stínovou mapu z kapitoly 12. Oheň je bodové světlo, které stíny nevrhá, aby byl program kratší. Scéna se
kreslí do textury `.RGBA16_Float` se čtyřmi vzorky na pixel a na obrazovku ji převede tone mapping ACES.

## 13.1 Míchání barev

Fragment shader vrací čtyři čísla: červenou, zelenou, modrou a **alfu**. Alfu jsme dosud nepoužívali. Říká, jak moc je
povrch neprůhledný: 0 je dokonale průhledný, 1 neprůhledný.

Když je míchání (*blending*) zapnuté, GPU barvu v attachmentu nepřepíše, ale spočítá z obou novou. Barvě z fragment
shaderu se říká **zdroj** (*source*, zkráceně src), barvě, která už v obraze je, **cíl** (*destination*, dst):

```
výsledek = zdroj * alfa + cíl * (1 - alfa)
```

Je to vážený průměr. Sklo s alfou 0,3 přispěje svou barvou ze tří desetin a ze sedmi propustí to, co je za ním. Této
operaci se říká **over**, protože zdroj pokládá přes cíl.

Výpočet nedělá fragment shader, ten starou barvu pixelu vůbec nezná. Dělá ho GPU samo až po něm. Shader proto jen vrátí
barvu a alfu a vzorec nastaví příkaz `gpu.cmd_set_blend_state`. Kód uvidíte v části 13.3, až si vzorec trochu upravíme.

> Fragment shadery běží paralelně, takže fragmenty dvou skel na stejném pixelu se mohou počítat zároveň. Míchání ale GPU
> provádí vždy **v pořadí, v jakém jsme trojúhelníky nakreslili**. Tohle pořadí zaručuje samo a žádná bariéra k tomu
> není potřeba.

Míchání počítá se světlem, a proto musí probíhat v lineárních hodnotách, stejně jako filtrování textur (kapitola 5).
Naše textura `.RGBA16_Float` lineární je a tone mapping přijde až po něm. S MSAA se míchá každý vzorek zvlášť, takže
i skla mají vyhlazené hrany.

## 13.2 Na pořadí záleží

Položme přes bílé pozadí modré a červené sklo, obě s alfou 0,5:

![Dvě skla ve dvou pořadích](obrazky/13-michani.svg)

Stejná skla, jiný výsledek. Víc je vidět to, které se nakreslilo jako poslední. Je to správně, i ve skutečnosti záleží
na tom, které sklo je vpředu. GPU ale o vzdálenosti nic neví. Za „vpředu" považuje to, co přišlo později. Pořadí musíme
zařídit my.

U neprůhledných objektů nás tahle starost minula díky hloubkovému bufferu: ať je nakreslíme v jakémkoli pořadí, zůstane
nejbližší. Pro průhledné nestačí, protože si pamatuje jedinou hloubku. My potřebujeme vidět všechny vrstvy.

### Postup

1. **Neprůhledné objekty** nakreslíme první, v libovolném pořadí, se zápisem hloubky.
2. **Průhledné objekty** nakreslíme po nich, **od nejvzdálenějšího k nejbližšímu**. Hloubku porovnávají, takže je bedna
   vpředu zakryje, ale nezapisují ji.

![Pořadí kreslení](obrazky/13-poradi.svg)

Neprůhledné musí být první, protože sklo potřebuje mít v obraze to, co je za ním. Říká se tomu *painter's algorithm*:
i malíř nejdřív namaluje pozadí a věci v popředí přes něj.

V programu si průhledné věci uložíme do pole `blended` i s jejich vzdáleností od kamery a seřadíme ho:

```odin
slice.sort_by(blended[:], proc(a, b: Blended) -> bool {
    return a.distance > b.distance
})
```

Kamera se hýbe, a tak řadíme v každém snímku znovu. Rozdíl v kreslení je pak jediné slovo, `.Write` v nastavení hloubky
chybí:

```odin
gpu.cmd_set_depth_state(cmd_buf, {mode = {.Read}, compare = .Greater})
```

### Co se stane, když se to nedodrží

![Správně, bez řazení a se zápisem hloubky](obrazky/13-rezimy.png)

- **Vlevo** je správný režim. Zelené sklo stojí za ohněm i za ztmavlým červeným.
- **Uprostřed** (klávesa 2) se skla kreslí v pořadí červené, zelené, modré. Zelené se nakreslilo přes červené, a tak
  vypadá, že je vpředu. Jak skla krouží, chyba se střídavě objevuje a mizí.
- **Vpravo** (klávesa 3) skla navíc zapisují hloubku. Červené zabralo místo a všechno za ním test hloubky zahodil.
  Zelené sklo, plameny i velká část kouře zmizely.

Se správným pořadím by zápis hloubky u skel většinou neškodil. Stačí ale jedna chyba v řazení a místo trochu špatné
barvy kus scény chybí. Proto ho vypínáme.

## 13.3 Předem vynásobená alfa

Vzorec z části 13.1 násobí alfou celou barvu z shaderu. Pro sklo to není dobře. Barva skla ať se klidně zeslabí, ale
**odlesk** slunce na čistém skle je stejně silný jako na jakémkoli jiném hladkém povrchu. Kdyby se násobil alfou, čím
průhlednější sklo, tím slabší odlesk, a dokonale čiré by se neleskla vůbec.

Pomůže drobná úprava. Alfou vynásobíme barvu už v shaderu a GPU necháme zdroj jen přičíst:

```
výsledek = zdroj + cíl * (1 - alfa)
```

Takové barvě se říká **předem vynásobená alfou** (*premultiplied alpha*). Když ji vynásobíme celou, vyjde úplně totéž co
předtím. Jenže teď se můžeme rozhodnout. Rozptýlené světlo alfou násobíme, lesk ne:

```
return vec4(shading.diffuse * obj.alpha + shading.highlight, obj.alpha) * texel.a;
```

Funkce `shade` proto vrací obě složky osvětlení zvlášť. Alfu tu máme ze dvou zdrojů a každá znamená něco jiného:

- `obj.alpha` je vlastnost **materiálu**. Sklo existuje, jen propouští světlo. Lesk tato alfa nezeslabí.
- `texel.a` říká, **jestli tam povrch vůbec je**. V díře plotu není ani drát, ani jeho lesk, a proto násobí všechno.

Míchání nastavíme podle upraveného vzorce:

```odin
gpu.cmd_set_blend_state(
    cmd_buf,
    {
        enable = true,
        color_op = .Add,
        src_color_factor = .One,
        dst_color_factor = .One_Minus_Src_Alpha,
        alpha_op = .Add,
        src_alpha_factor = .One,
        dst_alpha_factor = .One_Minus_Src_Alpha,
        color_write_mask = gpu.Color_Components_All,
    },
)
```

Faktory říkají, čím se zdroj a cíl vynásobí, a `color_op`, co se s nimi pak stane. První vzorec by měl
`src_color_factor = .Src_Alpha`. Pro alfu se faktory zadávají zvlášť, výsledná alfa nás ale nezajímá, protože textura se
scénou se už do ničeho nemíchá. V `color_write_mask` nesmíme zapomenout na složky, které se mají zapsat, jinak by se
nezapsalo nic.

Nastavení platí do dalšího `cmd_set_blend_state` nebo do konce render passu. Každý nový render pass začíná v no_gfx
s vypnutým mícháním, takže závěrečný tone mapping ho vypínat nemusí.

> Tohle není celá pravda o skle. Barevné sklo ve skutečnosti světlo za sebou **násobí**: červené propustí červenou a
> ostatní pohltí. S operací over se spíš chová jako tenký barevný závoj, který i sám odráží světlo (proto skla ztmavnou,
> když se od slunce odvrátí). Obraz za skleněnou koulí by se také měl lámat a u okraje víc zrcadlit. Násobení si
> vyzkoušíte ve cvičení 1, odrazy přijdou na řadu v kapitole 14.

## 13.4 Oheň a kouř

Kouř ani plamen nemají povrch, který by šel poskládat z trojúhelníků. Kreslí se jako **částice**: spousta malých
rozmazaných skvrn, které dohromady vypadají jako oblak. Naše skvrna je čtverec, ve fragment shaderu se od středu
k okraji plynule ztrácí:

```
density := max(1.0 - dot(input.corner, input.corner), 0.0);
return input.color * (density * density);
```

Aby čtverec nebyl nikdy vidět z boku, natočíme ho vždy ke kameře. Takovému čtverci se říká **billboard**. Vertex shader
k tomu potřebuje směry „doprava" a „nahoru" z pohledu kamery, a to jsou první dva sloupce její matice otočení:

```
world_pos := particle.pos + particle.radius * (corner.x * data.camera_right + corner.y * data.camera_up);
```

Všechny částice jsou instance (kapitola 9) jediného kreslení. Každá má polohu, poloměr a barvu, a tu počítá CPU jen
z času. Částice vznikne, chvíli stoupá, zanikne a začne znovu. Žádný stav si nepamatujeme.

### Jedno nastavení pro obojí

Kouř zakrývá, co je za ním. Oheň naopak nezakrývá skoro nic, jen přidává světlo. Dvě různá míchání? S předem vynásobenou
alfou ne. Dosaďte do vzorce `zdroj + cíl * (1 - alfa)` nulovou alfu a zbude `zdroj + cíl`, tedy prosté sčítání světla:

| | Barva (už vynásobená) | Alfa | Co udělá |
|---|---|---|---|
| kouř | šedá · alfa | do 0,4 | zakryje kus pozadí a přidá svou šeď |
| oheň | oranžová, až 1,6 | 0 | jen přičte světlo (**aditivní míchání**) |

Oheň i kouř proto kreslíme najednou, stejným shaderem i nastavením.

Jen sčítání nezávisí na pořadí, protože a + b = b + a. Samotný oheň bychom řadit nemuseli. Kouř ano, a tak seřadíme celé
pole částic. Mezi ostatními průhlednými věcmi je oheň s kouřem jedna položka se vzdáleností svého středu. Díky tomu je
sklo za ohněm pod plameny a sklo před ním přes ně.

Součet několika plamenů snadno přesáhne 1. Nevadí to, textura `.RGBA16_Float` ho uloží a tone mapping stlačí. Proto je
střed ohně skoro bílý a okraje oranžové, i když všechny jeho částice mají stejný odstín.

> Všimněte si rovné hrany, kde plamen vyrůstá z ohniště. Čtverec částice tam protíná krychli a test hloubky ho ostře
> ořízne. Hry to řeší **měkkými částicemi** (*soft particles*): shader si přečte hloubku scény a částici těsně před
> povrchem ztlumí.

## 13.5 Kdy řazení nestačí

Řadíme celé objekty podle vzdálenosti jejich středu. To je jen odhad a dá se vymyslet, kdy selže:

![Protínající se skla a malé sklo za velkým](obrazky/13-selhani.svg)

- **Objekty se protínají.** Vlevo je blíž jedno sklo, vpravo druhé. Žádné pořadí není správné pro všechny pixely.
- **Velký a malý objekt.** Malé sklo je celé za velkým, ale jeho střed je ke kameře blíž.
- **Objekt zakrývá sám sebe.** Jeho trojúhelníky se kreslí v pořadí, v jakém jsou v index bufferu.

### Dvě strany koule

Třetí případ má i naše koule: skrz přední stěnu je vidět zadní. Zadní stěnu zrovna GPU obvykle zahazuje, protože je
odvrácená (kapitola 6), tady ji ale vidět chceme. Nakreslíme proto každé sklo dvakrát. Nejdřív jen odvrácené
trojúhelníky, pak jen přivrácené:

```odin
for cull_mode in ([?]gpu.Cull_Mode{.Cull_CCW, .Cull_CW}) {
    gpu.cmd_set_raster_state(cmd_buf, {cull_mode = cull_mode})
    gpu.cmd_draw_indexed(cmd_buf, data, data, meshes[objects[item.object_index].mesh].indices)
}
```

U koule, krychle a každého jiného **konvexního** tvaru je to přesné: odvrácené strany jsou vždy za přivrácenými. Na
kouli díky tomu najdete dva odlesky slunce, jeden na přední stěně a druhý zevnitř na zadní. Sklo ve tvaru konvice by
takhle úplně správně nevyšlo. Rovným sklům dvojí kreslení neškodí, jejich čtverec projde vždycky jen jednou.

Normála odvrácené strany míří od nás, takže by osvětlení nevyšlo. Shader ji v tom případě otočí:

```
if dot(normal, to_camera) < 0.0 { normal = -normal; }
```

### Co s tím dál

Běžná odpověď je chyby nedělat vidět: velká skla rozdělit na menší, neprotínat je a u kouře se spolehnout na to, že malé
přehození nikdo nepozná. Pro náročnější případy existuje *order-independent transparency*, tedy průhlednost nezávislá na
pořadí. Shader si třeba uloží všechny vrstvy každého pixelu do paměti a na závěr je seřadí, nebo se správný výsledek jen
odhadne z váženého průměru vrstev. Obojí je dražší nebo méně přesné, a tak většina her pořád řadí.

### Co průhlednost stojí

Hloubkový buffer šetří práci: fragment za neprůhledným povrchem se většinou zahodí ještě před shaderem. Průhledné vrstvy
se počítají všechny. Když se kamera ponoří do kouře z padesáti velkých částic, spustí se pro každý pixel padesát
shaderů. Říká se tomu **overdraw** a kouř bývá dražší než dům, který z něj vyčnívá. Částice proto mívají jednoduchý
shader, v našem není ani textura, ani osvětlení.

Průhledné věci také nejsou v hloubkovém bufferu. Kdo z něj později čte, vidí jen to, co je za nimi.

A stíny? Stínová mapa umí jen „svítí" a „nesvítí", ne „svítí ze 70 %". Skla ani kouř do ní nekreslíme, a tak stín
nevrhají vůbec.

## 13.6 Díry podle textury

Drátěný plot by se dal vymodelovat, ale byly by to tisíce trojúhelníků. Stejně tak koruna stromu. Levnější je obyčejný
čtverec s texturou, která má mezi dráty alfu 0. Drát je přitom neprůhledný. Nepotřebujeme sklo, jen se rozhodnout, kde
povrch je. Klávesa F přepíná tři způsoby (zleva), nahoře zblízka a dole z dálky:

![Alpha test, alpha to coverage a míchání](obrazky/13-plot.png)

### Alpha test

Nejjednodušší je fragment s malou alfou zahodit. V NOSL k tomu slouží příkaz `discard`:

```
if texel.a * obj.alpha < 0.5 { discard; }
```

Zahozený fragment nezapíše ani barvu, ani hloubku, jako by tam trojúhelník nebyl. Zbytek je obyčejný neprůhledný povrch.
Zapisuje hloubku a **nemusí se řadit**. Stejný test používá i shader pro stínovou mapu, takže plot vrhá stín pletiva
a ne plné desky.

Má to dvě vady:

- **Zubaté hrany.** MSAA vyhlazuje jen okraje trojúhelníků. Tady je hrana uvnitř a shader ji rozhodne pro celý pixel.
- **Drát se v dálce rozpadne.** Mipmapy průměrují i alfu. Jakmile je texel širší než drát, vyjde jeho alfa pod 0,5
  a test ho zahodí. Na obrázku z pletiva zbyly tečky, na křížení drátů.

> `discard` má i skrytou cenu. GPU obvykle hloubku zapíše ještě před fragment shaderem. Když ale shader může fragment
> zahodit, musí se zápisem počkat, až doběhne. Proto máme `opaque_frag` a `alpha_test_frag` zvlášť a ostatní objekty
> test neplatí.

### Alpha to coverage

S MSAA má pixel čtyři vzorky (kapitola 11). Místo „celý, nebo nic" tedy můžeme zakrýt jen některé: při alfě 0,5 dva ze
čtyř, při 0,25 jeden. Resolve je pak zprůměruje. Převod alfy na počet zakrytých vzorků zařídí GPU, stačí ho zapnout:

```odin
gpu.cmd_set_raster_state(cmd_buf, {cull_mode = .None, alpha_to_coverage = true})
```

Fragment shader `coverage_frag` je stejný jako `opaque_frag` pro neprůhledné objekty, jen místo jedničky vrací alfu.
Barva zůstává **nevynásobená** a míchání je vypnuté.

> Proč nemají oba případy společný shader? U neprůhledných objektů přece alfu nikdo nečte. Podle Vulkanu by to šlo, ale
> na macOS by plot vypadal jako plná deska. Ovladač KosmicKrisp totiž alpha to coverage vkládá přímo do přeloženého
> shaderu a ve verzi z Mesy 26.3.3 zapomíná, že ho má pro obě nastavení přeložit zvlášť. Plot by dostal verzi přeloženou
> pro podlahu.

Hrany jsou hladší a v dálce drát plynule bledne. Zakryté vzorky přitom zapíšou hloubku, takže se ani teď nic řadit
nemusí. Nevýhodou je, že se čtyřmi vzorky existuje jen pět stupňů průhlednosti. U hrany drátu to nevadí, na sklo by to
nestačilo. (Které vzorky přesně se zakryjí, si volí GPU, takže se obraz může mezi grafickými kartami trochu lišit.)

### Míchání

Plot můžeme kreslit i jako sklo. Hrany jsou nejhladší, ale musí se řadit s ostatními průhlednými věcmi. U pěti dílců je
to snadné, u koruny s tisíci listy ne.

Shrnuto:

| | Hrany | Řazení | Hloubka | Kdy použít |
|---|---|---|---|---|
| alpha test | zubaté | ne | zapisuje | bez MSAA, do stínových map |
| alpha to coverage | hladké, 5 stupňů | ne | zapisuje | listí, tráva, ploty s MSAA |
| míchání | hladké | ano | jen čte | sklo, kouř, pár samostatných objektů |

### Barva průhledných texelů

Jakou barvu dát texelu, který není vidět? Zdálo by se, že je to jedno. Lineární filtr a mipmapy ale průměrují sousední
texely celé, i s jejich barvou. Kdyby byly díry černé, promíchala by se černá do okrajů drátu a kolem něj by vznikl
tmavý lem. Program proto dává všem texelům **stejnou** barvu a mění jen alfu:

```odin
texel = {255, 255, 255, is_wire ? 255 : 0}
```

U obrázků z grafických editorů na to myslete, průhledná místa v nich často mají černou nebo bílou. Druhá možnost je
vynásobit alfou i texely v textuře. Předem vynásobené barvy se průměrují správně.

## Shrnutí

- Míchání spočítá novou barvu pixelu z barvy fragmentu a z toho, co už v obraze je. GPU ho provádí v pořadí kreslení.
- Nejdřív neprůhledné objekty se zápisem hloubky, potom průhledné od nejvzdálenějšího a hloubku jen porovnávat.
- S předem vynásobenou alfou platí `zdroj + cíl * (1 - alfa)`. Lesk se alfou materiálu nenásobí a nulová alfa znamená
  prosté přičtení světla.
- Částice jsou čtverce natočené ke kameře, kreslené jako instance.
- Řazení podle středů je odhad. U konvexních tvarů pomůže nakreslit nejdřív odvrácené a pak přivrácené strany.
- Díry v neprůhledném povrchu nepotřebují míchání. Stačí `discard`, nebo s MSAA alpha to coverage.
- Průhledné texely mají mít stejnou barvu jako okolí, filtr ji průměruje také.

## Pojmy z této kapitoly

| Pojem | Význam |
|---|---|
| alfa | neprůhlednost, 0 je průhledný a 1 neprůhledný povrch |
| míchání (*blending*) | výpočet nové barvy pixelu z barvy fragmentu a barvy v attachmentu |
| zdroj a cíl (*source*, *destination*) | barva z fragment shaderu a barva, která už v attachmentu je |
| over | míchání, které zdroj položí přes cíl podle alfy |
| předem vynásobená alfa (*premultiplied alpha*) | barva, která už je alfou vynásobená |
| aditivní míchání | prosté sečtení barev, nezávisí na pořadí |
| *painter's algorithm* | kreslení od nejvzdálenějšího k nejbližšímu |
| částice | malé skvrny, ze kterých se skládá kouř, oheň nebo jiskry |
| billboard | čtverec natočený vždy ke kameře |
| overdraw | opakované počítání barvy téhož pixelu |
| alpha test | zahození fragmentů s malou alfou |
| alpha to coverage | převod alfy na počet zakrytých vzorků MSAA |

## Co si vyzkoušet

1. Udělejte ze skel barevné filtry. Nakreslete je s `src_color_factor = .Zero` a `dst_color_factor = .Src_Color` a jako
   barvu z shaderu vraťte přímo `obj.color`. Pro částice nastavte zase původní míchání. Přepněte na režim 2. Proč teď na
   pořadí skel nezáleží? A proč pořád záleží na pořadí skla a ohně?
2. Dejte průhledným texelům plotu černou barvu (`texel = is_wire ? 255 : 0`). Ve kterých způsobech kreslení je tmavý
   lem vidět a proč?
3. Dejte částicím ohně alfu 0,5 místo 0. Jak se plamen změní? Zkuste to i proti světlé obloze.
4. V režimu 3 zapněte řazení (změňte podmínku na `mode != .Not_Sorted`) a zápis hloubky nechte. Obraz je skoro stejný
   jako v režimu 1. Proč? Pak vynechte jen řazení částic. Co se stane s kouřem?
5. Přisuňte skla ke středu, v `translate({0, 0, 1.1})` zmenšete 1,1 na 0,2. Skla se protnou. Najděte místo, kde je
   pořadí špatně. Pomohlo by rozdělit každé sklo svisle na dvě poloviny?
6. Nakreslete kouli jediným kreslením s `cull_mode = .None`. V jakém pořadí se kreslí její trojúhelníky a kde by to
   mohlo být vidět? Pak ji nakreslete jen s `.Cull_CW`. Co jí chybí?
7. Nastavte `Msaa_Samples` na 1. Attachment s jedním vzorkem nejde převést pomocí `.Resolve`, scénu proto kreslete
   rovnou do `scene_texture`. Co z alpha to coverage zbylo?
8. Vyrobte stín skla. Kreslete skla do stínové mapy shaderem, který podle jemné šachovnice z UV (funkce `fract`) zahodí
   polovinu fragmentů. Proč filtr PCF udělá z šachovnice polostín?
9. Přidejte jiskry: malé jasné částice, které vyletí z ohně a obloukem spadnou. Jejich polohu jde také spočítat jen
   z času. Musí se řadit?

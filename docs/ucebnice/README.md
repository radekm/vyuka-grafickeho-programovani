# Učebnice moderního grafického programování

Učebnice grafického programování v jazyce Odin nad grafickým API [no_gfx](https://github.com/leotmp/no_gfx_api).
Ke každé kapitole patří program v adresáři `examples/`.

## Obsah

0. [Úvod](00-uvod.md): co je GPU, k čemu je grafické API, proč no_gfx, instalace
1. [Okno a barva](01-okno-a-barva.md): okno, swapchain, smyčka snímků, render pass, semafory, snímky v letu
2. [První trojúhelník a první shadery](02-prvni-trojuhelnik.md): shadery, jazyk NOSL, souřadnice NDC, rasterizace,
   interpolace, data pro shadery přes ukazatel, orientace trojúhelníku
3. [Paměť GPU](03-pamet-gpu.md): typy paměti, kopírování na GPU, bariéry, arény a data na snímek, animace
   v čase
4. [2D transformace](04-2d-transformace.md): body a vektory, souřadnicové soustavy, posun, otočení a měřítko maticí,
   homogenní souřadnice, skládání transformací, poměr stran okna
5. [Textury](05-textury.md): UV souřadnice, nahrání textury, tabulka textur a samplerů, filtrování, mipmapy,
   adresování, sRGB a lineární barvy
6. [Do 3D](06-do-3d.md): matice 4×4, kamera, perspektiva, ořezání, hloubkový buffer, odvrácené stěny, anizotropní
   filtrování
7. [Sítě a indexy](07-site-a-indexy.md): index buffer, sdílení vrcholů, normály, koule, načtení modelu OBJ
8. [Osvětlení](08-osvetleni.md): rozptýlené světlo (Lambert), lesk (Blinn–Phong), převod normál, slunce, lampy a okolní
   světlo, sčítání světel
9. [Mnoho objektů](09-mnoho-objektu.md): instancing, úsporná data instancí, pohyb ve vertex shaderu, pole struktur,
   nepřímé kreslení
10. [Compute shadery](10-compute-shadery.md): skupiny vláken, zápis do paměti a do textury, simulace vlnění, dvě
    střídající se pole, bariéry mezi výpočtem a kreslením
11. [Kreslení mimo obrazovku](11-kresleni-mimo-obrazovku.md): render targety, trojúhelník přes celý obraz, HDR, expozice
    a tone mapping, rozmazání a záře, vyhlazování hran (MSAA)
12. [Stíny](12-stiny.md): stínová mapa, ortografická projekce, falešné stíny a posun podél normály, porovnávací sampler,
    filtrování okrajů (PCF), stíny lamp
13. [Průhlednost](13-pruhlednost.md): míchání barev a alfa, předem vynásobená alfa, pořadí kreslení, částice, vyřezané
    textury a alpha to coverage
14. [Úvod do PBR](14-uvod-do-pbr.md): drsnost a kovovost, zachování energie, mikroplošky, Fresnelův jev, světlo z okolí
    a krychlové textury, normálové mapy a tangenty
15. [Kreslení řízené GPU](15-kresleni-rizene-gpu.md): roviny záběru, výběr viditelných instancí v compute shaderu,
    prefixový součet, úrovně detailu, čtení výsledků zpátky na CPU
16. [Deferred rendering](16-deferred-rendering.md) (nepovinná): více barevných attachmentů, G-buffer, poloha z hloubky,
    dosah světla, objemy světel, seznamy světel pro dlaždice
17. [Raytracing](17-raytracing.md) (nepovinná): paprsek a trojúhelník, strom kvádrů (BVH), path tracing, náhodné vzorky
    a jejich výběr, stínové paprsky, lom světla, hardwarový raytracing

Přílohy:

- A. [Referenční příručka NOSL](priloha-a-nosl.md): typy, operátory, atributy, vestavěné funkce, co v jazyce
  chybí a čím to nahradit, chyby překladu
- B. [Tahák lineární algebry pro grafiku](priloha-b-linearni-algebra.md): vzorce pro vektory a matice, skládání
  a inverze, kamera a projekce, převody mezi soustavami, roviny a paprsky, časté chyby
- C. [Ladění](priloha-c-ladeni.md): hlášky validačních vrstev, prázdné okno, hodnoty jako barvy, kontrola ukazatelů
  na GPU, záznam snímku, chyby v synchronizaci, měření výkonu

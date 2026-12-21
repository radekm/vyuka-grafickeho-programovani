// Program ke kapitole 5: dva obdélníky s texturami. Levý ukazuje zvětšený obrázek krajinky načtený ze souboru PNG,
// pravý šachovnici, kterou textura opakuje mnohokrát vedle sebe. Šachovnice se pomalu otáčí a mění velikost, takže
// je vidět, jak se textura chová při zmenšení. Klávesy 2 až 5 přepínají na chybná nastavení nebo na zobrazení mip
// úrovní, klávesa 1 vrátí správný režim. Mezerník pozastaví animaci, Escape program ukončí.
package main

import "core:fmt"
import "core:image/png"
import "core:math"
import "core:slice"

import sdl "vendor:sdl3"

import "../../third_party/no_gfx/gpu"

Frames_In_Flight :: 2

View_Radius :: 1.0

// Všechny textury mají stejnou velikost. Mip úroveň 0 má 128 × 128 texelů, každá další má poloviční šířku i výšku,
// poslední úroveň 7 má 1 × 1 texel.
Texture_Size :: 128
Mip_Count :: 8

// Šachovnice má políčka 4 × 4 texely, celá textura tak obsahuje 32 × 32 políček.
Checker_Cell_Size :: 4

// Polovina strany obou obdélníků a vzdálenost jejich středů od osy y, obojí v jednotkách světa.
Panel_Half_Size :: 0.8
Panel_Offset :: 0.85

// Šachovnice se opakuje 2^(Checker_Repeat_Exp ± Checker_Repeat_Amp) krát, tedy jednou až 64krát. Na začátku
// animace se opakuje jen jednou. Rychlosti jsou v radiánech za sekundu.
Checker_Repeat_Exp :: 3.0
Checker_Repeat_Amp :: 3.0
Checker_Zoom_Speed :: 0.3
Checker_Spin_Speed :: 0.1

Quad_Vertex_Count :: 6

Mode :: enum {
    Correct,
    Nearest_Filtering,
    No_Mipmaps,
    // Místo šachovnice a krajinky se kreslí textura, jejíž mip úrovně mají různé barvy.
    Mip_Levels,
    // Textury se čtou, jako by v nich byly lineární hodnoty, i když obsahují hodnoty v sRGB.
    No_Srgb_Decoding,
}

Mode_Names := [Mode]string {
    .Correct = "Correct",
    .Nearest_Filtering = "Nearest Filtering",
    .No_Mipmaps = "No Mipmaps (wrong)",
    .Mip_Levels = "Mip Levels Colored",
    .No_Srgb_Decoding = "Textures Without sRGB Decoding (wrong)",
}

// Textury v tabulce textur. Hodnota enumu je zároveň index textury v tabulce, kterým ji vybírá shader.
Texture_Id :: enum u32 {
    Landscape,
    // Stejné texely jako Landscape, ale formát bez převodu z sRGB.
    Landscape_Unorm,
    Checker,
    Checker_Unorm,
    // Šachovnice, která má jen mip úroveň 0.
    Checker_No_Mips,
    Mip_Levels,
}

// Samplery v tabulce samplerů, hodnota enumu je opět index.
Sampler_Id :: enum u32 {
    Linear_Repeat,
    Nearest_Repeat,
    Linear_Clamp,
    Nearest_Clamp,
}

// Následující tři struktury musí mít stejné položky jako stejnojmenné struktury v shaders/textured.nosl.
Vertex :: struct {
    pos: [2]f32,
    uv: [2]f32,
}

Frame_Data :: struct {
    world_to_ndc: matrix[3, 3]f32,
}

Object_Data :: struct {
    verts: rawptr,
    frame: rawptr,
    model: matrix[3, 3]f32,
    uv_transform: matrix[3, 3]f32,
    texture_index: Texture_Id,
    sampler_index: Sampler_Id,
}

// Matice posunu, otočení a změny měřítka jsou stejné jako v kapitole 4.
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

main :: proc() {
    // 1. Okno a GPU stejně jako v předchozích kapitolách.
    if !sdl.Init({.VIDEO}) {
        fmt.panicf("SDL_Init failed: %v", sdl.GetError())
    }
    defer sdl.Quit()

    // Na macOS musí SDL použít stejný Vulkan loader jako no_gfx (ten pak načte ovladač KosmicKrisp).
    // Loader z Homebrew macOS najde díky proměnné DYLD_FALLBACK_LIBRARY_PATH, viz docs/instalace.md.
    when ODIN_OS == .Darwin {
        if !sdl.Vulkan_LoadLibrary("libvulkan.1.dylib") {
            fmt.panicf("Cannot load libvulkan.1.dylib, is DYLD_FALLBACK_LIBRARY_PATH set? %v", sdl.GetError())
        }
    }

    window := sdl.CreateWindow("Textures", 1100, 600, {.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY})
    if window == nil {
        fmt.panicf("SDL_CreateWindow failed: %v", sdl.GetError())
    }
    defer sdl.DestroyWindow(window)

    if !gpu.init() {
        panic("gpu.init failed")
    }
    defer gpu.cleanup()

    // Novinka: swapchain ve formátu sRGB. Shader do něj zapisuje lineární hodnoty a GPU je při zápisu samo převede
    // do sRGB, které očekává monitor. Proto i `clear_color` níže zadáváme lineárně.
    gpu.swapchain_create_from_sdl(window, Frames_In_Flight, .SDR_Linear)

    // 2. Shadery.
    vert_shader := gpu.shader_create(#load("shaders/textured.vert.spv", []u32), .Vertex)
    defer gpu.shader_destroy(vert_shader)
    frag_shader := gpu.shader_create(#load("shaders/textured.frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(frag_shader)

    // 3. Obsah textur připravíme na CPU. Texel má čtyři bajty v pořadí červená, zelená, modrá, alfa (neprůhlednost,
    // zatím ji nepoužíváme). Řádky jdou shora dolů: první texel je levý horní roh obrázku.
    //
    // Krajinku načteme ze souboru PNG, který program obsahuje díky `#load`. Soubor PNG ukládá barvy v sRGB,
    // stejně jako téměř všechny obrázky.
    landscape, landscape_err := png.load_from_bytes(#load("assets/landscape.png"), {.alpha_add_if_missing})
    if landscape_err != nil {
        fmt.panicf("Cannot load landscape.png: %v", landscape_err)
    }
    defer png.destroy(landscape)
    if landscape.width != Texture_Size || landscape.height != Texture_Size || landscape.depth != 8 {
        fmt.panicf("landscape.png must be %v × %v with 8 bits per channel", Texture_Size, Texture_Size)
    }
    landscape_texels := (cast([^][4]u8)raw_data(landscape.pixels))[:Texture_Size * Texture_Size]

    // Černobílou šachovnici vyrobíme v programu. Černá a bílá mají v sRGB i lineárně stejné hodnoty 0 a 255.
    checker_texels := make([][4]u8, Texture_Size * Texture_Size)
    defer delete(checker_texels)
    for y in 0 ..< Texture_Size {
        for x in 0 ..< Texture_Size {
            white := (x / Checker_Cell_Size + y / Checker_Cell_Size) % 2 == 0
            checker_texels[y * Texture_Size + x] = white ? {255, 255, 255, 255} : {0, 0, 0, 255}
        }
    }

    // Textura pro zobrazení mip úrovní: každá úroveň má celá jednu barvu. Úrovně jsou v poli za sebou, úroveň 0
    // zabírá 128 × 128 texelů, úroveň 1 64 × 64 atd.
    mip_level_colors := [Mip_Count][4]u8 {
        {230, 40, 40, 255}, // 0: červená
        {240, 150, 30, 255}, // 1: oranžová
        {240, 230, 40, 255}, // 2: žlutá
        {60, 200, 60, 255}, // 3: zelená
        {40, 210, 220, 255}, // 4: tyrkysová
        {50, 90, 240, 255}, // 5: modrá
        {150, 60, 230, 255}, // 6: fialová
        {240, 240, 240, 255}, // 7: bílá
    }
    mip_level_texels := make([dynamic][4]u8)
    defer delete(mip_level_texels)
    for color, level in mip_level_colors {
        level_size := Texture_Size >> uint(level)
        for _ in 0 ..< level_size * level_size {
            append(&mip_level_texels, color)
        }
    }

    // 4. Textury v paměti GPU. Formát říká, jak se bajty texelu převádějí na čísla, která dostane shader.
    // `_Unorm` znamená, že se bajt 0–255 jen vydělí 255. `_SRGB` znamená, že se bajt navíc převede z sRGB na
    // lineární hodnotu. Usage `.Sampled` dovolí z textury číst v shaderu, `.Transfer_Src` je potřeba při výpočtu
    // mip úrovní, kdy se z textury kopíruje do ní samé.
    Texture_Source :: struct {
        texels: [][4]u8,
        format: gpu.Texture_Format,
        mip_count: u32,
    }
    texture_sources := [Texture_Id]Texture_Source {
        .Landscape = {landscape_texels, .RGBA8_SRGB, Mip_Count},
        .Landscape_Unorm = {landscape_texels, .RGBA8_Unorm, Mip_Count},
        .Checker = {checker_texels, .RGBA8_SRGB, Mip_Count},
        .Checker_Unorm = {checker_texels, .RGBA8_Unorm, Mip_Count},
        .Checker_No_Mips = {checker_texels, .RGBA8_SRGB, 1},
        .Mip_Levels = {mip_level_texels[:], .RGBA8_SRGB, Mip_Count},
    }
    textures: [Texture_Id]gpu.Texture
    for source, id in texture_sources {
        textures[id] = gpu.texture_alloc_and_create(
            {
                type = .D2,
                dimensions = {Texture_Size, Texture_Size, 1},
                mip_count = source.mip_count,
                format = source.format,
                usage = {.Sampled, .Transfer_Src},
            },
        )
    }
    defer for texture in textures {
        gpu.texture_free_and_destroy(texture)
    }

    // 5. Obdélník v paměti `.GPU`. Poloha jde od −1 do 1 s osou y nahoru, UV od 0 do 1 s osou v dolů, protože
    // řádky textury jdou shora dolů. Levý horní roh obdélníku tak dostane levý horní roh textury.
    quad := gpu.mem_alloc(Vertex, Quad_Vertex_Count, .GPU)
    defer gpu.mem_free(quad)

    // Všechna data pro GPU nahrajeme přes jednu dočasnou arénu v paměti `.Default`. Kopie do textury vyžaduje, aby
    // data začínala na adrese dělitelné velikostí texelu (4 bajty). Aréna ukládá data těsně za sebe a všechny
    // velikosti jsou násobky 4, takže to platí.
    staging := gpu.arena_create(1024 * 1024)

    quad_staging := gpu.arena_alloc(&staging, Vertex, Quad_Vertex_Count)
    quad_staging.cpu[0] = {pos = {-1, -1}, uv = {0, 1}}
    quad_staging.cpu[1] = {pos = {1, -1}, uv = {1, 1}}
    quad_staging.cpu[2] = {pos = {1, 1}, uv = {1, 0}}
    quad_staging.cpu[3] = {pos = {-1, -1}, uv = {0, 1}}
    quad_staging.cpu[4] = {pos = {1, 1}, uv = {1, 0}}
    quad_staging.cpu[5] = {pos = {-1, 1}, uv = {0, 0}}

    upload_cmd_buf := gpu.commands_begin(.Main)
    gpu.cmd_mem_copy(upload_cmd_buf, quad, quad_staging)

    // Do textur nahrajeme mip úroveň 0. Textura Mip_Levels je výjimka, té nahrajeme všechny úrovně.
    for source, id in texture_sources {
        texels_staging := gpu.arena_alloc(&staging, [4]u8, len(source.texels))
        copy(texels_staging.cpu, source.texels)
        level_count := id == .Mip_Levels ? u32(Mip_Count) : 1
        level_start := 0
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
    }
    // Ostatní mip úrovně spočítá GPU: každou úroveň zmenší z předchozí na polovinu a sousední texely zprůměruje.
    // Nejdřív ale musí doběhnout kopírování do úrovně 0, ze které se čte.
    gpu.cmd_barrier(upload_cmd_buf, .Transfer, .Transfer)
    for texture, id in textures {
        if id != .Mip_Levels {
            gpu.cmd_generate_mipmaps(upload_cmd_buf, texture)
        }
    }
    gpu.cmd_barrier(upload_cmd_buf, .Transfer, .All)

    upload_sem := gpu.semaphore_create(0)
    defer gpu.semaphore_destroy(upload_sem)
    gpu.cmd_add_signal_semaphore(upload_cmd_buf, upload_sem, 1)
    gpu.queue_submit(.Main, {upload_cmd_buf})

    // 6. Tabulka textur a tabulka samplerů (dohromady descriptor heap). Shader v nich textury a samplery vybírá
    // indexem. Do tabulky textur nedáváme přímo texturu, ale popis, jak se z ní má číst (descriptor). Prázdné
    // `Texture_View_Info` znamená: celou texturu, všechny mip úrovně, ve formátu textury.
    heap := gpu.descriptor_heap_create(texture_count = len(Texture_Id), sampler_count = len(Sampler_Id))
    defer gpu.descriptor_heap_destroy(heap)

    texture_descriptors: [Texture_Id]gpu.Texture_Descriptor
    for texture, id in textures {
        texture_descriptors[id] = gpu.texture_view_descriptor(texture, {})
    }
    gpu.descriptor_heap_set_textures(heap, 0, slice.enumerated_array(&texture_descriptors))

    // Sampler určuje, jak se z textury čte: `mag_filter` platí, když je texel na obrazovce větší než pixel,
    // `min_filter`, když je menší, `mip_filter` říká, jak se kombinují sousední mip úrovně. Režim adresování
    // `.Repeat` (výchozí) opakuje texturu donekonečna, UV souřadnice 1.25 se čte stejně jako 0.25. Režim
    // `.Clamp_To_Edge` místo toho UV omezí na rozsah 0 až 1, takže se za okrajem opakují krajní texely.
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
        .Nearest_Clamp = gpu.sampler_descriptor(
            {
                min_filter = .Nearest,
                mag_filter = .Nearest,
                mip_filter = .Nearest,
                address_mode_u = .Clamp_To_Edge,
                address_mode_v = .Clamp_To_Edge,
            },
        ),
    }
    gpu.descriptor_heap_set_samplers(heap, 0, slice.enumerated_array(&samplers))

    gpu.semaphore_wait(upload_sem, 1)
    gpu.arena_destroy(&staging)

    // 7. Arény pro data snímků jako v kapitole 3.
    frame_arenas: [Frames_In_Flight]gpu.Arena
    for &arena in frame_arenas {
        arena = gpu.arena_create(64 * 1024)
    }
    defer for &arena in frame_arenas {
        gpu.arena_destroy(&arena)
    }

    frame_sem := gpu.semaphore_create(0)
    defer gpu.semaphore_destroy(frame_sem)

    swapchain_size: [2]i32
    mode := Mode.Correct
    title_mode: Maybe(Mode)
    paused := false
    anim_time: f32
    last_ticks := sdl.GetTicksNS()
    next_frame := u64(1)

    // 8. Smyčka snímků.
    main_loop: for {
        free_all(context.temp_allocator)

        event: sdl.Event
        for sdl.PollEvent(&event) {
            #partial switch event.type {
            case .QUIT, .WINDOW_CLOSE_REQUESTED:
                break main_loop
            case .KEY_DOWN:
                switch event.key.key {
                case sdl.K_ESCAPE:
                    break main_loop
                case sdl.K_1:
                    mode = .Correct
                case sdl.K_2:
                    mode = .Nearest_Filtering
                case sdl.K_3:
                    mode = .No_Mipmaps
                case sdl.K_4:
                    mode = .Mip_Levels
                case sdl.K_5:
                    mode = .No_Srgb_Decoding
                case sdl.K_SPACE:
                    if !event.key.repeat {
                        paused = !paused
                    }
                }
            }
        }

        if title_mode != mode {
            title := fmt.ctprintf("Textures - %v: %v (keys 1-5, Space pauses)", int(mode) + 1, Mode_Names[mode])
            sdl.SetWindowTitle(window, title)
            title_mode = mode
        }

        now := sdl.GetTicksNS()
        if !paused {
            anim_time += f32(now - last_ticks) / 1e9
        }
        last_ticks = now

        pixel_size: [2]i32
        sdl.GetWindowSizeInPixels(window, &pixel_size.x, &pixel_size.y)
        if .MINIMIZED in sdl.GetWindowFlags(window) || pixel_size.x <= 0 || pixel_size.y <= 0 {
            sdl.Delay(16)
            continue
        }

        if next_frame > Frames_In_Flight {
            gpu.semaphore_wait(frame_sem, next_frame - Frames_In_Flight)
        }
        frame_arena := &frame_arenas[next_frame % Frames_In_Flight]
        gpu.arena_free_all(frame_arena)

        if pixel_size != swapchain_size {
            gpu.swapchain_resize({u32(pixel_size.x), u32(pixel_size.y)})
            swapchain_size = pixel_size
        }
        swapchain_image := gpu.swapchain_acquire_next()
        if swapchain_image == {} {
            gpu.swapchain_resize({u32(pixel_size.x), u32(pixel_size.y)})
            continue
        }
        // Když systém swapchain v sRGB nenabízí, no_gfx tiše použije jiný formát a barvy by byly špatně.
        if swapchain_image.format != .BGRA8_SRGB && swapchain_image.format != .RGBA8_SRGB &&
           swapchain_image.format != .ABGR8_SRGB {
            fmt.panicf("The swapchain does not use an sRGB format, it uses %v", swapchain_image.format)
        }

        aspect := f32(pixel_size.x) / f32(pixel_size.y)
        view_scale := [2]f32{1, 1}
        if aspect >= 1 {
            view_scale.x = 1 / aspect
        } else {
            view_scale.y = aspect
        }
        frame_data := gpu.arena_alloc(frame_arena, Frame_Data)
        frame_data.cpu.world_to_ndc = scale({view_scale.x / View_Radius, -view_scale.y / View_Radius})

        // Šachovnici animujeme maticí UV souřadnic: v rovině textury ji zvětšíme (textura se pak opakuje vícekrát)
        // a otočíme kolem středu obdélníku, tedy kolem bodu (0.5, 0.5). Matice se čtou zprava.
        checker_repeat_exp := Checker_Repeat_Exp - Checker_Repeat_Amp * math.cos(anim_time * Checker_Zoom_Speed)
        checker_repeat := math.pow(2, checker_repeat_exp)
        checker_uv_transform :=
            translate({0.5, 0.5}) * rotate(anim_time * Checker_Spin_Speed) * scale({checker_repeat, checker_repeat}) *
            translate({-0.5, -0.5})

        // Krajinka je jeden obrázek, a proto ji čteme s `.Clamp_To_Edge`. S `.Repeat` by lineární filtr na jejím
        // horním okraji přimíchal trávu z protějšího, spodního okraje textury. Šachovnici naopak opakovat chceme.
        landscape_texture := Texture_Id.Landscape
        landscape_sampler := Sampler_Id.Linear_Clamp
        checker_texture := Texture_Id.Checker
        checker_sampler := Sampler_Id.Linear_Repeat
        switch mode {
        case .Correct:
        case .Nearest_Filtering:
            landscape_sampler = .Nearest_Clamp
            checker_sampler = .Nearest_Repeat
        case .No_Mipmaps:
            checker_texture = .Checker_No_Mips
        case .Mip_Levels:
            landscape_texture = .Mip_Levels
            checker_texture = .Mip_Levels
        case .No_Srgb_Decoding:
            landscape_texture = .Landscape_Unorm
            checker_texture = .Checker_Unorm
        }

        Panel :: struct {
            model: matrix[3, 3]f32,
            uv_transform: matrix[3, 3]f32,
            texture: Texture_Id,
            sampler: Sampler_Id,
        }
        panels := [?]Panel {
            // Jednotková matice UV nemění, krajinka se ukáže celá právě jednou.
            {translate({-Panel_Offset, 0}) * scale(Panel_Half_Size), 1, landscape_texture, landscape_sampler},
            {
                translate({Panel_Offset, 0}) * scale(Panel_Half_Size),
                checker_uv_transform,
                checker_texture,
                checker_sampler,
            },
        }

        cmd_buf := gpu.commands_begin(.Main)
        // Shadery mohou číst jen z tabulek, které jsou nastavené v command bufferu.
        gpu.cmd_set_desc_heap(cmd_buf, heap)
        gpu.cmd_begin_render_pass(
            cmd_buf,
            {color_attachments = {{texture = swapchain_image, clear_color = {0.004, 0.004, 0.007, 1}}}},
        )
        gpu.cmd_set_shaders(cmd_buf, vert_shader, frag_shader)
        for panel in panels {
            obj := gpu.arena_alloc(frame_arena, Object_Data)
            obj.cpu^ = {
                verts = quad.gpu.ptr,
                frame = frame_data.gpu.ptr,
                model = panel.model,
                uv_transform = panel.uv_transform,
                texture_index = panel.texture,
                sampler_index = panel.sampler,
            }
            // Vertex i fragment shader dostanou stejná data objektu.
            gpu.cmd_draw(cmd_buf, obj, obj, Quad_Vertex_Count)
        }
        gpu.cmd_end_render_pass(cmd_buf)
        gpu.cmd_add_signal_semaphore(cmd_buf, frame_sem, next_frame)
        gpu.queue_submit(.Main, {cmd_buf})

        gpu.swapchain_present(.Main, frame_sem, next_frame)
        next_frame += 1
    }

    gpu.wait_idle()
}

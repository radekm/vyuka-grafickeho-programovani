// Program ke kapitole 4: malá sluneční soustava. Slunce se otáčí kolem své osy, planeta obíhá kolem slunce a měsíc
// kolem planety. Polohu, natočení a velikost každého tělesa určuje matice 3×3, kterou CPU složí z posunů, otočení
// a změn měřítka. Klávesa 2 vypne korekci poměru stran okna, klávesa 3 prohodí pořadí matic u oběžné dráhy planety,
// klávesa 1 vrátí správný režim. Mezerník pozastaví animaci, Escape program ukončí.
package main

import "core:fmt"
import "core:math"

import sdl "vendor:sdl3"

import "../../third_party/no_gfx/gpu"

Frames_In_Flight :: 2

// Rozměry jsou v jednotkách světa. Okno vždy ukáže celý kruh o poloměru View_Radius kolem počátku.
View_Radius :: 1.0

// Rychlosti otáčení jsou v radiánech za sekundu, kladná rychlost otáčí proti směru hodinových ručiček.
Sun_Size :: 0.22
Sun_Spin_Speed :: 0.3
Planet_Orbit_Radius :: 0.6
Planet_Orbit_Speed :: 0.5
Planet_Size :: 0.08
Planet_Spin_Speed :: 2.0
Moon_Orbit_Radius :: 0.2
Moon_Orbit_Speed :: 2.0
Moon_Size :: 0.035

Ring_Segments :: 64
// Šířka prstence vzhledem k jeho poloměru 1.
Ring_Width :: 0.012

Square_Vertex_Count :: 6
Ring_Vertex_Count :: Ring_Segments * 6

Mode :: enum {
    Correct,
    No_Aspect_Correction,
    // Oběžná dráha planety složená jako posun · otočení místo otočení · posun.
    Wrong_Order,
}

Mode_Names := [Mode]string {
    .Correct = "Correct",
    .No_Aspect_Correction = "No Aspect Correction (wrong)",
    .Wrong_Order = "Wrong Order of Orbit Matrices (wrong)",
}

// Následující tři struktury musí mít stejné položky jako stejnojmenné struktury v shaders/scene.nosl.
Vertex :: struct {
    pos: [2]f32,
    brightness: f32,
}

Frame_Data :: struct {
    world_to_ndc: matrix[3, 3]f32,
}

Object_Data :: struct {
    verts: rawptr,
    frame: rawptr,
    model: matrix[3, 3]f32,
    color: [3]f32,
}

// Matice posunu o vektor `t`.
translate :: proc(t: [2]f32) -> matrix[3, 3]f32 {
    return {
        1, 0, t.x,
        0, 1, t.y,
        0, 0, 1,
    }
}

// Matice otočení kolem počátku o úhel `angle` v radiánech proti směru hodinových ručiček.
rotate :: proc(angle: f32) -> matrix[3, 3]f32 {
    c := math.cos(angle)
    s := math.sin(angle)
    return {
        c, -s, 0,
        s, c, 0,
        0, 0, 1,
    }
}

// Matice změny měřítka: složka x se násobí `s.x`, složka y `s.y`.
scale :: proc(s: [2]f32) -> matrix[3, 3]f32 {
    return {
        s.x, 0, 0,
        0, s.y, 0,
        0, 0, 1,
    }
}

main :: proc() {
    // 1. Okno, GPU a swapchain stejně jako v předchozích kapitolách.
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

    window := sdl.CreateWindow("2D Transformations", 800, 600, {.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY})
    if window == nil {
        fmt.panicf("SDL_CreateWindow failed: %v", sdl.GetError())
    }
    defer sdl.DestroyWindow(window)

    if !gpu.init() {
        panic("gpu.init failed")
    }
    defer gpu.cleanup()
    gpu.swapchain_create_from_sdl(window, Frames_In_Flight)

    // 2. Shadery.
    vert_shader := gpu.shader_create(#load("shaders/scene.vert.spv", []u32), .Vertex)
    defer gpu.shader_destroy(vert_shader)
    frag_shader := gpu.shader_create(#load("shaders/scene.frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(frag_shader)

    // 3. Tvary v paměti `.GPU`: čtverec a za ním prstenec. Oba mají střed v počátku a sahají od −1 do 1, polohu
    // a velikost jim dají až matice. Osa y v souřadnicích modelu i světa míří nahoru, a tak vrcholy proti směru
    // hodinových ručiček zapisujeme jako v matematice.
    shapes := gpu.mem_alloc(Vertex, Square_Vertex_Count + Ring_Vertex_Count, .GPU)
    defer gpu.mem_free(shapes)
    square := gpu.subslice(shapes, 0, Square_Vertex_Count)
    ring := gpu.subslice(shapes, Square_Vertex_Count)

    staging := gpu.mem_alloc(Vertex, Square_Vertex_Count + Ring_Vertex_Count)
    // Čtverec ze dvou trojúhelníků. Horní hrana je světlejší, aby bylo vidět, jak je čtverec natočený.
    staging.cpu[0] = {pos = {-1, -1}, brightness = 0.5}
    staging.cpu[1] = {pos = {1, -1}, brightness = 0.5}
    staging.cpu[2] = {pos = {1, 1}, brightness = 1}
    staging.cpu[3] = {pos = {-1, -1}, brightness = 0.5}
    staging.cpu[4] = {pos = {1, 1}, brightness = 1}
    staging.cpu[5] = {pos = {-1, 1}, brightness = 1}
    // Prstenec z Ring_Segments dílů. Každý díl je čtyřúhelník mezi úhly a0 a a1 složený ze dvou trojúhelníků.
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

    upload_sem := gpu.semaphore_create(0)
    defer gpu.semaphore_destroy(upload_sem)

    upload_cmd_buf := gpu.commands_begin(.Main)
    gpu.cmd_mem_copy(upload_cmd_buf, shapes, staging)
    gpu.cmd_barrier(upload_cmd_buf, .Transfer, .Vertex_Shader)
    gpu.cmd_add_signal_semaphore(upload_cmd_buf, upload_sem, 1)
    gpu.queue_submit(.Main, {upload_cmd_buf})

    gpu.semaphore_wait(upload_sem, 1)
    gpu.mem_free(staging)

    // 4. Arény pro data snímků jako v kapitole 3.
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

    // 5. Smyčka snímků.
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
                    mode = .No_Aspect_Correction
                case sdl.K_3:
                    mode = .Wrong_Order
                case sdl.K_SPACE:
                    if !event.key.repeat {
                        paused = !paused
                    }
                }
            }
        }

        if title_mode != mode {
            title := fmt.ctprintf(
                "2D Transformations - %v: %v (keys 1-3, Space pauses)",
                int(mode) + 1,
                Mode_Names[mode],
            )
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

        // Ze světa do NDC. NDC jsou v obou osách od −1 do 1, ale okno bývá širší než vyšší. Delší osu proto
        // zmenšíme v poměru stran, aby čtverec zůstal čtvercem a kratší osa ukázala právě −View_Radius až
        // View_Radius. Záporné měřítko v ose y ji převrátí: ve světě míří nahoru, v NDC dolů.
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

        // Soustava planety: počátek ve středu planety, osy otočené spolu s oběžnou dráhou. Matice se čtou zprava:
        // nejdřív posun ze slunce na oběžnou dráhu, pak otočení kolem slunce.
        orbit_angle := anim_time * Planet_Orbit_Speed
        planet_frame: matrix[3, 3]f32
        if mode == .Wrong_Order {
            planet_frame = translate({Planet_Orbit_Radius, 0}) * rotate(orbit_angle)
        } else {
            planet_frame = rotate(orbit_angle) * translate({Planet_Orbit_Radius, 0})
        }

        // Střed planety ve světě: počátek soustavy planety, tedy bod (0, 0, 1) v homogenních souřadnicích.
        planet_pos := (planet_frame * [3]f32{0, 0, 1}).xy

        Body :: struct {
            shape: gpu.slice_t(Vertex),
            model: matrix[3, 3]f32,
            color: [3]f32,
        }
        // Tělesa kreslíme v pořadí, v jakém jsou v poli. Pozdější překreslí dřívější.
        bodies := [?]Body {
            // Dráha planety: prstenec s poloměrem 1 zvětšený na poloměr oběžné dráhy.
            {ring, scale(Planet_Orbit_Radius), {0.3, 0.3, 0.35}},
            {square, rotate(anim_time * Sun_Spin_Speed) * scale(Sun_Size), {1, 0.8, 0.2}},
            // Planeta se otáčí kolem své osy, proto k soustavě planety přidáme ještě otočení a zmenšení.
            {square, planet_frame * rotate(anim_time * Planet_Spin_Speed) * scale(Planet_Size), {0.2, 0.5, 1}},
            // Měsíc od planety převezme jen polohu, ne natočení její soustavy. Úhel jeho oběhu se tak měří od osy x
            // světa a oběh planety kolem slunce se k němu nepřičítá.
            {
                square,
                translate(planet_pos) * rotate(anim_time * Moon_Orbit_Speed) * translate({Moon_Orbit_Radius, 0}) *
                scale(Moon_Size),
                {0.8, 0.8, 0.8},
            },
        }

        cmd_buf := gpu.commands_begin(.Main)
        gpu.cmd_begin_render_pass(
            cmd_buf,
            {color_attachments = {{texture = swapchain_image, clear_color = {0.05, 0.05, 0.08, 1}}}},
        )
        gpu.cmd_set_shaders(cmd_buf, vert_shader, frag_shader)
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
        gpu.cmd_end_render_pass(cmd_buf)
        gpu.cmd_add_signal_semaphore(cmd_buf, frame_sem, next_frame)
        gpu.queue_submit(.Main, {cmd_buf})

        gpu.swapchain_present(.Main, frame_sem, next_frame)
        next_frame += 1
    }

    gpu.wait_idle()
}

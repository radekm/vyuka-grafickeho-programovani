// Program ke kapitole 3: kruh pulzujících trojúhelníků, který se otáčí kolem středu okna.
// Tvar trojúhelníku leží v paměti `.GPU`, kam se jednou na začátku zkopíruje. Data objektů se každý snímek alokují
// v aréně snímku. Klávesa 2 přepne na chybný způsob, kdy všechny objekty sdílejí jednu strukturu v paměti, klávesa 1
// vrátí správný. Mezerník pozastaví animaci, Escape program ukončí.
package main

import "core:fmt"
import "core:math"

import sdl "vendor:sdl3"

import "../../third_party/no_gfx/gpu"

Frames_In_Flight :: 2

Object_Count :: 8
Orbit_Radius :: 0.6
// Úhlová rychlost otáčení kruhu v radiánech za sekundu.
Orbit_Speed :: 0.5
Object_Scale :: 0.12

// Odkud se berou data objektů pro `gpu.cmd_draw`.
Mode :: enum {
    // Každý objekt v každém snímku dostane novou strukturu z arény snímku. To je správně.
    Frame_Arenas,
    // Všechny objekty používají jednu strukturu, kterou CPU před každým kreslením přepíše. To je chyba.
    Shared_Buffer,
}

Mode_Names := [Mode]string {
    .Frame_Arenas = "Frame Arenas",
    .Shared_Buffer = "Shared Buffer (wrong)",
}

// Následující tři struktury musí mít stejné položky jako stejnojmenné struktury v shaders/objects.nosl.
Vertex :: struct {
    pos: [2]f32,
    brightness: f32,
}

Frame_Data :: struct {
    time: f32,
}

Object_Data :: struct {
    verts: rawptr,
    frame: rawptr,
    offset: [2]f32,
    scale: f32,
    pulse_phase: f32,
    color: [3]f32,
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

    window := sdl.CreateWindow("GPU Memory", 800, 600, {.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY})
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
    vert_shader := gpu.shader_create(#load("shaders/objects.vert.spv", []u32), .Vertex)
    defer gpu.shader_destroy(vert_shader)
    frag_shader := gpu.shader_create(#load("shaders/objects.frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(frag_shader)

    // 3. Tvar trojúhelníku v paměti `.GPU`. Do ní CPU nevidí (slice `shape.cpu` má nulový ukazatel), a tak vrcholy
    // zapíšeme do pomocné paměti `.Default` a odtud je na GPU zkopírujeme příkazem v command bufferu.
    shape := gpu.mem_alloc(Vertex, 3, .GPU)
    defer gpu.mem_free(shape)

    staging := gpu.mem_alloc(Vertex, 3)
    // Rovnostranný trojúhelník s poloměrem 1, vrcholy proti směru hodinových ručiček (y v NDC roste dolů).
    staging.cpu[0] = {pos = {0, -1}, brightness = 1}
    staging.cpu[1] = {pos = {-0.866, 0.5}, brightness = 0.55}
    staging.cpu[2] = {pos = {0.866, 0.5}, brightness = 0.55}

    upload_sem := gpu.semaphore_create(0)
    defer gpu.semaphore_destroy(upload_sem)

    upload_cmd_buf := gpu.commands_begin(.Main)
    gpu.cmd_mem_copy(upload_cmd_buf, shape, staging)
    // Bariéra: vertex shadery spuštěné po ní začnou číst až ve chvíli, kdy je kopie hotová a její data viditelná.
    gpu.cmd_barrier(upload_cmd_buf, .Transfer, .Vertex_Shader)
    gpu.cmd_add_signal_semaphore(upload_cmd_buf, upload_sem, 1)
    gpu.queue_submit(.Main, {upload_cmd_buf})

    // Pomocnou paměť smíme uvolnit, až z ní GPU dočte. To nastane, když semafor dosáhne hodnoty 1.
    gpu.semaphore_wait(upload_sem, 1)
    gpu.mem_free(staging)

    // 4. Arény pro data snímků, pro každý snímek v letu jedna. 64 KiB stačí na stovky objektů. Kdyby nestačilo,
    // aréna si sama alokuje další blok.
    frame_arenas: [Frames_In_Flight]gpu.Arena
    for &arena in frame_arenas {
        arena = gpu.arena_create(64 * 1024)
    }
    defer for &arena in frame_arenas {
        gpu.arena_destroy(&arena)
    }

    // Jediná struktura pro chybný režim `.Shared_Buffer`.
    shared_object := gpu.mem_alloc(Object_Data)
    defer gpu.mem_free(shared_object)

    frame_sem := gpu.semaphore_create(0)
    defer gpu.semaphore_destroy(frame_sem)

    swapchain_size: [2]i32
    mode := Mode.Frame_Arenas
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
                    mode = .Frame_Arenas
                case sdl.K_2:
                    mode = .Shared_Buffer
                case sdl.K_SPACE:
                    if !event.key.repeat {
                        paused = !paused
                    }
                }
            }
        }

        if title_mode != mode {
            title := fmt.ctprintf("GPU Memory - %v: %v (keys 1-2, Space pauses)", int(mode) + 1, Mode_Names[mode])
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

        // Po tomto čekání je snímek `next_frame - Frames_In_Flight` na GPU hotový, a tak už nikdo nečte data
        // v jeho aréně. Je to tatáž aréna, kterou teď použijeme pro snímek `next_frame`.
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

        frame_data := gpu.arena_alloc(frame_arena, Frame_Data)
        frame_data.cpu.time = anim_time

        cmd_buf := gpu.commands_begin(.Main)
        gpu.cmd_begin_render_pass(
            cmd_buf,
            {color_attachments = {{texture = swapchain_image, clear_color = {0.1, 0.1, 0.12, 1}}}},
        )
        gpu.cmd_set_shaders(cmd_buf, vert_shader, frag_shader)
        for i in 0 ..< Object_Count {
            // Úhel objektu na kruhu. Objekty jsou rozmístěné rovnoměrně a celý kruh se otáčí rychlostí Orbit_Speed.
            angle := f32(i) / Object_Count * math.TAU
            orbit_angle := angle + anim_time * Orbit_Speed

            obj: gpu.ptr_t(Object_Data)
            if mode == .Frame_Arenas {
                obj = gpu.arena_alloc(frame_arena, Object_Data)
            } else {
                obj = shared_object
            }
            obj.cpu^ = {
                verts = shape.gpu.ptr,
                frame = frame_data.gpu.ptr,
                offset = Orbit_Radius * [2]f32{math.cos(orbit_angle), math.sin(orbit_angle)},
                scale = Object_Scale,
                pulse_phase = angle,
                // Barvy jako v kapitole 1: tři kosinusovky posunuté o třetinu periody.
                color = {
                    0.5 + 0.5 * math.cos(angle),
                    0.5 + 0.5 * math.cos(angle - math.TAU / 3),
                    0.5 + 0.5 * math.cos(angle - 2 * math.TAU / 3),
                },
            }
            // Fragment shader žádná data nečte, proto místo ukazatele předáme `gpu.null`.
            gpu.cmd_draw(cmd_buf, obj, gpu.null, 3)
        }
        gpu.cmd_end_render_pass(cmd_buf)
        gpu.cmd_add_signal_semaphore(cmd_buf, frame_sem, next_frame)
        gpu.queue_submit(.Main, {cmd_buf})

        gpu.swapchain_present(.Main, frame_sem, next_frame)
        next_frame += 1
    }

    gpu.wait_idle()
}

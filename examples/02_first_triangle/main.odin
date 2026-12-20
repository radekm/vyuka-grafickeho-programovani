// Program ke kapitole 2: nakreslí trojúhelník s barevnými vrcholy pomocí vertex a fragment shaderu.
// Klávesy 1, 2, 3 přepínají, co kreslí fragment shader (viz `Mode`), Escape program ukončí.
package main

import "core:fmt"

import sdl "vendor:sdl3"

import "../../third_party/no_gfx/gpu"

Frames_In_Flight :: 2

// Co kreslí fragment shader. Hodnoty musí odpovídat položce `mode` struktury `Frag_Data` v shaders/triangle.nosl.
Mode :: enum u32 {
    Interpolated_Colors = 0,
    Contour_Lines = 1,
    Solid_Color = 2,
}

Mode_Names := [Mode]string {
    .Interpolated_Colors = "Interpolated Colors",
    .Contour_Lines = "Contour Lines",
    .Solid_Color = "Solid Color",
}

// Následující tři struktury musí mít stejné položky jako stejnojmenné struktury v shaders/triangle.nosl.
Vertex :: struct {
    pos: [2]f32,
    color: [3]f32,
}

Vert_Data :: struct {
    // Ukazatel na pole vrcholů, jak ho vidí GPU. V shaderu je to `[]Vertex`, tedy obdoba `[^]Vertex` z Odinu.
    // Na CPU přes něj číst nejde, proto `rawptr`.
    verts: rawptr,
}

Frag_Data :: struct {
    mode: Mode,
    solid_color: [3]f32,
}

main :: proc() {
    // 1. Okno, GPU a swapchain stejně jako v kapitole 1.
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

    window := sdl.CreateWindow("First Triangle", 800, 600, {.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY})
    if window == nil {
        fmt.panicf("SDL_CreateWindow failed: %v", sdl.GetError())
    }
    defer sdl.DestroyWindow(window)

    if !gpu.init() {
        panic("gpu.init failed")
    }
    defer gpu.cleanup()
    gpu.swapchain_create_from_sdl(window, Frames_In_Flight)

    // 2. Shadery. Soubory .spv vyrobí build.sh z shaders/triangle.nosl a #load je vloží přímo do programu.
    vert_shader := gpu.shader_create(#load("shaders/triangle.vert.spv", []u32), .Vertex)
    defer gpu.shader_destroy(vert_shader)
    frag_shader := gpu.shader_create(#load("shaders/triangle.frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(frag_shader)

    // 3. Data pro shadery. Paměť alokovaná s výchozím typem `.Default` je přístupná z CPU i z GPU: přes `.cpu` do ní
    // zapisuje náš program, adresu `.gpu.ptr` předáváme shaderům. Data zapíšeme jednou a dál je neměníme.
    // Vrcholy jsou proti směru hodinových ručiček, jak je uvidíme na obrazovce (y v NDC roste dolů).
    verts := gpu.mem_alloc(Vertex, 3)
    defer gpu.mem_free(verts)
    verts.cpu[0] = {pos = {0, -0.7}, color = {1, 0, 0}}
    verts.cpu[1] = {pos = {-0.7, 0.7}, color = {0, 1, 0}}
    verts.cpu[2] = {pos = {0.7, 0.7}, color = {0, 0, 1}}

    vert_data := gpu.mem_alloc(Vert_Data)
    defer gpu.mem_free(vert_data)
    vert_data.cpu.verts = verts.gpu.ptr

    // Pro každý režim jedna struktura. Režim pak přepínáme jen tím, který ukazatel předáme do `gpu.cmd_draw`.
    frag_datas: [Mode]gpu.ptr_t(Frag_Data)
    for &frag_data, mode in frag_datas {
        frag_data = gpu.mem_alloc(Frag_Data)
        frag_data.cpu^ = {mode = mode, solid_color = {1, 0.6, 0.1}}
    }
    defer for frag_data in frag_datas {
        gpu.mem_free(frag_data)
    }

    frame_sem := gpu.semaphore_create(0)
    defer gpu.semaphore_destroy(frame_sem)

    swapchain_size: [2]i32
    mode := Mode.Interpolated_Colors
    title_mode: Maybe(Mode)
    next_frame := u64(1)

    // 4. Smyčka snímků.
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
                    mode = .Interpolated_Colors
                case sdl.K_2:
                    mode = .Contour_Lines
                case sdl.K_3:
                    mode = .Solid_Color
                }
            }
        }

        if title_mode != mode {
            title := fmt.ctprintf("First Triangle - %v: %v (keys 1-3)", int(mode) + 1, Mode_Names[mode])
            sdl.SetWindowTitle(window, title)
            title_mode = mode
        }

        pixel_size: [2]i32
        sdl.GetWindowSizeInPixels(window, &pixel_size.x, &pixel_size.y)
        if .MINIMIZED in sdl.GetWindowFlags(window) || pixel_size.x <= 0 || pixel_size.y <= 0 {
            sdl.Delay(16)
            continue
        }

        if next_frame > Frames_In_Flight {
            gpu.semaphore_wait(frame_sem, next_frame - Frames_In_Flight)
        }

        if pixel_size != swapchain_size {
            gpu.swapchain_resize({u32(pixel_size.x), u32(pixel_size.y)})
            swapchain_size = pixel_size
        }
        swapchain_image := gpu.swapchain_acquire_next()
        if swapchain_image == {} {
            gpu.swapchain_resize({u32(pixel_size.x), u32(pixel_size.y)})
            continue
        }

        cmd_buf := gpu.commands_begin(.Main)
        gpu.cmd_begin_render_pass(
            cmd_buf,
            {color_attachments = {{texture = swapchain_image, clear_color = {0.1, 0.1, 0.12, 1}}}},
        )
        // Shadery, které použijí všechna následující kreslení v tomto render passu.
        gpu.cmd_set_shaders(cmd_buf, vert_shader, frag_shader)
        // Spustí vertex shader pro 3 vrcholy. Ty tvoří jeden trojúhelník, jehož pixely obarví fragment shader.
        gpu.cmd_draw(cmd_buf, vert_data, frag_datas[mode], 3)
        gpu.cmd_end_render_pass(cmd_buf)
        gpu.cmd_add_signal_semaphore(cmd_buf, frame_sem, next_frame)
        gpu.queue_submit(.Main, {cmd_buf})

        gpu.swapchain_present(.Main, frame_sem, next_frame)
        next_frame += 1
    }

    gpu.wait_idle()
}

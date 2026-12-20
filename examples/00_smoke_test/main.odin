// Tento program jen ověřuje, že je prostředí správně nainstalované: otevře okno a nakreslí barevný trojúhelník
// na pozadí, které pomalu mění jas. Jednotlivé kroky postupně vysvětlí kapitoly 1 a 2 učebnice.
package main

import "core:fmt"
import "core:math"

import sdl "vendor:sdl3"

import "../../third_party/no_gfx/gpu"

Frames_In_Flight :: 3

main :: proc() {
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

    window := sdl.CreateWindow("Smoke Test", 800, 800, {.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY})
    if window == nil {
        fmt.panicf("SDL_CreateWindow failed: %v", sdl.GetError())
    }
    defer sdl.DestroyWindow(window)

    if !gpu.init() {
        panic("gpu.init failed")
    }
    defer gpu.cleanup()
    gpu.swapchain_create_from_sdl(window, Frames_In_Flight)

    vert_shader := gpu.shader_create(#load("shaders/triangle.vert.spv", []u32), .Vertex)
    defer gpu.shader_destroy(vert_shader)
    frag_shader := gpu.shader_create(#load("shaders/triangle.frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(frag_shader)

    // Musí odpovídat struktuře `Vertex` v shaderu.
    Vertex :: struct {
        pos:   [3]f32,
        color: [3]f32,
    }

    arena := gpu.arena_create()
    defer gpu.arena_destroy(&arena)

    verts := gpu.arena_alloc(&arena, Vertex, 3)
    verts.cpu[0] = {pos = {-0.5, 0.5, 0}, color = {1, 0, 0}}
    verts.cpu[1] = {pos = {0, -0.5, 0}, color = {0, 1, 0}}
    verts.cpu[2] = {pos = {0.5, 0.5, 0}, color = {0, 0, 1}}

    indices := gpu.arena_alloc(&arena, u32, 3)
    indices.cpu[0] = 0
    indices.cpu[1] = 2
    indices.cpu[2] = 1

    frame_arenas: [Frames_In_Flight]gpu.Arena
    for &frame_arena in frame_arenas {
        frame_arena = gpu.arena_create()
    }
    defer for &frame_arena in frame_arenas {
        gpu.arena_destroy(&frame_arena)
    }

    frame_sem := gpu.semaphore_create(0)
    defer gpu.semaphore_destroy(frame_sem)

    window_w, window_h: i32
    sdl.GetWindowSize(window, &window_w, &window_h)
    start_ts := sdl.GetTicks()
    next_frame := u64(1)
    main_loop: for {
        event: sdl.Event
        for sdl.PollEvent(&event) {
            #partial switch event.type {
            case .QUIT, .WINDOW_CLOSE_REQUESTED:
                break main_loop
            }
        }

        old_w, old_h := window_w, window_h
        sdl.GetWindowSize(window, &window_w, &window_h)
        if .MINIMIZED in sdl.GetWindowFlags(window) || window_w <= 0 || window_h <= 0 {
            sdl.Delay(16)
            continue
        }

        if next_frame > Frames_In_Flight {
            gpu.semaphore_wait(frame_sem, next_frame - Frames_In_Flight)
        }
        if old_w != window_w || old_h != window_h {
            gpu.swapchain_resize({u32(window_w), u32(window_h)})
        }
        swapchain := gpu.swapchain_acquire_next()
        if swapchain == {} {
            gpu.swapchain_resize({u32(window_w), u32(window_h)})
            continue
        }

        frame_arena := &frame_arenas[next_frame % Frames_In_Flight]
        gpu.arena_free_all(frame_arena)

        t := f32(sdl.GetTicks() - start_ts) / 1000
        brightness := 0.2 + 0.1 * math.sin(t * 2)

        cmd_buf := gpu.commands_begin(.Main)
        gpu.cmd_begin_render_pass(
            cmd_buf,
            {color_attachments = {{texture = swapchain, clear_color = {brightness, brightness, brightness, 1}}}},
        )
        gpu.cmd_set_shaders(cmd_buf, vert_shader, frag_shader)
        // Musí odpovídat struktuře `Data` v shaderu.
        Vert_Data :: struct {
            verts: rawptr,
        }
        vert_data := gpu.arena_alloc(frame_arena, Vert_Data)
        vert_data.cpu.verts = verts.gpu.ptr
        gpu.cmd_draw_indexed(cmd_buf, vert_data, {}, indices)
        gpu.cmd_end_render_pass(cmd_buf)
        gpu.cmd_add_signal_semaphore(cmd_buf, frame_sem, next_frame)
        gpu.queue_submit(.Main, {cmd_buf})

        gpu.swapchain_present(.Main, frame_sem, next_frame)
        next_frame += 1
    }

    gpu.wait_idle()
}

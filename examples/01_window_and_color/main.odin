// Program ke kapitole 1: otevře okno a každý snímek ho vyplní barvou, která plynule prochází duhou.
// Mezerník animaci pozastaví, Escape program ukončí. V titulku okna je počet snímků za sekundu.
package main

import "core:fmt"
import "core:math"

import sdl "vendor:sdl3"

import "../../third_party/no_gfx/gpu"

// Kolik snímků smí CPU odeslat dopředu, než musí počkat, až je GPU dokončí.
Frames_In_Flight :: 2
// Za kolik sekund projde barva pozadí celou duhou.
Color_Period :: 6.0

main :: proc() {
    // 1. Okno.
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

    // VULKAN: do okna se bude kreslit přes Vulkan. HIGH_PIXEL_DENSITY: na Retina displeji chceme plné rozlišení.
    window := sdl.CreateWindow("Window and Color", 800, 600, {.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY})
    if window == nil {
        fmt.panicf("SDL_CreateWindow failed: %v", sdl.GetError())
    }
    defer sdl.DestroyWindow(window)

    // 2. GPU a swapchain.
    if !gpu.init() {
        panic("gpu.init failed")
    }
    defer gpu.cleanup()
    gpu.swapchain_create_from_sdl(window, Frames_In_Flight)

    // Semafor je 64bitové počítadlo. GPU do něj po dokončení snímku N zapíše hodnotu N.
    frame_sem := gpu.semaphore_create(0)
    defer gpu.semaphore_destroy(frame_sem)

    // swapchain_create_from_sdl zná jen velikost okna v bodech, ne v pixelech. Nulová velikost zajistí, že první
    // iterace smyčky nastaví swapchainu skutečnou velikost okna v pixelech.
    swapchain_size: [2]i32
    paused := false
    anim_time: f32
    last_ticks := sdl.GetTicksNS()
    fps_frames := 0
    fps_start := last_ticks
    next_frame := u64(1)

    // 3. Smyčka snímků.
    main_loop: for {
        free_all(context.temp_allocator)

        event: sdl.Event
        for sdl.PollEvent(&event) {
            #partial switch event.type {
            case .QUIT, .WINDOW_CLOSE_REQUESTED:
                break main_loop
            case .KEY_DOWN:
                if event.key.key == sdl.K_ESCAPE {
                    break main_loop
                }
                // `repeat` je true pro opakované události, když uživatel klávesu drží.
                if event.key.key == sdl.K_SPACE && !event.key.repeat {
                    paused = !paused
                }
            }
        }

        now := sdl.GetTicksNS()
        if !paused {
            anim_time += f32(now - last_ticks) / 1e9
        }
        last_ticks = now

        // Do minimalizovaného okna se kreslit nedá. Chvíli počkáme, ať zbytečně nevytěžujeme CPU.
        pixel_size: [2]i32
        sdl.GetWindowSizeInPixels(window, &pixel_size.x, &pixel_size.y)
        if .MINIMIZED in sdl.GetWindowFlags(window) || pixel_size.x <= 0 || pixel_size.y <= 0 {
            sdl.Delay(16)
            continue
        }

        // Snímek `next_frame - Frames_In_Flight` musí být na GPU hotový, než začneme připravovat další.
        if next_frame > Frames_In_Flight {
            gpu.semaphore_wait(frame_sem, next_frame - Frames_In_Flight)
        }

        if pixel_size != swapchain_size {
            gpu.swapchain_resize({u32(pixel_size.x), u32(pixel_size.y)})
            swapchain_size = pixel_size
        }
        // Počká na volný obrázek swapchainu. Prázdný výsledek znamená, že swapchain neodpovídá oknu
        // (třeba se právě změnila jeho velikost) a je potřeba ho vytvořit znovu.
        swapchain_image := gpu.swapchain_acquire_next()
        if swapchain_image == {} {
            gpu.swapchain_resize({u32(pixel_size.x), u32(pixel_size.y)})
            continue
        }

        // Tři kosinusovky posunuté o třetinu periody: když je jedna složka barvy nahoře, ostatní jsou dole.
        phase := anim_time / Color_Period * math.TAU
        color := [4]f32 {
            0.5 + 0.5 * math.cos(phase),
            0.5 + 0.5 * math.cos(phase - math.TAU / 3),
            0.5 + 0.5 * math.cos(phase - 2 * math.TAU / 3),
            1,
        }

        // Render pass jen s vymazáním: GPU vyplní celý obrázek barvou `clear_color` a nic dalšího nekreslí.
        cmd_buf := gpu.commands_begin(.Main)
        gpu.cmd_begin_render_pass(cmd_buf, {color_attachments = {{texture = swapchain_image, clear_color = color}}})
        gpu.cmd_end_render_pass(cmd_buf)
        gpu.cmd_add_signal_semaphore(cmd_buf, frame_sem, next_frame)
        gpu.queue_submit(.Main, {cmd_buf})

        // Obrázek se zobrazí, až semafor dosáhne hodnoty `next_frame`, tedy až GPU dokončí command buffer.
        gpu.swapchain_present(.Main, frame_sem, next_frame)
        next_frame += 1

        fps_frames += 1
        if now - fps_start >= 1e9 {
            sdl.SetWindowTitle(window, fmt.ctprintf("Window and Color - %v FPS", fps_frames))
            fps_frames = 0
            fps_start = now
        }
    }

    // Před uvolněním semaforu a swapchainu (defer výše) musí GPU dokončit všechnu práci.
    gpu.wait_idle()
}

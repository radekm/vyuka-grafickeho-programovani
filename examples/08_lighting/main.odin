// Program ke kapitole 8: scéna osvětlená sluncem a třemi pohyblivými lampami. Kamera se ovládá stejně jako
// v kapitole 7: W, A, S, D, Q, E, šipky, nebo myš po kliknutí do okna. Klávesa 1 je správný režim, 2 zobrazí jen
// rozptýlené světlo, 3 jen lesk, 4 počítá lesk podle Phonga, 5 převádí normály chybně maticí modelu. Klávesa L
// přepíná, která světla svítí. Mezerník pozastaví animaci. Escape uvolní myš, a když je myš volná, program ukončí.
package main

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"

import sdl "vendor:sdl3"

import "../../common"
import "../../third_party/no_gfx/gpu"

Frames_In_Flight :: 2

Fov_Y :: 60.0 * math.RAD_PER_DEG
Near :: 0.1

Texture_Size :: 256
Mip_Count :: 9
Max_Anisotropy :: 16.0

Lamp_Diameter :: 0.12

Mode :: enum {
    Correct,
    Diffuse,
    Specular,
    Phong,
    Model_Matrix_Normals,
}

Mode_Names := [Mode]string {
    .Correct = "Correct",
    .Diffuse = "Diffuse",
    .Specular = "Specular",
    .Phong = "Phong Specular",
    .Model_Matrix_Normals = "Normals Transformed by the Model Matrix (wrong)",
}

Active_Lights :: enum {
    Sun_And_Lamps,
    Sun,
    Lamps,
}

Active_Lights_Names := [Active_Lights]string {
    .Sun_And_Lamps = "Sun and Lamps",
    .Sun = "Sun",
    .Lamps = "Lamps",
}

Texture_Id :: enum u32 {
    Floor,
    Crate,
    Teapot,
    White,
}

// Následující tři struktury musí odpovídat stejnojmenným strukturám v shaders/scene.nosl, kde jsou i popsané.
Light :: struct {
    pos: [3]f32,
    color: [3]f32,
}

Frame_Data :: struct {
    world_to_clip: matrix[4, 4]f32,
    camera_pos: [3]f32,
    ambient: [3]f32,
    to_sun: [3]f32,
    sun_color: [3]f32,
    lights: rawptr,
    light_count: u32,
    show_diffuse: b32,
    show_specular: b32,
    use_phong: b32,
}

Object_Data :: struct {
    model: matrix[4, 4]f32,
    normal_to_world: matrix[4, 4]f32,
    verts: rawptr,
    frame: rawptr,
    color: [3]f32,
    emission: [3]f32,
    specular: f32,
    shininess: f32,
    texture_index: Texture_Id,
    sampler_index: u32,
}

Mesh_Id :: enum {
    Floor,
    Cube,
    Sphere,
    Teapot,
}

main :: proc() {
    // 1. Okno, GPU a shadery stejně jako v předchozích kapitolách.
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

    window := sdl.CreateWindow("Lighting", 1100, 600, {.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY})
    if window == nil {
        fmt.panicf("SDL_CreateWindow failed: %v", sdl.GetError())
    }
    defer sdl.DestroyWindow(window)

    if !gpu.init() {
        panic("gpu.init failed")
    }
    defer gpu.cleanup()

    gpu.swapchain_create_from_sdl(window, Frames_In_Flight, .SDR_Linear)

    vert_shader := gpu.shader_create(#load("shaders/scene.vert.spv", []u32), .Vertex)
    defer gpu.shader_destroy(vert_shader)
    frag_shader := gpu.shader_create(#load("shaders/scene.frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(frag_shader)

    // 2. Sítě. Jejich výroba je v balíčku `common`.
    staging := gpu.arena_create(4 * 1024 * 1024)
    upload_cmd_buf := gpu.commands_begin(.Main)

    meshes := [Mesh_Id]common.Mesh {
        .Floor = common.mesh_upload(upload_cmd_buf, &staging, common.make_floor(50)),
        .Cube = common.mesh_upload(upload_cmd_buf, &staging, common.make_cube()),
        .Sphere = common.mesh_upload(upload_cmd_buf, &staging, common.make_sphere(64)),
        .Teapot = common.mesh_upload(
            upload_cmd_buf,
            &staging,
            common.parse_obj(#load("../07_meshes/assets/teapot.obj", string)),
        ),
    }
    defer for mesh in meshes {
        common.mesh_free(mesh)
    }

    // 3. Textury.
    textures: [Texture_Id]gpu.Texture
    for &texture, id in textures {
        texels := gpu.arena_alloc(&staging, [4]u8, Texture_Size * Texture_Size)
        for y in 0 ..< Texture_Size {
            for x in 0 ..< Texture_Size {
                color: [3]u8
                switch id {
                case .Floor:
                    color = (x / (Texture_Size / 2) + y / (Texture_Size / 2)) % 2 == 0 ? 190 : 90
                case .Crate:
                    edge_distance := min(x, y, Texture_Size - 1 - x, Texture_Size - 1 - y)
                    color = edge_distance < 16 ? 150 : 240
                case .Teapot:
                    // Tělo konvice používá dolní polovinu textury, ostatní části horní. Na těle je pás se špičkami
                    // nahoru.
                    color = {245, 240, 225}
                    spike_height := 32 - 2 * abs(x % 32 - 16)
                    if y >= 192 - spike_height && y < 208 {
                        color = {40, 90, 170}
                    }
                case .White:
                    color = 255
                }
                texels.cpu[y * Texture_Size + x] = {color.r, color.g, color.b, 255}
            }
        }
        texture = gpu.texture_alloc_and_create(
            {
                type = .D2,
                dimensions = {Texture_Size, Texture_Size, 1},
                mip_count = Mip_Count,
                format = .RGBA8_SRGB,
                usage = {.Sampled, .Transfer_Src},
            },
        )
        gpu.cmd_copy_to_texture(upload_cmd_buf, texture, texels)
    }
    defer for texture in textures {
        gpu.texture_free_and_destroy(texture)
    }
    gpu.cmd_barrier(upload_cmd_buf, .Transfer, .Transfer)
    for texture in textures {
        gpu.cmd_generate_mipmaps(upload_cmd_buf, texture)
    }
    gpu.cmd_barrier(upload_cmd_buf, .Transfer, .All)

    upload_sem := gpu.semaphore_create(0)
    defer gpu.semaphore_destroy(upload_sem)
    gpu.cmd_add_signal_semaphore(upload_cmd_buf, upload_sem, 1)
    gpu.queue_submit(.Main, {upload_cmd_buf})

    heap := gpu.descriptor_heap_create(texture_count = len(Texture_Id), sampler_count = 1)
    defer gpu.descriptor_heap_destroy(heap)

    texture_descriptors: [Texture_Id]gpu.Texture_Descriptor
    for texture, id in textures {
        texture_descriptors[id] = gpu.texture_view_descriptor(texture, {})
    }
    gpu.descriptor_heap_set_textures(heap, 0, slice.enumerated_array(&texture_descriptors))
    gpu.descriptor_heap_set_samplers(
        heap,
        0,
        {gpu.sampler_descriptor({max_anisotropy = min(Max_Anisotropy, gpu.device_limits().max_anisotropy)})},
    )

    gpu.semaphore_wait(upload_sem, 1)
    gpu.arena_destroy(&staging)

    // Hloubkový buffer vytvoříme až ve smyčce podle rozměrů obrázku swapchainu.
    depth_texture: gpu.Texture
    defer if depth_texture != {} {
        gpu.texture_free_and_destroy(depth_texture)
    }

    frame_arenas: [Frames_In_Flight]gpu.Arena
    for &arena in frame_arenas {
        arena = gpu.arena_create(64 * 1024)
    }
    defer for &arena in frame_arenas {
        gpu.arena_destroy(&arena)
    }

    frame_sem := gpu.semaphore_create(0)
    defer gpu.semaphore_destroy(frame_sem)

    camera := common.Camera {
        pos = {0, 2.4, 4},
        pitch = -0.35,
    }

    swapchain_size: [2]i32
    mode := Mode.Correct
    active_lights := Active_Lights.Sun_And_Lamps
    title_outdated := true
    paused := false
    anim_time: f32
    last_ticks := sdl.GetTicksNS()
    next_frame := u64(1)

    // 4. Smyčka snímků.
    main_loop: for {
        free_all(context.temp_allocator)

        event: sdl.Event
        for sdl.PollEvent(&event) {
            #partial switch event.type {
            case .QUIT, .WINDOW_CLOSE_REQUESTED:
                break main_loop
            case .MOUSE_BUTTON_DOWN:
                if !sdl.SetWindowRelativeMouseMode(window, true) {
                    fmt.eprintfln("Cannot capture the mouse: %v", sdl.GetError())
                }
            case .KEY_DOWN:
                title_outdated = true
                switch event.key.key {
                case sdl.K_ESCAPE:
                    if !sdl.GetWindowRelativeMouseMode(window) {
                        break main_loop
                    }
                    _ = sdl.SetWindowRelativeMouseMode(window, false)
                case sdl.K_1:
                    mode = .Correct
                case sdl.K_2:
                    mode = .Diffuse
                case sdl.K_3:
                    mode = .Specular
                case sdl.K_4:
                    mode = .Phong
                case sdl.K_5:
                    mode = .Model_Matrix_Normals
                case sdl.K_L:
                    if !event.key.repeat {
                        active_lights = Active_Lights((int(active_lights) + 1) % len(Active_Lights))
                    }
                case sdl.K_SPACE:
                    if !event.key.repeat {
                        paused = !paused
                    }
                }
            }
        }

        if title_outdated {
            title := fmt.ctprintf(
                "Lighting - %v: %v, %v (1-5, L, WASD, QE, arrows, mouse)",
                int(mode) + 1,
                Mode_Names[mode],
                Active_Lights_Names[active_lights],
            )
            sdl.SetWindowTitle(window, title)
            title_outdated = false
        }

        now := sdl.GetTicksNS()
        delta_time := f32(now - last_ticks) / 1e9
        last_ticks = now
        if !paused {
            anim_time += delta_time
        }
        common.camera_update(&camera, window, delta_time)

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

        if depth_texture.dimensions != swapchain_image.dimensions {
            if depth_texture != {} {
                gpu.wait_idle()
                gpu.texture_free_and_destroy(depth_texture)
            }
            depth_texture = gpu.texture_alloc_and_create(
                {
                    type = .D2,
                    dimensions = swapchain_image.dimensions,
                    format = .D32_Float,
                    usage = {.Depth_Stencil_Attachment},
                },
            )
        }

        aspect := f32(swapchain_image.dimensions.x) / f32(swapchain_image.dimensions.y)
        // 5. Světla. Oranžová lampa krouží nad scénou, modrá jezdí nízko před koulemi a růžová vysoko nad nimi.
        lamps := [?]Light {
            {{2.2 * math.sin(anim_time * 0.6), 2.1, 1.4 * math.cos(anim_time * 0.6)}, {2.4, 1.1, 0.3}},
            {{3.2 * math.sin(anim_time * 0.4 + 2), 0.4, -1.5}, {0.2, 0.9, 1.6}},
            {{3.2 * math.sin(anim_time * 0.5 + 4), 2.2, -2.2}, {1.8, 0.3, 1.2}},
        }
        lamp_count := active_lights == .Sun ? 0 : len(lamps)
        lights := gpu.arena_alloc(frame_arena, Light, len(lamps))
        copy(lights.cpu, lamps[:])

        frame_data := gpu.arena_alloc(frame_arena, Frame_Data)
        frame_data.cpu^ = {
            world_to_clip = common.perspective(Fov_Y, aspect, Near) * common.camera_view(camera),
            camera_pos = camera.pos,
            ambient = {0.03, 0.04, 0.06},
            to_sun = linalg.normalize([3]f32{-0.6, 0.7, 0.4}),
            sun_color = active_lights == .Lamps ? 0 : {0.6, 0.52, 0.42},
            lights = lights.gpu.ptr,
            light_count = u32(lamp_count),
            show_diffuse = mode != .Specular,
            show_specular = mode != .Diffuse,
            use_phong = mode == .Phong,
        }

        // 6. Scéna.
        Object :: struct {
            mesh: Mesh_Id,
            model: matrix[4, 4]f32,
            color: [3]f32,
            texture: Texture_Id,
            specular: f32,
            shininess: f32,
            emission: [3]f32,
        }
        objects := make([dynamic]Object, context.temp_allocator)
        append(&objects, Object{.Floor, 1, {0.6, 0.65, 0.6}, .Floor, 0.9, 60, 0})
        cube_model :=
            common.translate({-2.4, 0.9, 0.5}) * common.rotate_y(anim_time * 0.5) * common.rotate_x(anim_time * 0.35)
        append(&objects, Object{.Cube, cube_model, {1, 0.2, 0.15}, .Crate, 0.3, 30, 0})
        // Konvice na podstavci.
        append(
            &objects,
            Object{.Cube, common.translate({1.9, 0.4, 0}) * common.scale(0.8), {0.2, 0.4, 1}, .Crate, 0.3, 30, 0},
        )
        teapot_model := common.translate({1.9, 0.8, 0}) * common.rotate_y(anim_time * 0.3)
        append(&objects, Object{.Teapot, teapot_model, 1, .Teapot, 1, 150, 0})
        // Zploštělá koule. Měřítko není ve všech osách stejné, proto na ní záleží na správném převodu normál.
        ellipsoid_model :=
            common.translate({0, 0.7, 0.4}) *
            common.rotate_y(anim_time * 0.4) *
            common.rotate_x(0.5) *
            common.scale({1.3, 0.4, 1.3})
        append(&objects, Object{.Sphere, ellipsoid_model, {0.25, 0.7, 0.3}, .White, 0.5, 40, 0})
        // Čtyři koule, které se liší jen ostrostí lesku.
        for shininess, i in ([?]f32{5, 20, 80, 320}) {
            model := common.translate({f32(i) * 1.7 - 2.55, 0.65, -3}) * common.scale(1.3)
            append(&objects, Object{.Sphere, model, {0.9, 0.6, 0.15}, .White, 0.7, shininess, 0})
        }
        // Světla sama vidět nejsou, a tak na jejich místo nakreslíme malé svítící koule.
        for lamp in lamps[:lamp_count] {
            model := common.translate(lamp.pos) * common.scale(Lamp_Diameter)
            append(&objects, Object{.Sphere, model, 0, .White, 0, 1, lamp.color / linalg.max(lamp.color)})
        }

        cmd_buf := gpu.commands_begin(.Main)
        gpu.cmd_barrier(cmd_buf, .All, .All, {.Depth_Stencil})
        gpu.cmd_set_desc_heap(cmd_buf, heap)
        gpu.cmd_begin_render_pass(
            cmd_buf,
            {
                color_attachments = {{texture = swapchain_image, clear_color = {0.03, 0.05, 0.12, 1}}},
                depth_attachment = gpu.Render_Attachment{texture = depth_texture, store_op = .Dont_Care},
            },
        )
        gpu.cmd_set_shaders(cmd_buf, vert_shader, frag_shader)
        gpu.cmd_set_depth_state(cmd_buf, {mode = {.Read, .Write}, compare = .Greater})
        for object in objects {
            mesh := meshes[object.mesh]
            normal_to_world := linalg.transpose(linalg.inverse(object.model))
            if mode == .Model_Matrix_Normals {
                normal_to_world = object.model
            }
            obj := gpu.arena_alloc(frame_arena, Object_Data)
            obj.cpu^ = {
                model = object.model,
                normal_to_world = normal_to_world,
                verts = mesh.verts.gpu.ptr,
                frame = frame_data.gpu.ptr,
                color = object.color,
                emission = object.emission,
                specular = object.specular,
                shininess = object.shininess,
                texture_index = object.texture,
                sampler_index = 0,
            }
            gpu.cmd_draw_indexed(cmd_buf, obj, obj, mesh.indices)
        }
        gpu.cmd_end_render_pass(cmd_buf)
        gpu.cmd_add_signal_semaphore(cmd_buf, frame_sem, next_frame)
        gpu.queue_submit(.Main, {cmd_buf})

        gpu.swapchain_present(.Main, frame_sem, next_frame)
        next_frame += 1
    }

    gpu.wait_idle()
}

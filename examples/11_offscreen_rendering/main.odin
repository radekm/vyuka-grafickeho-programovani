// Program ke kapitole 11: scéna z kapitoly 8 se kreslí do vlastní textury s neomezeným jasem. Další průchody z ní
// vyrobí záři kolem lamp a převedou ji na barvy obrazovky. Kamera se ovládá stejně jako v předchozích kapitolách.
// Klávesy 1 až 3 přepínají převod na barvy obrazovky (tone mapping), J a K zmenší a zvětší expozici, B přepíná záři
// (zapnutá, vypnutá, jen rozmazaný obraz) a M vyhlazování hran. Mezerník pozastaví animaci. Escape uvolní myš, a když
// je myš volná, program ukončí.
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

Max_Anisotropy :: 16.0

Lamp_Diameter :: 0.12

// Počet vzorků na pixel při zapnutém vyhlazování. Čtyři umí každé GPU s Vulkanem.
Msaa_Samples :: 4

// Rozmazává se obraz zmenšený tolikrát v každém směru. Se stejným číslem počítá `downsample_frag`.
Bloom_Downscale :: 4
// Šířka rozmazání (směrodatná odchylka) jako zlomek výšky obrazu, aby záře nezávisela na rozlišení.
Bloom_Sigma :: 0.02
Bloom_Strength :: 0.04

// Hodnoty používá i shader `compose_frag`.
Tone_Mapping :: enum u32 {
    ACES,
    Reinhard,
    Clamp,
}

Tone_Mapping_Names := [Tone_Mapping]string {
    .ACES = "ACES",
    .Reinhard = "Reinhard",
    .Clamp = "No Tone Mapping",
}

Bloom :: enum {
    On,
    Off,
    // Místo scény ukázat jen rozmazaný obraz.
    Only,
}

Bloom_Names := [Bloom]string {
    .On = "Bloom",
    .Off = "No Bloom",
    .Only = "Blurred Image",
}

Texture_Id :: enum u32 {
    Floor,
    Crate,
    Teapot,
    White,
}

// Textury, do kterých kreslíme a pak z nich čteme. V tabulce textur leží hned za texturami scény.
Target_Id :: enum u32 {
    Scene = len(Texture_Id),
    Bloom_A,
    Bloom_B,
}

Sampler_Id :: enum u32 {
    // Pro textury scény.
    Repeat,
    // Pro celé obrazy. Za okrajem opakuje krajní texel.
    Clamp,
}

// Následující struktury musí odpovídat stejnojmenným strukturám v shaders/scene.nosl a shaders/post.nosl, kde jsou
// i popsané.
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
    sampler_index: Sampler_Id,
}

Downsample_Data :: struct {
    texel_size: [2]f32,
    src: Target_Id,
    linear_sampler: Sampler_Id,
}

Blur_Data :: struct {
    step: [2]f32,
    weights: rawptr,
    radius: i32,
    src: Target_Id,
    linear_sampler: Sampler_Id,
}

Compose_Data :: struct {
    scene: Target_Id,
    blurred: Target_Id,
    linear_sampler: Sampler_Id,
    bloom_strength: f32,
    exposure: f32,
    tone_mapping: Tone_Mapping,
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

    window := sdl.CreateWindow("Offscreen Rendering", 1100, 600, {.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY})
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

    fullscreen_vert_shader := gpu.shader_create(#load("shaders/post.fullscreen_vert.spv", []u32), .Vertex)
    defer gpu.shader_destroy(fullscreen_vert_shader)
    downsample_shader := gpu.shader_create(#load("shaders/post.downsample_frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(downsample_shader)
    blur_shader := gpu.shader_create(#load("shaders/post.blur_frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(blur_shader)
    compose_shader := gpu.shader_create(#load("shaders/post.compose_frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(compose_shader)

    // 2. Sítě a textury scény. Jejich výroba je v balíčku `common`.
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

    textures := [Texture_Id]gpu.Texture {
        .Floor = common.texture_upload(upload_cmd_buf, &staging, common.make_floor_texture()),
        .Crate = common.texture_upload(upload_cmd_buf, &staging, common.make_crate_texture()),
        .Teapot = common.texture_upload(upload_cmd_buf, &staging, common.make_teapot_texture()),
        .White = common.texture_upload(upload_cmd_buf, &staging, common.make_white_texture()),
    }
    defer for texture in textures {
        gpu.texture_free_and_destroy(texture)
    }
    gpu.cmd_barrier(upload_cmd_buf, .Transfer, .All)

    upload_sem := gpu.semaphore_create(0)
    defer gpu.semaphore_destroy(upload_sem)
    gpu.cmd_add_signal_semaphore(upload_cmd_buf, upload_sem, 1)
    gpu.queue_submit(.Main, {upload_cmd_buf})

    heap := gpu.descriptor_heap_create(
        texture_count = len(Texture_Id) + len(Target_Id),
        sampler_count = len(Sampler_Id),
    )
    defer gpu.descriptor_heap_destroy(heap)

    texture_descriptors: [Texture_Id]gpu.Texture_Descriptor
    for texture, id in textures {
        texture_descriptors[id] = gpu.texture_view_descriptor(texture, {})
    }
    gpu.descriptor_heap_set_textures(heap, 0, slice.enumerated_array(&texture_descriptors))
    samplers := [Sampler_Id]gpu.Sampler_Descriptor {
        .Repeat = gpu.sampler_descriptor({max_anisotropy = min(Max_Anisotropy, gpu.device_limits().max_anisotropy)}),
        .Clamp = gpu.sampler_descriptor({address_mode_u = .Clamp_To_Edge, address_mode_v = .Clamp_To_Edge}),
    }
    gpu.descriptor_heap_set_samplers(heap, 0, slice.enumerated_array(&samplers))

    gpu.semaphore_wait(upload_sem, 1)
    gpu.arena_destroy(&staging)

    // 3. Textury, do kterých kreslíme. Vytvoříme je až ve smyčce podle rozměrů obrázku swapchainu a počtu vzorků.
    targets: [Target_Id]gpu.Texture
    // Barva s více vzorky na pixel, existuje jen při zapnutém vyhlazování.
    msaa_color: gpu.Texture
    depth_texture: gpu.Texture
    defer if depth_texture != {} {
        for target in targets {
            gpu.texture_free_and_destroy(target)
        }
        if msaa_color != {} {
            gpu.texture_free_and_destroy(msaa_color)
        }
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
    tone_mapping := Tone_Mapping.ACES
    bloom := Bloom.On
    sample_count := u32(Msaa_Samples)
    // Expozice ve fotografických stupních, každý stupeň zdvojnásobí jas.
    exposure_stops: f32
    title_outdated := true
    paused := false
    anim_time: f32
    last_ticks := sdl.GetTicksNS()
    next_frame := u64(1)

    // Smyčka snímků.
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
                    tone_mapping = .ACES
                case sdl.K_2:
                    tone_mapping = .Reinhard
                case sdl.K_3:
                    tone_mapping = .Clamp
                case sdl.K_J:
                    exposure_stops = max(exposure_stops - 0.5, -10)
                case sdl.K_K:
                    exposure_stops = min(exposure_stops + 0.5, 10)
                case sdl.K_B:
                    if !event.key.repeat {
                        bloom = Bloom((int(bloom) + 1) % len(Bloom))
                    }
                case sdl.K_M:
                    if !event.key.repeat {
                        sample_count = sample_count == 1 ? Msaa_Samples : 1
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
                "Offscreen Rendering - %v (1-3), Exposure %+.1f (J, K), %v (B), MSAA %vx (M)",
                Tone_Mapping_Names[tone_mapping],
                exposure_stops,
                Bloom_Names[bloom],
                sample_count,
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

        // 4. Textury pro kreslení se při změně velikosti okna nebo počtu vzorků vytvoří znovu.
        if depth_texture.dimensions != swapchain_image.dimensions || depth_texture.sample_count != sample_count {
            if depth_texture != {} {
                gpu.wait_idle()
                for target in targets {
                    gpu.texture_free_and_destroy(target)
                }
                if msaa_color != {} {
                    gpu.texture_free_and_destroy(msaa_color)
                    msaa_color = {}
                }
                gpu.texture_free_and_destroy(depth_texture)
            }

            depth_texture = gpu.texture_alloc_and_create(
                {
                    type = .D2,
                    dimensions = swapchain_image.dimensions,
                    sample_count = sample_count,
                    format = .D32_Float,
                    usage = {.Depth_Stencil_Attachment},
                },
            )
            if sample_count > 1 {
                msaa_color = gpu.texture_alloc_and_create(
                    {
                        type = .D2,
                        dimensions = swapchain_image.dimensions,
                        sample_count = sample_count,
                        format = .RGBA16_Float,
                        usage = {.Color_Attachment},
                    },
                )
            }

            target_descriptors: [Target_Id]gpu.Texture_Descriptor
            for &target, id in targets {
                dimensions := swapchain_image.dimensions
                if id != .Scene {
                    dimensions.xy = linalg.max(dimensions.xy / Bloom_Downscale, 1)
                }
                target = gpu.texture_alloc_and_create(
                    {
                        type = .D2,
                        dimensions = dimensions,
                        format = .RGBA16_Float,
                        usage = {.Color_Attachment, .Sampled},
                    },
                )
                target_descriptors[id] = gpu.texture_view_descriptor(target, {})
            }
            gpu.descriptor_heap_set_textures(heap, len(Texture_Id), slice.enumerated_array(&target_descriptors))
        }

        aspect := f32(swapchain_image.dimensions.x) / f32(swapchain_image.dimensions.y)
        // 5. Světla a objekty jako v kapitole 8. Oranžová lampa krouží nad scénou, modrá jezdí nízko před koulemi
        // a růžová vysoko nad nimi.
        lamps := [?]Light {
            {{2.2 * math.sin(anim_time * 0.6), 2.1, 1.4 * math.cos(anim_time * 0.6)}, {2.4, 1.1, 0.3}},
            {{3.2 * math.sin(anim_time * 0.4 + 2), 0.4, -1.5}, {0.2, 0.9, 1.6}},
            {{3.2 * math.sin(anim_time * 0.5 + 4), 2.2, -2.2}, {1.8, 0.3, 1.2}},
        }
        lights := gpu.arena_alloc(frame_arena, Light, len(lamps))
        copy(lights.cpu, lamps[:])

        frame_data := gpu.arena_alloc(frame_arena, Frame_Data)
        frame_data.cpu^ = {
            world_to_clip = common.perspective(Fov_Y, aspect, Near) * common.camera_view(camera),
            camera_pos = camera.pos,
            ambient = {0.03, 0.04, 0.06},
            to_sun = linalg.normalize([3]f32{-0.6, 0.7, 0.4}),
            sun_color = {0.6, 0.52, 0.42},
            lights = lights.gpu.ptr,
            light_count = len(lamps),
        }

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
        // Lampy jsou malé koule. Ve vzdálenosti jednoho metru dají světlo `color`, na jejich povrchu je proto mnohem
        // silnější.
        for lamp in lamps {
            radius := f32(Lamp_Diameter / 2)
            model := common.translate(lamp.pos) * common.scale(Lamp_Diameter)
            append(&objects, Object{.Sphere, model, 0, .White, 0, 1, lamp.color / (radius * radius)})
        }

        cmd_buf := gpu.commands_begin(.Main)
        // Všechny textury pro kreslení má program jen jednou, předchozí snímek je může ještě používat.
        gpu.cmd_barrier(cmd_buf, .All, .All, {.Depth_Stencil})
        gpu.cmd_barrier(cmd_buf, .All, .Raster_Color_Out)
        gpu.cmd_set_desc_heap(cmd_buf, heap)

        // 6. První průchod: scéna do textury `.Scene`. S vyhlazováním se kreslí do `msaa_color` a na konci průchodu GPU
        // vzorky každého pixelu zprůměruje do `.Scene`.
        scene_attachment := gpu.Render_Attachment {
            texture = targets[.Scene],
            clear_color = {0.03, 0.05, 0.12, 1},
        }
        if sample_count > 1 {
            scene_attachment.texture = msaa_color
            scene_attachment.store_op = .Resolve
            scene_attachment.resolve_texture = targets[.Scene]
        }
        gpu.cmd_begin_render_pass(
            cmd_buf,
            {
                color_attachments = {scene_attachment},
                depth_attachment = gpu.Render_Attachment{texture = depth_texture, store_op = .Dont_Care},
            },
        )
        gpu.cmd_set_shaders(cmd_buf, vert_shader, frag_shader)
        gpu.cmd_set_depth_state(cmd_buf, {mode = {.Read, .Write}, compare = .Greater})
        for object in objects {
            mesh := meshes[object.mesh]
            obj := gpu.arena_alloc(frame_arena, Object_Data)
            obj.cpu^ = {
                model = object.model,
                normal_to_world = linalg.transpose(linalg.inverse(object.model)),
                verts = mesh.verts.gpu.ptr,
                frame = frame_data.gpu.ptr,
                color = object.color,
                emission = object.emission,
                specular = object.specular,
                shininess = object.shininess,
                texture_index = object.texture,
                sampler_index = .Repeat,
            }
            gpu.cmd_draw_indexed(cmd_buf, obj, obj, mesh.indices)
        }
        gpu.cmd_end_render_pass(cmd_buf)
        gpu.cmd_barrier(cmd_buf, .Raster_Color_Out, .Fragment_Shader)

        // 7. Zmenšení scény do `.Bloom_A`.
        downsample_data := gpu.arena_alloc(frame_arena, Downsample_Data)
        downsample_data.cpu^ = {
            texel_size = 1 / linalg.to_f32(swapchain_image.dimensions.xy),
            src = .Scene,
            linear_sampler = .Clamp,
        }
        gpu.cmd_begin_render_pass(
            cmd_buf,
            {color_attachments = {{texture = targets[.Bloom_A], load_op = .Dont_Care}}},
        )
        gpu.cmd_set_shaders(cmd_buf, fullscreen_vert_shader, downsample_shader)
        gpu.cmd_draw(cmd_buf, gpu.null, downsample_data, 3)
        gpu.cmd_end_render_pass(cmd_buf)
        gpu.cmd_barrier(cmd_buf, .Raster_Color_Out, .Fragment_Shader)

        // 8. Rozmazání, nejdřív vodorovně z `.Bloom_A` do `.Bloom_B`, pak svisle zpátky. Váhy tvoří Gaussovu křivku
        // a jejich součet přes celou řadu je 1, aby obraz rozmazáním neztmavl ani nezesvětlal.
        bloom_size := linalg.to_f32(targets[.Bloom_A].dimensions.xy)
        sigma := Bloom_Sigma * bloom_size.y
        radius := int(math.ceil(4 * sigma))
        weights := gpu.arena_alloc(frame_arena, f32, radius + 1)
        weight_sum: f32
        for &weight, i in weights.cpu {
            weight = math.exp(-f32(i * i) / (2 * sigma * sigma))
            weight_sum += i == 0 ? weight : 2 * weight
        }
        for &weight in weights.cpu {
            weight /= weight_sum
        }

        Blur_Pass :: struct {
            src, dst: Target_Id,
            step: [2]f32,
        }
        blur_passes := [?]Blur_Pass {
            {.Bloom_A, .Bloom_B, {1 / bloom_size.x, 0}},
            {.Bloom_B, .Bloom_A, {0, 1 / bloom_size.y}},
        }
        for pass in blur_passes {
            blur_data := gpu.arena_alloc(frame_arena, Blur_Data)
            blur_data.cpu^ = {
                step = pass.step,
                weights = weights.gpu.ptr,
                radius = i32(radius),
                src = pass.src,
                linear_sampler = .Clamp,
            }
            gpu.cmd_begin_render_pass(
                cmd_buf,
                {color_attachments = {{texture = targets[pass.dst], load_op = .Dont_Care}}},
            )
            gpu.cmd_set_shaders(cmd_buf, fullscreen_vert_shader, blur_shader)
            gpu.cmd_draw(cmd_buf, gpu.null, blur_data, 3)
            gpu.cmd_end_render_pass(cmd_buf)
            gpu.cmd_barrier(cmd_buf, .Raster_Color_Out, .Fragment_Shader)
        }

        // 9. Poslední průchod složí scénu se září a převede ji na barvy obrazovky. Teprve ten kreslí do okna.
        bloom_strengths := [Bloom]f32{.On = Bloom_Strength, .Off = 0, .Only = 1}
        compose_data := gpu.arena_alloc(frame_arena, Compose_Data)
        compose_data.cpu^ = {
            scene = .Scene,
            blurred = .Bloom_A,
            linear_sampler = .Clamp,
            bloom_strength = bloom_strengths[bloom],
            exposure = math.pow(2, exposure_stops),
            tone_mapping = tone_mapping,
        }
        gpu.cmd_begin_render_pass(
            cmd_buf,
            {color_attachments = {{texture = swapchain_image, load_op = .Dont_Care}}},
        )
        gpu.cmd_set_shaders(cmd_buf, fullscreen_vert_shader, compose_shader)
        gpu.cmd_draw(cmd_buf, gpu.null, compose_data, 3)
        gpu.cmd_end_render_pass(cmd_buf)

        gpu.cmd_add_signal_semaphore(cmd_buf, frame_sem, next_frame)
        gpu.queue_submit(.Main, {cmd_buf})

        gpu.swapchain_present(.Main, frame_sem, next_frame)
        next_frame += 1
    }

    gpu.wait_idle()
}

// Program ke kapitole 16: noční zahrada se stovkami lamp, kterou umíme osvětlit čtyřmi způsoby se stejným výsledkem.
// Kamera se ovládá stejně jako v předchozích kapitolách. Klávesy 1 až 4 přepínají způsob osvětlení, V ukazuje obsah
// G-bufferu a G mění počet lamp. Mezerník pozastaví animaci. Escape uvolní myš, a když je myš volná, program ukončí.
package main

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:slice"

import sdl "vendor:sdl3"

import "../../common"
import "../../third_party/no_gfx/gpu"

Frames_In_Flight :: 2

Fov_Y :: 60.0 * math.RAD_PER_DEG
Near :: 0.1

Max_Anisotropy :: 16.0

// Objekty stojí v mřížce Grid_Size × Grid_Size míst.
Grid_Size :: 20
Grid_Spacing :: 3.5
Garden_Half_Size :: Grid_Size * Grid_Spacing / 2

Lamp_Radius :: 0.05
// Možnosti pro klávesu G. Lampy jsou v náhodném pořadí, menší počet tedy znamená začátek pole.
Lamp_Counts := [?]int{64, 256, 1024}
Max_Lamp_Count :: 1024

// Strana dlaždice v pixelech.
Tile_Size :: 16
// Kolik čísel zabere seznam jedné dlaždice, první z nich je počet lamp.
Tile_Stride :: 256
// Musí se shodovat s velikostí skupiny u shaderu `cull_lamps`.
Group_Size :: 8

Title_Interval :: 0.5

// Hodnoty `Mode` a `View` používá i shader.
Mode :: enum u32 {
    // Osvětlení se počítá už při kreslení objektů.
    Forward,
    // Každý pixel projde všechny lampy.
    Deferred_All,
    // Každá lampa nakreslí krychli kolem svého dosahu.
    Deferred_Volumes,
    // Každá dlaždice obrazu má vlastní seznam lamp.
    Deferred_Tiles,
}

Mode_Names := [Mode]string {
    .Forward = "Forward",
    .Deferred_All = "Deferred, All Lamps",
    .Deferred_Volumes = "Deferred, Light Volumes",
    .Deferred_Tiles = "Deferred, Tiles",
}

View :: enum u32 {
    Result,
    Color,
    Normal,
    Material,
    Depth,
    Lamps_Per_Tile,
}

View_Names := [View]string {
    .Result = "Result",
    .Color = "Color",
    .Normal = "Normal",
    .Material = "Roughness And Metallic",
    .Depth = "Depth",
    .Lamps_Per_Tile = "Lamps Per Tile",
}

Texture_Id :: enum u32 {
    Floor,
    Crate,
    Teapot,
    White,
}

// Textury, do kterých kreslíme a pak z nich čteme. V tabulce textur leží hned za texturami scény.
Target_Id :: enum u32 {
    Color_Metallic = len(Texture_Id),
    Normal_Roughness,
    Depth,
    Scene,
}

Target_Formats := [Target_Id]gpu.Texture_Format {
    .Color_Metallic = .RGBA8_SRGB,
    .Normal_Roughness = .RGBA16_Float,
    .Depth = .D32_Float,
    .Scene = .RGBA16_Float,
}

Sampler_Id :: enum u32 {
    // Pro textury scény.
    Repeat,
    // Pro celé obrazy. Čte jediný texel.
    Nearest,
}

// Následující struktury musí odpovídat stejnojmenným strukturám v shaders/scene.nosl, kde jsou i popsané.
Instance :: struct {
    pos: [3]f32,
    yaw: f32,
    scale: [3]f32,
    roughness: f32,
    color: [3]f32,
    metallic: f32,
}

Lamp :: struct {
    pos: [3]f32,
    range: f32,
    color: [3]f32,
}

// V poli se musí shodovat i velikost prvku.
#assert(size_of(Instance) == 48)
#assert(size_of(Lamp) == 28)

Frame_Data :: struct {
    world_to_clip: matrix[4, 4]f32,
    clip_to_world: matrix[4, 4]f32,
    clip_x: [4]f32,
    clip_y: [4]f32,
    clip_w: [4]f32,
    camera_pos: [3]f32,
    near: f32,
    ambient: [3]f32,
    to_moon: [3]f32,
    moon_color: [3]f32,
    sky_color: [3]f32,
    lamp_radius: f32,
    lamps: rawptr,
    lamp_count: u32,
    mode: Mode,
    view: View,
    color_metallic: Target_Id,
    normal_roughness: Target_Id,
    depth: Target_Id,
    scene: Target_Id,
    nearest_sampler: Sampler_Id,
    size: [2]u32,
    tile_size: u32,
    tile_count: [2]u32,
    tile_stride: u32,
    tiles: rawptr,
}

Draw_Data :: struct {
    frame: rawptr,
    verts: rawptr,
    instances: rawptr,
    texture_index: Texture_Id,
    sampler_index: Sampler_Id,
}

// `Volume_Data` i `Glow_Data`.
Lamp_Mesh_Data :: struct {
    frame: rawptr,
    verts: rawptr,
}

Mesh_Id :: enum {
    Floor,
    Cube,
    Sphere,
    Teapot,
}

// Objekty jednoho druhu se kreslí jediným příkazem.
Object_Kind :: enum {
    Floor,
    // Podstavce a sloupy.
    Stone,
    Crate,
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

    window := sdl.CreateWindow("Deferred Rendering", 1100, 600, {.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY})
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
    forward_shader := gpu.shader_create(#load("shaders/scene.forward_frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(forward_shader)
    g_buffer_shader := gpu.shader_create(#load("shaders/scene.g_buffer_frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(g_buffer_shader)

    fullscreen_vert_shader := gpu.shader_create(#load("shaders/scene.fullscreen_vert.spv", []u32), .Vertex)
    defer gpu.shader_destroy(fullscreen_vert_shader)
    light_shader := gpu.shader_create(#load("shaders/scene.light_frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(light_shader)
    present_shader := gpu.shader_create(#load("shaders/scene.present_frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(present_shader)

    volume_vert_shader := gpu.shader_create(#load("shaders/scene.volume_vert.spv", []u32), .Vertex)
    defer gpu.shader_destroy(volume_vert_shader)
    volume_frag_shader := gpu.shader_create(#load("shaders/scene.volume_frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(volume_frag_shader)

    cull_shader := gpu.shader_create_compute(
        #load("shaders/scene.cull_lamps.spv", []u32),
        Group_Size,
        Group_Size,
    )
    defer gpu.shader_destroy(cull_shader)

    glow_vert_shader := gpu.shader_create(#load("shaders/scene.glow_vert.spv", []u32), .Vertex)
    defer gpu.shader_destroy(glow_vert_shader)
    glow_frag_shader := gpu.shader_create(#load("shaders/scene.glow_frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(glow_frag_shader)

    // 2. Zahrada. Generátor má pevný počátek, aby vypadala při každém spuštění stejně.
    rand.reset(16)
    instance_data: [Object_Kind][dynamic]Instance
    append(&instance_data[.Floor], Instance{scale = 1, roughness = 0.45, color = {0.6, 0.6, 0.62}})
    for i in 0 ..< Grid_Size * Grid_Size {
        x := (f32(i % Grid_Size) + 0.5) * Grid_Spacing - Garden_Half_Size + rand.float32_range(-0.5, 0.5)
        z := (f32(i / Grid_Size) + 0.5) * Grid_Spacing - Garden_Half_Size + rand.float32_range(-0.5, 0.5)
        yaw := rand.float32_range(0, math.TAU)
        roughness := rand.float32_range(0.15, 0.7)
        metallic := f32(rand.int_max(4) == 0 ? 1 : 0)
        color := [3]f32{rand.float32_range(0.2, 0.9), rand.float32_range(0.2, 0.9), rand.float32_range(0.2, 0.9)}
        stone := Instance {
            pos = {x, 0.35, z},
            yaw = yaw,
            scale = {0.9, 0.7, 0.9},
            roughness = 0.8,
            color = {0.55, 0.53, 0.5},
        }

        switch rand.int_max(4) {
        case 0:
            // Sloup.
            height := rand.float32_range(2, 4)
            stone.pos.y = height / 2
            stone.scale = {0.6, height, 0.6}
        case 1:
            append(
                &instance_data[.Crate],
                Instance{{x, 1.15, z}, yaw + 0.5, 0.9, roughness, color, 0},
            )
        case 2:
            append(&instance_data[.Sphere], Instance{{x, 1.2, z}, yaw, 1, roughness, color, metallic})
        case 3:
            append(&instance_data[.Teapot], Instance{{x, 0.7, z}, yaw, 0.9, roughness, color, metallic})
        }
        append(&instance_data[.Stone], stone)
    }

    // Lampa krouží kolem `center`. Dosah roste s jasem, na jeho hranici je světlo všech lamp podobně slabé.
    Lamp_Path :: struct {
        center: [3]f32,
        radius: f32,
        speed: f32,
        phase: f32,
        range: f32,
        color: [3]f32,
    }
    lamp_paths: [Max_Lamp_Count]Lamp_Path
    for &path in lamp_paths {
        half_size := f32(Garden_Half_Size)
        range := rand.float32_range(2, 4.5)
        // Sytá barva: odstín určuje, jak je každá složka posunutá na kosinusovce.
        hue := rand.float32_range(0, math.TAU)
        color := [3]f32{math.cos(hue), math.cos(hue - math.TAU / 3), math.cos(hue + math.TAU / 3)}
        path = {
            center = {
                rand.float32_range(-half_size, half_size),
                rand.float32_range(0.3, 2.6),
                rand.float32_range(-half_size, half_size),
            },
            radius = rand.float32_range(0.2, 1.5),
            speed = rand.float32_range(-0.8, 0.8),
            phase = rand.float32_range(0, math.TAU),
            range = range,
            color = 0.2 * range * range * (0.55 + 0.45 * color),
        }
    }

    // 3. Sítě, textury a instance na GPU.
    staging := gpu.arena_create(4 * 1024 * 1024)
    upload_cmd_buf := gpu.commands_begin(.Main)

    meshes := [Mesh_Id]common.Mesh {
        .Floor = common.mesh_upload(upload_cmd_buf, &staging, common.make_floor(Garden_Half_Size + 5)),
        .Cube = common.mesh_upload(upload_cmd_buf, &staging, common.make_cube()),
        .Sphere = common.mesh_upload(upload_cmd_buf, &staging, common.make_sphere(48)),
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

    instances: [Object_Kind]gpu.slice_t(Instance)
    for data, kind in instance_data {
        instances[kind] = gpu.mem_alloc(Instance, len(data), .GPU)
        instances_staging := gpu.arena_alloc(&staging, Instance, len(data))
        copy(instances_staging.cpu, data[:])
        gpu.cmd_mem_copy(upload_cmd_buf, instances[kind], instances_staging)
        delete(data)
    }
    defer for kind_instances in instances {
        gpu.mem_free(kind_instances)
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
        .Nearest = gpu.sampler_descriptor(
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

    // 4. Textury pro kreslení a seznamy dlaždic. Vytvoříme je až ve smyčce podle rozměrů obrázku swapchainu.
    targets: [Target_Id]gpu.Texture
    tile_count: [2]u32
    tiles: gpu.slice_t(u32)
    defer if targets[.Scene] != {} {
        for target in targets {
            gpu.texture_free_and_destroy(target)
        }
        gpu.mem_free(tiles)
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
        pos = {0, 5, Garden_Half_Size},
        pitch = -0.4,
    }

    swapchain_size: [2]i32
    mode := Mode.Deferred_Tiles
    selected_view := View.Result
    lamp_level := 2
    paused := false
    anim_time: f32
    last_ticks := sdl.GetTicksNS()
    next_frame := u64(1)

    title_ticks := last_ticks
    title_frames := 0

    // 5. Smyčka snímků.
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
                switch event.key.key {
                case sdl.K_ESCAPE:
                    if !sdl.GetWindowRelativeMouseMode(window) {
                        break main_loop
                    }
                    _ = sdl.SetWindowRelativeMouseMode(window, false)
                case sdl.K_1:
                    mode = .Forward
                case sdl.K_2:
                    mode = .Deferred_All
                case sdl.K_3:
                    mode = .Deferred_Volumes
                case sdl.K_4:
                    mode = .Deferred_Tiles
                case sdl.K_V:
                    if !event.key.repeat {
                        selected_view = View((int(selected_view) + 1) % len(View))
                    }
                case sdl.K_G:
                    if !event.key.repeat {
                        lamp_level = (lamp_level + 1) % len(Lamp_Counts)
                    }
                case sdl.K_SPACE:
                    if !event.key.repeat {
                        paused = !paused
                    }
                }
            }
        }
        // Forward žádný G-buffer nemá.
        view := mode == .Forward ? View.Result : selected_view
        lamp_count := Lamp_Counts[lamp_level]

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

        if targets[.Scene].dimensions != swapchain_image.dimensions {
            if targets[.Scene] != {} {
                gpu.wait_idle()
                for target in targets {
                    gpu.texture_free_and_destroy(target)
                }
                gpu.mem_free(tiles)
            }

            target_descriptors: [Target_Id]gpu.Texture_Descriptor
            for &target, id in targets {
                target = gpu.texture_alloc_and_create(
                    {
                        type = .D2,
                        dimensions = swapchain_image.dimensions,
                        format = Target_Formats[id],
                        usage = {.Sampled, id == .Depth ? .Depth_Stencil_Attachment : .Color_Attachment},
                    },
                )
                target_descriptors[id] = gpu.texture_view_descriptor(target, {})
            }
            gpu.descriptor_heap_set_textures(heap, len(Texture_Id), slice.enumerated_array(&target_descriptors))

            // Dlaždice u pravého a dolního okraje mohou obraz přesahovat.
            tile_count = (swapchain_image.dimensions.xy + Tile_Size - 1) / Tile_Size
            tiles = gpu.mem_alloc(u32, tile_count.x * tile_count.y * Tile_Stride, .GPU)
        }

        // 6. Data snímku.
        lamps := gpu.arena_alloc(frame_arena, Lamp, lamp_count)
        for &lamp, i in lamps.cpu {
            path := lamp_paths[i]
            angle := path.phase + path.speed * anim_time
            lamp = {
                pos = path.center + path.radius * [3]f32{math.cos(angle), 0, math.sin(angle)},
                range = path.range,
                color = path.color,
            }
        }

        aspect := f32(swapchain_image.dimensions.x) / f32(swapchain_image.dimensions.y)
        world_to_clip := common.perspective(Fov_Y, aspect, Near) * common.camera_view(camera)
        clip_rows := linalg.transpose(world_to_clip)
        sky_color := [3]f32{0.006, 0.009, 0.02}
        frame_data := gpu.arena_alloc(frame_arena, Frame_Data)
        frame_data.cpu^ = {
            world_to_clip = world_to_clip,
            clip_to_world = linalg.inverse(world_to_clip),
            clip_x = clip_rows[0],
            clip_y = clip_rows[1],
            clip_w = clip_rows[3],
            camera_pos = camera.pos,
            near = Near,
            ambient = {0.006, 0.008, 0.014},
            to_moon = linalg.normalize([3]f32{-0.5, 0.7, 0.3}),
            moon_color = {0.05, 0.07, 0.11},
            sky_color = sky_color,
            lamp_radius = Lamp_Radius,
            lamps = lamps.gpu.ptr,
            lamp_count = u32(lamp_count),
            mode = mode,
            view = view,
            color_metallic = .Color_Metallic,
            normal_roughness = .Normal_Roughness,
            depth = .Depth,
            scene = .Scene,
            nearest_sampler = .Nearest,
            size = swapchain_image.dimensions.xy,
            tile_size = Tile_Size,
            tile_count = tile_count,
            tile_stride = Tile_Stride,
            tiles = tiles.gpu.ptr,
        }

        cmd_buf := gpu.commands_begin(.Main)
        // Textury a seznamy má program jen jednou, předchozí snímek je může ještě používat.
        gpu.cmd_barrier(cmd_buf, .All, .All)
        gpu.cmd_set_desc_heap(cmd_buf, heap)

        // 7. Objekty. Forward je kreslí rovnou osvětlené do `.Scene`, deferred jen uloží vlastnosti povrchu do dvou
        // barevných attachmentů najednou.
        depth_attachment := gpu.Render_Attachment{texture = targets[.Depth]}
        scene_attachment := gpu.Render_Attachment {
            texture = targets[.Scene],
            clear_color = {sky_color.r, sky_color.g, sky_color.b, 1},
        }
        if mode == .Forward {
            gpu.cmd_begin_render_pass(
                cmd_buf,
                {color_attachments = {scene_attachment}, depth_attachment = depth_attachment},
            )
            gpu.cmd_set_shaders(cmd_buf, vert_shader, forward_shader)
        } else {
            gpu.cmd_begin_render_pass(
                cmd_buf,
                {
                    color_attachments = {{texture = targets[.Color_Metallic]}, {texture = targets[.Normal_Roughness]}},
                    depth_attachment = depth_attachment,
                },
            )
            gpu.cmd_set_shaders(cmd_buf, vert_shader, g_buffer_shader)
        }
        gpu.cmd_set_depth_state(cmd_buf, {mode = {.Read, .Write}, compare = .Greater})

        Look :: struct {
            mesh: Mesh_Id,
            texture: Texture_Id,
        }
        looks := [Object_Kind]Look {
            .Floor = {.Floor, .Floor},
            .Stone = {.Cube, .White},
            .Crate = {.Cube, .Crate},
            .Sphere = {.Sphere, .White},
            .Teapot = {.Teapot, .Teapot},
        }
        for look, kind in looks {
            mesh := meshes[look.mesh]
            draw := gpu.arena_alloc(frame_arena, Draw_Data)
            draw.cpu^ = {
                frame = frame_data.gpu.ptr,
                verts = mesh.verts.gpu.ptr,
                instances = instances[kind].gpu.ptr,
                texture_index = look.texture,
                sampler_index = .Repeat,
            }
            gpu.cmd_draw_indexed(cmd_buf, draw, draw, mesh.indices, u32(len(instances[kind].cpu)))
        }
        gpu.cmd_end_render_pass(cmd_buf)
        gpu.cmd_barrier(cmd_buf, .All, .All)

        if mode != .Forward {
            // 8. Seznamy lamp pro dlaždice. Čtou hloubku, takže musí počkat na G-buffer.
            if mode == .Deferred_Tiles || view == .Lamps_Per_Tile {
                gpu.cmd_set_compute_shader(cmd_buf, cull_shader)
                groups := (tile_count + Group_Size - 1) / Group_Size
                gpu.cmd_dispatch(cmd_buf, frame_data, groups.x, groups.y)
                gpu.cmd_barrier(cmd_buf, .Compute, .Fragment_Shader)
            }

            // 9. Osvětlení. Jediný trojúhelník přes celý obraz, každý pixel se osvětlí právě jednou.
            scene_attachment.load_op = .Dont_Care
            gpu.cmd_begin_render_pass(cmd_buf, {color_attachments = {scene_attachment}})
            gpu.cmd_set_shaders(cmd_buf, fullscreen_vert_shader, light_shader)
            gpu.cmd_draw(cmd_buf, gpu.null, frame_data, 3)

            if mode == .Deferred_Volumes {
                // Lampy se k základu přičítají. Kreslíme zadní stěny krychlí, protože ty jsou vidět, i když kamera
                // stojí uvnitř.
                volume_data := gpu.arena_alloc(frame_arena, Lamp_Mesh_Data)
                volume_data.cpu^ = {
                    frame = frame_data.gpu.ptr,
                    verts = meshes[.Cube].verts.gpu.ptr,
                }
                gpu.cmd_set_shaders(cmd_buf, volume_vert_shader, volume_frag_shader)
                gpu.cmd_set_raster_state(cmd_buf, {cull_mode = .Cull_CCW})
                gpu.cmd_set_blend_state(
                    cmd_buf,
                    {
                        enable = true,
                        color_op = .Add,
                        src_color_factor = .One,
                        dst_color_factor = .One,
                        alpha_op = .Add,
                        src_alpha_factor = .One,
                        dst_alpha_factor = .One,
                        color_write_mask = gpu.Color_Components_All,
                    },
                )
                gpu.cmd_draw_indexed(cmd_buf, volume_data, volume_data, meshes[.Cube].indices, u32(lamp_count))
            }
            gpu.cmd_end_render_pass(cmd_buf)
            gpu.cmd_barrier(cmd_buf, .All, .All)
        }

        // 10. Koule lamp. Dokreslí se přímo do osvětleného obrazu a hloubkový buffer z kroku 7 zařídí, že je objekty
        // správně zakryjí.
        scene_attachment.load_op = .Load
        depth_attachment.load_op = .Load
        glow_data := gpu.arena_alloc(frame_arena, Lamp_Mesh_Data)
        glow_data.cpu^ = {
            frame = frame_data.gpu.ptr,
            verts = meshes[.Sphere].verts.gpu.ptr,
        }
        gpu.cmd_begin_render_pass(
            cmd_buf,
            {color_attachments = {scene_attachment}, depth_attachment = depth_attachment},
        )
        gpu.cmd_set_shaders(cmd_buf, glow_vert_shader, glow_frag_shader)
        gpu.cmd_set_depth_state(cmd_buf, {mode = {.Read, .Write}, compare = .Greater})
        gpu.cmd_draw_indexed(cmd_buf, glow_data, gpu.null, meshes[.Sphere].indices, u32(lamp_count))
        gpu.cmd_end_render_pass(cmd_buf)
        gpu.cmd_barrier(cmd_buf, .All, .All)

        // 11. Tone mapping do okna, nebo ukázka G-bufferu.
        gpu.cmd_begin_render_pass(
            cmd_buf,
            {color_attachments = {{texture = swapchain_image, load_op = .Dont_Care}}},
        )
        gpu.cmd_set_shaders(cmd_buf, fullscreen_vert_shader, present_shader)
        gpu.cmd_draw(cmd_buf, gpu.null, frame_data, 3)
        gpu.cmd_end_render_pass(cmd_buf)

        gpu.cmd_add_signal_semaphore(cmd_buf, frame_sem, next_frame)
        gpu.queue_submit(.Main, {cmd_buf})

        gpu.swapchain_present(.Main, frame_sem, next_frame)
        next_frame += 1

        title_frames += 1
        title_time := f64(sdl.GetTicksNS() - title_ticks) / 1e9
        if title_time >= Title_Interval {
            title := fmt.ctprintf(
                "Deferred Rendering - %v: %v (1-4), %v (V), %v lamps (G), %.0f FPS",
                int(mode) + 1,
                Mode_Names[mode],
                View_Names[view],
                lamp_count,
                f64(title_frames) / title_time,
            )
            sdl.SetWindowTitle(window, title)
            title_ticks = sdl.GetTicksNS()
            title_frames = 0
        }
    }

    gpu.wait_idle()
}

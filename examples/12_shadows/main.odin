// Program ke kapitole 12: scéna z kapitoly 8, ve které slunce i lampy vrhají stíny. Každé světlo si nejdřív nakreslí
// scénu ze svého pohledu do stínové mapy a teprve pak se kreslí obraz pro kameru. Kamera se ovládá stejně jako
// v předchozích kapitolách. Klávesa 1 je správný režim, 2 nemá posun podél normály, 3 ho má příliš velký a 4 ukáže
// stínovou mapu slunce. Klávesa F zapíná a vypíná filtrování a L přepíná, která světla svítí. Mezerník pozastaví
// animaci. Escape uvolní myš, a když je myš volná, program ukončí.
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

Msaa_Samples :: 4

Max_Lamps :: 3
Faces_Per_Lamp :: 6

Sun_Map_Size :: 2048
// Stínová mapa slunce pokryje čtverec s touto polovinou strany, jeho střed je v počátku.
Sun_Half_Size :: 8.0
// Vzdálenost myšlené kamery slunce od počátku. Stejný kus prostoru zabere mapa i za počátkem, musí se do ní vejít
// všechno, co vrhá stín, i podlaha uvnitř čtverce.
Sun_Distance :: 12.0

Lamp_Map_Size :: 512
// Tangens poloviny zorného úhlu. Přesně 90° by dala 1. Pohledy se trochu překrývají, aby měl filtr i u hrany mezi nimi
// odkud číst.
Lamp_Tan_Half_Fov :: 1.02
// Koule, která lampu představuje, je celá blíž, a tak vlastní světlo nezastíní.
Lamp_Near :: 0.1

Mode :: enum {
    Correct,
    No_Offset,
    Large_Offset,
    Sun_Map,
}

Mode_Names := [Mode]string {
    .Correct = "Correct",
    .No_Offset = "No Offset (wrong)",
    .Large_Offset = "Large Offset (wrong)",
    .Sun_Map = "Shadow Map of the Sun",
}

// O kolik texelů stínové mapy se bod před porovnáním posune podél normály.
Shadow_Offsets := [Mode]f32 {
    .Correct = 2.5,
    .No_Offset = 0,
    .Large_Offset = 40,
    .Sun_Map = 2.5,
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

// Místa v tabulce textur. Za texturami scény leží obraz scény, stínová mapa slunce a šest map pro každou lampu.
Scene_Texture_Index :: u32(len(Texture_Id))
Sun_Map_Index :: Scene_Texture_Index + 1
Lamp_Maps_Index :: Sun_Map_Index + 1
Texture_Count :: Lamp_Maps_Index + Max_Lamps * Faces_Per_Lamp

Sampler_Id :: enum u32 {
    // Pro textury scény.
    Repeat,
    // Pro obraz scény a zobrazení stínové mapy. Čte jediný texel.
    Nearest,
    // Pro stíny. Místo hloubky vrací výsledek porovnání.
    Shadow,
}

// Následující struktury musí odpovídat stejnojmenným strukturám v adresáři shaders/, kde jsou i popsané.
Light :: struct {
    pos: [3]f32,
    color: [3]f32,
    first_shadow_view: u32,
}

Shadow_View :: struct {
    world_to_clip: matrix[4, 4]f32,
    texel_world_size: f32,
    texel_uv_size: f32,
    texture_index: u32,
    sampler_index: Sampler_Id,
}

// Pole čte shader, takže musí sedět i velikost prvku.
#assert(size_of(Light) == 28)
#assert(size_of(Shadow_View) == 80)

Frame_Data :: struct {
    world_to_clip: matrix[4, 4]f32,
    camera_pos: [3]f32,
    ambient: [3]f32,
    to_sun: [3]f32,
    sun_color: [3]f32,
    lights: rawptr,
    shadow_views: rawptr,
    light_count: u32,
    shadow_offset: f32,
    shadow_filter_radius: i32,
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

Shadow_Data :: struct {
    model_to_clip: matrix[4, 4]f32,
    verts: rawptr,
}

Tone_Map_Data :: struct {
    scene: u32,
    sun_map: u32,
    nearest_sampler: Sampler_Id,
    show_sun_map: b32,
    aspect: f32,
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

    window := sdl.CreateWindow("Shadows", 1100, 600, {.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY})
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

    shadow_vert_shader := gpu.shader_create(#load("shaders/shadow.vert.spv", []u32), .Vertex)
    defer gpu.shader_destroy(shadow_vert_shader)
    shadow_frag_shader := gpu.shader_create(#load("shaders/shadow.frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(shadow_frag_shader)

    fullscreen_vert_shader := gpu.shader_create(#load("shaders/post.fullscreen_vert.spv", []u32), .Vertex)
    defer gpu.shader_destroy(fullscreen_vert_shader)
    tone_map_shader := gpu.shader_create(#load("shaders/post.tone_map_frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(tone_map_shader)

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

    heap := gpu.descriptor_heap_create(texture_count = Texture_Count, sampler_count = len(Sampler_Id))
    defer gpu.descriptor_heap_destroy(heap)

    texture_descriptors: [Texture_Id]gpu.Texture_Descriptor
    for texture, id in textures {
        texture_descriptors[id] = gpu.texture_view_descriptor(texture, {})
    }
    gpu.descriptor_heap_set_textures(heap, 0, slice.enumerated_array(&texture_descriptors))
    samplers := [Sampler_Id]gpu.Sampler_Descriptor {
        .Repeat = gpu.sampler_descriptor({max_anisotropy = min(Max_Anisotropy, gpu.device_limits().max_anisotropy)}),
        .Nearest = gpu.sampler_descriptor({min_filter = .Nearest, mag_filter = .Nearest}),
        .Shadow = gpu.sampler_descriptor(
            {address_mode_u = .Clamp_To_Edge, address_mode_v = .Clamp_To_Edge, compare_op = .Greater_Equal},
        ),
    }
    gpu.descriptor_heap_set_samplers(heap, 0, slice.enumerated_array(&samplers))

    gpu.semaphore_wait(upload_sem, 1)
    gpu.arena_destroy(&staging)

    // 3. Stínové mapy. Jejich velikost na okně nezávisí, takže je vytvoříme jednou.
    shadow_maps: [1 + Max_Lamps * Faces_Per_Lamp]gpu.Texture
    shadow_map_descriptors: [len(shadow_maps)]gpu.Texture_Descriptor
    for &shadow_map, i in shadow_maps {
        size := u32(i == 0 ? Sun_Map_Size : Lamp_Map_Size)
        shadow_map = gpu.texture_alloc_and_create(
            {
                type = .D2,
                dimensions = {size, size, 1},
                format = .D32_Float,
                usage = {.Depth_Stencil_Attachment, .Sampled},
            },
        )
        shadow_map_descriptors[i] = gpu.texture_view_descriptor(shadow_map, {})
    }
    defer for shadow_map in shadow_maps {
        gpu.texture_free_and_destroy(shadow_map)
    }
    gpu.descriptor_heap_set_textures(heap, Sun_Map_Index, shadow_map_descriptors[:])

    // Textury velké jako okno vytvoříme až ve smyčce.
    scene_texture, msaa_color, depth_texture: gpu.Texture
    defer if depth_texture != {} {
        gpu.texture_free_and_destroy(scene_texture)
        gpu.texture_free_and_destroy(msaa_color)
        gpu.texture_free_and_destroy(depth_texture)
    }

    frame_arenas: [Frames_In_Flight]gpu.Arena
    for &arena in frame_arenas {
        arena = gpu.arena_create(128 * 1024)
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
    filter_shadows := true
    active_lights := Active_Lights.Sun_And_Lamps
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
                    mode = .Correct
                case sdl.K_2:
                    mode = .No_Offset
                case sdl.K_3:
                    mode = .Large_Offset
                case sdl.K_4:
                    mode = .Sun_Map
                case sdl.K_F:
                    if !event.key.repeat {
                        filter_shadows = !filter_shadows
                    }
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
                "Shadows - %v (1-4), %v (F), %v (L)",
                Mode_Names[mode],
                filter_shadows ? "Filtered" : "Not Filtered",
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
                gpu.texture_free_and_destroy(scene_texture)
                gpu.texture_free_and_destroy(msaa_color)
                gpu.texture_free_and_destroy(depth_texture)
            }
            depth_texture = gpu.texture_alloc_and_create(
                {
                    type = .D2,
                    dimensions = swapchain_image.dimensions,
                    sample_count = Msaa_Samples,
                    format = .D32_Float,
                    usage = {.Depth_Stencil_Attachment},
                },
            )
            msaa_color = gpu.texture_alloc_and_create(
                {
                    type = .D2,
                    dimensions = swapchain_image.dimensions,
                    sample_count = Msaa_Samples,
                    format = .RGBA16_Float,
                    usage = {.Color_Attachment},
                },
            )
            scene_texture = gpu.texture_alloc_and_create(
                {
                    type = .D2,
                    dimensions = swapchain_image.dimensions,
                    format = .RGBA16_Float,
                    usage = {.Color_Attachment, .Sampled},
                },
            )
            gpu.descriptor_heap_set_textures(
                heap,
                Scene_Texture_Index,
                {gpu.texture_view_descriptor(scene_texture, {})},
            )
        }

        aspect := f32(swapchain_image.dimensions.x) / f32(swapchain_image.dimensions.y)
        // 4. Světla jako v kapitole 8. Lampa číslo i má stínové pohledy od 1 + 6 * i, pohled 0 patří slunci.
        lamps := [Max_Lamps]Light {
            {{2.2 * math.sin(anim_time * 0.6), 2.1, 1.4 * math.cos(anim_time * 0.6)}, {2.4, 1.1, 0.3}, 1},
            {{3.2 * math.sin(anim_time * 0.4 + 2), 0.4, -1.5}, {0.2, 0.9, 1.6}, 1 + Faces_Per_Lamp},
            {{3.2 * math.sin(anim_time * 0.5 + 4), 2.2, -2.2}, {1.8, 0.3, 1.2}, 1 + 2 * Faces_Per_Lamp},
        }
        lamp_count := active_lights == .Sun ? 0 : len(lamps)
        lights := gpu.arena_alloc(frame_arena, Light, len(lamps))
        copy(lights.cpu, lamps[:])
        to_sun := linalg.normalize([3]f32{-0.6, 0.7, 0.4})

        // 5. Stínové pohledy. Pro slunce i pro každý směr lampy si představíme kameru, která stojí ve světle.
        shadow_views: [len(shadow_maps)]Shadow_View
        shadow_view_count := 1 + lamp_count * Faces_Per_Lamp

        sun_camera := common.Camera {
            pos = to_sun * Sun_Distance,
            yaw = math.atan2(to_sun.x, to_sun.z),
            pitch = -math.asin(to_sun.y),
        }
        // Ortografická projekce. Hloubka je 1 u kamery a klesá rovnoměrně k 0 ve vzdálenosti 2 * Sun_Distance.
        sun_projection := matrix[4, 4]f32{
            1 / Sun_Half_Size, 0, 0, 0,
            0, -1 / Sun_Half_Size, 0, 0,
            0, 0, 1 / (2 * Sun_Distance), 1,
            0, 0, 0, 1,
        }
        shadow_views[0] = {
            world_to_clip = sun_projection * common.camera_view(sun_camera),
            texel_world_size = 2 * Sun_Half_Size / Sun_Map_Size,
            texel_uv_size = 1.0 / Sun_Map_Size,
            texture_index = Sun_Map_Index,
            sampler_index = .Shadow,
        }

        // Lampa svítí na všechny strany, a tak má šest kamer: +x, -x, +y, -y, +z, -z. Stejné pořadí má `lamp_face`
        // v shaderu.
        Quarter_Turn :: math.PI / 2
        face_angles := [Faces_Per_Lamp][2]f32 {
            {-Quarter_Turn, 0},
            {Quarter_Turn, 0},
            {0, Quarter_Turn},
            {0, -Quarter_Turn},
            {math.PI, 0},
            {0, 0},
        }
        lamp_projection := common.perspective(2 * math.atan(f32(Lamp_Tan_Half_Fov)), 1, Lamp_Near)
        for lamp in lamps[:lamp_count] {
            for angles, face in face_angles {
                view_id := lamp.first_shadow_view + u32(face)
                face_camera := common.Camera {
                    pos = lamp.pos,
                    yaw = angles.x,
                    pitch = angles.y,
                }
                shadow_views[view_id] = {
                    world_to_clip = lamp_projection * common.camera_view(face_camera),
                    texel_world_size = 2 * Lamp_Tan_Half_Fov / Lamp_Map_Size,
                    texel_uv_size = 1.0 / Lamp_Map_Size,
                    texture_index = Sun_Map_Index + view_id,
                    sampler_index = .Shadow,
                }
            }
        }
        shadow_views_gpu := gpu.arena_alloc(frame_arena, Shadow_View, len(shadow_views))
        copy(shadow_views_gpu.cpu, shadow_views[:])

        frame_data := gpu.arena_alloc(frame_arena, Frame_Data)
        frame_data.cpu^ = {
            world_to_clip = common.perspective(Fov_Y, aspect, Near) * common.camera_view(camera),
            camera_pos = camera.pos,
            ambient = {0.03, 0.04, 0.06},
            to_sun = to_sun,
            sun_color = active_lights == .Lamps ? 0 : {0.6, 0.52, 0.42},
            lights = lights.gpu.ptr,
            shadow_views = shadow_views_gpu.gpu.ptr,
            light_count = u32(lamp_count),
            shadow_offset = Shadow_Offsets[mode],
            shadow_filter_radius = filter_shadows ? 1 : 0,
        }

        // 6. Objekty.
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
        for lamp in lamps[:lamp_count] {
            radius := f32(Lamp_Diameter / 2)
            model := common.translate(lamp.pos) * common.scale(Lamp_Diameter)
            append(&objects, Object{.Sphere, model, 0, .White, 0, 1, lamp.color / (radius * radius)})
        }

        cmd_buf := gpu.commands_begin(.Main)
        // Stínové mapy i textury velké jako okno má program jen jednou, předchozí snímek je může ještě používat.
        gpu.cmd_barrier(cmd_buf, .All, .All)
        gpu.cmd_set_desc_heap(cmd_buf, heap)

        // 7. Stínové mapy: celá scéna z pohledu každého světla, jen do hloubky.
        // no_gfx nastavuje míchání barev jen v průchodech s barevným attachmentem, ale validační vrstvy ho chtějí vždy.
        gpu.cmd_set_blend_state(cmd_buf, {color_write_mask = gpu.Color_Components_All})
        for view, i in shadow_views[:shadow_view_count] {
            gpu.cmd_begin_render_pass(cmd_buf, {depth_attachment = gpu.Render_Attachment{texture = shadow_maps[i]}})
            gpu.cmd_set_shaders(cmd_buf, shadow_vert_shader, shadow_frag_shader)
            gpu.cmd_set_depth_state(cmd_buf, {mode = {.Read, .Write}, compare = .Greater})
            for object in objects {
                mesh := meshes[object.mesh]
                shadow_data := gpu.arena_alloc(frame_arena, Shadow_Data)
                shadow_data.cpu^ = {
                    model_to_clip = view.world_to_clip * object.model,
                    verts = mesh.verts.gpu.ptr,
                }
                gpu.cmd_draw_indexed(cmd_buf, shadow_data, gpu.null, mesh.indices)
            }
            gpu.cmd_end_render_pass(cmd_buf)
        }
        gpu.cmd_barrier(cmd_buf, .All, .Fragment_Shader)

        // 8. Scéna z pohledu kamery do textury `scene_texture`, stejně jako v kapitole 11.
        scene_attachment := gpu.Render_Attachment {
            texture = msaa_color,
            store_op = .Resolve,
            resolve_texture = scene_texture,
            clear_color = {0.03, 0.05, 0.12, 1},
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

        // 9. Převod na barvy obrazovky.
        tone_map_data := gpu.arena_alloc(frame_arena, Tone_Map_Data)
        tone_map_data.cpu^ = {
            scene = Scene_Texture_Index,
            sun_map = Sun_Map_Index,
            nearest_sampler = .Nearest,
            show_sun_map = mode == .Sun_Map,
            aspect = aspect,
        }
        gpu.cmd_begin_render_pass(
            cmd_buf,
            {color_attachments = {{texture = swapchain_image, load_op = .Dont_Care}}},
        )
        gpu.cmd_set_shaders(cmd_buf, fullscreen_vert_shader, tone_map_shader)
        gpu.cmd_draw(cmd_buf, gpu.null, tone_map_data, 3)
        gpu.cmd_end_render_pass(cmd_buf)

        gpu.cmd_add_signal_semaphore(cmd_buf, frame_sem, next_frame)
        gpu.queue_submit(.Main, {cmd_buf})

        gpu.swapchain_present(.Main, frame_sem, next_frame)
        next_frame += 1
    }

    gpu.wait_idle()
}

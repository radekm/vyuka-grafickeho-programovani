// Program ke kapitole 13: sklo, kouř, oheň a drátěný plot. Neprůhledné objekty se kreslí první, průhledné po nich
// odzadu dopředu a jejich barvy se míchají s tím, co už je nakreslené. Kamera se ovládá stejně jako v předchozích
// kapitolách. Klávesa 1 je správný režim, 2 průhledné objekty neřadí a 3 navíc zapisuje jejich hloubku. Klávesa F
// přepíná způsob kreslení plotu. Mezerník pozastaví animaci. Escape uvolní myš, a když je myš volná, program ukončí.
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

Msaa_Samples :: 4

// Stínová mapa slunce, stejná jako v kapitole 12.
Sun_Map_Size :: 2048
Sun_Half_Size :: 8.0
Sun_Distance :: 12.0
Shadow_Offset_Texels :: 2.5

Fire_Particles :: 40
Smoke_Particles :: 30

Mode :: enum {
    Correct,
    Not_Sorted,
    Depth_Write,
}

Mode_Names := [Mode]string {
    .Correct = "Correct",
    .Not_Sorted = "Not Sorted (wrong)",
    .Depth_Write = "Not Sorted, Depth Write (wrong)",
}

// Jak se kreslí plot, jehož textura má místa s nulovou alfou.
Fence_Mode :: enum {
    Alpha_Test,
    Alpha_To_Coverage,
    Blending,
}

Fence_Mode_Names := [Fence_Mode]string {
    .Alpha_Test = "Alpha Test",
    .Alpha_To_Coverage = "Alpha to Coverage",
    .Blending = "Blending",
}

Texture_Id :: enum u32 {
    Floor,
    Crate,
    Teapot,
    White,
    Fence,
}

// Místa v tabulce textur za texturami scény.
Scene_Texture_Index :: u32(len(Texture_Id))
Sun_Map_Index :: Scene_Texture_Index + 1
Texture_Count :: Sun_Map_Index + 1

Sampler_Id :: enum u32 {
    // Pro textury scény.
    Repeat,
    // Pro obraz scény. Čte jediný texel.
    Nearest,
    // Pro stíny. Místo hloubky vrací výsledek porovnání.
    Shadow,
}

// Následující struktury musí odpovídat stejnojmenným strukturám v adresáři shaders/, kde jsou i popsané.
Frame_Data :: struct {
    world_to_clip: matrix[4, 4]f32,
    world_to_sun: matrix[4, 4]f32,
    camera_pos: [3]f32,
    ambient: [3]f32,
    to_sun: [3]f32,
    sun_color: [3]f32,
    fire_pos: [3]f32,
    fire_color: [3]f32,
    shadow_map: u32,
    shadow_sampler: Sampler_Id,
    shadow_texel_uv: f32,
    shadow_offset: f32,
}

Object_Data :: struct {
    model: matrix[4, 4]f32,
    normal_to_world: matrix[4, 4]f32,
    verts: rawptr,
    frame: rawptr,
    color: [3]f32,
    alpha: f32,
    specular: f32,
    shininess: f32,
    texture_index: Texture_Id,
    sampler_index: Sampler_Id,
}

Shadow_Data :: struct {
    model_to_clip: matrix[4, 4]f32,
    verts: rawptr,
    texture_index: Texture_Id,
    sampler_index: Sampler_Id,
}

Particle :: struct {
    pos: [3]f32,
    radius: f32,
    color: [4]f32,
}

// Pole čte shader, takže musí sedět i velikost prvku.
#assert(size_of(Particle) == 32)

Particles_Data :: struct {
    world_to_clip: matrix[4, 4]f32,
    particles: rawptr,
    camera_right: [3]f32,
    camera_up: [3]f32,
}

Tone_Map_Data :: struct {
    scene: u32,
    nearest_sampler: Sampler_Id,
}

Mesh_Id :: enum {
    Floor,
    Cube,
    Sphere,
    Teapot,
    // Čtverec o straně 2 metry pro sklo a plot.
    Panel,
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

    window := sdl.CreateWindow("Transparency", 1100, 600, {.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY})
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
    opaque_shader := gpu.shader_create(#load("shaders/scene.opaque_frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(opaque_shader)

    alpha_test_shader := gpu.shader_create(#load("shaders/scene.alpha_test_frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(alpha_test_shader)
    coverage_shader := gpu.shader_create(#load("shaders/scene.coverage_frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(coverage_shader)
    blend_shader := gpu.shader_create(#load("shaders/scene.blend_frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(blend_shader)

    particles_vert_shader := gpu.shader_create(#load("shaders/particles.vert.spv", []u32), .Vertex)
    defer gpu.shader_destroy(particles_vert_shader)
    particles_frag_shader := gpu.shader_create(#load("shaders/particles.frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(particles_frag_shader)

    shadow_vert_shader := gpu.shader_create(#load("shaders/shadow.vert.spv", []u32), .Vertex)
    defer gpu.shader_destroy(shadow_vert_shader)
    shadow_frag_shader := gpu.shader_create(#load("shaders/shadow.frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(shadow_frag_shader)
    shadow_alpha_test_shader := gpu.shader_create(#load("shaders/shadow.alpha_test_frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(shadow_alpha_test_shader)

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
        .Panel = common.mesh_upload(upload_cmd_buf, &staging, common.make_floor(1)),
    }
    defer for mesh in meshes {
        common.mesh_free(mesh)
    }

    // Drátěné pletivo. Barvu drátu mají i průhledné texely, protože filtr a mipmapy průměrují
    // i je.
    fence_texels := make(common.Texture_Data, common.Texture_Size * common.Texture_Size)
    for &texel, i in fence_texels {
        x, y := i % common.Texture_Size, i / common.Texture_Size
        Cell :: 32
        // Vzdálenost od nejbližší úhlopříčky každého směru a od okraje dílce.
        diagonal_a := abs((x + y) % Cell - Cell / 2)
        diagonal_b := abs((x - y + common.Texture_Size) % Cell - Cell / 2)
        edge := min(x, y, common.Texture_Size - 1 - x, common.Texture_Size - 1 - y)
        is_wire := min(diagonal_a, diagonal_b) <= 2 || edge < 6
        texel = {255, 255, 255, is_wire ? 255 : 0}
    }

    textures := [Texture_Id]gpu.Texture {
        .Floor = common.texture_upload(upload_cmd_buf, &staging, common.make_floor_texture()),
        .Crate = common.texture_upload(upload_cmd_buf, &staging, common.make_crate_texture()),
        .Teapot = common.texture_upload(upload_cmd_buf, &staging, common.make_teapot_texture()),
        .White = common.texture_upload(upload_cmd_buf, &staging, common.make_white_texture()),
        .Fence = common.texture_upload(upload_cmd_buf, &staging, fence_texels),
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

    // 3. Stínová mapa. Její velikost na okně nezávisí, takže ji vytvoříme jednou.
    sun_map := gpu.texture_alloc_and_create(
        {
            type = .D2,
            dimensions = {Sun_Map_Size, Sun_Map_Size, 1},
            format = .D32_Float,
            usage = {.Depth_Stencil_Attachment, .Sampled},
        },
    )
    defer gpu.texture_free_and_destroy(sun_map)
    gpu.descriptor_heap_set_textures(heap, Sun_Map_Index, {gpu.texture_view_descriptor(sun_map, {})})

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
        pos = {0.1, 1.7, 3.9},
        pitch = -0.22,
    }

    swapchain_size: [2]i32
    mode := Mode.Correct
    fence_mode := Fence_Mode.Alpha_To_Coverage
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
                    mode = .Not_Sorted
                case sdl.K_3:
                    mode = .Depth_Write
                case sdl.K_F:
                    if !event.key.repeat {
                        fence_mode = Fence_Mode((int(fence_mode) + 1) % len(Fence_Mode))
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
                "Transparency - %v (1-3), Fence: %v (F)",
                Mode_Names[mode],
                Fence_Mode_Names[fence_mode],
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
        // 4. Světla. Slunce s ortografickým pohledem pro stínovou mapu a oheň, který stíny nevrhá.
        to_sun := linalg.normalize([3]f32{-0.6, 0.7, 0.4})
        sun_camera := common.Camera {
            pos = to_sun * Sun_Distance,
            yaw = math.atan2(to_sun.x, to_sun.z),
            pitch = -math.asin(to_sun.y),
        }
        sun_projection := matrix[4, 4]f32{
            1 / Sun_Half_Size, 0, 0, 0,
            0, -1 / Sun_Half_Size, 0, 0,
            0, 0, 1 / (2 * Sun_Distance), 1,
            0, 0, 0, 1,
        }
        world_to_sun := sun_projection * common.camera_view(sun_camera)
        world_to_clip := common.perspective(Fov_Y, aspect, Near) * common.camera_view(camera)

        fire_base := [3]f32{-0.7, 0.2, 0}
        flicker := 1 + 0.12 * math.sin(anim_time * 11) * math.sin(anim_time * 7.3)
        frame_data := gpu.arena_alloc(frame_arena, Frame_Data)
        frame_data.cpu^ = {
            world_to_clip = world_to_clip,
            world_to_sun = world_to_sun,
            camera_pos = camera.pos,
            ambient = {0.08, 0.1, 0.14},
            to_sun = to_sun,
            sun_color = {0.9, 0.8, 0.65},
            fire_pos = fire_base + {0, 0.5, 0},
            fire_color = flicker * [3]f32{0.9, 0.35, 0.08},
            shadow_map = Sun_Map_Index,
            shadow_sampler = .Shadow,
            shadow_texel_uv = 1.0 / Sun_Map_Size,
            shadow_offset = Shadow_Offset_Texels * 2 * Sun_Half_Size / Sun_Map_Size,
        }

        // 5. Objekty.
        Material :: enum {
            Opaque,
            Fence,
            Glass,
        }
        Object :: struct {
            material: Material,
            mesh: Mesh_Id,
            model: matrix[4, 4]f32,
            color: [3]f32,
            alpha: f32,
            texture: Texture_Id,
            specular: f32,
            shininess: f32,
        }
        objects := make([dynamic]Object, context.temp_allocator)
        append(&objects, Object{.Opaque, .Floor, 1, {0.6, 0.65, 0.6}, 1, .Floor, 0.3, 60})
        crate_model := common.translate({-3.2, 0.5, -1.4}) * common.rotate_y(0.5)
        append(&objects, Object{.Opaque, .Cube, crate_model, {1, 0.2, 0.15}, 1, .Crate, 0.3, 30})
        teapot_model := common.translate({2.2, 0, -1}) * common.rotate_y(anim_time * 0.3)
        append(&objects, Object{.Opaque, .Teapot, teapot_model, 1, 1, .Teapot, 1, 150})
        // Ohniště.
        hearth_model := common.translate(fire_base * {1, 0.5, 1}) * common.scale({0.5, fire_base.y, 0.5})
        append(&objects, Object{.Opaque, .Cube, hearth_model, 0.08, 1, .White, 0, 1})
        // Panel leží v rovině y = 0, otočením kolem osy x ho postavíme.
        stand_up := common.rotate_x(math.PI / 2)
        for x in ([?]f32{-4, -2, 0, 2, 4}) {
            model := common.translate({x, 1, -3.5}) * stand_up
            append(&objects, Object{.Fence, .Panel, model, {0.08, 0.35, 0.16}, 1, .Fence, 0.3, 40})
        }
        // Tři skla, která krouží kolem ohně.
        glass_colors := [3][3]f32{{0.9, 0.1, 0.1}, {0.1, 0.7, 0.2}, {0.1, 0.25, 0.9}}
        for color, i in glass_colors {
            angle := anim_time * 0.3 + f32(i) * math.TAU / 3
            model :=
                common.translate({fire_base.x, 0.85, fire_base.z}) *
                common.rotate_y(angle) *
                common.translate({0, 0, 1.1}) *
                stand_up *
                common.scale({0.7, 1, 0.8})
            append(&objects, Object{.Glass, .Panel, model, color, 0.45, .White, 0.8, 200})
        }
        sphere_model := common.translate({1.5, 0.7, 0.8}) * common.scale(1.4)
        append(&objects, Object{.Glass, .Sphere, sphere_model, {0.5, 0.8, 0.9}, 0.25, .White, 1, 300})

        // 6. Částice. Každá stále dokola opakuje svůj život, `age` jde od 0 (vznik) do 1 (zánik).
        particles := make([dynamic]Particle, context.temp_allocator)
        for i in 0 ..< Fire_Particles + Smoke_Particles {
            is_smoke := i >= Fire_Particles
            lifetime := f32(is_smoke ? 3.5 : 0.9)
            // Násobky zlatého řezu se v intervalu 0 až 1 rozloží rovnoměrně, částice tak nevznikají ve shlucích.
            age := math.mod(anim_time / lifetime + f32(i) * 0.618034, 1)
            angle := f32(i) * 2.4
            spread := 0.18 * math.sqrt(math.mod(f32(i) * 0.7548777, 1))
            offset := [3]f32{math.cos(angle) * spread, 0, math.sin(angle) * spread}
            if is_smoke {
                // Kouř stoupá, rozpíná se a řídne. Jeho barvu násobíme alfou.
                pos := fire_base + offset * (1 + 2 * age) + {0.35 * age * age, 0.7 + 1.7 * age, 0}
                alpha := 0.4 * math.sin(age * math.PI)
                append(&particles, Particle{pos, 0.15 + 0.35 * age, {0.3 * alpha, 0.3 * alpha, 0.32 * alpha, alpha}})
            } else {
                // Oheň jen svítí a nic nezakrývá, má tedy nulovou alfu.
                pos := fire_base + offset * (1 - 0.8 * age) + {0, 0.9 * age, 0}
                strength := 1.6 * math.sin(math.sqrt(age) * math.PI)
                append(&particles, Particle{pos, 0.2 - 0.14 * age, {strength, 0.35 * strength, 0.06 * strength, 0}})
            }
        }

        // 7. Průhledné věci k nakreslení. Oheň s kouřem je jedna položka, sklo i plot také.
        Blended :: struct {
            // Pořadí v `objects`, nebo -1 pro částice.
            object_index: int,
            distance: f32,
        }
        blended := make([dynamic]Blended, context.temp_allocator)
        for object, i in objects {
            if object.material == .Glass || object.material == .Fence && fence_mode == .Blending {
                center := object.model[3].xyz
                append(&blended, Blended{i, linalg.distance(center, camera.pos)})
            }
        }
        append(&blended, Blended{-1, linalg.distance(fire_base + {0, 0.8, 0}, camera.pos)})
        if mode == .Correct {
            // Nejvzdálenější první.
            slice.sort_by(blended[:], proc(a, b: Blended) -> bool {
                return a.distance > b.distance
            })
            context.user_ptr = &camera
            slice.sort_by(particles[:], proc(a, b: Particle) -> bool {
                camera := (^common.Camera)(context.user_ptr)
                return linalg.length2(a.pos - camera.pos) > linalg.length2(b.pos - camera.pos)
            })
        }

        particles_gpu := gpu.arena_alloc(frame_arena, Particle, len(particles))
        copy(particles_gpu.cpu, particles[:])
        camera_rotation := common.rotate_y(camera.yaw) * common.rotate_x(camera.pitch)
        particles_data := gpu.arena_alloc(frame_arena, Particles_Data)
        particles_data.cpu^ = {
            world_to_clip = world_to_clip,
            particles = particles_gpu.gpu.ptr,
            camera_right = camera_rotation[0].xyz,
            camera_up = camera_rotation[1].xyz,
        }

        cmd_buf := gpu.commands_begin(.Main)
        // Stínovou mapu i textury velké jako okno má program jen jednou, předchozí snímek je může ještě používat.
        gpu.cmd_barrier(cmd_buf, .All, .All)
        gpu.cmd_set_desc_heap(cmd_buf, heap)

        // 8. Stínová mapa. Sklo ani částice do ní nekreslíme, protože umí jen úplný stín.
        // no_gfx nastavuje míchání barev jen v průchodech s barevným attachmentem, ale validační vrstvy ho chtějí vždy.
        gpu.cmd_set_blend_state(cmd_buf, {color_write_mask = gpu.Color_Components_All})
        gpu.cmd_begin_render_pass(cmd_buf, {depth_attachment = gpu.Render_Attachment{texture = sun_map}})
        gpu.cmd_set_depth_state(cmd_buf, {mode = {.Read, .Write}, compare = .Greater})
        for object in objects {
            if object.material == .Glass {
                continue
            }
            is_fence := object.material == .Fence
            gpu.cmd_set_shaders(
                cmd_buf,
                shadow_vert_shader,
                is_fence ? shadow_alpha_test_shader : shadow_frag_shader,
            )
            gpu.cmd_set_raster_state(cmd_buf, {cull_mode = is_fence ? .None : .Cull_CW})
            mesh := meshes[object.mesh]
            shadow_data := gpu.arena_alloc(frame_arena, Shadow_Data)
            shadow_data.cpu^ = {
                model_to_clip = world_to_sun * object.model,
                verts = mesh.verts.gpu.ptr,
                texture_index = object.texture,
                sampler_index = .Repeat,
            }
            gpu.cmd_draw_indexed(cmd_buf, shadow_data, is_fence ? shadow_data : gpu.null, mesh.indices)
        }
        gpu.cmd_end_render_pass(cmd_buf)
        gpu.cmd_barrier(cmd_buf, .All, .Fragment_Shader)

        // 9. Scéna do textury `scene_texture`.
        scene_attachment := gpu.Render_Attachment {
            texture = msaa_color,
            store_op = .Resolve,
            resolve_texture = scene_texture,
            clear_color = {0.18, 0.28, 0.45, 1},
        }
        gpu.cmd_begin_render_pass(
            cmd_buf,
            {
                color_attachments = {scene_attachment},
                depth_attachment = gpu.Render_Attachment{texture = depth_texture, store_op = .Dont_Care},
            },
        )

        object_data := make([]gpu.ptr_t(Object_Data), len(objects), context.temp_allocator)
        for object, i in objects {
            object_data[i] = gpu.arena_alloc(frame_arena, Object_Data)
            object_data[i].cpu^ = {
                model = object.model,
                normal_to_world = linalg.transpose(linalg.inverse(object.model)),
                verts = meshes[object.mesh].verts.gpu.ptr,
                frame = frame_data.gpu.ptr,
                color = object.color,
                alpha = object.alpha,
                specular = object.specular,
                shininess = object.shininess,
                texture_index = object.texture,
                sampler_index = .Repeat,
            }
        }

        // 9a. Nejdřív všechno, co zapisuje hloubku. Na pořadí tu nezáleží.
        gpu.cmd_set_depth_state(cmd_buf, {mode = {.Read, .Write}, compare = .Greater})
        for object, i in objects {
            if object.material == .Glass || object.material == .Fence && fence_mode == .Blending {
                continue
            }
            is_fence := object.material == .Fence
            shader := opaque_shader
            if is_fence {
                shader = fence_mode == .Alpha_Test ? alpha_test_shader : coverage_shader
            }
            gpu.cmd_set_shaders(cmd_buf, vert_shader, shader)
            gpu.cmd_set_raster_state(
                cmd_buf,
                {
                    cull_mode = is_fence ? .None : .Cull_CW,
                    alpha_to_coverage = is_fence && fence_mode == .Alpha_To_Coverage,
                },
            )
            gpu.cmd_draw_indexed(cmd_buf, object_data[i], object_data[i], meshes[object.mesh].indices)
        }

        // 9b. Pak průhledné věci. Hloubku jen porovnávají, nezapisují.
        gpu.cmd_set_depth_state(
            cmd_buf,
            {mode = mode == .Depth_Write ? {.Read, .Write} : {.Read}, compare = .Greater},
        )
        gpu.cmd_set_blend_state(
            cmd_buf,
            {
                enable = true,
                color_op = .Add,
                src_color_factor = .One,
                dst_color_factor = .One_Minus_Src_Alpha,
                alpha_op = .Add,
                src_alpha_factor = .One,
                dst_alpha_factor = .One_Minus_Src_Alpha,
                color_write_mask = gpu.Color_Components_All,
            },
        )
        for item in blended {
            if item.object_index < 0 {
                gpu.cmd_set_shaders(cmd_buf, particles_vert_shader, particles_frag_shader)
                gpu.cmd_set_raster_state(cmd_buf, {cull_mode = .None})
                gpu.cmd_draw(cmd_buf, particles_data, gpu.null, 6, u32(len(particles)))
                continue
            }
            gpu.cmd_set_shaders(cmd_buf, vert_shader, blend_shader)
            data := object_data[item.object_index]
            // Dvakrát: nejdřív odvrácené strany, které jsou dál, potom přivrácené.
            for cull_mode in ([?]gpu.Cull_Mode{.Cull_CCW, .Cull_CW}) {
                gpu.cmd_set_raster_state(cmd_buf, {cull_mode = cull_mode})
                gpu.cmd_draw_indexed(cmd_buf, data, data, meshes[objects[item.object_index].mesh].indices)
            }
        }
        gpu.cmd_end_render_pass(cmd_buf)
        gpu.cmd_barrier(cmd_buf, .Raster_Color_Out, .Fragment_Shader)

        // 10. Převod na barvy obrazovky. Nový render pass začíná s vypnutým mícháním.
        tone_map_data := gpu.arena_alloc(frame_arena, Tone_Map_Data)
        tone_map_data.cpu^ = {
            scene = Scene_Texture_Index,
            nearest_sampler = .Nearest,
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

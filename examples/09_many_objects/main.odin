// Program ke kapitole 9: louka s desítkami tisíc trsů trávy, stromy a kameny. Kamera se ovládá stejně jako
// v kapitole 8. Klávesy 1 až 3 přepínají, jak se scéna kreslí: 1 jedním příkazem na síť (instancing), 2 nepřímým
// kreslením, 3 samostatným příkazem pro každý objekt. Obraz je vždy stejný, liší se práce CPU, která je vidět
// v titulku okna. Klávesa G mění množství trávy. Mezerník pozastaví vítr. Escape uvolní myš, a když je myš volná,
// program ukončí.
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

// Louka je čtverec se stranou dvakrát delší.
Meadow_Half_Size :: 24.0
Tree_Count :: 160
Rock_Count :: 200
// Nejmenší vzdálenost dvou stromů.
Tree_Spacing :: 2.2

Grass_Counts := [?]int{2_000, 8_000, 32_000, 128_000}
Max_Grass_Count :: 128_000

// Jak často se přepisuje titulek okna s naměřeným časem.
Title_Interval :: 0.5

Mode :: enum {
    Instanced,
    Indirect,
    One_By_One,
}

Mode_Names := [Mode]string {
    .Instanced = "Instanced",
    .Indirect = "Indirect",
    .One_By_One = "One by One",
}

// Následující tři struktury musí odpovídat stejnojmenným strukturám v shaders/scene.nosl, kde jsou i popsané.
Frame_Data :: struct {
    world_to_clip: matrix[4, 4]f32,
    to_sun: [3]f32,
    sun_color: [3]f32,
    ambient: [3]f32,
    time: f32,
}

Instance :: struct {
    pos: [3]f32,
    yaw: f32,
    scale: f32,
    tint: f32,
}

Draw :: struct {
    using command: gpu.Draw_Indexed_Indirect_Command,
    sway: f32,
    frame: rawptr,
    verts: rawptr,
    instances: rawptr,
    color: [3]f32,
}

// V poli se musí shodovat i velikost prvku, NOSL ji zaokrouhluje na násobek 8 kvůli ukazatelům.
#assert(size_of(Instance) == 24)
#assert(size_of(Draw) == 64)

Mesh_Id :: enum {
    Ground,
    Trunk,
    Crown,
    Rock,
    Grass,
}

// Druhy instancí. Kmen a koruna stromu používají tytéž instance.
Instance_Group :: enum {
    Ground,
    Trees,
    Rocks,
    Grass,
}

// Souvislá část společného pole.
Range :: struct {
    first: int,
    count: int,
}

// Přidá do sítě trojúhelník s vlastními vrcholy, aby měl ostré hrany.
append_flat_triangle :: proc(mesh: ^common.Mesh_Data, a, b, c: [3]f32) {
    normal := linalg.normalize(linalg.cross(b - a, c - a))
    base := u32(len(mesh.verts))
    append(&mesh.verts, common.Vertex{a, normal, 0}, common.Vertex{b, normal, 0}, common.Vertex{c, normal, 0})
    append(&mesh.indices, base, base + 1, base + 2)
}

// Bod na vodorovné kružnici, `step` z `steps` dílků.
ring_point :: proc(step, steps: int, radius, height: f32) -> [3]f32 {
    angle := f32(step) / f32(steps) * math.TAU
    return {radius * math.sin(angle), height, radius * math.cos(angle)}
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

    window := sdl.CreateWindow("Many Objects", 1100, 600, {.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY})
    if window == nil {
        fmt.panicf("SDL_CreateWindow failed: %v", sdl.GetError())
    }
    defer sdl.DestroyWindow(window)

    if !gpu.init() {
        panic("gpu.init failed")
    }
    defer gpu.cleanup()

    multi_draw_supported := .Draw_Indirect_Multi in gpu.features_available()
    fmt.printfln("Multiple indirect draws in one command supported: %v", multi_draw_supported)

    gpu.swapchain_create_from_sdl(window, Frames_In_Flight, .SDR_Linear)

    vert_shader := gpu.shader_create(#load("shaders/scene.vert.spv", []u32), .Vertex)
    defer gpu.shader_destroy(vert_shader)
    frag_shader := gpu.shader_create(#load("shaders/scene.frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(frag_shader)

    // 2. Sítě v paměti CPU. Všechny stojí na rovině y = 0.
    mesh_data: [Mesh_Id]common.Mesh_Data
    mesh_data[.Ground] = common.make_floor(Meadow_Half_Size)
    for &vertex in mesh_data[.Ground].verts {
        vertex.uv = 0
    }

    Trunk_Sides :: 6
    for side in 0 ..< Trunk_Sides {
        bottom_left := ring_point(side, Trunk_Sides, 0.14, 0)
        bottom_right := ring_point(side + 1, Trunk_Sides, 0.14, 0)
        top_left := ring_point(side, Trunk_Sides, 0.09, 1)
        top_right := ring_point(side + 1, Trunk_Sides, 0.09, 1)
        append_flat_triangle(&mesh_data[.Trunk], bottom_left, bottom_right, top_right)
        append_flat_triangle(&mesh_data[.Trunk], bottom_left, top_right, top_left)
    }

    // Koruna jsou tři kužely nad sebou.
    Crown_Sides :: 8
    for cone in ([?]struct {
            radius, bottom, top: f32,
        }{{1, 0.7, 2.1}, {0.8, 1.4, 2.7}, {0.55, 2.1, 3.3}}) {
        for side in 0 ..< Crown_Sides {
            left := ring_point(side, Crown_Sides, cone.radius, cone.bottom)
            right := ring_point(side + 1, Crown_Sides, cone.radius, cone.bottom)
            append_flat_triangle(&mesh_data[.Crown], left, right, {0, cone.top, 0})
            append_flat_triangle(&mesh_data[.Crown], right, left, {0, cone.bottom, 0})
        }
    }

    // Kámen je hrubá koule s pokřiveným povrchem, zčásti pod zemí.
    sphere := common.make_sphere(10)
    for &vertex in sphere.verts {
        p := vertex.pos
        vertex.pos *= 1 + 0.25 * math.sin(7 * p.x + 2) * math.cos(6 * p.z) + 0.15 * math.sin(9 * p.y + 5 * p.x)
        vertex.pos.y = 0.7 * vertex.pos.y + 0.12
    }
    for i := 0; i < len(sphere.indices); i += 3 {
        append_flat_triangle(
            &mesh_data[.Rock],
            sphere.verts[sphere.indices[i]].pos,
            sphere.verts[sphere.indices[i + 1]].pos,
            sphere.verts[sphere.indices[i + 2]].pos,
        )
    }
    delete(sphere.verts)
    delete(sphere.indices)

    // Trs trávy má několik stébel. Normály míří nahoru, takže je tráva osvětlená stejně jako zem pod ní.
    Blade_Count :: 6
    for blade in 0 ..< Blade_Count {
        root := ring_point(blade, Blade_Count, 0.02 + 0.03 * f32(blade % 3), 0)
        angle := f32(blade) * 2.4
        side := 0.013 * [3]f32{math.cos(angle), 0, -math.sin(angle)}
        lean := 0.09 * [3]f32{math.sin(angle), 0, math.cos(angle)}
        height := 0.24 + 0.05 * f32(blade % 4)

        mesh := &mesh_data[.Grass]
        base := u32(len(mesh.verts))
        middle := root + 0.35 * lean + {0, 0.55 * height, 0}
        tip := root + lean + {0, height, 0}
        up := [3]f32{0, 1, 0}
        append(&mesh.verts, common.Vertex{root - side, up, {0, 1}}, common.Vertex{root + side, up, {0, 1}})
        append(&mesh.verts, common.Vertex{middle + 0.8 * side, up, {0, 0.45}})
        append(&mesh.verts, common.Vertex{middle - 0.8 * side, up, {0, 0.45}}, common.Vertex{tip, up, {0, 0}})
        append(&mesh.indices, base, base + 1, base + 2, base, base + 2, base + 3, base + 3, base + 2, base + 4)
    }

    // 3. Instance. Generátor má pevný počátek, aby louka vypadala při každém spuštění stejně.
    rand.reset(9)
    instance_data := make([dynamic]Instance)
    groups: [Instance_Group]Range
    for &group, id in groups {
        group.first = len(instance_data)
        switch id {
        case .Ground:
            append(&instance_data, Instance{scale = 1, tint = 1})
        case .Trees:
            for len(instance_data) - group.first < Tree_Count {
                x := rand.float32_range(-Meadow_Half_Size, Meadow_Half_Size)
                z := rand.float32_range(-Meadow_Half_Size, Meadow_Half_Size)
                // Před kamerou necháme mýtinu.
                has_space := linalg.length([2]f32{x, z - 10}) > 8
                for tree in instance_data[group.first:] {
                    has_space &&= linalg.length(tree.pos.xz - {x, z}) > Tree_Spacing
                }
                if has_space {
                    append(
                        &instance_data,
                        Instance {
                            pos = {x, 0, z},
                            yaw = rand.float32_range(0, math.TAU),
                            scale = rand.float32_range(0.8, 1.7),
                            tint = rand.float32_range(0.7, 1.3),
                        },
                    )
                }
            }
        case .Rocks, .Grass:
            is_rock := id == .Rocks
            for _ in 0 ..< (is_rock ? Rock_Count : Max_Grass_Count) {
                x := rand.float32_range(-Meadow_Half_Size, Meadow_Half_Size)
                z := rand.float32_range(-Meadow_Half_Size, Meadow_Half_Size)
                append(
                    &instance_data,
                    Instance {
                        pos = {x, 0, z},
                        yaw = rand.float32_range(0, math.TAU),
                        scale = is_rock ? rand.float32_range(0.2, 0.8) : rand.float32_range(0.7, 1.4),
                        tint = rand.float32_range(0.7, 1.3),
                    },
                )
            }
        }
        group.count = len(instance_data) - group.first
    }

    // 4. Nahrání na GPU. Indexy všech sítí jsou v jednom poli, aby je mohl použít jediný příkaz.
    index_ranges: [Mesh_Id]Range
    index_total := 0
    for data, id in mesh_data {
        index_ranges[id] = {index_total, len(data.indices)}
        index_total += len(data.indices)
    }

    staging := gpu.arena_create(4 * 1024 * 1024)
    upload_cmd_buf := gpu.commands_begin(.Main)

    verts: [Mesh_Id]gpu.slice_t(common.Vertex)
    indices := gpu.mem_alloc(u32, index_total, .GPU)
    defer gpu.mem_free(indices)
    indices_staging := gpu.arena_alloc(&staging, u32, index_total)
    for data, id in mesh_data {
        copy(indices_staging.cpu[index_ranges[id].first:], data.indices[:])

        verts[id] = gpu.mem_alloc(common.Vertex, len(data.verts), .GPU)
        verts_staging := gpu.arena_alloc(&staging, common.Vertex, len(data.verts))
        copy(verts_staging.cpu, data.verts[:])
        gpu.cmd_mem_copy(upload_cmd_buf, verts[id], verts_staging)

        delete(data.verts)
        delete(data.indices)
    }
    defer for mesh_verts in verts {
        gpu.mem_free(mesh_verts)
    }
    gpu.cmd_mem_copy(upload_cmd_buf, indices, indices_staging)

    instances := gpu.mem_alloc(Instance, len(instance_data), .GPU)
    defer gpu.mem_free(instances)
    instances_staging := gpu.arena_alloc(&staging, Instance, len(instance_data))
    copy(instances_staging.cpu, instance_data[:])
    gpu.cmd_mem_copy(upload_cmd_buf, instances, instances_staging)
    delete(instance_data)

    gpu.cmd_barrier(upload_cmd_buf, .Transfer, .All)
    upload_sem := gpu.semaphore_create(0)
    defer gpu.semaphore_destroy(upload_sem)
    gpu.cmd_add_signal_semaphore(upload_cmd_buf, upload_sem, 1)
    gpu.queue_submit(.Main, {upload_cmd_buf})
    gpu.semaphore_wait(upload_sem, 1)
    gpu.arena_destroy(&staging)

    // Hloubkový buffer vytvoříme až ve smyčce podle rozměrů obrázku swapchainu.
    depth_texture: gpu.Texture
    defer if depth_texture != {} {
        gpu.texture_free_and_destroy(depth_texture)
    }

    frame_arenas: [Frames_In_Flight]gpu.Arena
    for &arena in frame_arenas {
        arena = gpu.arena_create(1024 * 1024)
    }
    defer for &arena in frame_arenas {
        gpu.arena_destroy(&arena)
    }

    // Kreslení schválně nejsou v aréně. Horní mez jejich počtu určí no_gfx podle toho, kolik se jich vejde do konce
    // alokace, a některé ovladače procházejí všechna. Alokace proto musí být jen tak velká, jak je potřeba.
    frame_draws: [Frames_In_Flight]gpu.slice_t(Draw)
    for &draws in frame_draws {
        draws = gpu.mem_alloc(Draw, len(Mesh_Id))
    }
    defer for draws in frame_draws {
        gpu.mem_free(draws)
    }

    frame_sem := gpu.semaphore_create(0)
    defer gpu.semaphore_destroy(frame_sem)

    camera := common.Camera {
        pos = {0, 1.7, 17},
        pitch = -0.1,
    }

    swapchain_size: [2]i32
    mode := Mode.Instanced
    grass_level := 2
    paused := false
    anim_time: f32
    last_ticks := sdl.GetTicksNS()
    next_frame := u64(1)

    // Měření od posledního přepsání titulku.
    title_ticks := last_ticks
    title_frames := 0
    title_record_ns := u64(0)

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
                    mode = .Instanced
                case sdl.K_2:
                    mode = .Indirect
                case sdl.K_3:
                    mode = .One_By_One
                case sdl.K_G:
                    if !event.key.repeat {
                        grass_level = (grass_level + 1) % len(Grass_Counts)
                    }
                case sdl.K_SPACE:
                    if !event.key.repeat {
                        paused = !paused
                    }
                }
            }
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
        draws := frame_draws[next_frame % Frames_In_Flight]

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

        // Odtud měříme práci CPU. Čekání na GPU a na obrázek swapchainu už proběhlo.
        record_start := sdl.GetTicksNS()

        aspect := f32(swapchain_image.dimensions.x) / f32(swapchain_image.dimensions.y)
        frame_data := gpu.arena_alloc(frame_arena, Frame_Data)
        frame_data.cpu^ = {
            world_to_clip = common.perspective(Fov_Y, aspect, Near) * common.camera_view(camera),
            to_sun = linalg.normalize([3]f32{-0.6, 0.6, 0.45}),
            sun_color = {1.1, 0.98, 0.8},
            ambient = {0.2, 0.26, 0.36},
            time = anim_time,
        }

        // 6. Pro každou síť jedno kreslení. Tuto část mají všechny režimy společnou.
        Mesh_Look :: struct {
            group: Instance_Group,
            color: [3]f32,
            sway: f32,
        }
        looks := [Mesh_Id]Mesh_Look {
            .Ground = {.Ground, {0.055, 0.1, 0.02}, 0},
            .Trunk = {.Trees, {0.16, 0.09, 0.05}, 0.006},
            .Crown = {.Trees, {0.04, 0.17, 0.07}, 0.006},
            .Rock = {.Rocks, {0.3, 0.29, 0.27}, 0},
            .Grass = {.Grass, {0.17, 0.33, 0.05}, 0.6},
        }
        // Skládáme je v běžné paměti a pak zkopírujeme. Číst z paměti sdílené s GPU může být pro CPU velmi pomalé.
        draw_data: [Mesh_Id]Draw
        for look, id in looks {
            group := groups[look.group]
            instance_count := id == .Grass ? Grass_Counts[grass_level] : group.count
            draw_data[id] = {
                command = {
                    index_count = u32(index_ranges[id].count),
                    instance_count = u32(instance_count),
                    first_index = u32(index_ranges[id].first),
                },
                sway = look.sway,
                frame = frame_data.gpu.ptr,
                verts = verts[id].gpu.ptr,
                instances = gpu.subslice(instances, group.first).gpu.ptr,
                color = look.color,
            }
        }
        copy(draws.cpu, slice.enumerated_array(&draw_data))

        cmd_buf := gpu.commands_begin(.Main)
        gpu.cmd_barrier(cmd_buf, .All, .All, {.Depth_Stencil})
        gpu.cmd_begin_render_pass(
            cmd_buf,
            {
                color_attachments = {{texture = swapchain_image, clear_color = {0.35, 0.55, 0.8, 1}}},
                depth_attachment = gpu.Render_Attachment{texture = depth_texture, store_op = .Dont_Care},
            },
        )
        gpu.cmd_set_shaders(cmd_buf, vert_shader, frag_shader)
        gpu.cmd_set_depth_state(cmd_buf, {mode = {.Read, .Write}, compare = .Greater})
        // Stéblo trávy je plochý list, který musí být vidět z obou stran.
        gpu.cmd_set_raster_state(cmd_buf, {cull_mode = .None})

        // 7. Tři způsoby, jak totéž nakreslit.
        command_count := 0
        switch mode {
        case .Instanced:
            for draw, id in draw_data {
                gpu.cmd_draw_indexed(
                    cmd_buf,
                    gpu.subslice(draws, int(id)),
                    frame_data,
                    gpu.subslice(indices, draw.first_index, draw.first_index + draw.index_count),
                    draw.instance_count,
                )
                command_count += 1
            }

        case .Indirect:
            if multi_draw_supported {
                draw_count := gpu.arena_alloc(frame_arena, u32)
                draw_count.cpu^ = len(Mesh_Id)
                gpu.cmd_draw_indexed_indirect_multi(cmd_buf, draws, frame_data, indices, draws, draw_count)
                command_count = 1
            } else {
                for i in 0 ..< len(Mesh_Id) {
                    draw := gpu.slice_to_ptr(gpu.subslice(draws, i))
                    gpu.cmd_draw_indexed_indirect(cmd_buf, draw, frame_data, indices, draw)
                    command_count += 1
                }
            }

        case .One_By_One:
            for draw in draw_data {
                mesh_indices := gpu.subslice(indices, draw.first_index, draw.first_index + draw.index_count)
                for i in 0 ..< int(draw.instance_count) {
                    object := gpu.arena_alloc(frame_arena, Draw)
                    object.cpu^ = draw
                    object.cpu.instances = rawptr(uintptr(draw.instances) + uintptr(i * size_of(Instance)))
                    gpu.cmd_draw_indexed(cmd_buf, object, frame_data, mesh_indices)
                    command_count += 1
                }
            }
        }

        gpu.cmd_end_render_pass(cmd_buf)
        gpu.cmd_add_signal_semaphore(cmd_buf, frame_sem, next_frame)
        gpu.queue_submit(.Main, {cmd_buf})
        title_record_ns += sdl.GetTicksNS() - record_start

        gpu.swapchain_present(.Main, frame_sem, next_frame)
        next_frame += 1

        // 8. Naměřené hodnoty do titulku.
        title_frames += 1
        title_time := f64(sdl.GetTicksNS() - title_ticks) / 1e9
        if title_time >= Title_Interval {
            title := fmt.ctprintf(
                "Many Objects - %v: %v, %v grass, draw commands: %v, CPU %.3f ms, %.0f FPS (1-3, G)",
                int(mode) + 1,
                Mode_Names[mode],
                Grass_Counts[grass_level],
                command_count,
                f64(title_record_ns) / 1e6 / f64(title_frames),
                f64(title_frames) / title_time,
            )
            sdl.SetWindowTitle(window, title)
            title_ticks = sdl.GetTicksNS()
            title_frames = 0
            title_record_ns = 0
        }
    }

    gpu.wait_idle()
}

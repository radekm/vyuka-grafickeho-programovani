// Program ke kapitole 15: velká louka, na které GPU samo vybírá, co se nakreslí. Kamera se ovládá stejně jako
// v kapitole 9. Klávesy 1 až 3 přepínají výběr: 1 vynechá instance mimo záběr a vzdálené kreslí jednodušší sítí, 2 jen
// vynechá instance mimo záběr, 3 kreslí všechno. Klávesa C zmrazí výběr, takže se dá prohlédnout zvenku. Klávesa L
// obarví úrovně detailu. Klávesa G mění množství trávy. Mezerník pozastaví vítr. Escape uvolní myš, a když je myš
// volná, program ukončí.
package main

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:math/rand"

import sdl "vendor:sdl3"

import "../../common"
import "../../third_party/no_gfx/gpu"

Frames_In_Flight :: 2

Fov_Y :: 60.0 * math.RAD_PER_DEG
Near :: 0.1

// Louka je čtverec se stranou dvakrát delší.
Meadow_Half_Size :: 100.0
Tree_Count :: 1_500
Rock_Count :: 3_000
// Nejmenší vzdálenost dvou stromů.
Tree_Spacing :: 2.2
Max_Tree_Scale :: 1.7
Max_Rock_Scale :: 0.8
Max_Grass_Scale :: 1.4

Grass_Counts := [?]int{64_000, 256_000, 1_000_000}
Max_Grass_Count :: 1_000_000

// Největší hodnota, kterou může mít proměnná `wind` ve vertex shaderu.
Max_Wind :: 1.9

// Kolik úrovní detailu má každá síť. Shader s tímto počtem počítá napevno.
Lod_Count :: 3
// Kolik instancí zpracuje jedno vlákno compute shaderu.
Chunk_Size :: 512
// Počet vláken ve skupině.
Group_Size :: 64

// Jak často se přepisuje titulek okna.
Title_Interval :: 0.5

Mode :: enum {
    Culling_And_Lod,
    Culling,
    Everything,
}

Mode_Names := [Mode]string {
    .Culling_And_Lod = "Culling and LOD",
    .Culling = "Culling",
    .Everything = "Everything",
}

// Následující struktury musí odpovídat stejnojmenným strukturám v shaders/scene.nosl, kde jsou i popsané.
Frame_Data :: struct {
    world_to_clip: matrix[4, 4]f32,
    to_sun: [3]f32,
    sun_color: [3]f32,
    ambient: [3]f32,
    time: f32,
    show_lods: b32,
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
    visible: rawptr,
    color: [3]f32,
    group_index: u32,
    lod: u32,
}

// V poli se musí shodovat i velikost prvku.
#assert(size_of(Instance) == 24)
#assert(size_of(Draw) == 80)

Cull_View :: struct {
    planes: rawptr,
    camera_pos: [3]f32,
    cull_frustum: b32,
    select_lod: b32,
}

Cull_Group :: struct {
    view: rawptr,
    instances: rawptr,
    chunks: rawptr,
    visible: rawptr,
    draws: rawptr,
    instance_count: u32,
    chunk_size: u32,
    chunk_count: u32,
    list_capacity: u32,
    draw_count: u32,
    group_index: u32,
    center_height: f32,
    radius: f32,
    margin: f32,
    lod_distances: rawptr,
}

Mesh_Id :: enum {
    Ground,
    Trunk,
    Crown,
    Rock,
    Grass,
}

// Zem má jen nejpodrobnější úroveň, ostatní sítě mají všechny.
Draw_Count :: 1 + (len(Mesh_Id) - 1) * Lod_Count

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

    window := sdl.CreateWindow("GPU-Driven Rendering", 1100, 600, {.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY})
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
    count_shader := gpu.shader_create_compute(#load("shaders/scene.count_visible.spv", []u32), Group_Size)
    defer gpu.shader_destroy(count_shader)
    sum_shader := gpu.shader_create_compute(#load("shaders/scene.sum_chunks.spv", []u32), 1)
    defer gpu.shader_destroy(sum_shader)
    write_shader := gpu.shader_create_compute(#load("shaders/scene.write_visible.spv", []u32), Group_Size)
    defer gpu.shader_destroy(write_shader)

    // 2. Sítě v paměti CPU, stejné jako v kapitole 9, jen každá ve třech úrovních detailu. Úroveň 0 je nejpodrobnější.
    mesh_data: [Mesh_Id][Lod_Count]common.Mesh_Data
    mesh_data[.Ground][0] = common.make_floor(Meadow_Half_Size)
    for &vertex in mesh_data[.Ground][0].verts {
        vertex.uv = 0
    }

    Lod_Detail :: struct {
        trunk_sides, crown_sides, rock_segments, blade_count: int,
        blade_half_width: f32,
    }
    lod_details := [Lod_Count]Lod_Detail{{10, 16, 20, 6, 0.013}, {6, 8, 10, 4, 0.022}, {3, 5, 6, 2, 0.045}}
    for detail, lod in lod_details {
        for side in 0 ..< detail.trunk_sides {
            bottom_left := ring_point(side, detail.trunk_sides, 0.14, 0)
            bottom_right := ring_point(side + 1, detail.trunk_sides, 0.14, 0)
            top_left := ring_point(side, detail.trunk_sides, 0.09, 1)
            top_right := ring_point(side + 1, detail.trunk_sides, 0.09, 1)
            append_flat_triangle(&mesh_data[.Trunk][lod], bottom_left, bottom_right, top_right)
            append_flat_triangle(&mesh_data[.Trunk][lod], bottom_left, top_right, top_left)
        }

        // Koruna jsou tři kužely nad sebou.
        for cone in ([?]struct {
                radius, bottom, top: f32,
            }{{1, 0.7, 2.1}, {0.8, 1.4, 2.7}, {0.55, 2.1, 3.3}}) {
            for side in 0 ..< detail.crown_sides {
                left := ring_point(side, detail.crown_sides, cone.radius, cone.bottom)
                right := ring_point(side + 1, detail.crown_sides, cone.radius, cone.bottom)
                append_flat_triangle(&mesh_data[.Crown][lod], left, right, {0, cone.top, 0})
                append_flat_triangle(&mesh_data[.Crown][lod], right, left, {0, cone.bottom, 0})
            }
        }

        // Kámen je koule s pokřiveným povrchem, zčásti pod zemí.
        sphere := common.make_sphere(detail.rock_segments)
        for &vertex in sphere.verts {
            p := vertex.pos
            vertex.pos *= 1 + 0.25 * math.sin(7 * p.x + 2) * math.cos(6 * p.z) + 0.15 * math.sin(9 * p.y + 5 * p.x)
            vertex.pos.y = 0.7 * vertex.pos.y + 0.12
        }
        for i := 0; i < len(sphere.indices); i += 3 {
            append_flat_triangle(
                &mesh_data[.Rock][lod],
                sphere.verts[sphere.indices[i]].pos,
                sphere.verts[sphere.indices[i + 1]].pos,
                sphere.verts[sphere.indices[i + 2]].pos,
            )
        }
        delete(sphere.verts)
        delete(sphere.indices)

        // Vzdálenější trsy mají méně stébel, ale širších, aby louka neprořídla. Mimo úroveň 0 je stéblo jediný
        // trojúhelník.
        for blade in 0 ..< detail.blade_count {
            root := ring_point(blade, detail.blade_count, 0.02 + 0.03 * f32(blade % 3), 0)
            angle := f32(blade) * 2.4
            side := detail.blade_half_width * [3]f32{math.cos(angle), 0, -math.sin(angle)}
            lean := 0.09 * [3]f32{math.sin(angle), 0, math.cos(angle)}
            height := 0.24 + 0.05 * f32(blade % 4)

            mesh := &mesh_data[.Grass][lod]
            base := u32(len(mesh.verts))
            tip := root + lean + {0, height, 0}
            up := [3]f32{0, 1, 0}
            append(&mesh.verts, common.Vertex{root - side, up, {0, 1}}, common.Vertex{root + side, up, {0, 1}})
            append(&mesh.verts, common.Vertex{tip, up, {0, 0}})
            if lod == 0 {
                middle := root + 0.35 * lean + {0, 0.55 * height, 0}
                append(&mesh.verts, common.Vertex{middle + 0.8 * side, up, {0, 0.45}})
                append(&mesh.verts, common.Vertex{middle - 0.8 * side, up, {0, 0.45}})
                append(&mesh.indices, base, base + 1, base + 3, base, base + 3, base + 4, base + 4, base + 3, base + 2)
            } else {
                append(&mesh.indices, base, base + 1, base + 2)
            }
        }
    }

    // 3. Vzhled sítí a pravidla výběru pro skupiny instancí.
    Mesh_Look :: struct {
        group: Instance_Group,
        color: [3]f32,
        sway: f32,
    }
    looks := [Mesh_Id]Mesh_Look {
        .Ground = {.Ground, {0.07, 0.135, 0.022}, 0},
        .Trunk = {.Trees, {0.16, 0.09, 0.05}, 0.006},
        .Crown = {.Trees, {0.04, 0.17, 0.07}, 0.006},
        .Rock = {.Rocks, {0.3, 0.29, 0.27}, 0},
        .Grass = {.Grass, {0.17, 0.33, 0.05}, 0.6},
    }

    Group_Rules :: struct {
        max_scale: f32,
        lod_distances: [Lod_Count]f32,
        // Koule, do které se vejde každá síť skupiny.
        center_height: f32,
        radius: f32,
        margin: f32,
    }
    rules := [Instance_Group]Group_Rules {
        .Ground = {max_scale = 1, lod_distances = math.F32_MAX},
        .Trees = {max_scale = Max_Tree_Scale, lod_distances = {15, 40, math.F32_MAX}},
        .Rocks = {max_scale = Max_Rock_Scale, lod_distances = {15, 40, math.F32_MAX}},
        .Grass = {max_scale = Max_Grass_Scale, lod_distances = {12, 30, 80}},
    }
    for &rule, group in rules {
        top, bottom: f32
        for lods, id in mesh_data {
            if looks[id].group == group {
                for data in lods {
                    for vertex in data.verts {
                        top = max(top, vertex.pos.y)
                        bottom = min(bottom, vertex.pos.y)
                    }
                }
            }
        }
        rule.center_height = (top + bottom) / 2
        for lods, id in mesh_data {
            if looks[id].group == group {
                for data in lods {
                    for vertex in data.verts {
                        rule.radius = max(rule.radius, linalg.length(vertex.pos - {0, rule.center_height, 0}))
                    }
                }
                highest := top * rule.max_scale
                rule.margin = max(rule.margin, looks[id].sway * highest * highest * Max_Wind)
            }
        }
    }

    // 4. Instance. Generátor má pevný počátek, aby louka vypadala při každém spuštění stejně.
    rand.reset(15)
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
                has_space := linalg.length([2]f32{x, z - 40}) > 9
                for tree in instance_data[group.first:] {
                    has_space &&= linalg.length(tree.pos.xz - {x, z}) > Tree_Spacing
                }
                if has_space {
                    append(
                        &instance_data,
                        Instance {
                            pos = {x, 0, z},
                            yaw = rand.float32_range(0, math.TAU),
                            scale = rand.float32_range(0.8, Max_Tree_Scale),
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
                        scale = is_rock ? rand.float32_range(0.2, Max_Rock_Scale) :
                            rand.float32_range(0.7, Max_Grass_Scale),
                        tint = rand.float32_range(0.7, 1.3),
                    },
                )
            }
        }
        group.count = len(instance_data) - group.first
    }

    // 5. Nahrání na GPU. Indexy všech sítí jsou v jednom poli, aby je mohl použít jediný příkaz.
    index_ranges: [Mesh_Id][Lod_Count]Range
    index_total := 0
    for lods, id in mesh_data {
        for data, lod in lods {
            index_ranges[id][lod] = {index_total, len(data.indices)}
            index_total += len(data.indices)
        }
    }

    staging := gpu.arena_create(32 * 1024 * 1024)
    upload_cmd_buf := gpu.commands_begin(.Main)

    verts: [Mesh_Id][Lod_Count]gpu.slice_t(common.Vertex)
    indices := gpu.mem_alloc(u32, index_total, .GPU)
    defer gpu.mem_free(indices)
    indices_staging := gpu.arena_alloc(&staging, u32, index_total)
    for lods, id in mesh_data {
        for data, lod in lods {
            if len(data.verts) == 0 {
                continue
            }
            copy(indices_staging.cpu[index_ranges[id][lod].first:], data.indices[:])

            verts[id][lod] = gpu.mem_alloc(common.Vertex, len(data.verts), .GPU)
            verts_staging := gpu.arena_alloc(&staging, common.Vertex, len(data.verts))
            copy(verts_staging.cpu, data.verts[:])
            gpu.cmd_mem_copy(upload_cmd_buf, verts[id][lod], verts_staging)

            delete(data.verts)
            delete(data.indices)
        }
    }
    defer for lods in verts {
        for lod_verts in lods {
            if lod_verts.gpu != {} {
                gpu.mem_free(lod_verts)
            }
        }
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

    // 6. Výsledky výběru. Zapisuje i čte je jen GPU, a tak stačí jedna sada pro všechny snímky v letu.
    chunks: [Instance_Group]gpu.slice_t(u32)
    visible: [Instance_Group]gpu.slice_t(u32)
    for group, id in groups {
        chunks[id] = gpu.mem_alloc(u32, Lod_Count * ((group.count + Chunk_Size - 1) / Chunk_Size), .GPU)
        visible[id] = gpu.mem_alloc(u32, Lod_Count * group.count, .GPU)
    }
    defer for id in Instance_Group {
        gpu.mem_free(chunks[id])
        gpu.mem_free(visible[id])
    }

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

    // Kreslení nejsou v aréně, protože jejich alokace musí být jen tak velká, jak je potřeba (kapitola 9). GPU do nich
    // doplní počty instancí a hotové je zkopíruje do paměti `.Readback`, aby se CPU dozvědělo, co se nakreslilo.
    frame_draws: [Frames_In_Flight]gpu.slice_t(Draw)
    frame_results: [Frames_In_Flight]gpu.slice_t(Draw)
    for i in 0 ..< Frames_In_Flight {
        frame_draws[i] = gpu.mem_alloc(Draw, Draw_Count)
        frame_results[i] = gpu.mem_alloc(Draw, Draw_Count, .Readback)
    }
    defer for i in 0 ..< Frames_In_Flight {
        gpu.mem_free(frame_draws[i])
        gpu.mem_free(frame_results[i])
    }

    frame_sem := gpu.semaphore_create(0)
    defer gpu.semaphore_destroy(frame_sem)

    camera := common.Camera {
        pos = {0, 2.2, 46},
        pitch = -0.08,
    }

    swapchain_size: [2]i32
    mode := Mode.Culling_And_Lod
    grass_level := 1
    show_lods := false
    paused := false
    anim_time: f32
    last_ticks := sdl.GetTicksNS()
    next_frame := u64(1)

    // Pohled, podle kterého se vybírá. Obvykle je stejný jako pohled kamery, klávesa C ho zmrazí.
    cull_frozen := false
    cull_world_to_clip: matrix[4, 4]f32
    cull_camera_pos: [3]f32

    // Hodnoty do titulku.
    title_ticks := last_ticks
    title_frames := 0
    title_record_ns := u64(0)
    drawn_triangles := 0

    // 7. Smyčka snímků.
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
                    mode = .Culling_And_Lod
                case sdl.K_2:
                    mode = .Culling
                case sdl.K_3:
                    mode = .Everything
                case sdl.K_C:
                    if !event.key.repeat {
                        cull_frozen = !cull_frozen
                    }
                case sdl.K_L:
                    if !event.key.repeat {
                        show_lods = !show_lods
                    }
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
        results := frame_results[next_frame % Frames_In_Flight]
        // GPU už dokončilo snímek, který tuto paměť použil naposledy, a tak jsou v ní jeho výsledky.
        if next_frame > Frames_In_Flight {
            drawn_triangles = 0
            for draw in results.cpu {
                drawn_triangles += int(draw.index_count / 3) * int(draw.instance_count)
            }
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
        world_to_clip := common.perspective(Fov_Y, aspect, Near) * common.camera_view(camera)
        frame_data := gpu.arena_alloc(frame_arena, Frame_Data)
        frame_data.cpu^ = {
            world_to_clip = world_to_clip,
            to_sun = linalg.normalize([3]f32{-0.6, 0.6, 0.45}),
            sun_color = {1.1, 0.98, 0.8},
            ambient = {0.2, 0.26, 0.36},
            time = anim_time,
            show_lods = b32(show_lods),
        }

        // 8. Roviny záběru. Bod je v záběru, když pro jeho souřadnice v clip space platí -w <= x <= w, -w <= y <= w
        // a z <= w. Každá nerovnost je po dosazení řádků matice jedna rovina.
        if !cull_frozen {
            cull_world_to_clip = world_to_clip
            cull_camera_pos = camera.pos
        }
        rows := linalg.transpose(cull_world_to_clip)
        planes := gpu.arena_alloc(frame_arena, [4]f32, 5)
        for plane, i in ([5][4]f32 {
                rows[3] + rows[0],
                rows[3] - rows[0],
                rows[3] + rows[1],
                rows[3] - rows[1],
                rows[3] - rows[2],
            }) {
            planes.cpu[i] = plane / linalg.length(plane.xyz)
        }
        cull_view := gpu.arena_alloc(frame_arena, Cull_View)
        cull_view.cpu^ = {
            planes = planes.gpu.ptr,
            camera_pos = cull_camera_pos,
            cull_frustum = mode != .Everything,
            select_lod = mode == .Culling_And_Lod,
        }

        // 9. Kreslení bez počtu instancí, ten doplní GPU.
        draw_data := make([dynamic]Draw, 0, Draw_Count, context.temp_allocator)
        for look, id in looks {
            group := groups[look.group]
            for lod in 0 ..< Lod_Count {
                if index_ranges[id][lod].count == 0 {
                    continue
                }
                append(
                    &draw_data,
                    Draw {
                        command = {
                            index_count = u32(index_ranges[id][lod].count),
                            first_index = u32(index_ranges[id][lod].first),
                        },
                        sway = look.sway,
                        frame = frame_data.gpu.ptr,
                        verts = verts[id][lod].gpu.ptr,
                        instances = gpu.subslice(instances, group.first).gpu.ptr,
                        visible = gpu.subslice(visible[look.group], lod * group.count).gpu.ptr,
                        color = look.color,
                        group_index = u32(look.group),
                        lod = u32(lod),
                    },
                )
            }
        }
        copy(draws.cpu, draw_data[:])

        // 10. Výběr na GPU. Skupiny jsou na sobě nezávislé, bariéra stačí mezi průchody.
        cull_groups: [Instance_Group]gpu.ptr_t(Cull_Group)
        chunk_counts: [Instance_Group]u32
        for group, id in groups {
            instance_count := id == .Grass ? Grass_Counts[grass_level] : group.count
            chunk_counts[id] = u32((instance_count + Chunk_Size - 1) / Chunk_Size)
            lod_distances := gpu.arena_alloc(frame_arena, f32, Lod_Count)
            copy(lod_distances.cpu, rules[id].lod_distances[:])

            cull_groups[id] = gpu.arena_alloc(frame_arena, Cull_Group)
            cull_groups[id].cpu^ = {
                view = cull_view.gpu.ptr,
                instances = gpu.subslice(instances, group.first).gpu.ptr,
                chunks = chunks[id].gpu.ptr,
                visible = visible[id].gpu.ptr,
                draws = draws.gpu.ptr,
                instance_count = u32(instance_count),
                chunk_size = Chunk_Size,
                chunk_count = chunk_counts[id],
                list_capacity = u32(group.count),
                draw_count = Draw_Count,
                group_index = u32(id),
                center_height = rules[id].center_height,
                radius = rules[id].radius,
                margin = rules[id].margin,
                lod_distances = lod_distances.gpu.ptr,
            }
        }

        cmd_buf := gpu.commands_begin(.Main)
        // Předchozí snímek může ještě číst seznamy, které teď přepíšeme.
        gpu.cmd_barrier(cmd_buf, .All, .Compute)

        gpu.cmd_set_compute_shader(cmd_buf, count_shader)
        for group, id in cull_groups {
            gpu.cmd_dispatch(cmd_buf, group, (chunk_counts[id] + Group_Size - 1) / Group_Size)
        }
        gpu.cmd_barrier(cmd_buf, .Compute, .Compute)

        gpu.cmd_set_compute_shader(cmd_buf, sum_shader)
        for group in cull_groups {
            gpu.cmd_dispatch(cmd_buf, group, 1)
        }
        gpu.cmd_barrier(cmd_buf, .Compute, .Compute)

        gpu.cmd_set_compute_shader(cmd_buf, write_shader)
        for group, id in cull_groups {
            gpu.cmd_dispatch(cmd_buf, group, (chunk_counts[id] + Group_Size - 1) / Group_Size)
        }

        // Počty instancí čte hardware, seznamy vertex shader a celé pole kreslení kopie pro CPU.
        gpu.cmd_barrier(cmd_buf, .Compute, .All, {.Draw_Arguments})
        gpu.cmd_barrier(cmd_buf, .Compute, .Vertex_Shader)
        gpu.cmd_barrier(cmd_buf, .Compute, .Transfer)
        gpu.cmd_mem_copy(cmd_buf, results, draws)

        // 11. Kreslení. CPU neví, kolik čeho se nakreslí.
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

        if multi_draw_supported {
            draw_count := gpu.arena_alloc(frame_arena, u32)
            draw_count.cpu^ = Draw_Count
            gpu.cmd_draw_indexed_indirect_multi(cmd_buf, draws, frame_data, indices, draws, draw_count)
        } else {
            for i in 0 ..< Draw_Count {
                draw := gpu.slice_to_ptr(gpu.subslice(draws, i))
                gpu.cmd_draw_indexed_indirect(cmd_buf, draw, frame_data, indices, draw)
            }
        }

        gpu.cmd_end_render_pass(cmd_buf)
        gpu.cmd_add_signal_semaphore(cmd_buf, frame_sem, next_frame)
        gpu.queue_submit(.Main, {cmd_buf})
        title_record_ns += sdl.GetTicksNS() - record_start

        gpu.swapchain_present(.Main, frame_sem, next_frame)
        next_frame += 1

        // 12. Naměřené hodnoty do titulku.
        title_frames += 1
        title_time := f64(sdl.GetTicksNS() - title_ticks) / 1e9
        if title_time >= Title_Interval {
            all_triangles := 0
            for look, id in looks {
                instance_count := id == .Grass ? Grass_Counts[grass_level] : groups[look.group].count
                all_triangles += index_ranges[id][0].count / 3 * instance_count
            }
            title := fmt.ctprintf(
                "GPU-Driven Rendering - %v: %v%v, %v grass, %.2f of %.2f M triangles, CPU %.3f ms, %.0f FPS (1-3, C, L, G)",
                int(mode) + 1,
                Mode_Names[mode],
                cull_frozen ? " (frozen)" : "",
                Grass_Counts[grass_level],
                f64(drawn_triangles) / 1e6,
                f64(all_triangles) / 1e6,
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

// Program ke kapitole 17: místnost s jednou lampou, jejíž obraz spočítá path tracer v compute shaderu. Každý snímek
// přidá do každého pixelu jeden náhodný vzorek a průměr se postupně čistí, dokud se kamera nepohne. Kamera se ovládá
// stejně jako v předchozích kapitolách. Klávesy 1 až 3 přepínají režim, J a K mění nejvyšší počet odrazů a H
// zapíná hardwarový raytracing, pokud ho GPU umí. Escape uvolní myš, a když je myš volná, program ukončí.
package main

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"

import sdl "vendor:sdl3"

import "../../common"
import "../../third_party/no_gfx/gpu"

Frames_In_Flight :: 2

Fov_Y :: 50.0 * math.RAD_PER_DEG

// Na tolik míst v zásobníku má místo shader v shaders/software.nosl.
Max_Bvh_Depth :: 32
// Na tolik stejných dílků se rozdělí uzel BVH, když se hledá nejlepší místo řezu.
Bin_Count :: 16

// Musí se shodovat s velikostí skupiny, kterou dostane `shader_create_compute`.
Group_Size :: 8
Bounce_Limit :: 16
// Po tolika vzorcích se výpočet zastaví, dokud se něco nezmění. Obraz už by se zlepšoval jen nepatrně.
Max_Samples :: 8192

Title_Interval :: 0.5

// Hodnoty používá i shader.
Mode :: enum u32 {
    // Stínový paprsek k lampě po každém odrazu.
    Path_Tracing,
    // Cesta musí na lampu narazit náhodou.
    No_Shadow_Rays,
    // Kolik uzlů BVH navštíví paprsek z kamery.
    Bvh_Cost,
}

Mode_Names := [Mode]string {
    .Path_Tracing = "Path Tracing",
    .No_Shadow_Rays = "No Shadow Rays",
    .Bvh_Cost = "BVH Cost",
}

Texture_Id :: enum u32 {
    Floor,
    Crate,
    Teapot,
    White,
}

Sampler_Id :: enum u32 {
    Repeat,
}

Bvh_Id :: enum u32 {
    Scene,
}

// Následující struktury musí odpovídat stejnojmenným strukturám v shaders/path_tracer.nosl, kde jsou i popsané.
Material :: struct {
    color: [3]f32,
    roughness: f32,
    emission: [3]f32,
    metallic: f32,
    texture_index: Texture_Id,
    glass: b32,
}

Triangle :: struct {
    corner: [3]f32,
    edge1: [3]f32,
    edge2: [3]f32,
    material: Material_Id,
}

Node :: struct {
    box_min: [3]f32,
    first: u32,
    box_max: [3]f32,
    count: u32,
}

// V poli se musí shodovat i velikost prvku.
#assert(size_of(Material) == 40)
#assert(size_of(Triangle) == 40)
#assert(size_of(Node) == 32)

Frame_Data :: struct {
    camera_pos: [3]f32,
    camera_forward: [3]f32,
    camera_right: [3]f32,
    camera_up: [3]f32,
    sky_color: [3]f32,
    lamp_corner: [3]f32,
    lamp_edge1: [3]f32,
    lamp_edge2: [3]f32,
    lamp_normal: [3]f32,
    lamp_area: f32,
    lamp_emission: [3]f32,
    verts: rawptr,
    indices: rawptr,
    triangles: rawptr,
    nodes: rawptr,
    materials: rawptr,
    linear_sampler: Sampler_Id,
    size: [2]u32,
    sums: rawptr,
    sample_index: u32,
    sample_count: u32,
    mode: Mode,
    max_bounces: u32,
}

// Struktura ze shaders/hardware.nosl.
Hardware_Data :: struct {
    frame: rawptr,
    scene_bvh: Bvh_Id,
}

Mesh_Id :: enum {
    Floor,
    Cube,
    Sphere,
    Teapot,
    Lamp,
}

Material_Id :: enum u32 {
    Floor,
    White_Wall,
    Red_Wall,
    Blue_Wall,
    Lamp,
    Crate,
    Teapot,
    Mirror,
    Gold,
    Glass,
}

// Postaví BVH nad trojúhelníky a zároveň přeskládá `triangles` i `indices` tak, aby trojúhelníky každého listu ležely
// za sebou.
build_bvh :: proc(triangles: []Triangle, indices: []u32) -> (nodes: [dynamic]Node, max_depth: int) {
    Box :: struct {
        min, max: [3]f32,
    }
    Empty_Box :: Box{math.INF_F32, math.NEG_INF_F32}

    join :: proc(a, b: Box) -> Box {
        return {linalg.min(a.min, b.min), linalg.max(a.max, b.max)}
    }
    // Povrch kvádru.
    surface_area :: proc(box: Box) -> f32 {
        size := box.max - box.min
        return 2 * (size.x * size.y + size.y * size.z + size.z * size.x)
    }

    // Během stavby přesouváme jen čísla trojúhelníků, samotné trojúhelníky se přeskládají na konci.
    order := make([]u32, len(triangles), context.temp_allocator)
    boxes := make([]Box, len(triangles), context.temp_allocator)
    centers := make([][3]f32, len(triangles), context.temp_allocator)
    for triangle, i in triangles {
        order[i] = u32(i)
        a := triangle.corner
        b := triangle.corner + triangle.edge1
        c := triangle.corner + triangle.edge2
        boxes[i] = {linalg.min(a, b, c), linalg.max(a, b, c)}
        centers[i] = (boxes[i].min + boxes[i].max) / 2
    }

    // Uzly, které zbývá zpracovat. Každý je zatím listem se všemi svými trojúhelníky.
    Task :: struct {
        node: int,
        depth: int,
    }
    tasks := make([dynamic]Task, context.temp_allocator)
    append(&nodes, Node{first = 0, count = u32(len(triangles))})
    append(&tasks, Task{node = 0, depth = 0})

    for len(tasks) > 0 {
        task := pop(&tasks)
        node := &nodes[task.node]
        max_depth = max(max_depth, task.depth)
        node_order := order[node.first:][:node.count]

        // 1. Kvádr uzlu a kvádr kolem středů trojúhelníků.
        node_box := Empty_Box
        center_box := Empty_Box
        for index in node_order {
            node_box = join(node_box, boxes[index])
            center_box = join(center_box, {centers[index], centers[index]})
        }
        node.box_min = node_box.min
        node.box_max = node_box.max

        // 2. Vyzkoušíme řezy kolmé na každou osu a vybereme nejlevnější. Cena je odhad, kolik práce bude stát paprsek,
        // který uzel zasáhl: průchod uzlem stojí 1, test trojúhelníku také 1.
        best_cost := f32(node.count)
        best_axis := -1
        best_bin := 0
        for axis in 0 ..< 3 {
            extent := center_box.max[axis] - center_box.min[axis]
            if extent <= 0 {
                continue
            }

            Bin :: struct {
                box: Box,
                count: int,
            }
            bins: [Bin_Count]Bin
            for &bin in bins {
                bin.box = Empty_Box
            }
            for index in node_order {
                position := (centers[index][axis] - center_box.min[axis]) / extent
                bin := &bins[min(int(position * Bin_Count), Bin_Count - 1)]
                bin.box = join(bin.box, boxes[index])
                bin.count += 1
            }

            // Cena všeho, co leží vpravo od řezu před dílkem `i`.
            right_costs: [Bin_Count]f32
            right := Bin{box = Empty_Box}
            #reverse for bin, i in bins {
                right.box = join(right.box, bin.box)
                right.count += bin.count
                right_costs[i] = right.count == 0 ? 0 : surface_area(right.box) * f32(right.count)
            }
            left := Bin{box = Empty_Box}
            for bin, i in bins[:Bin_Count - 1] {
                left.box = join(left.box, bin.box)
                left.count += bin.count
                if left.count == 0 || left.count == len(node_order) {
                    continue
                }
                left_cost := surface_area(left.box) * f32(left.count)
                cost := 1 + (left_cost + right_costs[i + 1]) / surface_area(node_box)
                if cost < best_cost {
                    best_cost = cost
                    best_axis = axis
                    best_bin = i
                }
            }
        }
        // Žádný řez se nevyplatí, uzel zůstane listem.
        if best_axis < 0 {
            continue
        }

        // 3. Trojúhelníky z levé části přesuneme na začátek.
        extent := center_box.max[best_axis] - center_box.min[best_axis]
        left_count := 0
        for index, i in node_order {
            position := (centers[index][best_axis] - center_box.min[best_axis]) / extent
            if min(int(position * Bin_Count), Bin_Count - 1) <= best_bin {
                slice.swap(node_order, i, left_count)
                left_count += 1
            }
        }

        // 4. Z listu se stane vnitřní uzel se dvěma novými listy. `append` může pole přesunout, `node` pak neplatí.
        first := node.first
        count := node.count
        node.first = u32(len(nodes))
        node.count = 0
        append(&tasks, Task{node = len(nodes), depth = task.depth + 1})
        append(&tasks, Task{node = len(nodes) + 1, depth = task.depth + 1})
        append(&nodes, Node{first = first, count = u32(left_count)})
        append(&nodes, Node{first = first + u32(left_count), count = count - u32(left_count)})
    }

    old_triangles := slice.clone(triangles, context.temp_allocator)
    old_indices := slice.clone(indices, context.temp_allocator)
    for old, new in order {
        triangles[new] = old_triangles[old]
        copy(indices[3 * new:][:3], old_indices[3 * old:][:3])
    }
    return nodes, max_depth
}

main :: proc() {
    // 1. Okno, GPU a shadery stejně jako v předchozích kapitolách. Okno nemá příznak `.HIGH_PIXEL_DENSITY`, na displeji
    // Retina by paprsků bylo čtyřikrát víc.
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

    window := sdl.CreateWindow("Raytracing", 1100, 600, {.VULKAN, .RESIZABLE})
    if window == nil {
        fmt.panicf("SDL_CreateWindow failed: %v", sdl.GetError())
    }
    defer sdl.DestroyWindow(window)

    if !gpu.init() {
        panic("gpu.init failed")
    }
    defer gpu.cleanup()

    gpu.swapchain_create_from_sdl(window, Frames_In_Flight, .SDR_Linear)

    software_shader := gpu.shader_create_compute(
        #load("shaders/software.software.spv", []u32),
        Group_Size,
        Group_Size,
    )
    defer gpu.shader_destroy(software_shader)
    present_vert_shader := gpu.shader_create(#load("shaders/present.vert.spv", []u32), .Vertex)
    defer gpu.shader_destroy(present_vert_shader)
    present_frag_shader := gpu.shader_create(#load("shaders/present.frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(present_frag_shader)

    // Shader s raytracingem smíme vytvořit, jen když ho GPU podporuje.
    has_hardware := .Raytracing in gpu.features_available()
    hardware_shader: gpu.Shader
    if has_hardware {
        hardware_shader = gpu.shader_create_compute(
            #load("shaders/hardware.hardware.spv", []u32),
            Group_Size,
            Group_Size,
        )
    }
    defer if has_hardware {
        gpu.shader_destroy(hardware_shader)
    }

    // 2. Scéna. Místnost je 8 metrů široká, 8 hluboká a 4 vysoká, směrem ke kameře je otevřená.
    lamp_corner := [3]f32{-1, 3.98, -2}
    lamp_edge1 := [3]f32{2, 0, 0}
    lamp_edge2 := [3]f32{0, 0, 2}
    lamp_emission := [3]f32{10, 8.5, 6.5}

    materials := [Material_Id]Material {
        .Floor = {color = 0.9, roughness = 0.6, texture_index = .Floor},
        .White_Wall = {color = 0.75, roughness = 1, texture_index = .White},
        .Red_Wall = {color = {0.7, 0.1, 0.06}, roughness = 1, texture_index = .White},
        .Blue_Wall = {color = {0.08, 0.2, 0.65}, roughness = 1, texture_index = .White},
        .Lamp = {color = 0.8, roughness = 1, emission = lamp_emission, texture_index = .White},
        .Crate = {color = {0.8, 0.5, 0.25}, roughness = 0.7, texture_index = .Crate},
        .Teapot = {color = 0.9, roughness = 0.15, texture_index = .Teapot},
        .Mirror = {color = 0.95, roughness = 0, metallic = 1, texture_index = .White},
        .Gold = {color = {1, 0.77, 0.34}, roughness = 0.3, metallic = 1, texture_index = .White},
        .Glass = {color = {0.95, 1, 0.97}, texture_index = .White, glass = true},
    }

    mesh_data := [Mesh_Id]common.Mesh_Data {
        .Floor = common.make_floor(4),
        .Cube = common.make_cube(),
        .Sphere = common.make_sphere(96),
        .Teapot = common.parse_obj(#load("../07_meshes/assets/teapot.obj", string)),
        .Lamp = {},
    }
    lamp_normal := linalg.normalize(linalg.cross(lamp_edge1, lamp_edge2))
    append(&mesh_data[.Lamp].verts, common.Vertex{lamp_corner, lamp_normal, {0, 0}})
    append(&mesh_data[.Lamp].verts, common.Vertex{lamp_corner + lamp_edge1, lamp_normal, {1, 0}})
    append(&mesh_data[.Lamp].verts, common.Vertex{lamp_corner + lamp_edge1 + lamp_edge2, lamp_normal, {1, 1}})
    append(&mesh_data[.Lamp].verts, common.Vertex{lamp_corner + lamp_edge2, lamp_normal, {0, 1}})
    append(&mesh_data[.Lamp].indices, 0, 1, 2, 0, 2, 3)

    Object :: struct {
        mesh: Mesh_Id,
        material: Material_Id,
        pos: [3]f32,
        yaw: f32,
        scale: [3]f32,
    }
    objects := [?]Object {
        {.Floor, .Floor, {0, 0, -1}, 0, 1},
        // Strop, zadní, levá a pravá stěna.
        {.Cube, .White_Wall, {0, 4.1, -1}, 0, {8.4, 0.2, 8}},
        {.Cube, .White_Wall, {0, 2, -5.1}, 0, {8.4, 4, 0.2}},
        {.Cube, .Red_Wall, {-4.1, 2, -1}, 0, {0.2, 4, 8}},
        {.Cube, .Blue_Wall, {4.1, 2, -1}, 0, {0.2, 4, 8}},
        {.Lamp, .Lamp, 0, 0, 1},
        {.Cube, .Crate, {-2.4, 0.6, -2.4}, 0.4, 1.2},
        {.Teapot, .Teapot, {-2.4, 1.2, -2.4}, 0.5, 1.7},
        {.Cube, .White_Wall, {2.6, 1.1, -3.2}, -0.35, {1.1, 2.2, 1.1}},
        {.Sphere, .Mirror, {0.2, 1, -3.3}, 0, 2},
        {.Sphere, .Gold, {-0.8, 0.55, -0.6}, 0, 1.1},
        {.Sphere, .Glass, {1.5, 0.7, -0.8}, 0, 1.4},
    }

    // 3. Paprsek může po odrazu narazit na cokoliv, a tak musí mít shader po ruce celou scénu najednou. Všechny
    // objekty převedeme do světa a jejich trojúhelníky spojíme do jediné sítě.
    scene: common.Mesh_Data
    triangles: [dynamic]Triangle
    for object in objects {
        base := u32(len(scene.verts))
        object_to_world :=
            common.translate(object.pos) * common.rotate_y(object.yaw) * common.scale(object.scale)
        normal_to_world := linalg.transpose(linalg.inverse(object_to_world))
        for vertex in mesh_data[object.mesh].verts {
            append(
                &scene.verts,
                common.Vertex {
                    (object_to_world * [4]f32{vertex.pos.x, vertex.pos.y, vertex.pos.z, 1}).xyz,
                    linalg.normalize(
                        (normal_to_world * [4]f32{vertex.normal.x, vertex.normal.y, vertex.normal.z, 0}).xyz,
                    ),
                    vertex.uv,
                },
            )
        }
        indices := mesh_data[object.mesh].indices
        for i := 0; i < len(indices); i += 3 {
            a, b, c := base + indices[i], base + indices[i + 1], base + indices[i + 2]
            append(&scene.indices, a, b, c)
            corner := scene.verts[a].pos
            append(
                &triangles,
                Triangle{corner, scene.verts[b].pos - corner, scene.verts[c].pos - corner, object.material},
            )
        }
    }
    for data in mesh_data {
        delete(data.verts)
        delete(data.indices)
    }

    build_ticks := sdl.GetTicksNS()
    nodes, bvh_depth := build_bvh(triangles[:], scene.indices[:])
    // Průchod si pro každou úroveň stromu odkládá nejvýš jeden uzel.
    fmt.assertf(bvh_depth <= Max_Bvh_Depth, "The BVH is too deep: %v", bvh_depth)
    fmt.printfln(
        "BVH: %v triangles, %v nodes, depth %v, built in %.0f ms",
        len(triangles),
        len(nodes),
        bvh_depth,
        f64(sdl.GetTicksNS() - build_ticks) / 1e6,
    )

    // 4. Všechno nahrajeme na GPU.
    triangle_count := len(triangles)
    staging := gpu.arena_create(8 * 1024 * 1024)
    upload_cmd_buf := gpu.commands_begin(.Main)

    scene_mesh := common.mesh_upload(upload_cmd_buf, &staging, scene)
    defer common.mesh_free(scene_mesh)

    scene_triangles := gpu.mem_alloc(Triangle, triangle_count, .GPU)
    defer gpu.mem_free(scene_triangles)
    triangles_staging := gpu.arena_alloc(&staging, Triangle, triangle_count)
    copy(triangles_staging.cpu, triangles[:])
    gpu.cmd_mem_copy(upload_cmd_buf, scene_triangles, triangles_staging)
    delete(triangles)

    scene_nodes := gpu.mem_alloc(Node, len(nodes), .GPU)
    defer gpu.mem_free(scene_nodes)
    nodes_staging := gpu.arena_alloc(&staging, Node, len(nodes))
    copy(nodes_staging.cpu, nodes[:])
    gpu.cmd_mem_copy(upload_cmd_buf, scene_nodes, nodes_staging)
    delete(nodes)

    scene_materials := gpu.mem_alloc(Material, len(materials), .GPU)
    defer gpu.mem_free(scene_materials)
    materials_staging := gpu.arena_alloc(&staging, Material, len(materials))
    copy(materials_staging.cpu, slice.enumerated_array(&materials))
    gpu.cmd_mem_copy(upload_cmd_buf, scene_materials, materials_staging)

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

    // 5. Hardwarový raytracing má vlastní BVH, kterou postaví ovladač. BLAS obsahuje trojúhelníky, TLAS instance BLAS.
    // Naše scéna je jediný BLAS s jedinou instancí. Indexy už jsou přeskládané, takže čísla trojúhelníků odpovídají
    // poli `triangles`.
    blas, tlas: gpu.BVH
    build_scratch: gpu.Arena
    if has_hardware {
        blas_info := gpu.BLAS_Info {
            hint = .Prefer_Fast_Trace,
            shapes = {
                gpu.BVH_Mesh_Info {
                    opacity = .Fully_Opaque,
                    vertex_stride = size_of(common.Vertex),
                    max_vertex = u32(len(scene_mesh.verts.cpu)) - 1,
                    tri_count = u32(triangle_count),
                },
            },
        }
        tlas_info := gpu.TLAS_Info {
            hint = .Prefer_Fast_Trace,
            instance_count = 1,
        }
        blas = gpu.bvh_alloc_and_create(blas_info)
        tlas = gpu.bvh_alloc_and_create(tlas_info)

        // Pracovní paměť potřebuje GPU jen během stavby.
        build_scratch = gpu.arena_create(16 * 1024 * 1024, .GPU)
        blas_scratch := gpu.bvh_alloc_build_scratch_buffer(&build_scratch, blas_info)
        tlas_scratch := gpu.bvh_alloc_build_scratch_buffer(&build_scratch, tlas_info)

        instances := gpu.arena_alloc(&staging, gpu.BVH_Instance)
        instances.cpu^ = {
            // Řádky matice 3 × 4. Trojúhelníky už ve světě jsou, a tak stačí jednotková matice.
            transform = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0},
            mask = 0xff,
            blas_root = gpu.bvh_root_ptr(blas),
        }

        gpu.cmd_build_blas(
            upload_cmd_buf,
            blas,
            blas_scratch,
            {gpu.BVH_Mesh{verts = scene_mesh.verts.gpu.ptr, indices = scene_mesh.indices.gpu.ptr}},
        )
        // TLAS potřebuje hotový BLAS.
        gpu.cmd_barrier(upload_cmd_buf, .Build_BVH, .Build_BVH, {.BVHs})
        gpu.cmd_build_tlas(upload_cmd_buf, tlas, tlas_scratch, instances)
        gpu.cmd_barrier(upload_cmd_buf, .Build_BVH, .Compute, {.BVHs})
    }
    defer if has_hardware {
        gpu.bvh_free_and_destroy(tlas)
        gpu.bvh_free_and_destroy(blas)
    }

    upload_sem := gpu.semaphore_create(0)
    defer gpu.semaphore_destroy(upload_sem)
    gpu.cmd_add_signal_semaphore(upload_cmd_buf, upload_sem, 1)
    gpu.queue_submit(.Main, {upload_cmd_buf})

    heap := gpu.descriptor_heap_create(texture_count = len(Texture_Id), sampler_count = len(Sampler_Id))
    defer gpu.descriptor_heap_destroy(heap)

    texture_descriptors: [Texture_Id]gpu.Texture_Descriptor
    for texture, id in textures {
        texture_descriptors[id] = gpu.texture_view_descriptor(texture, {})
    }
    gpu.descriptor_heap_set_textures(heap, 0, slice.enumerated_array(&texture_descriptors))
    samplers := [Sampler_Id]gpu.Sampler_Descriptor {
        .Repeat = gpu.sampler_descriptor({}),
    }
    gpu.descriptor_heap_set_samplers(heap, 0, slice.enumerated_array(&samplers))

    if has_hardware {
        gpu.descriptor_heap_set_bvhs(heap, u32(Bvh_Id.Scene), {tlas})
    }

    gpu.semaphore_wait(upload_sem, 1)
    gpu.arena_destroy(&staging)
    if has_hardware {
        gpu.arena_destroy(&build_scratch)
    }

    // 6. Součty vzorků, jeden na pixel. Vytvoříme je až ve smyčce podle rozměrů obrázku swapchainu.
    sums: gpu.slice_t([3]f32)
    sums_size: [2]u32
    defer if sums_size != {} {
        gpu.mem_free(sums)
    }

    frame_arenas: [Frames_In_Flight]gpu.Arena
    for &arena in frame_arenas {
        arena = gpu.arena_create(4 * 1024)
    }
    defer for &arena in frame_arenas {
        gpu.arena_destroy(&arena)
    }

    frame_sem := gpu.semaphore_create(0)
    defer gpu.semaphore_destroy(frame_sem)

    camera := common.Camera {
        pos = {0, 2, 5.6},
        pitch = -0.05,
    }

    swapchain_size: [2]i32
    mode := Mode.Path_Tracing
    max_bounces := 8
    use_hardware := false
    // Kolik vzorků je v součtech. Změna kamery nebo nastavení počet vynuluje.
    sample_count := 0
    last_ticks := sdl.GetTicksNS()
    next_frame := u64(1)

    title_ticks := last_ticks
    title_frames := 0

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
                last_mode, last_max_bounces, last_use_hardware := mode, max_bounces, use_hardware
                switch event.key.key {
                case sdl.K_ESCAPE:
                    if !sdl.GetWindowRelativeMouseMode(window) {
                        break main_loop
                    }
                    _ = sdl.SetWindowRelativeMouseMode(window, false)
                case sdl.K_1:
                    mode = .Path_Tracing
                case sdl.K_2:
                    mode = .No_Shadow_Rays
                case sdl.K_3:
                    mode = .Bvh_Cost
                case sdl.K_H:
                    if !event.key.repeat {
                        use_hardware = has_hardware && !use_hardware
                    }
                case sdl.K_J:
                    max_bounces = max(max_bounces - 1, 0)
                case sdl.K_K:
                    max_bounces = min(max_bounces + 1, Bounce_Limit)
                }
                if mode != last_mode || max_bounces != last_max_bounces || use_hardware != last_use_hardware {
                    sample_count = 0
                }
            }
        }

        now := sdl.GetTicksNS()
        delta_time := f32(now - last_ticks) / 1e9
        last_ticks = now
        last_camera := camera
        common.camera_update(&camera, window, delta_time)
        if camera != last_camera {
            sample_count = 0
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

        if sums_size != swapchain_image.dimensions.xy {
            if sums_size != {} {
                gpu.wait_idle()
                gpu.mem_free(sums)
            }
            sums_size = swapchain_image.dimensions.xy
            sums = gpu.mem_alloc([3]f32, sums_size.x * sums_size.y, .GPU)
            sample_count = 0
        }

        // 8. Data snímku.
        add_sample := sample_count < Max_Samples
        sample_index := sample_count
        if add_sample {
            sample_count += 1
        }

        camera_rotation := common.rotate_y(camera.yaw) * common.rotate_x(camera.pitch)
        half_height := math.tan(f32(Fov_Y) / 2)
        half_width := half_height * f32(sums_size.x) / f32(sums_size.y)
        frame_data := gpu.arena_alloc(frame_arena, Frame_Data)
        frame_data.cpu^ = {
            camera_pos = camera.pos,
            camera_forward = (camera_rotation * [4]f32{0, 0, -1, 0}).xyz,
            camera_right = half_width * (camera_rotation * [4]f32{1, 0, 0, 0}).xyz,
            camera_up = half_height * (camera_rotation * [4]f32{0, 1, 0, 0}).xyz,
            sky_color = {0.02, 0.03, 0.06},
            lamp_corner = lamp_corner,
            lamp_edge1 = lamp_edge1,
            lamp_edge2 = lamp_edge2,
            lamp_normal = lamp_normal,
            lamp_area = linalg.length(linalg.cross(lamp_edge1, lamp_edge2)),
            lamp_emission = lamp_emission,
            verts = scene_mesh.verts.gpu.ptr,
            indices = scene_mesh.indices.gpu.ptr,
            triangles = scene_triangles.gpu.ptr,
            nodes = scene_nodes.gpu.ptr,
            materials = scene_materials.gpu.ptr,
            linear_sampler = .Repeat,
            size = sums_size,
            sums = sums.gpu.ptr,
            sample_index = u32(sample_index),
            sample_count = u32(sample_count),
            mode = mode,
            max_bounces = u32(max_bounces),
        }

        cmd_buf := gpu.commands_begin(.Main)
        gpu.cmd_set_desc_heap(cmd_buf, heap)

        // 9. Jeden vzorek pro každý pixel. Součty jsou jen jedny, předchozí snímek je musí nejdřív dopsat i přečíst.
        if add_sample {
            gpu.cmd_barrier(cmd_buf, .All, .Compute)
            groups := (sums_size + Group_Size - 1) / Group_Size
            // Počet navštívených uzlů hardware neprozradí.
            if use_hardware && mode != .Bvh_Cost {
                hardware_data := gpu.arena_alloc(frame_arena, Hardware_Data)
                hardware_data.cpu^ = {
                    frame = frame_data.gpu.ptr,
                    scene_bvh = .Scene,
                }
                gpu.cmd_set_compute_shader(cmd_buf, hardware_shader)
                gpu.cmd_dispatch(cmd_buf, hardware_data, groups.x, groups.y)
            } else {
                gpu.cmd_set_compute_shader(cmd_buf, software_shader)
                gpu.cmd_dispatch(cmd_buf, frame_data, groups.x, groups.y)
            }
            gpu.cmd_barrier(cmd_buf, .Compute, .Fragment_Shader)
        }

        // 10. Průměr vzorků s tone mappingem do okna.
        gpu.cmd_begin_render_pass(
            cmd_buf,
            {color_attachments = {{texture = swapchain_image, load_op = .Dont_Care}}},
        )
        gpu.cmd_set_shaders(cmd_buf, present_vert_shader, present_frag_shader)
        gpu.cmd_draw(cmd_buf, gpu.null, frame_data, 3)
        gpu.cmd_end_render_pass(cmd_buf)

        gpu.cmd_add_signal_semaphore(cmd_buf, frame_sem, next_frame)
        gpu.queue_submit(.Main, {cmd_buf})

        gpu.swapchain_present(.Main, frame_sem, next_frame)
        next_frame += 1

        title_frames += 1
        title_time := f64(sdl.GetTicksNS() - title_ticks) / 1e9
        if title_time >= Title_Interval {
            tracer := "software only"
            if has_hardware {
                tracer = use_hardware && mode != .Bvh_Cost ? "hardware (H)" : "software (H)"
            }
            title := fmt.ctprintf(
                "Raytracing - %v: %v (1-3), %v bounces (J/K), %v, %v samples, %.0f FPS",
                int(mode) + 1,
                Mode_Names[mode],
                max_bounces,
                tracer,
                sample_count,
                f64(title_frames) / title_time,
            )
            sdl.SetWindowTitle(window, title)
            title_ticks = sdl.GetTicksNS()
            title_frames = 0
        }
    }

    gpu.wait_idle()
}

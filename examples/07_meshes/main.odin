// Program ke kapitole 7: sítě trojúhelníků s index bufferem. Krychle a koule vytvoří program sám, konvici načte ze
// souboru OBJ. Kamera se ovládá stejně jako v kapitole 6: W, A, S, D, Q, E, šipky, nebo myš po kliknutí do okna.
// Klávesa 1 je správný režim, 2 obarví trojúhelníky, 3 kreslí krychle jen s osmi vrcholy, 4 zobrazí normály. Mezerník
// pozastaví animaci. Escape uvolní myš, a když je myš volná, program ukončí.
package main

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strconv"
import "core:strings"

import sdl "vendor:sdl3"

import "../../common"
import "../../third_party/no_gfx/gpu"

Frames_In_Flight :: 2

Fov_Y :: 60.0 * math.RAD_PER_DEG
Near :: 0.1

Floor_Half_Size :: 50.0

Texture_Size :: 256
Mip_Count :: 9
Max_Anisotropy :: 16.0

Mode :: enum {
    Correct,
    Triangles,
    Shared_Cube_Corners,
    Normals,
}

Mode_Names := [Mode]string {
    .Correct = "Correct",
    .Triangles = "Triangles",
    .Shared_Cube_Corners = "Shared Cube Corners (wrong)",
    .Normals = "Normals",
}

Texture_Id :: enum u32 {
    Floor,
    Crate,
    Globe,
    Teapot,
}

// Následující tři struktury musí odpovídat stejnojmenným strukturám v shaders/scene.nosl.
Vertex :: struct {
    pos: [3]f32,
    normal: [3]f32,
    uv: [2]f32,
}

Frame_Data :: struct {
    world_to_clip: matrix[4, 4]f32,
    show_triangles: b32,
    show_normals: b32,
}

Object_Data :: struct {
    model: matrix[4, 4]f32,
    verts: rawptr,
    indices: rawptr,
    frame: rawptr,
    color: [3]f32,
    texture_index: Texture_Id,
    sampler_index: u32,
}

Mesh_Id :: enum {
    Floor,
    Cube,
    Cube_Shared_Corners,
    Sphere_8,
    Sphere_16,
    Sphere_32,
    Sphere_64,
    Teapot,
}

// Síť v paměti CPU. Každé tři indexy tvoří trojúhelník, index je pořadí vrcholu ve `verts`.
Mesh_Data :: struct {
    verts: [dynamic]Vertex,
    indices: [dynamic]u32,
}

// Síť v paměti GPU.
Mesh :: struct {
    verts: gpu.slice_t(Vertex),
    indices: gpu.slice_t(u32),
}

// Přečte síť z textu ve formátu OBJ. Podporuje polohy, UV, normály a konvexní mnohoúhelníky, ostatní řádky přeskočí.
// Na chybu v souboru reaguje panikou, modely jsou součástí programu.
parse_obj :: proc(text: string) -> (mesh: Mesh_Data) {
    positions := make([dynamic][3]f32)
    defer delete(positions)
    uvs := make([dynamic][2]f32)
    defer delete(uvs)
    normals := make([dynamic][3]f32)
    defer delete(normals)

    // Pro trojici indexů (poloha, UV, normála) vrátí index hotového vrcholu v síti.
    vertex_lookup := make(map[[3]int]u32)
    defer delete(vertex_lookup)

    rest := text
    line_number := 0
    for line in strings.split_lines_iterator(&rest) {
        line_number += 1
        fields := line
        keyword, has_keyword := strings.fields_iterator(&fields)
        if !has_keyword {
            continue
        }

        switch keyword {
        case "v", "vn", "vt":
            value: [3]f32
            count := keyword == "vt" ? 2 : 3
            for i in 0 ..< count {
                field, _ := strings.fields_iterator(&fields)
                ok: bool
                value[i], ok = strconv.parse_f32(field)
                fmt.assertf(ok, "OBJ line %d: expected %d numbers", line_number, count)
            }
            switch keyword {
            case "v":
                append(&positions, value)
            case "vn":
                append(&normals, value)
            case "vt":
                // V OBJ leží v = 0 u dolního okraje obrázku, u nás u horního.
                append(&uvs, [2]f32{value.x, 1 - value.y})
            }

        case "f":
            first, previous: u32
            corner_count := 0
            for corner in strings.fields_iterator(&fields) {
                // Roh má tvar `poloha/uv/normála`.
                attribute_counts := [3]int{len(positions), len(uvs), len(normals)}
                key: [3]int
                corner_rest := corner
                for attribute_count, i in attribute_counts {
                    part, _ := strings.split_iterator(&corner_rest, "/")
                    index, ok := strconv.parse_int(part, 10)
                    fmt.assertf(ok, "OBJ line %d: expected position/uv/normal, got '%s'", line_number, corner)
                    // Kladné indexy začínají od 1, záporné se počítají od konce, -1 je poslední načtená položka.
                    key[i] = index > 0 ? index - 1 : attribute_count + index
                    fmt.assertf(
                        index != 0 && key[i] >= 0 && key[i] < attribute_count,
                        "OBJ line %d: index %d is out of range",
                        line_number,
                        index,
                    )
                }

                vertex_index, found := vertex_lookup[key]
                if !found {
                    vertex_index = u32(len(mesh.verts))
                    vertex_lookup[key] = vertex_index
                    append(&mesh.verts, Vertex{positions[key[0]], normals[key[2]], uvs[key[1]]})
                }

                // Mnohoúhelník rozdělíme na vějíř trojúhelníků, které mají společný první roh.
                if corner_count == 0 {
                    first = vertex_index
                } else if corner_count >= 2 {
                    append(&mesh.indices, first, previous, vertex_index)
                }
                previous = vertex_index
                corner_count += 1
            }
            fmt.assertf(corner_count >= 3, "OBJ line %d: a face needs at least 3 corners", line_number)
        }
    }
    return mesh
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

    window := sdl.CreateWindow("Meshes", 1100, 600, {.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY})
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

    // 2. Sítě v paměti CPU.
    mesh_data: [Mesh_Id]Mesh_Data

    // Podlaha: čtverec ze čtyř vrcholů. Textura pokrývá 2 × 2 metry.
    {
        mesh := &mesh_data[.Floor]
        h := f32(Floor_Half_Size)
        append(&mesh.verts, Vertex{{-h, 0, h}, {0, 1, 0}, {0, h}})
        append(&mesh.verts, Vertex{{h, 0, h}, {0, 1, 0}, {h, h}})
        append(&mesh.verts, Vertex{{h, 0, -h}, {0, 1, 0}, {h, 0}})
        append(&mesh.verts, Vertex{{-h, 0, -h}, {0, 1, 0}, {0, 0}})
        append(&mesh.indices, 0, 1, 2, 0, 2, 3)
    }

    // Krychle s hranou 1 a středem v počátku. Stěny popisujeme stejně jako v kapitole 6.
    Cube_Face :: struct {
        out, right, up: [3]f32,
    }
    cube_faces := [6]Cube_Face {
        {{1, 0, 0}, {0, 0, -1}, {0, 1, 0}},
        {{-1, 0, 0}, {0, 0, 1}, {0, 1, 0}},
        {{0, 1, 0}, {1, 0, 0}, {0, 0, -1}},
        {{0, -1, 0}, {1, 0, 0}, {0, 0, 1}},
        {{0, 0, 1}, {1, 0, 0}, {0, 1, 0}},
        {{0, 0, -1}, {-1, 0, 0}, {0, 1, 0}},
    }
    // Správně: každá stěna má čtyři vlastní vrcholy.
    for face in cube_faces {
        mesh := &mesh_data[.Cube]
        base := u32(len(mesh.verts))
        append(&mesh.verts, Vertex{0.5 * (face.out - face.right - face.up), face.out, {0, 1}})
        append(&mesh.verts, Vertex{0.5 * (face.out + face.right - face.up), face.out, {1, 1}})
        append(&mesh.verts, Vertex{0.5 * (face.out + face.right + face.up), face.out, {1, 0}})
        append(&mesh.verts, Vertex{0.5 * (face.out - face.right + face.up), face.out, {0, 0}})
        append(&mesh.indices, base, base + 1, base + 2, base, base + 2, base + 3)
    }
    // Chybně: každý roh krychle je jediný vrchol, o který se dělí tři stěny. Bity čísla rohu říkají, na které straně
    // roh leží: bit 0 pro osu x, bit 1 pro y, bit 2 pro z.
    {
        mesh := &mesh_data[.Cube_Shared_Corners]
        for corner in 0 ..< 8 {
            pos := [3]f32{f32(corner & 1), f32(corner >> 1 & 1), f32(corner >> 2 & 1)} - 0.5
            append(&mesh.verts, Vertex{pos, pos / math.sqrt(f32(0.75)), {pos.x + 0.5, 0.5 - pos.y}})
        }
        for face in cube_faces {
            corners: [4]u32
            for &corner, i in corners {
                x := f32(i == 1 || i == 2 ? 1 : -1)
                y := f32(i >= 2 ? 1 : -1)
                pos := face.out + x * face.right + y * face.up
                corner = u32(pos.x > 0 ? 1 : 0) | u32(pos.y > 0 ? 2 : 0) | u32(pos.z > 0 ? 4 : 0)
            }
            append(&mesh.indices, corners[0], corners[1], corners[2], corners[0], corners[2], corners[3])
        }
    }

    // Koule o průměru 1. Povrch dělíme na mřížku jako zeměkouli: `rings` pásů mezi póly a `segments` dílků kolem
    // osy y.
    for id in Mesh_Id.Sphere_8 ..= Mesh_Id.Sphere_64 {
        mesh := &mesh_data[id]
        segments := 8 << uint(id - .Sphere_8)
        rings := segments / 2
        for ring in 0 ..= rings {
            for segment in 0 ..= segments {
                u := f32(segment) / f32(segments)
                v := f32(ring) / f32(rings)
                // `theta` je úhel od severního pólu, `phi` úhel kolem osy y od osy z k ose x.
                theta := v * math.PI
                phi := u * math.TAU
                normal := [3]f32 {
                    math.sin(theta) * math.sin(phi),
                    math.cos(theta),
                    math.sin(theta) * math.cos(phi),
                }
                append(&mesh.verts, Vertex{0.5 * normal, normal, {u, v}})
            }
        }
        row_length := segments + 1
        for ring in 0 ..< rings {
            for segment in 0 ..< segments {
                top_left := u32(ring * row_length + segment)
                top_right := top_left + 1
                bottom_left := top_left + u32(row_length)
                bottom_right := bottom_left + 1
                // U pólů má políčko dva rohy na stejném místě, takže z něj zbude jen jeden trojúhelník.
                if ring < rings - 1 {
                    append(&mesh.indices, bottom_left, bottom_right, top_right)
                }
                if ring > 0 {
                    append(&mesh.indices, bottom_left, top_right, top_left)
                }
            }
        }
    }

    mesh_data[.Teapot] = parse_obj(#load("assets/teapot.obj", string))

    // Kolik paměti by síť zabrala s vrcholem pro každý roh a kolik zabere s index bufferem.
    fmt.printfln("%-20s %9s %8s %15s %13s", "Mesh", "Triangles", "Vertices", "Without indices", "With indices")
    for mesh, id in mesh_data {
        fmt.printfln(
            "%-20v %9d %8d %13d B %11d B",
            id,
            len(mesh.indices) / 3,
            len(mesh.verts),
            len(mesh.indices) * size_of(Vertex),
            len(mesh.verts) * size_of(Vertex) + len(mesh.indices) * size_of(u32),
        )
    }

    // 3. Kopie sítí do paměti GPU.
    staging := gpu.arena_create(4 * 1024 * 1024)
    upload_cmd_buf := gpu.commands_begin(.Main)

    meshes: [Mesh_Id]Mesh
    for &mesh, id in meshes {
        data := &mesh_data[id]
        mesh = {
            verts = gpu.mem_alloc(Vertex, len(data.verts), .GPU),
            indices = gpu.mem_alloc(u32, len(data.indices), .GPU),
        }
        verts_staging := gpu.arena_alloc(&staging, Vertex, len(data.verts))
        copy(verts_staging.cpu, data.verts[:])
        gpu.cmd_mem_copy(upload_cmd_buf, mesh.verts, verts_staging)

        indices_staging := gpu.arena_alloc(&staging, u32, len(data.indices))
        copy(indices_staging.cpu, data.indices[:])
        gpu.cmd_mem_copy(upload_cmd_buf, mesh.indices, indices_staging)

        delete(data.verts)
        delete(data.indices)
    }
    defer for mesh in meshes {
        gpu.mem_free(mesh.verts)
        gpu.mem_free(mesh.indices)
    }

    // 4. Textury.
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
                case .Globe:
                    // Obvod koule je dvakrát delší než vzdálenost mezi póly, proto 16 × 8 políček.
                    color = (x / (Texture_Size / 16) + y / (Texture_Size / 8)) % 2 == 0 ? 240 : 150
                case .Teapot:
                    // Tělo konvice používá dolní polovinu textury, ostatní části horní. Na těle je pás se špičkami
                    // nahoru.
                    color = {245, 240, 225}
                    spike_height := 32 - 2 * abs(x % 32 - 16)
                    if y >= 192 - spike_height && y < 208 {
                        color = {40, 90, 170}
                    }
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
    // Index buffer čte GPU ještě před vertex shaderem. Fáze `.Vertex_Shader` by na něj nestačila, `.All` ano.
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
        pos = {0, 1.7, 3},
        pitch = -0.1,
    }

    swapchain_size: [2]i32
    mode := Mode.Correct
    title_mode: Maybe(Mode)
    paused := false
    anim_time: f32
    last_ticks := sdl.GetTicksNS()
    next_frame := u64(1)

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
                    mode = .Correct
                case sdl.K_2:
                    mode = .Triangles
                case sdl.K_3:
                    mode = .Shared_Cube_Corners
                case sdl.K_4:
                    mode = .Normals
                case sdl.K_SPACE:
                    if !event.key.repeat {
                        paused = !paused
                    }
                }
            }
        }

        if title_mode != mode {
            title := fmt.ctprintf("Meshes - %v: %v (1-4, WASD, QE, arrows, mouse)", int(mode) + 1, Mode_Names[mode])
            sdl.SetWindowTitle(window, title)
            title_mode = mode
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
        frame_data := gpu.arena_alloc(frame_arena, Frame_Data)
        frame_data.cpu^ = {
            world_to_clip = common.perspective(Fov_Y, aspect, Near) * common.camera_view(camera),
            show_triangles = mode == .Triangles,
            show_normals = mode == .Normals,
        }

        // 6. Scéna.
        Object :: struct {
            mesh: Mesh_Id,
            model: matrix[4, 4]f32,
            color: [3]f32,
            texture: Texture_Id,
        }
        cube := Mesh_Id.Cube_Shared_Corners if mode == .Shared_Cube_Corners else Mesh_Id.Cube
        objects := make([dynamic]Object, context.temp_allocator)
        append(&objects, Object{.Floor, 1, {0.6, 0.65, 0.6}, .Floor})
        append(
            &objects,
            Object {
                cube,
                common.translate({-1.4, 0.9, 0}) * common.rotate_y(anim_time * 0.7) * common.rotate_x(anim_time * 0.5),
                {1, 0.2, 0.15},
                .Crate,
            },
        )
        // Konvice na podstavci. Model konvice stojí na rovině y = 0, takže ho stačí zvednout o výšku podstavce.
        append(&objects, Object{cube, common.translate({1.2, 0.4, 0}) * common.scale(0.8), {0.2, 0.4, 1}, .Crate})
        append(
            &objects,
            Object{.Teapot, common.translate({1.2, 0.8, 0}) * common.rotate_y(anim_time * 0.4), 1, .Teapot},
        )
        for i in 0 ..< 4 {
            append(
                &objects,
                Object {
                    Mesh_Id.Sphere_8 + Mesh_Id(i),
                    common.translate({f32(i) * 1.8 - 2.7, 2.6, -3}) * common.scale(1.5),
                    {1, 0.7, 0.1},
                    .Globe,
                },
            )
        }

        cmd_buf := gpu.commands_begin(.Main)
        gpu.cmd_barrier(cmd_buf, .All, .All, {.Depth_Stencil})
        gpu.cmd_set_desc_heap(cmd_buf, heap)
        gpu.cmd_begin_render_pass(
            cmd_buf,
            {
                color_attachments = {{texture = swapchain_image, clear_color = {0.25, 0.45, 0.75, 1}}},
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
                verts = mesh.verts.gpu.ptr,
                indices = mesh.indices.gpu.ptr,
                frame = frame_data.gpu.ptr,
                color = object.color,
                texture_index = object.texture,
                sampler_index = 0,
            }
            if mode == .Triangles {
                // Bez index bufferu: vertex shader se spustí pro každý roh a index si přečte sám.
                gpu.cmd_draw(cmd_buf, obj, obj, u32(gpu.slice_len(mesh.indices)))
            } else {
                gpu.cmd_draw_indexed(cmd_buf, obj, obj, mesh.indices)
            }
        }
        gpu.cmd_end_render_pass(cmd_buf)
        gpu.cmd_add_signal_semaphore(cmd_buf, frame_sem, next_frame)
        gpu.queue_submit(.Main, {cmd_buf})

        gpu.swapchain_present(.Main, frame_sem, next_frame)
        next_frame += 1
    }

    gpu.wait_idle()
}

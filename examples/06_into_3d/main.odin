// Program ke kapitole 6: 3D scéna s podlahou a kvádry, kterou se dá prolétat kamerou. Klávesy W, A, S, D posouvají
// kameru dopředu, doleva, dozadu a doprava, Q a E dolů a nahoru. Rozhlížet se dá šipkami, nebo myší po kliknutí do
// okna. Klávesy 2 až 5 přepínají na chybná nastavení nebo na zobrazení hloubky, klávesa 1 vrátí správný režim.
// Mezerník pozastaví animaci. Escape uvolní myš, a když je myš volná, program ukončí.
package main

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"

import sdl "vendor:sdl3"

import "../../third_party/no_gfx/gpu"

Frames_In_Flight :: 2

// Délky ve světě jsou v metrech, úhly v radiánech.
Fov_Y :: 60.0 * math.RAD_PER_DEG
Near :: 0.1

Camera_Speed :: 4.0
Camera_Turn_Speed :: 1.5
// Úhel, o který se kamera otočí při pohybu myši o jeden bod.
Mouse_Sensitivity :: 0.002
// Kamera se smí podívat skoro kolmo nahoru a dolů, ale nesmí se překlopit.
Max_Pitch :: 89.0 * math.RAD_PER_DEG

Floor_Half_Size :: 50.0

// Na každé straně cesty stojí řada krychlí.
Row_Cube_Count :: 8
Row_Spacing :: 4.0
Row_Offset :: 4.0

Texture_Size :: 128
Mip_Count :: 8
Crate_Border :: 8
Max_Anisotropy :: 16.0

Cube_Vertex_Count :: 36
Floor_Vertex_Count :: 6

Mode :: enum {
    Correct,
    No_Depth_Buffer,
    Front_Faces_Culled,
    No_Anisotropic_Filtering,
    Depth,
}

Mode_Names := [Mode]string {
    .Correct = "Correct",
    .No_Depth_Buffer = "No Depth Buffer (wrong)",
    .Front_Faces_Culled = "Front Faces Culled (wrong)",
    .No_Anisotropic_Filtering = "No Anisotropic Filtering",
    .Depth = "Depth",
}

// Hodnoty enumů jsou indexy do tabulky textur a tabulky samplerů.
Texture_Id :: enum u32 {
    Floor,
    Crate,
}

Sampler_Id :: enum u32 {
    Trilinear,
    Anisotropic,
}

// Následující tři struktury musí odpovídat stejnojmenným strukturám v shaders/scene.nosl.
Vertex :: struct {
    pos: [3]f32,
    uv: [2]f32,
    brightness: f32,
}

// Matici 4 × 4 zarovnává Odin na 16 bajtů, ale NOSL jen na 4. Když je ve struktuře první, leží na obou stranách na
// začátku a před ní nemůže vzniknout výplň, o které by shader nevěděl.
Frame_Data :: struct {
    world_to_clip: matrix[4, 4]f32,
    // `bool` v NOSL má 4 bajty, proto `b32`.
    show_depth: b32,
}

Object_Data :: struct {
    model: matrix[4, 4]f32,
    verts: rawptr,
    frame: rawptr,
    color: [3]f32,
    texture_index: Texture_Id,
    sampler_index: Sampler_Id,
}

translate :: proc(t: [3]f32) -> matrix[4, 4]f32 {
    return {
        1, 0, 0, t.x,
        0, 1, 0, t.y,
        0, 0, 1, t.z,
        0, 0, 0, 1,
    }
}

scale :: proc(s: [3]f32) -> matrix[4, 4]f32 {
    return {
        s.x, 0, 0, 0,
        0, s.y, 0, 0,
        0, 0, s.z, 0,
        0, 0, 0, 1,
    }
}

// Otočení kolem osy x. Kladný úhel otáčí od osy y k ose z.
rotate_x :: proc(angle: f32) -> matrix[4, 4]f32 {
    c := math.cos(angle)
    s := math.sin(angle)
    return {
        1, 0, 0, 0,
        0, c, -s, 0,
        0, s, c, 0,
        0, 0, 0, 1,
    }
}

// Otočení kolem osy y. Kladný úhel otáčí od osy z k ose x.
rotate_y :: proc(angle: f32) -> matrix[4, 4]f32 {
    c := math.cos(angle)
    s := math.sin(angle)
    return {
        c, 0, s, 0,
        0, 1, 0, 0,
        -s, 0, c, 0,
        0, 0, 0, 1,
    }
}

// Perspektivní projekce z prostoru kamery (osa x doprava, y nahoru, kamera se dívá proti ose z) do clip space.
// Hloubka vyjde `near / vzdálenost`: 1 v blízké rovině, v nekonečnu 0.
perspective :: proc(fov_y, aspect, near: f32) -> matrix[4, 4]f32 {
    f := 1 / math.tan(fov_y / 2)
    return {
        f / aspect, 0, 0, 0,
        0, -f, 0, 0,
        0, 0, 0, near,
        0, 0, -1, 0,
    }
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

    window := sdl.CreateWindow("Into 3D", 1100, 600, {.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY})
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

    // 2. Tvary. Krychle má střed v počátku a hranu dlouhou 1, takže měřítko v matici modelu udává přímo rozměry
    // kvádru. Oba tvary leží v jedné alokaci, krychle na začátku.
    shapes := gpu.mem_alloc(Vertex, Cube_Vertex_Count + Floor_Vertex_Count, .GPU)
    defer gpu.mem_free(shapes)
    cube := gpu.subslice(shapes, 0, Cube_Vertex_Count)
    floor := gpu.subslice(shapes, Cube_Vertex_Count)

    staging := gpu.arena_create(1024 * 1024)

    shapes_staging := gpu.arena_alloc(&staging, Vertex, Cube_Vertex_Count + Floor_Vertex_Count)

    // Stěnu popisuje směr ven z krychle a směry doprava a nahoru, jak je vidí ten, kdo se na stěnu dívá zvenku.
    Cube_Face :: struct {
        out, right, up: [3]f32,
        brightness: f32,
    }
    cube_faces := [6]Cube_Face {
        {{1, 0, 0}, {0, 0, -1}, {0, 1, 0}, 0.6},
        {{-1, 0, 0}, {0, 0, 1}, {0, 1, 0}, 0.6},
        {{0, 1, 0}, {1, 0, 0}, {0, 0, -1}, 1},
        {{0, -1, 0}, {1, 0, 0}, {0, 0, 1}, 0.15},
        {{0, 0, 1}, {1, 0, 0}, {0, 1, 0}, 0.35},
        {{0, 0, -1}, {-1, 0, 0}, {0, 1, 0}, 0.35},
    }
    for face, i in cube_faces {
        bottom_left := Vertex{0.5 * (face.out - face.right - face.up), {0, 1}, face.brightness}
        bottom_right := Vertex{0.5 * (face.out + face.right - face.up), {1, 1}, face.brightness}
        top_right := Vertex{0.5 * (face.out + face.right + face.up), {1, 0}, face.brightness}
        top_left := Vertex{0.5 * (face.out - face.right + face.up), {0, 0}, face.brightness}
        // Při pohledu zvenku obíhají vrcholy proti směru hodinových ručiček.
        v := shapes_staging.cpu[i * 6:]
        v[0] = bottom_left
        v[1] = bottom_right
        v[2] = top_right
        v[3] = bottom_left
        v[4] = top_right
        v[5] = top_left
    }

    // Podlaha leží v rovině y = 0 a je vidět shora. Textura pokrývá 2 × 2 metry a má 2 × 2 políčka, políčko má tedy
    // hranu 1 metr.
    {
        h := f32(Floor_Half_Size)
        v := shapes_staging.cpu[Cube_Vertex_Count:]
        v[0] = {{-h, 0, h}, {0, h}, 1}
        v[1] = {{h, 0, h}, {h, h}, 1}
        v[2] = {{h, 0, -h}, {h, 0}, 1}
        v[3] = {{-h, 0, h}, {0, h}, 1}
        v[4] = {{h, 0, -h}, {h, 0}, 1}
        v[5] = {{-h, 0, -h}, {0, 0}, 1}
    }

    upload_cmd_buf := gpu.commands_begin(.Main)
    gpu.cmd_mem_copy(upload_cmd_buf, shapes, shapes_staging)

    // 3. Textury. Podlaha je šachovnice ze dvou odstínů šedé, bedna je světlý čtverec s tmavým okrajem, který se
    // v shaderu násobí barvou objektu.
    textures: [Texture_Id]gpu.Texture
    for &texture, id in textures {
        texels := gpu.arena_alloc(&staging, [4]u8, Texture_Size * Texture_Size)
        for y in 0 ..< Texture_Size {
            for x in 0 ..< Texture_Size {
                gray: u8
                switch id {
                case .Floor:
                    gray = (x / (Texture_Size / 2) + y / (Texture_Size / 2)) % 2 == 0 ? 190 : 90
                case .Crate:
                    edge_distance := min(x, y, Texture_Size - 1 - x, Texture_Size - 1 - y)
                    gray = edge_distance < Crate_Border ? 150 : 240
                }
                texels.cpu[y * Texture_Size + x] = {gray, gray, gray, 255}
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

    heap := gpu.descriptor_heap_create(texture_count = len(Texture_Id), sampler_count = len(Sampler_Id))
    defer gpu.descriptor_heap_destroy(heap)

    texture_descriptors: [Texture_Id]gpu.Texture_Descriptor
    for texture, id in textures {
        texture_descriptors[id] = gpu.texture_view_descriptor(texture, {})
    }
    gpu.descriptor_heap_set_textures(heap, 0, slice.enumerated_array(&texture_descriptors))

    // Anizotropní sampler smí pro jeden pixel přečíst až `max_anisotropy` míst textury. Kolik GPU dovolí nejvýš,
    // zjistíme z `gpu.device_limits`.
    samplers := [Sampler_Id]gpu.Sampler_Descriptor {
        .Trilinear = gpu.sampler_descriptor({}),
        .Anisotropic = gpu.sampler_descriptor(
            {max_anisotropy = min(Max_Anisotropy, gpu.device_limits().max_anisotropy)},
        ),
    }
    gpu.descriptor_heap_set_samplers(heap, 0, slice.enumerated_array(&samplers))

    gpu.semaphore_wait(upload_sem, 1)
    gpu.arena_destroy(&staging)

    // 4. Hloubkový buffer. Musí mít stejné rozměry jako obrázek swapchainu, proto ho vytváříme až ve smyčce.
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

    // Kamera: poloha a dva úhly. `yaw` otáčí kolem svislé osy (kladný doleva), `pitch` zvedá pohled nahoru.
    // S nulovými úhly se kamera dívá proti ose z.
    camera_pos := [3]f32{0, 1.7, 3}
    camera_yaw: f32
    camera_pitch := f32(-0.1)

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
                // V relativním režimu je kurzor skrytý, nezastaví se o okraj okna a události hlásí jen posun myši.
                if !sdl.SetWindowRelativeMouseMode(window, true) {
                    fmt.eprintfln("Cannot capture the mouse: %v", sdl.GetError())
                }
            case .MOUSE_MOTION:
                if sdl.GetWindowRelativeMouseMode(window) {
                    camera_yaw -= event.motion.xrel * Mouse_Sensitivity
                    camera_pitch -= event.motion.yrel * Mouse_Sensitivity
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
                    mode = .No_Depth_Buffer
                case sdl.K_3:
                    mode = .Front_Faces_Culled
                case sdl.K_4:
                    mode = .No_Anisotropic_Filtering
                case sdl.K_5:
                    mode = .Depth
                case sdl.K_SPACE:
                    if !event.key.repeat {
                        paused = !paused
                    }
                }
            }
        }

        if title_mode != mode {
            title := fmt.ctprintf("Into 3D - %v: %v (1-5, WASD, QE, arrows, mouse)", int(mode) + 1, Mode_Names[mode])
            sdl.SetWindowTitle(window, title)
            title_mode = mode
        }

        now := sdl.GetTicksNS()
        delta_time := f32(now - last_ticks) / 1e9
        last_ticks = now
        if !paused {
            anim_time += delta_time
        }

        // Pohyb kamery. Na rozdíl od událostí nás tu zajímá, které klávesy jsou právě teď stisknuté. Scancode je
        // poloha klávesy, takže ovládání funguje stejně na klávesnici QWERTY i QWERTZ.
        keys := sdl.GetKeyboardState(nil)
        key_axis :: proc(keys: [^]bool, negative, positive: sdl.Scancode) -> f32 {
            return f32(int(keys[positive])) - f32(int(keys[negative]))
        }
        camera_yaw += key_axis(keys, .RIGHT, .LEFT) * Camera_Turn_Speed * delta_time
        camera_pitch += key_axis(keys, .DOWN, .UP) * Camera_Turn_Speed * delta_time
        camera_pitch = clamp(camera_pitch, -Max_Pitch, Max_Pitch)

        // Směry pohybu jsou osy kamery převedené do světa. Směr má složku w rovnou 0. Kamera se dívá proti ose z,
        // takže dopředu znamená záporné z.
        camera_rotation := rotate_y(camera_yaw) * rotate_x(camera_pitch)
        move := (camera_rotation * [4]f32{key_axis(keys, .A, .D), 0, key_axis(keys, .W, .S), 0}).xyz
        move.y += key_axis(keys, .Q, .E)
        // Bez normalizace by byl šikmý pohyb rychlejší. Nulový vektor nechá `normalize0` nulový.
        camera_pos += linalg.normalize0(move) * Camera_Speed * delta_time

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

        // Po změně velikosti okna vytvoříme nový hloubkový buffer. Do starého může ještě kreslit předchozí snímek,
        // a tak před jeho uvolněním počkáme, až GPU všechno dokončí.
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

        // Matice view je inverzní k matici, která by kameru umístila do světa: `translate(camera_pos) *
        // rotate_y(camera_yaw) * rotate_x(camera_pitch)`. Opačné transformace v opačném pořadí.
        view := rotate_x(-camera_pitch) * rotate_y(-camera_yaw) * translate(-camera_pos)
        aspect := f32(swapchain_image.dimensions.x) / f32(swapchain_image.dimensions.y)
        frame_data := gpu.arena_alloc(frame_arena, Frame_Data)
        frame_data.cpu^ = {
            world_to_clip = perspective(Fov_Y, aspect, Near) * view,
            show_depth = mode == .Depth,
        }

        // 6. Scéna.
        Object :: struct {
            shape: gpu.slice_t(Vertex),
            model: matrix[4, 4]f32,
            color: [3]f32,
            texture: Texture_Id,
        }
        objects := make([dynamic]Object, context.temp_allocator)
        append(&objects, Object{floor, 1, {0.6, 0.65, 0.6}, .Floor})
        // Sloup a trám, který jím prochází a otáčí se v něm. Tyto dva kvádry se protínají.
        append(&objects, Object{cube, translate({1.5, 1.5, -3}) * scale({0.8, 3, 0.8}), {0.2, 0.4, 1}, .Crate})
        append(
            &objects,
            Object {
                cube,
                translate({1.5, 1.5, -3}) * rotate_y(anim_time * 0.5) * scale({3, 0.4, 0.4}),
                {1, 0.7, 0.1},
                .Crate,
            },
        )
        // Krychle ve vzduchu, která se otáčí kolem dvou os.
        append(
            &objects,
            Object {
                cube,
                translate({-1.5, 1.7, -2}) * rotate_y(anim_time * 0.7) * rotate_x(anim_time * 0.5),
                {1, 0.2, 0.15},
                .Crate,
            },
        )
        for i in 0 ..< Row_Cube_Count {
            z := -Row_Spacing * f32(i)
            append(&objects, Object{cube, translate({-Row_Offset, 0.5, z}), {0.3, 0.8, 0.3}, .Crate})
            append(&objects, Object{cube, translate({Row_Offset, 0.5, z}), {0.8, 0.4, 0.8}, .Crate})
        }

        cmd_buf := gpu.commands_begin(.Main)
        // Hloubkový buffer je jen jeden a předchozí snímek s ním ještě může pracovat, proto počkáme.
        gpu.cmd_barrier(cmd_buf, .All, .All, {.Depth_Stencil})
        gpu.cmd_set_desc_heap(cmd_buf, heap)
        gpu.cmd_begin_render_pass(
            cmd_buf,
            {
                color_attachments = {{texture = swapchain_image, clear_color = {0.25, 0.45, 0.75, 1}}},
                // Hloubka se na začátku vyplní první složkou `clear_color`, tady nulou, tedy nekonečnou vzdáleností.
                // Po skončení render passu ji nepotřebujeme, a tak se nemusí ukládat.
                depth_attachment = gpu.Render_Attachment{texture = depth_texture, store_op = .Dont_Care},
            },
        )
        gpu.cmd_set_shaders(cmd_buf, vert_shader, frag_shader)
        // Fragment projde, když je jeho hloubka větší než hloubka v bufferu, tedy když je blíž, a svou hloubku do
        // bufferu zapíše. Na začátku render passu je test hloubky vypnutý.
        if mode != .No_Depth_Buffer {
            gpu.cmd_set_depth_state(cmd_buf, {mode = {.Read, .Write}, compare = .Greater})
        }
        if mode == .Front_Faces_Culled {
            gpu.cmd_set_raster_state(cmd_buf, {cull_mode = .Cull_CCW})
        }
        for object in objects {
            obj := gpu.arena_alloc(frame_arena, Object_Data)
            obj.cpu^ = {
                model = object.model,
                verts = object.shape.gpu.ptr,
                frame = frame_data.gpu.ptr,
                color = object.color,
                texture_index = object.texture,
                sampler_index = mode == .No_Anisotropic_Filtering ? .Trilinear : .Anisotropic,
            }
            gpu.cmd_draw(cmd_buf, obj, obj, u32(gpu.slice_len(object.shape)))
        }
        gpu.cmd_end_render_pass(cmd_buf)
        gpu.cmd_add_signal_semaphore(cmd_buf, frame_sem, next_frame)
        gpu.queue_submit(.Main, {cmd_buf})

        gpu.swapchain_present(.Main, frame_sem, next_frame)
        next_frame += 1
    }

    gpu.wait_idle()
}

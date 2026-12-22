// Program ke kapitole 10: bazén, ve kterém vlnění vody počítají compute shadery. Po hladině krouží plovoucí koule
// a dělá vlny, další vznikají od kapek deště. Kamera se ovládá stejně jako v předchozích kapitolách. Když je myš
// zachycená, levé tlačítko hodí do vody kámen tam, kam se kamera dívá. Klávesa R zapíná a vypíná déšť, mezerník
// pozastaví simulaci. Klávesy 2 až 4 přepínají na chybnou simulaci a na zobrazení pomocných dat, klávesa 1 vrátí
// správný režim. Escape uvolní myš, a když je myš volná, program ukončí.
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

// Hladina má Grid_Size × Grid_Size bodů a compute shadery ji počítají po skupinách Group_Size × Group_Size vláken.
Grid_Size :: 256
Group_Size :: 8
#assert(Grid_Size % Group_Size == 0)

// Strana bazénu v metrech.
Pool_Size :: 10.0
Cell_Size :: Pool_Size / Grid_Size

// Simulace běží vždy stejně dlouhými kroky, nezávisle na tom, jak rychle se kreslí.
Step_Time :: 1.0 / 120.0
Max_Steps_Per_Frame :: 8
Wave_Speed :: 2.0
Damping :: 0.25
// S delším krokem nebo rychlejšími vlnami by se simulace rozkmitala do nekonečna, viz část 10.5.
#assert(Wave_Speed * Step_Time / Cell_Size < 0.7)

Ball_Radius :: 0.3
Ball_Orbit :: 2.8
Ball_Speed :: 0.55
// Zrychlení, které koule udělí vodě, v metrech za sekundu na druhou.
Ball_Force :: 19.0
Rain_Interval :: 0.35

Mode :: enum {
    Correct,
    // Simulace čte i zapisuje stejné pole.
    Single_Buffer,
    // Hladina ukazuje obsah textury, kterou zapsal compute shader.
    Surface_Texture,
    // Hladina ukazuje rozdělení na skupiny vláken.
    Groups,
}

Mode_Names := [Mode]string {
    .Correct = "Correct",
    .Single_Buffer = "Single Buffer (wrong)",
    .Surface_Texture = "Surface Texture",
    .Groups = "Thread Groups",
}

// Následující struktury musí odpovídat stejnojmenným strukturám v shaders/water.nosl, kde jsou i popsané.
Cell :: struct {
    height: f32,
    velocity: f32,
}

Push :: struct {
    pos: [2]f32,
    radius: f32,
    strength: f32,
}

Step_Data :: struct {
    src: rawptr,
    dst: rawptr,
    pushes: rawptr,
    push_count: u32,
    grid_size: u32,
    cell_size: f32,
    delta_time: f32,
    wave_speed: f32,
    damping: f32,
    reset: b32,
}

Surface_Data :: struct {
    cells: rawptr,
    grid_size: u32,
    cell_size: f32,
    surface: u32,
}

Frame_Data :: struct {
    world_to_clip: matrix[4, 4]f32,
    camera_pos: [3]f32,
    to_sun: [3]f32,
    cells: rawptr,
    grid_size: u32,
    cell_size: f32,
    surface: u32,
    surface_sampler: u32,
    view: u32,
}

Object_Data :: struct {
    model: matrix[4, 4]f32,
    color: [3]f32,
    float_cell: i32,
    verts: rawptr,
    frame: rawptr,
}

main :: proc() {
    // 1. Okno a GPU stejně jako v předchozích kapitolách.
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

    window := sdl.CreateWindow("Compute Shaders", 1100, 600, {.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY})
    if window == nil {
        fmt.panicf("SDL_CreateWindow failed: %v", sdl.GetError())
    }
    defer sdl.DestroyWindow(window)

    if !gpu.init() {
        panic("gpu.init failed")
    }
    defer gpu.cleanup()

    gpu.swapchain_create_from_sdl(window, Frames_In_Flight, .SDR_Linear)

    // 2. Shadery. U compute shaderu se zadává i velikost skupiny vláken.
    simulate_shader := gpu.shader_create_compute(
        #load("shaders/water.simulate.spv", []u32),
        Group_Size,
        Group_Size,
    )
    defer gpu.shader_destroy(simulate_shader)
    surface_shader := gpu.shader_create_compute(
        #load("shaders/water.build_surface.spv", []u32),
        Group_Size,
        Group_Size,
    )
    defer gpu.shader_destroy(surface_shader)

    water_vert_shader := gpu.shader_create(#load("shaders/water.water_vert.spv", []u32), .Vertex)
    defer gpu.shader_destroy(water_vert_shader)
    water_frag_shader := gpu.shader_create(#load("shaders/water.water_frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(water_frag_shader)
    object_vert_shader := gpu.shader_create(#load("shaders/water.object_vert.spv", []u32), .Vertex)
    defer gpu.shader_destroy(object_vert_shader)
    object_frag_shader := gpu.shader_create(#load("shaders/water.object_frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(object_frag_shader)

    // 3. Hladina ve dvou polích. V každém kroku se z jednoho čte a do druhého zapisuje, pak si role vymění. CPU do nich
    // nikdy nesahá, počáteční stav zapíše compute shader.
    cells: [2]gpu.slice_t(Cell)
    for &buffer in cells {
        buffer = gpu.mem_alloc(Cell, Grid_Size * Grid_Size, .GPU)
    }
    defer for buffer in cells {
        gpu.mem_free(buffer)
    }

    // 4. Textura se sklonem hladiny. Zapisuje do ní compute shader (`.Storage`) a čte z ní fragment shader
    // (`.Sampled`). Sklon může být i záporný, proto formát s desetinnými čísly.
    surface_texture := gpu.texture_alloc_and_create(
        {
            type = .D2,
            dimensions = {Grid_Size, Grid_Size, 1},
            format = .RGBA16_Float,
            usage = {.Sampled, .Storage},
        },
    )
    defer gpu.texture_free_and_destroy(surface_texture)

    // Textury pro čtení a pro zápis mají každá svou tabulku. Naše textura je v obou na indexu 0.
    heap := gpu.descriptor_heap_create(texture_count = 1, texture_rw_count = 1, sampler_count = 1)
    defer gpu.descriptor_heap_destroy(heap)
    gpu.descriptor_heap_set_textures(heap, 0, {gpu.texture_view_descriptor(surface_texture, {})})
    gpu.descriptor_heap_set_textures_rw(heap, 0, {gpu.texture_rw_view_descriptor(surface_texture, {})})
    gpu.descriptor_heap_set_samplers(
        heap,
        0,
        {gpu.sampler_descriptor({address_mode_u = .Clamp_To_Edge, address_mode_v = .Clamp_To_Edge})},
    )

    // 5. Sítě. Hladina má jen indexy, polohu vrcholu spočítá vertex shader z jeho čísla.
    staging := gpu.arena_create(4 * 1024 * 1024)
    upload_cmd_buf := gpu.commands_begin(.Main)

    cube := common.mesh_upload(upload_cmd_buf, &staging, common.make_cube())
    defer common.mesh_free(cube)
    sphere := common.mesh_upload(upload_cmd_buf, &staging, common.make_sphere(32))
    defer common.mesh_free(sphere)

    water_indices := gpu.mem_alloc(u32, (Grid_Size - 1) * (Grid_Size - 1) * 6, .GPU)
    defer gpu.mem_free(water_indices)
    water_indices_staging := gpu.arena_alloc(&staging, u32, len(water_indices.cpu))
    index_count := 0
    for z in 0 ..< u32(Grid_Size - 1) {
        for x in 0 ..< u32(Grid_Size - 1) {
            back_left := z * Grid_Size + x
            front_left := back_left + Grid_Size
            square := [6]u32 {
                front_left, front_left + 1, back_left + 1,
                front_left, back_left + 1, back_left,
            }
            copy(water_indices_staging.cpu[index_count:], square[:])
            index_count += len(square)
        }
    }
    gpu.cmd_mem_copy(upload_cmd_buf, water_indices, water_indices_staging)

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
        arena = gpu.arena_create(64 * 1024)
    }
    defer for &arena in frame_arenas {
        gpu.arena_destroy(&arena)
    }

    frame_sem := gpu.semaphore_create(0)
    defer gpu.semaphore_destroy(frame_sem)

    camera := common.Camera {
        pos = {0, 2.7, 5.6},
        pitch = -0.5,
    }

    swapchain_size: [2]i32
    mode := Mode.Correct
    title_mode: Maybe(Mode)
    paused := false
    raining := true
    last_ticks := sdl.GetTicksNS()
    next_frame := u64(1)

    // Index pole, ve kterém je nejnovější stav hladiny.
    current := 0
    reset := true
    // Čas, který uplynul, ale simulace ho ještě nedohnala.
    pending_time: f32
    sim_time: f32
    next_drop_time: f32
    ball_pos: [2]f32
    // Co strčí do hladiny v příštím kroku simulace.
    pushes := make([dynamic]Push)
    defer delete(pushes)

    // 6. Smyčka snímků.
    main_loop: for {
        free_all(context.temp_allocator)

        event: sdl.Event
        for sdl.PollEvent(&event) {
            #partial switch event.type {
            case .QUIT, .WINDOW_CLOSE_REQUESTED:
                break main_loop
            case .MOUSE_BUTTON_DOWN:
                if !sdl.GetWindowRelativeMouseMode(window) {
                    if !sdl.SetWindowRelativeMouseMode(window, true) {
                        fmt.eprintfln("Cannot capture the mouse: %v", sdl.GetError())
                    }
                } else if event.button.button == sdl.BUTTON_LEFT {
                    // Kámen dopadne tam, kde polopřímka z kamery ve směru pohledu protne rovinu y = 0.
                    rotation := common.rotate_y(camera.yaw) * common.rotate_x(camera.pitch)
                    dir := (rotation * [4]f32{0, 0, -1, 0}).xyz
                    hit := camera.pos - camera.pos.y / dir.y * dir
                    if dir.y * camera.pos.y < 0 && max(abs(hit.x), abs(hit.z)) < Pool_Size / 2 {
                        append(&pushes, Push{pos = hit.xz, radius = 0.25, strength = -4})
                    }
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
                    mode = .Single_Buffer
                case sdl.K_3:
                    mode = .Surface_Texture
                case sdl.K_4:
                    mode = .Groups
                case sdl.K_R:
                    if !event.key.repeat {
                        raining = !raining
                    }
                case sdl.K_SPACE:
                    if !event.key.repeat {
                        paused = !paused
                    }
                }
            }
        }

        if title_mode != mode {
            // Chybná simulace začíná i končí klidnou hladinou, aby se její stav nemíchal se správným.
            if title_mode == .Single_Buffer || mode == .Single_Buffer {
                reset = true
            }
            title := fmt.ctprintf(
                "Compute Shaders - %v: %v (1-4, R rain, Space pauses)",
                int(mode) + 1,
                Mode_Names[mode],
            )
            sdl.SetWindowTitle(window, title)
            title_mode = mode
        }

        now := sdl.GetTicksNS()
        delta_time := f32(now - last_ticks) / 1e9
        last_ticks = now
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

        // 7. Kolik kroků simulace má tento snímek provést. Když počítač nestíhá, simulace se raději zpomalí.
        if !paused {
            pending_time += delta_time
        }
        step_count := int(pending_time / Step_Time)
        pending_time -= f32(step_count) * Step_Time
        step_count = min(step_count, Max_Steps_Per_Frame)
        if reset {
            step_count = max(step_count, 1)
        }

        cmd_buf := gpu.commands_begin(.Main)
        gpu.cmd_set_desc_heap(cmd_buf, heap)

        // Předchozí snímek může z hladiny a textury ještě kreslit, zápis musí počkat.
        gpu.cmd_barrier(cmd_buf, .All, .Compute)

        // 8. Simulace. Každý krok čte výsledek předchozího, proto je za každým bariéra.
        gpu.cmd_set_compute_shader(cmd_buf, simulate_shader)
        for _ in 0 ..< step_count {
            sim_time += Step_Time

            // Koule tlačí do vody před sebou a za sebou ji nechává stoupat.
            angle := sim_time * Ball_Speed
            ball_pos = Ball_Orbit * [2]f32{math.cos(angle), math.sin(angle)}
            ball_dir := [2]f32{-math.sin(angle), math.cos(angle)}
            append(&pushes, Push{ball_pos + 0.5 * Ball_Radius * ball_dir, Ball_Radius, -Ball_Force * Step_Time})
            append(&pushes, Push{ball_pos - 0.5 * Ball_Radius * ball_dir, Ball_Radius, Ball_Force * Step_Time})
            if raining && sim_time >= next_drop_time {
                next_drop_time = sim_time + Rain_Interval
                pos := [2]f32{rand.float32_range(-0.5, 0.5), rand.float32_range(-0.5, 0.5)} * Pool_Size
                append(&pushes, Push{pos, 0.14, -3})
            }
            step_pushes := gpu.arena_alloc(frame_arena, Push, len(pushes))
            copy(step_pushes.cpu, pushes[:])

            next := mode == .Single_Buffer ? current : 1 - current
            step_data := gpu.arena_alloc(frame_arena, Step_Data)
            step_data.cpu^ = {
                src = cells[current].gpu.ptr,
                dst = cells[next].gpu.ptr,
                pushes = step_pushes.gpu.ptr,
                push_count = u32(len(pushes)),
                grid_size = Grid_Size,
                cell_size = Cell_Size,
                delta_time = Step_Time,
                wave_speed = Wave_Speed,
                damping = Damping,
                reset = b32(reset),
            }
            gpu.cmd_dispatch(cmd_buf, step_data, Grid_Size / Group_Size, Grid_Size / Group_Size)
            gpu.cmd_barrier(cmd_buf, .Compute, .Compute)

            current = next
            reset = false
            clear(&pushes)
        }

        // 9. Sklon hladiny do textury.
        surface_data := gpu.arena_alloc(frame_arena, Surface_Data)
        surface_data.cpu^ = {
            cells = cells[current].gpu.ptr,
            grid_size = Grid_Size,
            cell_size = Cell_Size,
            surface = 0,
        }
        gpu.cmd_set_compute_shader(cmd_buf, surface_shader)
        gpu.cmd_dispatch(cmd_buf, surface_data, Grid_Size / Group_Size, Grid_Size / Group_Size)
        // Výšky čte vertex shader, texturu fragment shader.
        gpu.cmd_barrier(cmd_buf, .Compute, .Vertex_Shader)
        gpu.cmd_barrier(cmd_buf, .Compute, .Fragment_Shader)

        // 10. Kreslení.
        aspect := f32(swapchain_image.dimensions.x) / f32(swapchain_image.dimensions.y)
        frame_data := gpu.arena_alloc(frame_arena, Frame_Data)
        frame_data.cpu^ = {
            world_to_clip = common.perspective(Fov_Y, aspect, Near) * common.camera_view(camera),
            camera_pos = camera.pos,
            to_sun = linalg.normalize([3]f32{-0.35, 0.45, -0.8}),
            cells = cells[current].gpu.ptr,
            grid_size = Grid_Size,
            cell_size = Cell_Size,
            surface = 0,
            surface_sampler = 0,
            view = mode == .Surface_Texture ? 1 : mode == .Groups ? 2 : 0,
        }

        gpu.cmd_barrier(cmd_buf, .All, .All, {.Depth_Stencil})
        gpu.cmd_begin_render_pass(
            cmd_buf,
            {
                color_attachments = {{texture = swapchain_image, clear_color = {0.55, 0.7, 0.85, 1}}},
                depth_attachment = gpu.Render_Attachment{texture = depth_texture, store_op = .Dont_Care},
            },
        )
        gpu.cmd_set_depth_state(cmd_buf, {mode = {.Read, .Write}, compare = .Greater})

        gpu.cmd_set_shaders(cmd_buf, water_vert_shader, water_frag_shader)
        gpu.cmd_draw_indexed(cmd_buf, frame_data, frame_data, water_indices)

        Object :: struct {
            mesh: common.Mesh,
            pos: [3]f32,
            size: [3]f32,
            color: [3]f32,
            floats: bool,
        }
        Wall :: 0.3
        Wall_Height :: 0.9
        // Stěny trochu přečnívají přes okraj hladiny, aby mezi nimi a vodou nebyla mezera.
        Wall_Pos :: Pool_Size / 2 + Wall / 2 - Cell_Size
        Wall_Y :: 0.25 - Wall_Height / 2
        objects := [?]Object {
            {sphere, {ball_pos.x, 0.05, ball_pos.y}, 2 * Ball_Radius, {0.8, 0.12, 0.05}, true},
            {cube, {-Wall_Pos, Wall_Y, 0}, {Wall, Wall_Height, Pool_Size + 2 * Wall}, {0.5, 0.45, 0.4}, false},
            {cube, {Wall_Pos, Wall_Y, 0}, {Wall, Wall_Height, Pool_Size + 2 * Wall}, {0.5, 0.45, 0.4}, false},
            {cube, {0, Wall_Y, -Wall_Pos}, {Pool_Size, Wall_Height, Wall}, {0.5, 0.45, 0.4}, false},
            {cube, {0, Wall_Y, Wall_Pos}, {Pool_Size, Wall_Height, Wall}, {0.5, 0.45, 0.4}, false},
        }
        gpu.cmd_set_shaders(cmd_buf, object_vert_shader, object_frag_shader)
        for object in objects {
            float_cell := i32(-1)
            if object.floats {
                // CPU výšku hladiny nezná, a tak shaderu řekne jen to, ze kterého bodu si ji má přečíst.
                cell_x := i32((object.pos.x + Pool_Size / 2) / Cell_Size)
                cell_z := i32((object.pos.z + Pool_Size / 2) / Cell_Size)
                float_cell = cell_z * Grid_Size + cell_x
            }
            obj := gpu.arena_alloc(frame_arena, Object_Data)
            obj.cpu^ = {
                model = common.translate(object.pos) * common.scale(object.size),
                color = object.color,
                float_cell = float_cell,
                verts = object.mesh.verts.gpu.ptr,
                frame = frame_data.gpu.ptr,
            }
            gpu.cmd_draw_indexed(cmd_buf, obj, frame_data, object.mesh.indices)
        }
        gpu.cmd_end_render_pass(cmd_buf)

        gpu.cmd_add_signal_semaphore(cmd_buf, frame_sem, next_frame)
        gpu.queue_submit(.Main, {cmd_buf})

        gpu.swapchain_present(.Main, frame_sem, next_frame)
        next_frame += 1
    }

    gpu.wait_idle()
}

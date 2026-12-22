// Program ke kapitole 14: fyzikálně založené osvětlení. Povrch popisuje barva, drsnost a kovovost, světlo přichází ze
// slunce, z lampy i z celého okolí a drobné nerovnosti přidávají normálové mapy. Kamera se ovládá stejně jako
// v předchozích kapitolách. Klávesa 1 ukáže celé osvětlení, 2 jen slunce a lampu, 3 jen okolí, 4 jen rozptýlené světlo
// a 5 jen zrcadlové. Klávesa N zapíná a vypíná normálové mapy. Mezerník pozastaví animaci. Escape uvolní myš, a když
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

Msaa_Samples :: 4

Sun_Map_Size :: 2048
Sun_Half_Size :: 8.0
Sun_Distance :: 12.0
Shadow_Offset_Texels :: 2.5

Lamp_Diameter :: 0.12

// Kolik verzí okolí s různým rozmazáním si připravíme. První je ostrá pro drsnost 0, poslední patří drsnosti 1.
Reflection_Count :: 6
// Strana stěny krychlové textury. Rozmazaným verzím stačí menší.
Reflection_Sizes := [Reflection_Count]u32{512, 256, 128, 64, 32, 32}
Diffuse_Environment_Size :: 32
Reflectance_Table_Size :: 64
Environment_Samples :: 1024

Texture_Size :: common.Texture_Size

Mode :: enum {
    Full,
    Lights,
    Environment,
    Diffuse,
    Specular,
}

Mode_Names := [Mode]string {
    .Full = "Full Lighting",
    .Lights = "Sun and Lamp Only",
    .Environment = "Environment Only",
    .Diffuse = "Diffuse Only",
    .Specular = "Specular Only",
}

Texture_Id :: enum u32 {
    White,
    Flat_Normal,
    Tiles_Color,
    Tiles_Normal,
    Tiles_Material,
    Paint_Color,
    Paint_Normal,
    Paint_Material,
    Hammered_Normal,
}

// Místa v tabulce textur za texturami scény.
Scene_Texture_Index :: u32(len(Texture_Id))
Sun_Map_Index :: Scene_Texture_Index + 1
Diffuse_Environment_Index :: Sun_Map_Index + 1
Reflectance_Table_Index :: Diffuse_Environment_Index + 1
Reflections_Index :: Reflectance_Table_Index + 1
Texture_Count :: Reflections_Index + Reflection_Count

Sampler_Id :: enum u32 {
    // Pro textury scény.
    Repeat,
    // Pro okolí a tabulku odrazivosti. Za okrajem opakuje krajní texel.
    Linear,
    // Pro obraz scény. Čte jediný texel.
    Nearest,
    // Pro stíny. Místo hloubky vrací výsledek porovnání.
    Shadow,
}

// Následující struktury musí odpovídat stejnojmenným strukturám v adresáři shaders/, kde jsou i popsané.
Bake_Data :: struct {
    forward: [3]f32,
    right: [3]f32,
    down: [3]f32,
    to_sun: [3]f32,
    roughness: f32,
    sample_count: u32,
}

Frame_Data :: struct {
    world_to_clip: matrix[4, 4]f32,
    world_to_sun: matrix[4, 4]f32,
    camera_pos: [3]f32,
    to_sun: [3]f32,
    sun_color: [3]f32,
    lamp_pos: [3]f32,
    lamp_color: [3]f32,
    reflections: rawptr,
    reflection_count: i32,
    diffuse_environment: u32,
    reflectance_table: u32,
    linear_sampler: Sampler_Id,
    shadow_map: u32,
    shadow_sampler: Sampler_Id,
    shadow_texel_uv: f32,
    shadow_offset: f32,
    lights_strength: f32,
    environment_strength: f32,
    diffuse_strength: f32,
    specular_strength: f32,
    use_normal_maps: b32,
}

Object_Data :: struct {
    model: matrix[4, 4]f32,
    normal_to_world: matrix[4, 4]f32,
    verts: rawptr,
    tangents: rawptr,
    frame: rawptr,
    base_color: [3]f32,
    roughness: f32,
    emission: [3]f32,
    metallic: f32,
    uv_scale: [2]f32,
    color_texture: Texture_Id,
    normal_texture: Texture_Id,
    material_texture: Texture_Id,
    sampler_index: Sampler_Id,
}

Background_Data :: struct {
    clip_to_direction: matrix[4, 4]f32,
    environment: u32,
    linear_sampler: Sampler_Id,
}

Shadow_Data :: struct {
    model_to_clip: matrix[4, 4]f32,
    verts: rawptr,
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
}

// Plynulý šum od 0 do 1, `cells` je počet políček na stranu textury. Na okrajích na sebe navazuje.
noise :: proc(x, y: int, cells: int, seed: u32) -> f32 {
    random :: proc(x, y: int, seed: u32) -> f32 {
        h := (u32(x) * 374761393) ~ (u32(y) * 668265263) ~ (seed * 2246822519)
        h = (h ~ (h >> 13)) * 1274126177
        return f32((h ~ (h >> 16)) & 0xffff) / 0xffff
    }
    cell_size := Texture_Size / cells
    cell_x, cell_y := x / cell_size, y / cell_size
    tx := math.smoothstep(f32(0), 1, f32(x % cell_size) / f32(cell_size))
    ty := math.smoothstep(f32(0), 1, f32(y % cell_size) / f32(cell_size))
    next_x, next_y := (cell_x + 1) % cells, (cell_y + 1) % cells
    top := math.lerp(random(cell_x, cell_y, seed), random(next_x, cell_y, seed), tx)
    bottom := math.lerp(random(cell_x, next_y, seed), random(next_x, next_y, seed), tx)
    return math.lerp(top, bottom, ty)
}

// Vyrobí normálovou mapu z výšek povrchu. Výšky jsou v texelech, uvolnit je musí volající.
make_normal_map :: proc(heights: []f32) -> common.Texture_Data {
    texels := make(common.Texture_Data, len(heights))
    for &texel, i in texels {
        x, y := i % Texture_Size, i / Texture_Size
        // Sousedé přes okraj leží na opačné straně, protože se textura opakuje.
        left := heights[y * Texture_Size + (x + Texture_Size - 1) % Texture_Size]
        right := heights[y * Texture_Size + (x + 1) % Texture_Size]
        up := heights[(y + Texture_Size - 1) % Texture_Size * Texture_Size + x]
        down := heights[(y + 1) % Texture_Size * Texture_Size + x]
        normal := linalg.normalize([3]f32{(left - right) / 2, (up - down) / 2, 1})
        encoded := linalg.round((normal * 0.5 + 0.5) * 255)
        texel = {u8(encoded.x), u8(encoded.y), u8(encoded.z), 255}
    }
    return texels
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

    window := sdl.CreateWindow("Intro to PBR", 1100, 600, {.VULKAN, .RESIZABLE, .HIGH_PIXEL_DENSITY})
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
    glass_shader := gpu.shader_create(#load("shaders/scene.glass_frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(glass_shader)

    background_vert_shader := gpu.shader_create(#load("shaders/scene.background_vert.spv", []u32), .Vertex)
    defer gpu.shader_destroy(background_vert_shader)
    background_frag_shader := gpu.shader_create(#load("shaders/scene.background_frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(background_frag_shader)

    shadow_vert_shader := gpu.shader_create(#load("shaders/shadow.vert.spv", []u32), .Vertex)
    defer gpu.shader_destroy(shadow_vert_shader)
    shadow_frag_shader := gpu.shader_create(#load("shaders/shadow.frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(shadow_frag_shader)

    fullscreen_vert_shader := gpu.shader_create(#load("shaders/post.fullscreen_vert.spv", []u32), .Vertex)
    defer gpu.shader_destroy(fullscreen_vert_shader)
    tone_map_shader := gpu.shader_create(#load("shaders/post.tone_map_frag.spv", []u32), .Fragment)
    defer gpu.shader_destroy(tone_map_shader)

    to_sun := linalg.normalize([3]f32{-0.6, 0.7, 0.4})

    // 2. Sítě. Ke každé spočítáme tangenty a uložíme je do vlastního pole, struktura vrcholu se tak nemění.
    staging := gpu.arena_create(8 * 1024 * 1024)
    setup_cmd_buf := gpu.commands_begin(.Main)

    mesh_data := [Mesh_Id]common.Mesh_Data {
        .Floor = common.make_floor(50),
        .Cube = common.make_cube(),
        .Sphere = common.make_sphere(64),
        .Teapot = common.parse_obj(#load("../07_meshes/assets/teapot.obj", string)),
    }
    meshes: [Mesh_Id]common.Mesh
    mesh_tangents: [Mesh_Id]gpu.slice_t([4]f32)
    for data, id in mesh_data {
        // Směry rostoucího u a v, sečtené ze všech trojúhelníků kolem vrcholu.
        u_axes := make([][3]f32, len(data.verts))
        defer delete(u_axes)
        v_axes := make([][3]f32, len(data.verts))
        defer delete(v_axes)
        for i := 0; i < len(data.indices); i += 3 {
            triangle := data.indices[i:i + 3]
            a, b, c := data.verts[triangle[0]], data.verts[triangle[1]], data.verts[triangle[2]]
            edge_b, edge_c := b.pos - a.pos, c.pos - a.pos
            uv_b, uv_c := b.uv - a.uv, c.uv - a.uv
            // Dvojnásobek plochy trojúhelníku v textuře. Nulu má trojúhelník, na který připadá jediná čára textury.
            uv_area := uv_b.x * uv_c.y - uv_c.x * uv_b.y
            if uv_area == 0 {
                continue
            }
            u_axis := linalg.normalize0((edge_b * uv_c.y - edge_c * uv_b.y) / uv_area)
            v_axis := linalg.normalize0((edge_c * uv_b.x - edge_b * uv_c.x) / uv_area)
            for vertex_index in triangle {
                u_axes[vertex_index] += u_axis
                v_axes[vertex_index] += v_axis
            }
        }

        tangents_staging := gpu.arena_alloc(&staging, [4]f32, len(data.verts))
        for vertex, i in data.verts {
            // Tangenta musí být kolmá na normálu, odečteme proto tu část, která míří podél ní.
            tangent := u_axes[i] - linalg.dot(u_axes[i], vertex.normal) * vertex.normal
            if linalg.length2(tangent) < 1e-6 {
                // Textura tu žádný směr neurčuje, vyhoví kterýkoli kolmý.
                helper := abs(vertex.normal.x) < 0.9 ? [3]f32{1, 0, 0} : [3]f32{0, 1, 0}
                tangent = linalg.cross(vertex.normal, helper)
            }
            tangent = linalg.normalize(tangent)
            side := f32(linalg.dot(linalg.cross(vertex.normal, tangent), v_axes[i]) < 0 ? -1 : 1)
            tangents_staging.cpu[i] = {tangent.x, tangent.y, tangent.z, side}
        }
        mesh_tangents[id] = gpu.mem_alloc([4]f32, len(data.verts), .GPU)
        gpu.cmd_mem_copy(setup_cmd_buf, mesh_tangents[id], tangents_staging)
        meshes[id] = common.mesh_upload(setup_cmd_buf, &staging, data)
    }
    defer for id in Mesh_Id {
        gpu.mem_free(mesh_tangents[id])
        common.mesh_free(meshes[id])
    }

    // 3. Textury materiálů. V mapě materiálu je v zelené složce drsnost a v modré kovovost.
    texture_data: [Texture_Id]common.Texture_Data
    for id in ([?]Texture_Id{.Flat_Normal, .Tiles_Color, .Tiles_Material, .Paint_Color, .Paint_Material}) {
        texture_data[id] = make(common.Texture_Data, Texture_Size * Texture_Size)
    }
    texture_data[.White] = common.make_white_texture()
    slice.fill(texture_data[.Flat_Normal], [4]u8{128, 128, 255, 255})

    heights := make([]f32, Texture_Size * Texture_Size)
    // Kamenná dlažba, čtyři dlaždice se spárami.
    for &height, i in heights {
        x, y := i % Texture_Size, i / Texture_Size
        Tile :: Texture_Size / 2
        tile := x / Tile + 2 * (y / Tile)
        edge_distance := f32(min(x % Tile, y % Tile, Tile - 1 - x % Tile, Tile - 1 - y % Tile))
        // 0 ve spáře, 1 na dlaždici.
        surface := math.smoothstep(f32(1), 5, edge_distance)
        grain := noise(x, y, 64, 1)
        stain := noise(x, y, 8, 2)
        height = 3 * surface + 0.5 * grain + 1.5 * noise(x, y, 16, 3)
        tile_shades := [4]f32{0.5, 0.4, 0.44, 0.54}
        shade := math.lerp(f32(0.22), tile_shades[tile] - 0.06 * grain - 0.08 * stain, surface)
        texture_data[.Tiles_Color][i] = {u8(255 * shade), u8(250 * shade), u8(238 * shade), 255}
        // Ohlazený kámen, místy víc a místy méně.
        roughness := math.lerp(f32(0.95), 0.3 + 0.35 * stain, surface)
        texture_data[.Tiles_Material][i] = {255, u8(255 * roughness), 0, 255}
    }
    texture_data[.Tiles_Normal] = make_normal_map(heights)

    // Natřená ocelová bedna s vyvýšeným rámem. Na hranách a v náhodných skvrnách je barva odřená až na kov.
    for &height, i in heights {
        x, y := i % Texture_Size, i / Texture_Size
        edge_distance := f32(min(x, y, Texture_Size - 1 - x, Texture_Size - 1 - y))
        frame_height := 4 * math.smoothstep(f32(30), 24, edge_distance)
        frame_edge := math.smoothstep(f32(7), 0, abs(edge_distance - 25))
        block_edge := math.smoothstep(f32(12), 0, edge_distance)
        wear := 0.55 * noise(x, y, 32, 4) + 0.45 * noise(x, y, 8, 5) + 0.3 * max(frame_edge, block_edge)
        // 0 je holý kov, 1 nátěr.
        paint := math.smoothstep(f32(0.76), 0.7, wear)
        height = frame_height + 1.2 * paint
        if paint > 0.5 {
            texture_data[.Paint_Color][i] = {30, 95, 150, 255}
        } else {
            texture_data[.Paint_Color][i] = {196, 192, 186, 255}
        }
        roughness := math.lerp(0.25 + 0.3 * noise(x, y, 64, 6), 0.4, paint)
        texture_data[.Paint_Material][i] = {255, u8(255 * roughness), paint > 0.5 ? 0 : 255, 255}
    }
    texture_data[.Paint_Normal] = make_normal_map(heights)

    // Tepaný kov, plynulé důlky.
    for &height, i in heights {
        x, y := i % Texture_Size, i / Texture_Size
        height = 10 * noise(x, y, 8, 7)
    }
    texture_data[.Hammered_Normal] = make_normal_map(heights)
    delete(heights)

    textures: [Texture_Id]gpu.Texture
    for data, id in texture_data {
        // V sRGB jsou jen barvy.
        is_color := id == .White || id == .Tiles_Color || id == .Paint_Color
        textures[id] = common.texture_upload(setup_cmd_buf, &staging, data, is_color ? .RGBA8_SRGB : .RGBA8_Unorm)
    }
    defer for texture in textures {
        gpu.texture_free_and_destroy(texture)
    }
    gpu.cmd_barrier(setup_cmd_buf, .Transfer, .All)

    // 4. Okolí. Každou stěnu každé krychlové textury nakreslíme zvlášť.
    bake_vert_shader := gpu.shader_create(#load("shaders/environment.fullscreen_vert.spv", []u32), .Vertex)
    reflection_shader := gpu.shader_create(#load("shaders/environment.reflection_frag.spv", []u32), .Fragment)
    diffuse_shader := gpu.shader_create(#load("shaders/environment.diffuse_frag.spv", []u32), .Fragment)
    reflectance_shader := gpu.shader_create(#load("shaders/environment.reflectance_frag.spv", []u32), .Fragment)

    // Verze pro odrazy a za nimi jedna pro rozptýlené světlo.
    environment_maps: [Reflection_Count + 1]gpu.Texture
    for &environment_map, map_index in environment_maps {
        is_reflection := map_index < Reflection_Count
        size := is_reflection ? Reflection_Sizes[map_index] : Diffuse_Environment_Size
        environment_map = gpu.texture_alloc_and_create(
            {
                type = .Cube,
                dimensions = {size, size, 1},
                layer_count = 6,
                format = .RGBA16_Float,
                usage = {.Color_Attachment, .Sampled},
            },
        )
        // Pořadí a natočení stěn určuje Vulkan: +x, -x, +y, -y, +z, -z.
        Face :: struct {
            forward, right, down: [3]f32,
        }
        faces := [6]Face {
            {{1, 0, 0}, {0, 0, -1}, {0, -1, 0}},
            {{-1, 0, 0}, {0, 0, 1}, {0, -1, 0}},
            {{0, 1, 0}, {1, 0, 0}, {0, 0, 1}},
            {{0, -1, 0}, {1, 0, 0}, {0, 0, -1}},
            {{0, 0, 1}, {1, 0, 0}, {0, -1, 0}},
            {{0, 0, -1}, {-1, 0, 0}, {0, -1, 0}},
        }
        for face, face_index in faces {
            bake_data := gpu.arena_alloc(&staging, Bake_Data)
            bake_data.cpu^ = {
                forward = face.forward,
                right = face.right,
                down = face.down,
                to_sun = to_sun,
                roughness = f32(map_index) / (Reflection_Count - 1),
                sample_count = Environment_Samples,
            }
            attachment := gpu.Render_Attachment {
                texture = environment_map,
                view = {type = .D2, base_layer = u16(face_index), layer_count = 1},
                load_op = .Dont_Care,
            }
            gpu.cmd_begin_render_pass(setup_cmd_buf, {color_attachments = {attachment}})
            gpu.cmd_set_shaders(setup_cmd_buf, bake_vert_shader, is_reflection ? reflection_shader : diffuse_shader)
            gpu.cmd_draw(setup_cmd_buf, gpu.null, bake_data, 3)
            gpu.cmd_end_render_pass(setup_cmd_buf)
        }
    }
    defer for environment_map in environment_maps {
        gpu.texture_free_and_destroy(environment_map)
    }

    // Tabulka odrazivosti na okolí nezávisí, popisuje jen povrch.
    reflectance_table := gpu.texture_alloc_and_create(
        {
            type = .D2,
            dimensions = {Reflectance_Table_Size, Reflectance_Table_Size, 1},
            format = .RGBA16_Float,
            usage = {.Color_Attachment, .Sampled},
        },
    )
    defer gpu.texture_free_and_destroy(reflectance_table)
    table_data := gpu.arena_alloc(&staging, Bake_Data)
    table_data.cpu^ = {
        sample_count = Environment_Samples,
    }
    gpu.cmd_begin_render_pass(
        setup_cmd_buf,
        {color_attachments = {{texture = reflectance_table, load_op = .Dont_Care}}},
    )
    gpu.cmd_set_shaders(setup_cmd_buf, bake_vert_shader, reflectance_shader)
    gpu.cmd_draw(setup_cmd_buf, gpu.null, table_data, 3)
    gpu.cmd_end_render_pass(setup_cmd_buf)
    gpu.cmd_barrier(setup_cmd_buf, .Raster_Color_Out, .Fragment_Shader)

    // Čísla textur s odrazy pro shader, za běhu se nemění.
    reflection_indices := gpu.mem_alloc(u32, Reflection_Count)
    defer gpu.mem_free(reflection_indices)
    for i in 0 ..< u32(Reflection_Count) {
        reflection_indices.cpu[i] = Reflections_Index + i
    }

    setup_sem := gpu.semaphore_create(0)
    defer gpu.semaphore_destroy(setup_sem)
    gpu.cmd_add_signal_semaphore(setup_cmd_buf, setup_sem, 1)
    gpu.queue_submit(.Main, {setup_cmd_buf})

    heap := gpu.descriptor_heap_create(texture_count = Texture_Count, sampler_count = len(Sampler_Id))
    defer gpu.descriptor_heap_destroy(heap)

    texture_descriptors: [Texture_Id]gpu.Texture_Descriptor
    for texture, id in textures {
        texture_descriptors[id] = gpu.texture_view_descriptor(texture, {})
    }
    gpu.descriptor_heap_set_textures(heap, 0, slice.enumerated_array(&texture_descriptors))
    reflection_descriptors: [Reflection_Count]gpu.Texture_Descriptor
    for &descriptor, i in reflection_descriptors {
        descriptor = gpu.texture_view_descriptor(environment_maps[i], {})
    }
    gpu.descriptor_heap_set_textures(heap, Reflections_Index, reflection_descriptors[:])
    gpu.descriptor_heap_set_textures(
        heap,
        Diffuse_Environment_Index,
        {
            gpu.texture_view_descriptor(environment_maps[Reflection_Count], {}),
            gpu.texture_view_descriptor(reflectance_table, {}),
        },
    )
    samplers := [Sampler_Id]gpu.Sampler_Descriptor {
        .Repeat = gpu.sampler_descriptor({max_anisotropy = min(Max_Anisotropy, gpu.device_limits().max_anisotropy)}),
        .Linear = gpu.sampler_descriptor({address_mode_u = .Clamp_To_Edge, address_mode_v = .Clamp_To_Edge}),
        .Nearest = gpu.sampler_descriptor({min_filter = .Nearest, mag_filter = .Nearest}),
        .Shadow = gpu.sampler_descriptor(
            {address_mode_u = .Clamp_To_Edge, address_mode_v = .Clamp_To_Edge, compare_op = .Greater_Equal},
        ),
    }
    gpu.descriptor_heap_set_samplers(heap, 0, slice.enumerated_array(&samplers))

    gpu.semaphore_wait(setup_sem, 1)
    gpu.arena_destroy(&staging)
    gpu.shader_destroy(bake_vert_shader)
    gpu.shader_destroy(reflection_shader)
    gpu.shader_destroy(diffuse_shader)
    gpu.shader_destroy(reflectance_shader)

    // 5. Stínová mapa a textury velké jako okno stejně jako v kapitole 13.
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
        pos = {0, 2.3, 3.9},
        pitch = -0.36,
    }

    swapchain_size: [2]i32
    mode := Mode.Full
    use_normal_maps := true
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
                    mode = .Full
                case sdl.K_2:
                    mode = .Lights
                case sdl.K_3:
                    mode = .Environment
                case sdl.K_4:
                    mode = .Diffuse
                case sdl.K_5:
                    mode = .Specular
                case sdl.K_N:
                    if !event.key.repeat {
                        use_normal_maps = !use_normal_maps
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
                "Intro to PBR - %v (1-5), Normal Maps: %v (N)",
                Mode_Names[mode],
                use_normal_maps ? "On" : "Off",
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
        // 6. Světla. Slunce s pohledem pro stínovou mapu a lampa, která krouží nad scénou a stíny nevrhá.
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
        projection := common.perspective(Fov_Y, aspect, Near)
        world_to_clip := projection * common.camera_view(camera)

        lamp_pos := [3]f32{2.4 * math.sin(anim_time * 0.5), 1.5, 0.3 + 0.9 * math.cos(anim_time * 0.5)}
        lamp_color := [3]f32{5, 2.2, 0.7}
        frame_data := gpu.arena_alloc(frame_arena, Frame_Data)
        frame_data.cpu^ = {
            world_to_clip = world_to_clip,
            world_to_sun = world_to_sun,
            camera_pos = camera.pos,
            to_sun = to_sun,
            sun_color = {2.5, 2.1, 1.6},
            lamp_pos = lamp_pos,
            lamp_color = lamp_color,
            reflections = reflection_indices.gpu.ptr,
            reflection_count = Reflection_Count,
            diffuse_environment = Diffuse_Environment_Index,
            reflectance_table = Reflectance_Table_Index,
            linear_sampler = .Linear,
            shadow_map = Sun_Map_Index,
            shadow_sampler = .Shadow,
            shadow_texel_uv = 1.0 / Sun_Map_Size,
            shadow_offset = Shadow_Offset_Texels * 2 * Sun_Half_Size / Sun_Map_Size,
            lights_strength = mode == .Environment ? 0 : 1,
            environment_strength = mode == .Lights ? 0 : 1,
            diffuse_strength = mode == .Specular ? 0 : 1,
            specular_strength = mode == .Diffuse ? 0 : 1,
            use_normal_maps = b32(use_normal_maps),
        }

        // 7. Objekty.
        Material :: struct {
            base_color: [3]f32,
            roughness: f32,
            metallic: f32,
            color_texture: Texture_Id,
            normal_texture: Texture_Id,
            material_texture: Texture_Id,
            uv_scale: [2]f32,
        }
        // Materiál bez textur. Bílá textura při násobení nic nezmění.
        plain :: proc(base_color: [3]f32, roughness, metallic: f32) -> Material {
            return {base_color, roughness, metallic, .White, .Flat_Normal, .White, 1}
        }
        Object :: struct {
            mesh: Mesh_Id,
            model: matrix[4, 4]f32,
            material: Material,
            emission: [3]f32,
        }
        gold := [3]f32{1, 0.77, 0.34}
        copper := [3]f32{0.95, 0.64, 0.54}

        objects := make([dynamic]Object, context.temp_allocator)
        append(&objects, Object{.Floor, 1, {1, 1, 1, .Tiles_Color, .Tiles_Normal, .Tiles_Material, 1}, 0})
        // Dvě řady koulí, drsnost roste zleva doprava. Vpředu červený plast, vzadu na stupni zlato.
        step_model := common.translate({0, 0.4, -2.9}) * common.scale({7.6, 0.8, 1.2})
        append(&objects, Object{.Cube, step_model, plain({0.35, 0.33, 0.3}, 0.8, 0), 0})
        for i in 0 ..< 6 {
            x := f32(i) * 1.2 - 3
            roughness := f32(i) / 5
            front_model := common.translate({x, 0.5, -1.4})
            append(&objects, Object{.Sphere, front_model, plain({0.7, 0.05, 0.04}, roughness, 0), 0})
            back_model := common.translate({x, 1.3, -2.9})
            append(&objects, Object{.Sphere, back_model, plain(gold, roughness, 1), 0})
        }
        crate_model := common.translate({-2.2, 0.5, 0.6}) * common.rotate_y(anim_time * 0.1 - 0.6)
        append(&objects, Object{.Cube, crate_model, {1, 1, 1, .Paint_Color, .Paint_Normal, .Paint_Material, 1}, 0})
        hammered_model := common.translate({-0.6, 0.45, 0.8}) * common.rotate_y(anim_time * 0.3) * common.scale(0.9)
        hammered_copper := Material{copper, 0.25, 1, .White, .Hammered_Normal, .White, {4, 2}}
        append(&objects, Object{.Sphere, hammered_model, hammered_copper, 0})
        teapot_model := common.translate({2.2, 0, 0.5}) * common.rotate_y(anim_time * 0.3) * common.scale(1.3)
        append(&objects, Object{.Teapot, teapot_model, plain({0.85, 0.83, 0.76}, 0.15, 0), 0})
        // Jas povrchu lampy: světlo ve vzdálenosti 1 metr vydělené plochou, kterou z té dálky vidíme.
        lamp_radius := f32(Lamp_Diameter / 2)
        lamp_model := common.translate(lamp_pos) * common.scale(Lamp_Diameter)
        lamp_emission := lamp_color / (math.PI * lamp_radius * lamp_radius)
        append(&objects, Object{.Sphere, lamp_model, plain(0, 1, 0), lamp_emission})
        // Skleněná koule musí být poslední, kreslí se s mícháním.
        glass_model := common.translate({0.7, 0.45, 0.8}) * common.scale(0.9)
        append(&objects, Object{.Sphere, glass_model, plain(0, 0, 0), 0})
        glass_index := len(objects) - 1

        cmd_buf := gpu.commands_begin(.Main)
        // Stínovou mapu i textury velké jako okno má program jen jednou, předchozí snímek je může ještě používat.
        gpu.cmd_barrier(cmd_buf, .All, .All)
        gpu.cmd_set_desc_heap(cmd_buf, heap)

        // 8. Stínová mapa. Sklo a lampa stín nevrhají.
        // no_gfx nastavuje míchání barev jen v průchodech s barevným attachmentem, ale validační vrstvy ho chtějí vždy.
        gpu.cmd_set_blend_state(cmd_buf, {color_write_mask = gpu.Color_Components_All})
        gpu.cmd_begin_render_pass(cmd_buf, {depth_attachment = gpu.Render_Attachment{texture = sun_map}})
        gpu.cmd_set_shaders(cmd_buf, shadow_vert_shader, shadow_frag_shader)
        gpu.cmd_set_depth_state(cmd_buf, {mode = {.Read, .Write}, compare = .Greater})
        for object, i in objects {
            if i == glass_index || object.emission != 0 {
                continue
            }
            mesh := meshes[object.mesh]
            shadow_data := gpu.arena_alloc(frame_arena, Shadow_Data)
            shadow_data.cpu^ = {
                model_to_clip = world_to_sun * object.model,
                verts = mesh.verts.gpu.ptr,
            }
            gpu.cmd_draw_indexed(cmd_buf, shadow_data, gpu.null, mesh.indices)
        }
        gpu.cmd_end_render_pass(cmd_buf)
        gpu.cmd_barrier(cmd_buf, .All, .Fragment_Shader)

        // 9. Scéna do textury `scene_texture`. Obrazovku celou zakryje obloha, mazat barvu tedy není potřeba.
        scene_attachment := gpu.Render_Attachment {
            texture = msaa_color,
            load_op = .Dont_Care,
            store_op = .Resolve,
            resolve_texture = scene_texture,
        }
        gpu.cmd_begin_render_pass(
            cmd_buf,
            {
                color_attachments = {scene_attachment},
                depth_attachment = gpu.Render_Attachment{texture = depth_texture, store_op = .Dont_Care},
            },
        )
        gpu.cmd_set_shaders(cmd_buf, vert_shader, opaque_shader)
        gpu.cmd_set_depth_state(cmd_buf, {mode = {.Read, .Write}, compare = .Greater})
        for object, i in objects {
            mesh := meshes[object.mesh]
            material := object.material
            object_data := gpu.arena_alloc(frame_arena, Object_Data)
            object_data.cpu^ = {
                model = object.model,
                normal_to_world = linalg.transpose(linalg.inverse(object.model)),
                verts = mesh.verts.gpu.ptr,
                tangents = mesh_tangents[object.mesh].gpu.ptr,
                frame = frame_data.gpu.ptr,
                base_color = material.base_color,
                roughness = material.roughness,
                emission = object.emission,
                metallic = material.metallic,
                uv_scale = material.uv_scale,
                color_texture = material.color_texture,
                normal_texture = material.normal_texture,
                material_texture = material.material_texture,
                sampler_index = .Repeat,
            }
            if i != glass_index {
                gpu.cmd_draw_indexed(cmd_buf, object_data, object_data, mesh.indices)
                continue
            }

            // 9a. Obloha po všech neprůhledných objektech a před sklem. Má hloubku 0 jako smazaný hloubkový buffer.
            background_data := gpu.arena_alloc(frame_arena, Background_Data)
            background_data.cpu^ = {
                clip_to_direction = linalg.inverse(projection * common.camera_view({0, camera.yaw, camera.pitch})),
                environment = Reflections_Index,
                linear_sampler = .Linear,
            }
            gpu.cmd_set_shaders(cmd_buf, background_vert_shader, background_frag_shader)
            gpu.cmd_set_depth_state(cmd_buf, {mode = {.Read}, compare = .Greater_Equal})
            gpu.cmd_set_raster_state(cmd_buf, {cull_mode = .None})
            gpu.cmd_draw(cmd_buf, background_data, background_data, 3)

            // 9b. Sklo s předem vynásobenou alfou. Nejdřív odvrácená strana koule, potom přivrácená.
            gpu.cmd_set_shaders(cmd_buf, vert_shader, glass_shader)
            gpu.cmd_set_depth_state(cmd_buf, {mode = {.Read}, compare = .Greater})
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
            for cull_mode in ([?]gpu.Cull_Mode{.Cull_CCW, .Cull_CW}) {
                gpu.cmd_set_raster_state(cmd_buf, {cull_mode = cull_mode})
                gpu.cmd_draw_indexed(cmd_buf, object_data, object_data, mesh.indices)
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

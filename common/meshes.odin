package common

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"

import "../third_party/no_gfx/gpu"

// Sítě z kapitoly 7.

// Stejnou strukturu musí mít i shadery, které síť kreslí.
Vertex :: struct {
    pos: [3]f32,
    normal: [3]f32,
    uv: [2]f32,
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

// Čtverec v rovině y = 0 se středem v počátku, který míří nahoru. UV se zvětší o 1 na každé 2 metry.
make_floor :: proc(half_size: f32) -> (mesh: Mesh_Data) {
    h := half_size
    append(&mesh.verts, Vertex{{-h, 0, h}, {0, 1, 0}, {0, h}})
    append(&mesh.verts, Vertex{{h, 0, h}, {0, 1, 0}, {h, h}})
    append(&mesh.verts, Vertex{{h, 0, -h}, {0, 1, 0}, {h, 0}})
    append(&mesh.verts, Vertex{{-h, 0, -h}, {0, 1, 0}, {0, 0}})
    append(&mesh.indices, 0, 1, 2, 0, 2, 3)
    return mesh
}

// Krychle s hranou 1 a středem v počátku.
make_cube :: proc() -> (mesh: Mesh_Data) {
    Face :: struct {
        out, right, up: [3]f32,
    }
    faces := [6]Face {
        {{1, 0, 0}, {0, 0, -1}, {0, 1, 0}},
        {{-1, 0, 0}, {0, 0, 1}, {0, 1, 0}},
        {{0, 1, 0}, {1, 0, 0}, {0, 0, -1}},
        {{0, -1, 0}, {1, 0, 0}, {0, 0, 1}},
        {{0, 0, 1}, {1, 0, 0}, {0, 1, 0}},
        {{0, 0, -1}, {-1, 0, 0}, {0, 1, 0}},
    }
    for face in faces {
        base := u32(len(mesh.verts))
        append(&mesh.verts, Vertex{0.5 * (face.out - face.right - face.up), face.out, {0, 1}})
        append(&mesh.verts, Vertex{0.5 * (face.out + face.right - face.up), face.out, {1, 1}})
        append(&mesh.verts, Vertex{0.5 * (face.out + face.right + face.up), face.out, {1, 0}})
        append(&mesh.verts, Vertex{0.5 * (face.out - face.right + face.up), face.out, {0, 0}})
        append(&mesh.indices, base, base + 1, base + 2, base, base + 2, base + 3)
    }
    return mesh
}

// Koule o průměru 1 se středem v počátku. Kolem osy y má `segments` dílků, mezi póly polovinu.
make_sphere :: proc(segments: int) -> (mesh: Mesh_Data) {
    rings := segments / 2
    for ring in 0 ..= rings {
        for segment in 0 ..= segments {
            u := f32(segment) / f32(segments)
            v := f32(ring) / f32(rings)
            // `theta` je úhel od severního pólu, `phi` úhel kolem osy y od osy z k ose x.
            theta := v * math.PI
            phi := u * math.TAU
            normal := [3]f32{math.sin(theta) * math.sin(phi), math.cos(theta), math.sin(theta) * math.cos(phi)}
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
    return mesh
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

// Zapíše do `cmd_buf` kopii sítě do paměti GPU a data v paměti CPU uvolní. Arénu `staging` smí volající zrušit, až GPU
// kopii dokončí. Před kreslením je potřeba bariéra `.Transfer` → `.All`.
mesh_upload :: proc(cmd_buf: gpu.Command_Buffer, staging: ^gpu.Arena, data: Mesh_Data) -> Mesh {
    mesh := Mesh {
        verts = gpu.mem_alloc(Vertex, len(data.verts), .GPU),
        indices = gpu.mem_alloc(u32, len(data.indices), .GPU),
    }
    verts_staging := gpu.arena_alloc(staging, Vertex, len(data.verts))
    copy(verts_staging.cpu, data.verts[:])
    gpu.cmd_mem_copy(cmd_buf, mesh.verts, verts_staging)

    indices_staging := gpu.arena_alloc(staging, u32, len(data.indices))
    copy(indices_staging.cpu, data.indices[:])
    gpu.cmd_mem_copy(cmd_buf, mesh.indices, indices_staging)

    delete(data.verts)
    delete(data.indices)
    return mesh
}

mesh_free :: proc(mesh: Mesh) {
    gpu.mem_free(mesh.verts)
    gpu.mem_free(mesh.indices)
}

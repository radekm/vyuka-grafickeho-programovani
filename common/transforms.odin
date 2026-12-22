// Kód, který používá víc příkladů. Každá část je podrobně vysvětlená v kapitole, kde se objevila poprvé.
package common

import "core:math"

// Matice 4 × 4 z kapitoly 6.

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

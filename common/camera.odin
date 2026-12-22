package common

import "core:math"
import "core:math/linalg"

import sdl "vendor:sdl3"

Camera_Speed :: 4.0
Camera_Turn_Speed :: 1.5
// Úhel, o který se kamera otočí při pohybu myši o jeden bod.
Mouse_Sensitivity :: 0.002
// Kamera se smí podívat skoro kolmo nahoru a dolů, ale nesmí se překlopit.
Max_Pitch :: 89.0 * math.RAD_PER_DEG

// Létající kamera z kapitoly 6. `yaw` otáčí kolem svislé osy (kladný doleva), `pitch` zvedá pohled nahoru. S nulovými
// úhly se kamera dívá proti ose z.
Camera :: struct {
    pos: [3]f32,
    yaw: f32,
    pitch: f32,
}

// Pohne kamerou podle klávesnice a myši, volá se jednou za snímek po zpracování událostí. Myš kamerou otáčí, jen když
// je okno v relativním režimu.
camera_update :: proc(camera: ^Camera, window: ^sdl.Window, delta_time: f32) {
    // Funkce vrátí posun myši od svého minulého volání. Voláme ji pokaždé, aby se posun nehromadil, když je myš volná.
    mouse: [2]f32
    _ = sdl.GetRelativeMouseState(&mouse.x, &mouse.y)
    if sdl.GetWindowRelativeMouseMode(window) {
        camera.yaw -= mouse.x * Mouse_Sensitivity
        camera.pitch -= mouse.y * Mouse_Sensitivity
    }

    keys := sdl.GetKeyboardState(nil)
    key_axis :: proc(keys: [^]bool, negative, positive: sdl.Scancode) -> f32 {
        return f32(int(keys[positive])) - f32(int(keys[negative]))
    }
    camera.yaw += key_axis(keys, .RIGHT, .LEFT) * Camera_Turn_Speed * delta_time
    camera.pitch += key_axis(keys, .DOWN, .UP) * Camera_Turn_Speed * delta_time
    camera.pitch = clamp(camera.pitch, -Max_Pitch, Max_Pitch)

    // Směry pohybu jsou osy kamery převedené do světa.
    rotation := rotate_y(camera.yaw) * rotate_x(camera.pitch)
    move := (rotation * [4]f32{key_axis(keys, .A, .D), 0, key_axis(keys, .W, .S), 0}).xyz
    move.y += key_axis(keys, .Q, .E)
    camera.pos += linalg.normalize0(move) * Camera_Speed * delta_time
}

// Matice view, tedy převod ze světa do prostoru kamery.
camera_view :: proc(camera: Camera) -> matrix[4, 4]f32 {
    return rotate_x(-camera.pitch) * rotate_y(-camera.yaw) * translate(-camera.pos)
}

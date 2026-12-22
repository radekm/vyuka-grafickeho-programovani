package common

import "../third_party/no_gfx/gpu"

// Textury scény z kapitoly 8. Každá z nich se barví barvou objektu, a proto jsou skoro bezbarvé.

Texture_Size :: 256
Mip_Count :: 9

// Čtvercový obrázek o straně Texture_Size v paměti CPU. Obrázky z tohoto souboru mají složky v sRGB.
Texture_Data :: [][4]u8

// Šachovnice se dvěma políčky na každou stranu.
make_floor_texture :: proc() -> Texture_Data {
    texels := make(Texture_Data, Texture_Size * Texture_Size)
    for &texel, i in texels {
        x, y := i % Texture_Size, i / Texture_Size
        texel = (x / (Texture_Size / 2) + y / (Texture_Size / 2)) % 2 == 0 ? 190 : 90
        texel.a = 255
    }
    return texels
}

// Stěna bedny s tmavším rámem.
make_crate_texture :: proc() -> Texture_Data {
    texels := make(Texture_Data, Texture_Size * Texture_Size)
    for &texel, i in texels {
        x, y := i % Texture_Size, i / Texture_Size
        edge_distance := min(x, y, Texture_Size - 1 - x, Texture_Size - 1 - y)
        texel = edge_distance < 16 ? 150 : 240
        texel.a = 255
    }
    return texels
}

// Tělo konvice používá dolní polovinu textury, ostatní části horní. Na těle je pás se špičkami nahoru.
make_teapot_texture :: proc() -> Texture_Data {
    texels := make(Texture_Data, Texture_Size * Texture_Size)
    for &texel, i in texels {
        x, y := i % Texture_Size, i / Texture_Size
        spike_height := 32 - 2 * abs(x % 32 - 16)
        texel = y >= 192 - spike_height && y < 208 ? {40, 90, 170, 255} : {245, 240, 225, 255}
    }
    return texels
}

make_white_texture :: proc() -> Texture_Data {
    texels := make(Texture_Data, Texture_Size * Texture_Size)
    for &texel in texels {
        texel = 255
    }
    return texels
}

// Vytvoří texturu na GPU, zapíše do `cmd_buf` nahrání obrázku i výpočet mipmap a data v paměti CPU uvolní. Arénu
// `staging` smí volající zrušit, až GPU příkazy dokončí. Před kreslením je potřeba bariéra `.Transfer` → `.All`.
// Textury, které neobsahují barvy, potřebují formát `.RGBA8_Unorm`.
texture_upload :: proc(
    cmd_buf: gpu.Command_Buffer,
    staging: ^gpu.Arena,
    data: Texture_Data,
    format := gpu.Texture_Format.RGBA8_SRGB,
) -> gpu.Texture {
    texture := gpu.texture_alloc_and_create(
        {
            type = .D2,
            dimensions = {Texture_Size, Texture_Size, 1},
            mip_count = Mip_Count,
            format = format,
            usage = {.Sampled, .Transfer_Src},
        },
    )
    texels := gpu.arena_alloc(staging, [4]u8, len(data))
    copy(texels.cpu, data)
    gpu.cmd_copy_to_texture(cmd_buf, texture, texels)
    gpu.cmd_barrier(cmd_buf, .Transfer, .Transfer)
    gpu.cmd_generate_mipmaps(cmd_buf, texture)

    delete(data)
    return texture
}

package render

import "core:math"

// Perceptual color helpers: sRGB <-> linear light, OKLab, CIELab, and dithering.

RGB :: struct {
	r, g, b: u8,
}

OKLab :: struct {
	l, a, b: f32,
}

CIELab :: struct {
	l, a, b: f32,
}

LAB_DIST_SCALE :: 1_000_000
CIE_DIST_SCALE :: 100.0

SRGB_LINEAR_LUT_SIZE :: 4096

@(private)
srgb_to_linear_lut: [256]f32

@(private)
linear_to_srgb_lut: [SRGB_LINEAR_LUT_SIZE + 1]u8

@(private)
srgb_decode_exact :: proc "contextless" (v: f32) -> f32 {
	if v <= 0.04045 {
		return v / 12.92
	}
	return math.pow_f32((v + 0.055) / 1.055, 2.4)
}

@(private)
srgb_encode_exact :: proc "contextless" (v: f32) -> f32 {
	if v <= 0.0031308 {
		return 12.92 * v
	}
	return 1.055 * math.pow_f32(v, 1.0 / 2.4) - 0.055
}

@(init)
init_color_math_luts :: proc "contextless" () {
	for i in 0 ..< 256 {
		srgb_to_linear_lut[i] = srgb_decode_exact(f32(i) / 255.0)
	}
	for i in 0 ..< SRGB_LINEAR_LUT_SIZE + 1 {
		v := srgb_encode_exact(f32(i) / f32(SRGB_LINEAR_LUT_SIZE))
		enc := clamp(v * 255.0 + 0.5, 0.0, 255.0)
		linear_to_srgb_lut[i] = u8(enc)
	}
}

@(private)
srgb_to_linear :: proc(c: u8) -> f32 {
	return srgb_to_linear_lut[c]
}

@(private)
linear_to_srgb :: proc(v: f32) -> u8 {
	if v <= 0.0 {
		return 0
	}
	if v >= 1.0 {
		return 255
	}
	idx := int(v * f32(SRGB_LINEAR_LUT_SIZE) + 0.5)
	return linear_to_srgb_lut[idx]
}

rgb_to_linear :: proc(c: RGB) -> [3]f32 {
	return {srgb_to_linear(c.r), srgb_to_linear(c.g), srgb_to_linear(c.b)}
}

rgb_from_linear :: proc(r, g, b: f32) -> RGB {
	return RGB{linear_to_srgb(r), linear_to_srgb(g), linear_to_srgb(b)}
}

oklab_from_linear :: proc "contextless" (r, g, b: f32) -> OKLab {
	l := math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
	m := math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
	s := math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)

	return OKLab{
		l = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
		a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
		b = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
	}
}

@(private)
cie_f :: proc "contextless" (t: f32) -> f32 {
	if t > 0.008856 {
		return math.cbrt(t)
	}
	return (903.3 * t + 16.0) / 116.0
}

cie_lab_from_linear :: proc "contextless" (r, g, b: f32) -> CIELab {
	x := (0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047
	y := 0.2126729 * r + 0.7151522 * g + 0.0721750 * b
	z := (0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883
	fx := cie_f(x)
	fy := cie_f(y)
	fz := cie_f(z)
	return CIELab{
		l = 116.0 * fy - 16.0,
		a = 500.0 * (fx - fy),
		b = 200.0 * (fy - fz),
	}
}

// Used during @(init) before the LUTs are guaranteed to be ready.
rgb_to_cie_lab_exact :: proc "contextless" (c: RGB) -> CIELab {
	r := srgb_decode_exact(f32(c.r) / 255.0)
	g := srgb_decode_exact(f32(c.g) / 255.0)
	b := srgb_decode_exact(f32(c.b) / 255.0)
	return cie_lab_from_linear(r, g, b)
}

rgb_to_cie_lab :: proc(c: RGB) -> CIELab {
	lin := rgb_to_linear(c)
	return cie_lab_from_linear(lin[0], lin[1], lin[2])
}

cie_lab_distance_sq :: proc(a, b: CIELab) -> f32 {
	dl := a.l - b.l
	da := a.a - b.a
	db := a.b - b.b
	return dl * dl + da * da + db * db
}

cie_dist2_int :: proc(a, b: CIELab) -> int {
	return int(cie_lab_distance_sq(a, b) * CIE_DIST_SCALE + 0.5)
}

// Used during @(init) before the LUTs are guaranteed to be ready.
rgb_to_oklab_exact :: proc "contextless" (c: RGB) -> OKLab {
	r := srgb_decode_exact(f32(c.r) / 255.0)
	g := srgb_decode_exact(f32(c.g) / 255.0)
	b := srgb_decode_exact(f32(c.b) / 255.0)
	return oklab_from_linear(r, g, b)
}

rgb_to_oklab :: proc(c: RGB) -> OKLab {
	lin := rgb_to_linear(c)
	return oklab_from_linear(lin[0], lin[1], lin[2])
}

oklab_distance_sq :: proc(a, b: OKLab) -> f32 {
	dl := a.l - b.l
	da := a.a - b.a
	db := a.b - b.b
	return dl * dl + da * da + db * db
}

lab_dist2_int :: proc(a, b: OKLab) -> int {
	return int(oklab_distance_sq(a, b) * LAB_DIST_SCALE)
}

lab_chroma :: proc(c: OKLab) -> f32 {
	return math.sqrt(c.a * c.a + c.b * c.b)
}

// -----------------------------------------------------------------------------
// Ordered dithering (Bayer 4x4)
// -----------------------------------------------------------------------------

BAYER_4X4 := [4][4]int{
	{0, 8, 2, 10},
	{12, 4, 14, 6},
	{3, 11, 1, 9},
	{15, 7, 13, 5},
}

BAYER_DITHER_STRENGTH :: f32(0.04)
CHROMA_PENALTY_THRESHOLD :: f32(0.02)

// Toggled by the diagnostic comparison mode.
dither_enabled := false

bayer_dither :: proc(cell_x, cell_y: int) -> OKLab {
	if !dither_enabled {
		return {}
	}

	x := cell_x & 3
	y := cell_y & 3
	b0 := (f32(BAYER_4X4[y][x]) + 0.5) / 16.0 - 0.5
	b1 := (f32(BAYER_4X4[(y + 1) & 3][(x + 2) & 3]) + 0.5) / 16.0 - 0.5
	b2 := (f32(BAYER_4X4[(y + 2) & 3][(x + 1) & 3]) + 0.5) / 16.0 - 0.5

	return OKLab{
		l = b0 * BAYER_DITHER_STRENGTH,
		a = b1 * BAYER_DITHER_STRENGTH * 0.5,
		b = b2 * BAYER_DITHER_STRENGTH * 0.5,
	}
}

// -----------------------------------------------------------------------------
// Cell color with cached perceptual and linear-light representations
// -----------------------------------------------------------------------------

Cell_Color :: struct {
	rgb:       RGB,
	lin:       [3]f32,
	lab:       OKLab,
	cie:       CIELab,
	chroma:    f32,
	chromatic: bool,
}

make_cell_color :: proc(c: RGB) -> Cell_Color {
	lin := rgb_to_linear(c)
	lab := oklab_from_linear(lin[0], lin[1], lin[2])
	chroma := lab_chroma(lab)
	return Cell_Color{
		rgb       = c,
		lin       = lin,
		lab       = lab,
		cie       = cie_lab_from_linear(lin[0], lin[1], lin[2]),
		chroma    = chroma,
		chromatic = chroma > CHROMA_PENALTY_THRESHOLD,
	}
}

cell_color_from_linear_sum :: proc(sum: [3]f32, count: int) -> (rgb: RGB, lab: OKLab) {
	if count <= 0 {
		return {}, {}
	}
	inv := 1.0 / f32(count)
	r := sum[0] * inv
	g := sum[1] * inv
	b := sum[2] * inv
	return rgb_from_linear(r, g, b), oklab_from_linear(r, g, b)
}

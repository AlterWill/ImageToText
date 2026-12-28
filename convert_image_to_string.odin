package main

import "core:fmt"
import "core:image"
import "core:strings"

Cell_Color_Algorithm :: enum {
	Two_Means,     // basic 2-means, default
	Kmeans_PP,     // k-means++ init, 5 iterations
	Otsu,          // Otsu luminance threshold
	Median_MAD,    // median color + MAD outliers
	Outlier,       // distance-from-average (good for line art)
	Luminance_split,
	Spatial,       // color + subpixel position clustering
	Gradient,      // edge/gradient-aware foreground
	Adaptive,      // picks solid/k-means++ based on cell spread
}

active_cell_color_algorithm: Cell_Color_Algorithm = .Two_Means

parse_cell_color_algorithm :: proc(s: string) -> (Cell_Color_Algorithm, bool) {
	lower := strings.to_lower(s, context.temp_allocator)
	switch lower {
	case "two_means", "two-means", "twomeans", "2means", "2-means", "two":
		return .Two_Means, true
	case "kmeans_pp", "kmeans++", "k-means++", "kmeanspp", "kpp", "kmeans":
		return .Kmeans_PP, true
	case "otsu", "otsu_threshold", "otsu-threshold":
		return .Otsu, true
	case "median_mad", "median-mad", "median", "mad":
		return .Median_MAD, true
	case "outlier", "distance", "edge", "avg_distance", "average_distance":
		return .Outlier, true
	case "luminance_split", "luminance", "lum", "luma", "brightness", "threshold":
		return .Luminance_split, true
	case "spatial", "spatial_cluster", "spatial_clustering":
		return .Spatial, true
	case "gradient", "gradient_aware", "edges", "edge_aware":
		return .Gradient, true
	case "adaptive", "auto":
		return .Adaptive, true
	}
	return .Two_Means, false
}

convertImageToTextRGBABlock :: proc(img: ^image.Image) -> string {
	builder := strings.builder_make()
	//defer strings.builder_destroy(&builder)

	pixels := img.pixels
	cell: RGB

	for i: int = 0; i < len(pixels); i += img.channels {
		cell.r = pixels[i]
		cell.g = pixels[i + 1]
		cell.b = pixels[i + 2]

		write_bg_rgb(&builder, cell)
		strings.write_string(&builder, " ")
		write_reset(&builder)

		if i % img.width * img.channels == 0 {
			strings.write_string(&builder, "\n")
		}
	}

	// maybe making a allocation here
	return strings.to_string(builder)
}

convertImageToTextRGBAHalfBlock :: proc(img: ^image.Image) -> string {
	builder := strings.builder_make()

	for y := 0; y < img.height; y += 2 {
		for x := 0; x < img.width; x += 1 {
			top := pixel_at(img, x, y)
			bottom := pixel_at(img, x, y + 1) // returns black if out of bounds

			write_fg_bg_rgb(&builder, bottom, top)
			strings.write_string(&builder, "▄")
			write_reset(&builder)
		}
		strings.write_byte(&builder, '\n')
	}

	return strings.to_string(builder)
}

// Returns the RGB color at pixel (x, y). Out-of-bounds returns black.
// Coordinates are int because image dimensions are int (u8 only covers 0..255).
pixel_at :: proc(img: ^image.Image, x, y: int) -> RGB {
	if img == nil || x < 0 || y < 0 || x >= img.width || y >= img.height {
		return {}
	}
	if img.channels < 1 {
		return {}
	}

	idx := (y * img.width + x) * img.channels
	p := img.pixels

	switch img.channels {
	case 1:
		v := p[idx]
		return RGB{v, v, v}
	case 2:
		v := p[idx]
		return RGB{v, v, v}
	case 3:
		return RGB{p[idx], p[idx + 1], p[idx + 2]}
	case 4:
		return RGB{p[idx], p[idx + 1], p[idx + 2]}
	}
	return {}
}

@(private)
cell_luminance :: proc(p: RGB) -> int {
	return (int(p.r) * 77 + int(p.g) * 150 + int(p.b) * 29) >> 8
}

@(private)
cell_dist2 :: proc(a, b: RGB) -> int {
	dr := int(a.r) - int(b.r)
	dg := int(a.g) - int(b.g)
	db := int(a.b) - int(b.b)
	return dr * dr + dg * dg + db * db
}

@(private)
cell_all_mask :: proc(count: int) -> u16 {
	return u16((1 << uint(count)) - 1)
}

@(private)
cell_average_color :: proc(cell: []RGB, count: int) -> RGB {
	sum_r, sum_g, sum_b := 0, 0, 0
	for i in 0 ..< count {
		p := cell[i]
		sum_r += int(p.r)
		sum_g += int(p.g)
		sum_b += int(p.b)
	}
	return RGB{u8(sum_r / count), u8(sum_g / count), u8(sum_b / count)}
}

@(private)
cell_colors_from_mask :: proc(cell: []RGB, count: int, mask: u16) -> (fg, bg: RGB) {
	on_r, on_g, on_b, on_count := 0, 0, 0, 0
	off_r, off_g, off_b, off_count := 0, 0, 0, 0

	for i in 0 ..< count {
		p := cell[i]
		if (mask & (u16(1) << uint(i))) != 0 {
			on_r += int(p.r)
			on_g += int(p.g)
			on_b += int(p.b)
			on_count += 1
		} else {
			off_r += int(p.r)
			off_g += int(p.g)
			off_b += int(p.b)
			off_count += 1
		}
	}

	if on_count > 0 {
		fg = RGB{u8(on_r / on_count), u8(on_g / on_count), u8(on_b / on_count)}
	}
	if off_count > 0 {
		bg = RGB{u8(off_r / off_count), u8(off_g / off_count), u8(off_b / off_count)}
	}
	if on_count == 0 {
		fg = bg
	}
	if off_count == 0 {
		bg = fg
	}
	return
}

// Averages the two color groups for a mask, preferring the minority group as fg.
@(private)
cell_colors_mask_result :: proc(cell: []RGB, count: int, on_mask: u16) -> (fg, bg: RGB, mask: u16) {
	on_count := 0
	for i in 0 ..< count {
		if (on_mask & (u16(1) << uint(i))) != 0 {
			on_count += 1
		}
	}

	mask = on_mask
	if on_count > count - on_count {
		mask = cell_all_mask(count) ~ mask
	}
	fg, bg = cell_colors_from_mask(cell, count, mask)
	return
}

@(private)
median_int_small :: proc(values: [8]int, count: int) -> int {
	n := min(count, 8)
	a := values
	for i in 1 ..< n {
		v := a[i]
		j := i - 1
		for j >= 0 && a[j] > v {
			a[j + 1] = a[j]
			j -= 1
		}
		a[j + 1] = v
	}
	if n <= 0 {
		return 0
	}
	if n % 2 == 1 {
		return a[n / 2]
	}
	return (a[n / 2 - 1] + a[n / 2]) / 2
}

@(private)
cell_median_color :: proc(cell: []RGB, count: int) -> RGB {
	n := min(count, 8)
	rvals, gvals, bvals: [8]int
	for i in 0 ..< n {
		p := cell[i]
		rvals[i] = int(p.r)
		gvals[i] = int(p.g)
		bvals[i] = int(p.b)
	}
	return RGB{
		u8(median_int_small(rvals, n)),
		u8(median_int_small(gvals, n)),
		u8(median_int_small(bvals, n)),
	}
}

// K-means++ (improved seeding + more iterations).
cell_colors_kmeans_pp :: proc(cell: []RGB, count: int) -> (fg, bg: RGB, mask: u16) {
	if count <= 0 {
		return
	}
	if count == 1 {
		return cell[0], cell[0], 1
	}

	// Deterministic hash from cell contents so results are reproducible.
	hash: u32 = 2166136261
	for i in 0 ..< count {
		p := cell[i]
		hash = (hash ~ u32(p.r)) * 16777619
		hash = (hash ~ u32(p.g)) * 16777619
		hash = (hash ~ u32(p.b)) * 16777619
	}

	first := int(hash % u32(count))

	// Pick second seed with probability proportional to squared distance.
	weights: [8]int
	n := min(count, 8)
	total_weight := 0
	for i in 0 ..< n {
		w := cell_dist2(cell[i], cell[first])
		weights[i] = w
		total_weight += w
	}
	if total_weight == 0 {
		return cell_colors_luminance_split(cell, count)
	}

	rng := hash * 1664525 + 1013904223
	target := int(rng % u32(total_weight))
	second := first
	acc := 0
	for i in 0 ..< n {
		acc += weights[i]
		if acc > target {
			second = i
			break
		}
	}
	if second == first && count > 1 {
		second = (first + 1) % count
	}

	// Run 5 k-means iterations from the k-means++ seeds.
	fg = cell[first]
	bg = cell[second]
	prev_fg, prev_bg := fg, bg
	prev_mask: u16
	have_prev := false
	on_count, off_count := 0, 0
	iterations := 5

	for _ in 0 ..< iterations {
		on_r, on_g, on_b := 0, 0, 0
		off_r, off_g, off_b := 0, 0, 0
		on_count, off_count = 0, 0
		m: u16

		for i in 0 ..< count {
			p := cell[i]
			if cell_dist2(p, fg) <= cell_dist2(p, bg) {
				m |= u16(1) << uint(i)
				on_r += int(p.r)
				on_g += int(p.g)
				on_b += int(p.b)
				on_count += 1
			} else {
				off_r += int(p.r)
				off_g += int(p.g)
				off_b += int(p.b)
				off_count += 1
			}
		}

		if on_count == 0 || off_count == 0 {
			if !have_prev {
				return cell_colors_luminance_split(cell, count)
			}
			return prev_fg, prev_bg, prev_mask
		}

		new_fg := RGB{u8(on_r / on_count), u8(on_g / on_count), u8(on_b / on_count)}
		new_bg := RGB{u8(off_r / off_count), u8(off_g / off_count), u8(off_b / off_count)}

		prev_fg, prev_bg, prev_mask = new_fg, new_bg, m
		have_prev = true
		fg, bg, mask = new_fg, new_bg, m
	}

	if on_count > off_count {
		fg, bg = bg, fg
		mask = cell_all_mask(count) ~ mask
	}
	return fg, bg, mask
}

// Otsu's method: choose the luminance threshold that maximizes between-class variance.
cell_colors_otsu :: proc(cell: []RGB, count: int) -> (fg, bg: RGB, mask: u16) {
	if count <= 0 {
		return
	}
	if count == 1 {
		return cell[0], cell[0], 1
	}

	hist: [256]int
	sum_all := 0
	for i in 0 ..< count {
		l := cell_luminance(cell[i]) & 0xFF
		hist[l] += 1
		sum_all += l
	}

	w_bg, sum_bg := 0, 0
	best_variance := f64(-1)
	best_t := -1

	for t in 0 ..< 256 {
		w_bg += hist[t]
		sum_bg += t * hist[t]
		if w_bg == 0 {
			continue
		}
		w_fg := count - w_bg
		if w_fg == 0 {
			break
		}

		mean_bg := f64(sum_bg) / f64(w_bg)
		mean_fg := f64(sum_all - sum_bg) / f64(w_fg)
		diff := mean_bg - mean_fg
		variance := f64(w_bg) * f64(w_fg) * diff * diff

		if variance > best_variance {
			best_variance = variance
			best_t = t
		}
	}

	if best_t < 0 {
		return cell_colors_luminance_split(cell, count)
	}

	on_mask: u16
	for i in 0 ..< count {
		if cell_luminance(cell[i]) > best_t {
			on_mask |= u16(1) << uint(i)
		}
	}
	return cell_colors_mask_result(cell, count, on_mask)
}

// Median color + MAD: robust outlier detection that resists being pulled by outliers.
cell_colors_median_mad :: proc(cell: []RGB, count: int) -> (fg, bg: RGB, mask: u16) {
	if count <= 0 {
		return
	}
	if count == 1 {
		return cell[0], cell[0], 1
	}

	n := min(count, 8)
	median := cell_median_color(cell, count)

	dists: [8]int
	for i in 0 ..< n {
		dists[i] = cell_dist2(cell[i], median)
	}
	med_dist := median_int_small(dists, n)

	devs: [8]int
	for i in 0 ..< n {
		d := dists[i] - med_dist
		if d < 0 {
			d = -d
		}
		devs[i] = d
	}
	mad := median_int_small(devs, n)
	threshold := med_dist + 3 * mad

	on_mask: u16
	for i in 0 ..< n {
		if dists[i] > threshold && dists[i] > 0 {
			on_mask |= u16(1) << uint(i)
		}
	}
	return cell_colors_mask_result(cell, count, on_mask)
}

SPATIAL_LAMBDA :: 1024

@(private)
spatial_cost :: proc(p: RGB, x, y: int, c: RGB, cx, cy: int) -> int {
	dx := x - cx
	dy := y - cy
	return cell_dist2(p, c) + SPATIAL_LAMBDA * (dx * dx + dy * dy)
}

// Spatial clustering: RGB distance + subpixel position distance.
cell_colors_spatial :: proc(cell: []RGB, count: int, cell_w, cell_h: int) -> (fg, bg: RGB, mask: u16) {
	if count <= 0 || cell_w <= 0 || cell_h <= 0 {
		return
	}
	if count == 1 {
		return cell[0], cell[0], 1
	}

	a := 0
	for i in 1 ..< count {
		if cell_luminance(cell[i]) < cell_luminance(cell[a]) {
			a = i
		}
	}
	b := 0
	best := -1
	for i in 0 ..< count {
		d := cell_dist2(cell[a], cell[i])
		if d > best {
			best = d
			b = i
		}
	}

	fg, bg = cell[a], cell[b]
	fx, fy := a % cell_w, a / cell_w
	bx, by := b % cell_w, b / cell_w

	prev_fg, prev_bg := fg, bg
	prev_mask: u16
	have_prev := false
	on_count, off_count := 0, 0

	for _ in 0 ..< 3 {
		on_r, on_g, on_b := 0, 0, 0
		off_r, off_g, off_b := 0, 0, 0
		on_x, on_y := 0, 0
		off_x, off_y := 0, 0
		on_count, off_count = 0, 0
		m: u16

		for i in 0 ..< count {
			x := i % cell_w
			y := i / cell_w
			p := cell[i]

			da := spatial_cost(p, x, y, fg, fx, fy)
			db := spatial_cost(p, x, y, bg, bx, by)

			if da <= db {
				m |= u16(1) << uint(i)
				on_r += int(p.r)
				on_g += int(p.g)
				on_b += int(p.b)
				on_x += x
				on_y += y
				on_count += 1
			} else {
				off_r += int(p.r)
				off_g += int(p.g)
				off_b += int(p.b)
				off_x += x
				off_y += y
				off_count += 1
			}
		}

		if on_count == 0 || off_count == 0 {
			if !have_prev {
				return cell_colors_luminance_split(cell, count)
			}
			return prev_fg, prev_bg, prev_mask
		}

		new_fg := RGB{u8(on_r / on_count), u8(on_g / on_count), u8(on_b / on_count)}
		new_bg := RGB{u8(off_r / off_count), u8(off_g / off_count), u8(off_b / off_count)}

		prev_fg, prev_bg, prev_mask = new_fg, new_bg, m
		have_prev = true
		fg, bg, mask = new_fg, new_bg, m
		fx, fy = on_x / on_count, on_y / on_count
		bx, by = off_x / off_count, off_y / off_count
	}

	if on_count > off_count {
		fg, bg = bg, fg
		mask = cell_all_mask(count) ~ mask
	}
	return fg, bg, mask
}

// Gradient-aware: pixels with stronger local color differences become foreground.
cell_colors_gradient :: proc(cell: []RGB, count: int, cell_w, cell_h: int) -> (fg, bg: RGB, mask: u16) {
	if count <= 0 || cell_w <= 0 || cell_h <= 0 {
		return
	}
	if count == 1 {
		return cell[0], cell[0], 1
	}

	n := min(count, 8)
	grads: [8]int
	total := 0
	for i in 0 ..< n {
		x := i % cell_w
		y := i / cell_w
		p := cell[i]
		g := 0
		if x > 0 {
			g += cell_dist2(p, cell[i - 1])
		}
		if x + 1 < cell_w {
			g += cell_dist2(p, cell[i + 1])
		}
		if y > 0 {
			g += cell_dist2(p, cell[i - cell_w])
		}
		if y + 1 < cell_h {
			g += cell_dist2(p, cell[i + cell_w])
		}
		grads[i] = g
		total += g
	}

	avg := total / n
	on_mask: u16
	for i in 0 ..< n {
		if grads[i] > avg && grads[i] > 0 {
			on_mask |= u16(1) << uint(i)
		}
	}
	return cell_colors_mask_result(cell, count, on_mask)
}

// Adaptive: solid cell if nearly uniform, otherwise k-means++.
cell_colors_adaptive :: proc(cell: []RGB, count: int) -> (fg, bg: RGB, mask: u16) {
	if count <= 0 {
		return
	}
	if count == 1 {
		return cell[0], cell[0], 1
	}

	avg := cell_average_color(cell, count)
	max_dist := 0
	for i in 0 ..< count {
		d := cell_dist2(cell[i], avg)
		if d > max_dist {
			max_dist = d
		}
	}

	if max_dist < 20 * 20 {
		return avg, avg, 0
	}
	return cell_colors_kmeans_pp(cell, count)
}

// Simple threshold split: bright/dark by average luminance.
cell_colors_luminance_split :: proc(cell: []RGB, count: int) -> (fg, bg: RGB, mask: u16) {
	total := 0
	for i in 0 ..< count {
		total += cell_luminance(cell[i])
	}
	avg := total / count

	on_r, on_g, on_b, on_count := 0, 0, 0, 0
	off_r, off_g, off_b, off_count := 0, 0, 0, 0

	for i in 0 ..< count {
		p := cell[i]
		if cell_luminance(p) >= avg {
			mask |= u16(1) << uint(i)
			on_r += int(p.r)
			on_g += int(p.g)
			on_b += int(p.b)
			on_count += 1
		} else {
			off_r += int(p.r)
			off_g += int(p.g)
			off_b += int(p.b)
			off_count += 1
		}
	}

	if on_count > 0 {
		fg = RGB{u8(on_r / on_count), u8(on_g / on_count), u8(on_b / on_count)}
	}
	if off_count > 0 {
		bg = RGB{u8(off_r / off_count), u8(off_g / off_count), u8(off_b / off_count)}
	}
	if on_count == 0 {
		fg = bg
	}
	if off_count == 0 {
		bg = fg
	}
	return
}

// Algorithm 2: 2-means clustering in RGB space.
// Finds two representative colors, then assigns each subpixel to the nearer one.
// Returns the color of the minority cluster as fg and the majority as bg.
cell_colors_two_means :: proc(cell: []RGB, count: int) -> (fg, bg: RGB, mask: u16) {
	if count <= 0 {
		return
	}
	if count == 1 {
		return cell[0], cell[0], 1
	}

	// Seed A = darkest pixel. Seed B = pixel farthest from A.
	a := 0
	for i in 1 ..< count {
		if cell_luminance(cell[i]) < cell_luminance(cell[a]) {
			a = i
		}
	}

	b := 0
	best := -1
	for i in 0 ..< count {
		d := cell_dist2(cell[a], cell[i])
		if d > best {
			best = d
			b = i
		}
	}

	fg = cell[a]
	bg = cell[b]

	prev_fg, prev_bg := fg, bg
	prev_mask: u16 = 0
	have_prev := false
	on_count, off_count := 0, 0

	for _ in 0 ..< 2 {
		on_r, on_g, on_b := 0, 0, 0
		off_r, off_g, off_b := 0, 0, 0
		on_count, off_count = 0, 0
		m: u16 = 0

		for i in 0 ..< count {
			p := cell[i]
			if cell_dist2(p, fg) <= cell_dist2(p, bg) {
				m |= u16(1) << uint(i)
				on_r += int(p.r)
				on_g += int(p.g)
				on_b += int(p.b)
				on_count += 1
			} else {
				off_r += int(p.r)
				off_g += int(p.g)
				off_b += int(p.b)
				off_count += 1
			}
		}

		if on_count == 0 || off_count == 0 {
			if !have_prev {
				return cell_colors_luminance_split(cell, count)
			}
			return prev_fg, prev_bg, prev_mask
		}

		new_fg := RGB{u8(on_r / on_count), u8(on_g / on_count), u8(on_b / on_count)}
		new_bg := RGB{u8(off_r / off_count), u8(off_g / off_count), u8(off_b / off_count)}

		prev_fg, prev_bg, prev_mask = new_fg, new_bg, m
		have_prev = true
		fg, bg, mask = new_fg, new_bg, m
	}

	// Prefer the minority cluster as the foreground (dots/details).
	if on_count > off_count {
		fg, bg = bg, fg
		all_mask := u16((1 << uint(count)) - 1)
		mask = all_mask ~ mask
	}

	return fg, bg, mask
}

// Algorithm 3: outlier detection against the cell's average color.
// Pixels sufficiently far from the average become foreground; the rest become
// background. Useful for line-art/icons where the background is mostly uniform.
cell_colors_outlier :: proc(
	cell: []RGB,
	count: int,
	threshold: int = 48,
) -> (
	fg, bg: RGB,
	mask: u16,
) {
	if count <= 0 {
		return
	}
	if count == 1 {
		return cell[0], cell[0], 1
	}

	sum_r, sum_g, sum_b := 0, 0, 0
	for i in 0 ..< count {
		p := cell[i]
		sum_r += int(p.r)
		sum_g += int(p.g)
		sum_b += int(p.b)
	}
	avg := RGB{u8(sum_r / count), u8(sum_g / count), u8(sum_b / count)}
	th2 := threshold * threshold

	on_r, on_g, on_b, on_count := 0, 0, 0, 0
	off_r, off_g, off_b, off_count := 0, 0, 0, 0

	for i in 0 ..< count {
		p := cell[i]
		if cell_dist2(p, avg) > th2 {
			mask |= u16(1) << uint(i)
			on_r += int(p.r)
			on_g += int(p.g)
			on_b += int(p.b)
			on_count += 1
		} else {
			off_r += int(p.r)
			off_g += int(p.g)
			off_b += int(p.b)
			off_count += 1
		}
	}

	// If everything or nothing is an outlier, this threshold is unusable.
	if on_count == 0 || off_count == 0 {
		return cell_colors_luminance_split(cell, count)
	}

	fg = RGB{u8(on_r / on_count), u8(on_g / on_count), u8(on_b / on_count)}
	bg = RGB{u8(off_r / off_count), u8(off_g / off_count), u8(off_b / off_count)}
	return
}

convertImageToTextUnicode :: proc(img: ^image.Image, mode: Render_Mode) -> string {
	builder := strings.builder_make()

	if img == nil || img.width <= 0 || img.height <= 0 {
		return strings.to_string(builder)
	}
	if img.depth != 8 {
		fmt.eprintfln(
			"convertImageToTextUnicode: unsupported bit depth %d (expected 8)",
			img.depth,
		)
		return strings.to_string(builder)
	}

	cellW, cellH := mode_subpixels(mode)
	cell_count := cellW * cellH
	cell := make([]RGB, cell_count)
	defer delete(cell)

	for y := 0; y < img.height; y += cellH {
		for x := 0; x < img.width; x += cellW {
			for dy in 0 ..< cellH {
				for dx in 0 ..< cellW {
					cell[dy * cellW + dx] = pixel_at(img, x + dx, y + dy)
				}
			}

			switch mode {
			case .Full_Block:
				c := pixel_at(img, x, y)
				write_bg_rgb(&builder, c)
				strings.write_byte(&builder, ' ')
				write_reset(&builder)

			case .Half_Block:
				top := pixel_at(img, x, y)
				bottom := pixel_at(img, x, y + 1)
				write_fg_bg_rgb(&builder, bottom, top)
				strings.write_string(&builder, "▄")
				write_reset(&builder)

			case .Braille, .Sextant, .Octant:
				fg, bg: RGB
				mask: u16
				switch active_cell_color_algorithm {
				case .Two_Means:
					fg, bg, mask = cell_colors_two_means(cell[:cell_count], cell_count)
				case .Kmeans_PP:
					fg, bg, mask = cell_colors_kmeans_pp(cell[:cell_count], cell_count)
				case .Otsu:
					fg, bg, mask = cell_colors_otsu(cell[:cell_count], cell_count)
				case .Median_MAD:
					fg, bg, mask = cell_colors_median_mad(cell[:cell_count], cell_count)
				case .Outlier:
					fg, bg, mask = cell_colors_outlier(cell[:cell_count], cell_count)
				case .Luminance_split:
					fg, bg, mask = cell_colors_luminance_split(cell[:cell_count], cell_count)
				case .Spatial:
					fg, bg, mask = cell_colors_spatial(cell[:cell_count], cell_count, cellW, cellH)
				case .Gradient:
					fg, bg, mask = cell_colors_gradient(cell[:cell_count], cell_count, cellW, cellH)
				case .Adaptive:
					fg, bg, mask = cell_colors_adaptive(cell[:cell_count], cell_count)
				}

				write_fg_rgb(&builder, fg)
				write_bg_rgb(&builder, bg)
				strings.write_rune(&builder, glyph_for_mask(mode, mask))
				write_reset(&builder)

			case .Sixel:
			// Sixel is not glyph-based; handled separately.
			}
		}
		strings.write_byte(&builder, '\n')
	}

	return strings.to_string(builder)
}

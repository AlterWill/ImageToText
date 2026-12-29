package render

import "../config"

// Per-cell color clustering algorithms and automatic algorithm selection.

@(private)
cell_luminance :: proc(p: Cell_Color) -> int {
	l := p.lab.l
	if l <= 0.0 {
		return 0
	}
	if l >= 1.0 {
		return 255
	}
	return int(l * 255.0 + 0.5)
}

@(private)
cell_dist2 :: proc(a, b: OKLab) -> int {
	return lab_dist2_int(a, b)
}

@(private)
cell_all_mask :: proc(count: int) -> u16 {
	return u16((1 << uint(count)) - 1)
}

@(private)
cell_average :: proc(cell: []Cell_Color, count: int) -> (rgb: RGB, lab: OKLab) {
	sum: [3]f32
	for i in 0 ..< count {
		p := cell[i]
		sum[0] += p.lin[0]
		sum[1] += p.lin[1]
		sum[2] += p.lin[2]
	}
	return cell_color_from_linear_sum(sum, count)
}

@(private)
cell_average_color :: proc(cell: []Cell_Color, count: int) -> RGB {
	rgb, _ := cell_average(cell, count)
	return rgb
}

@(private)
cell_colors_from_mask :: proc(cell: []Cell_Color, count: int, mask: u16) -> (fg, bg: RGB) {
	on_sum, off_sum: [3]f32
	on_count, off_count := 0, 0

	for i in 0 ..< count {
		p := cell[i]
		if (mask & (u16(1) << uint(i))) != 0 {
			on_sum[0] += p.lin[0]
			on_sum[1] += p.lin[1]
			on_sum[2] += p.lin[2]
			on_count += 1
		} else {
			off_sum[0] += p.lin[0]
			off_sum[1] += p.lin[1]
			off_sum[2] += p.lin[2]
			off_count += 1
		}
	}

	if on_count > 0 {
		fg = rgb_from_linear(
			on_sum[0] / f32(on_count),
			on_sum[1] / f32(on_count),
			on_sum[2] / f32(on_count),
		)
	}
	if off_count > 0 {
		bg = rgb_from_linear(
			off_sum[0] / f32(off_count),
			off_sum[1] / f32(off_count),
			off_sum[2] / f32(off_count),
		)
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
cell_colors_mask_result :: proc(cell: []Cell_Color, count: int, on_mask: u16) -> (fg, bg: RGB, mask: u16) {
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
cell_median_color :: proc(cell: []Cell_Color, count: int) -> RGB {
	n := min(count, 8)
	rvals, gvals, bvals: [8]int
	for i in 0 ..< n {
		p := cell[i].rgb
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
cell_colors_kmeans_pp :: proc(cell: []Cell_Color, count: int) -> (fg, bg: RGB, mask: u16) {
	if count <= 0 {
		return
	}
	if count == 1 {
		return cell[0].rgb, cell[0].rgb, 1
	}

	// Deterministic hash from cell contents so results are reproducible.
	hash: u32 = 2166136261
	for i in 0 ..< count {
		p := cell[i].rgb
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
		w := cell_dist2(cell[i].lab, cell[first].lab)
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
	fg = cell[first].rgb
	bg = cell[second].rgb
	fg_lab := cell[first].lab
	bg_lab := cell[second].lab
	prev_fg, prev_bg := fg, bg
	prev_mask: u16
	have_prev := false
	on_count, off_count := 0, 0
	iterations := 5

	for _ in 0 ..< iterations {
		on_sum, off_sum: [3]f32
		on_count, off_count = 0, 0
		m: u16

		for i in 0 ..< count {
			p := cell[i]
			if cell_dist2(p.lab, fg_lab) <= cell_dist2(p.lab, bg_lab) {
				m |= u16(1) << uint(i)
				on_sum[0] += p.lin[0]
				on_sum[1] += p.lin[1]
				on_sum[2] += p.lin[2]
				on_count += 1
			} else {
				off_sum[0] += p.lin[0]
				off_sum[1] += p.lin[1]
				off_sum[2] += p.lin[2]
				off_count += 1
			}
		}

		if on_count == 0 || off_count == 0 {
			if !have_prev {
				return cell_colors_luminance_split(cell, count)
			}
			return prev_fg, prev_bg, prev_mask
		}

		new_fg, new_fg_lab := cell_color_from_linear_sum(on_sum, on_count)
		new_bg, new_bg_lab := cell_color_from_linear_sum(off_sum, off_count)

		prev_fg, prev_bg, prev_mask = new_fg, new_bg, m
		have_prev = true
		fg, bg, mask = new_fg, new_bg, m
		fg_lab, bg_lab = new_fg_lab, new_bg_lab
	}

	if on_count > off_count {
		fg, bg = bg, fg
		mask = cell_all_mask(count) ~ mask
	}
	return fg, bg, mask
}

// Otsu's method: choose the luminance threshold that maximizes between-class variance.
cell_colors_otsu :: proc(cell: []Cell_Color, count: int) -> (fg, bg: RGB, mask: u16) {
	if count <= 0 {
		return
	}
	if count == 1 {
		return cell[0].rgb, cell[0].rgb, 1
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
cell_colors_median_mad :: proc(cell: []Cell_Color, count: int) -> (fg, bg: RGB, mask: u16) {
	if count <= 0 {
		return
	}
	if count == 1 {
		return cell[0].rgb, cell[0].rgb, 1
	}

	n := min(count, 8)
	median_rgb := cell_median_color(cell, count)
	median := rgb_to_oklab(median_rgb)

	dists: [8]int
	for i in 0 ..< n {
		dists[i] = cell_dist2(cell[i].lab, median)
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
spatial_cost :: proc(p: OKLab, x, y: int, c: OKLab, cx, cy: int) -> int {
	dx := x - cx
	dy := y - cy
	return cell_dist2(p, c) + SPATIAL_LAMBDA * (dx * dx + dy * dy)
}

// Spatial clustering: OKLab distance + subpixel position distance.
cell_colors_spatial :: proc(cell: []Cell_Color, count: int, cell_w, cell_h: int) -> (fg, bg: RGB, mask: u16) {
	if count <= 0 || cell_w <= 0 || cell_h <= 0 {
		return
	}
	if count == 1 {
		return cell[0].rgb, cell[0].rgb, 1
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
		d := cell_dist2(cell[a].lab, cell[i].lab)
		if d > best {
			best = d
			b = i
		}
	}

	fg, bg = cell[a].rgb, cell[b].rgb
	fg_lab, bg_lab := cell[a].lab, cell[b].lab
	fx, fy := a % cell_w, a / cell_w
	bx, by := b % cell_w, b / cell_w

	prev_fg, prev_bg := fg, bg
	prev_mask: u16
	have_prev := false
	on_count, off_count := 0, 0

	for _ in 0 ..< 3 {
		on_sum, off_sum: [3]f32
		on_x, on_y := 0, 0
		off_x, off_y := 0, 0
		on_count, off_count = 0, 0
		m: u16

		for i in 0 ..< count {
			x := i % cell_w
			y := i / cell_w
			p := cell[i]

			da := spatial_cost(p.lab, x, y, fg_lab, fx, fy)
			db := spatial_cost(p.lab, x, y, bg_lab, bx, by)

			if da <= db {
				m |= u16(1) << uint(i)
				on_sum[0] += p.lin[0]
				on_sum[1] += p.lin[1]
				on_sum[2] += p.lin[2]
				on_x += x
				on_y += y
				on_count += 1
			} else {
				off_sum[0] += p.lin[0]
				off_sum[1] += p.lin[1]
				off_sum[2] += p.lin[2]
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

		new_fg, new_fg_lab := cell_color_from_linear_sum(on_sum, on_count)
		new_bg, new_bg_lab := cell_color_from_linear_sum(off_sum, off_count)

		prev_fg, prev_bg, prev_mask = new_fg, new_bg, m
		have_prev = true
		fg, bg, mask = new_fg, new_bg, m
		fg_lab, bg_lab = new_fg_lab, new_bg_lab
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
cell_colors_gradient :: proc(cell: []Cell_Color, count: int, cell_w, cell_h: int) -> (fg, bg: RGB, mask: u16) {
	if count <= 0 || cell_w <= 0 || cell_h <= 0 {
		return
	}
	if count == 1 {
		return cell[0].rgb, cell[0].rgb, 1
	}

	n := min(count, 8)
	grads: [8]int
	total := 0
	for i in 0 ..< n {
		x := i % cell_w
		y := i / cell_w
		p := cell[i].lab
		g := 0
		if x > 0 {
			g += cell_dist2(p, cell[i - 1].lab)
		}
		if x + 1 < cell_w {
			g += cell_dist2(p, cell[i + 1].lab)
		}
		if y > 0 {
			g += cell_dist2(p, cell[i - cell_w].lab)
		}
		if y + 1 < cell_h {
			g += cell_dist2(p, cell[i + cell_w].lab)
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
cell_colors_adaptive :: proc(cell: []Cell_Color, count: int) -> (fg, bg: RGB, mask: u16) {
	if count <= 0 {
		return
	}
	if count == 1 {
		return cell[0].rgb, cell[0].rgb, 1
	}

	avg, avg_lab := cell_average(cell, count)
	max_dist := 0
	for i in 0 ..< count {
		d := cell_dist2(cell[i].lab, avg_lab)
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
cell_colors_luminance_split :: proc(cell: []Cell_Color, count: int) -> (fg, bg: RGB, mask: u16) {
	if count <= 0 {
		return
	}
	total := 0
	for i in 0 ..< count {
		total += cell_luminance(cell[i])
	}
	avg := total / count

	for i in 0 ..< count {
		if cell_luminance(cell[i]) >= avg {
			mask |= u16(1) << uint(i)
		}
	}
	fg, bg = cell_colors_from_mask(cell, count, mask)
	return
}

// Algorithm 2: 2-means clustering in OKLab space.
// Finds two representative colors, then assigns each subpixel to the nearer one.
// Returns the color of the minority cluster as fg and the majority as bg.
cell_colors_two_means :: proc(cell: []Cell_Color, count: int) -> (fg, bg: RGB, mask: u16) {
	if count <= 0 {
		return
	}
	if count == 1 {
		return cell[0].rgb, cell[0].rgb, 1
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
		d := cell_dist2(cell[a].lab, cell[i].lab)
		if d > best {
			best = d
			b = i
		}
	}

	fg = cell[a].rgb
	bg = cell[b].rgb
	fg_lab := cell[a].lab
	bg_lab := cell[b].lab

	prev_fg, prev_bg := fg, bg
	prev_mask: u16 = 0
	have_prev := false
	on_count, off_count := 0, 0

	for _ in 0 ..< 2 {
		on_sum, off_sum: [3]f32
		on_count, off_count = 0, 0
		m: u16 = 0

		for i in 0 ..< count {
			p := cell[i]
			if cell_dist2(p.lab, fg_lab) <= cell_dist2(p.lab, bg_lab) {
				m |= u16(1) << uint(i)
				on_sum[0] += p.lin[0]
				on_sum[1] += p.lin[1]
				on_sum[2] += p.lin[2]
				on_count += 1
			} else {
				off_sum[0] += p.lin[0]
				off_sum[1] += p.lin[1]
				off_sum[2] += p.lin[2]
				off_count += 1
			}
		}

		if on_count == 0 || off_count == 0 {
			if !have_prev {
				return cell_colors_luminance_split(cell, count)
			}
			return prev_fg, prev_bg, prev_mask
		}

		new_fg, new_fg_lab := cell_color_from_linear_sum(on_sum, on_count)
		new_bg, new_bg_lab := cell_color_from_linear_sum(off_sum, off_count)

		prev_fg, prev_bg, prev_mask = new_fg, new_bg, m
		have_prev = true
		fg, bg, mask = new_fg, new_bg, m
		fg_lab, bg_lab = new_fg_lab, new_bg_lab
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
	cell: []Cell_Color,
	count: int,
	threshold_sq: int = 12000,
) -> (
	fg, bg: RGB,
	mask: u16,
) {
	if count <= 0 {
		return
	}
	if count == 1 {
		return cell[0].rgb, cell[0].rgb, 1
	}

	_, avg_lab := cell_average(cell, count)

	for i in 0 ..< count {
		if cell_dist2(cell[i].lab, avg_lab) > threshold_sq {
			mask |= u16(1) << uint(i)
		}
	}

	// If everything or nothing is an outlier, this threshold is unusable.
	if mask == 0 || mask == cell_all_mask(count) {
		return cell_colors_luminance_split(cell, count)
	}

	fg, bg = cell_colors_from_mask(cell, count, mask)
	return
}

@(private)
auto_alg_fastest := [1]config.Cell_Color_Algorithm{.Luminance_split}

@(private)
auto_alg_fast := [1]config.Cell_Color_Algorithm{.Two_Means}

@(private)
auto_alg_decent_truecolor := [3]config.Cell_Color_Algorithm{.Two_Means, .Kmeans_PP, .Adaptive}

@(private)
auto_alg_decent_palette := [4]config.Cell_Color_Algorithm{.Two_Means, .Kmeans_PP, .Adaptive, .Gradient}

@(private)
auto_alg_quality_truecolor := [6]config.Cell_Color_Algorithm{
	.Kmeans_PP,
	.Adaptive,
	.Spatial,
	.Gradient,
	.Median_MAD,
	.Outlier,
}

@(private)
auto_alg_quality_palette := [8]config.Cell_Color_Algorithm{
	.Kmeans_PP,
	.Adaptive,
	.Spatial,
	.Gradient,
	.Median_MAD,
	.Outlier,
	.Otsu,
	.Two_Means,
}

@(private)
auto_alg_highquality := [9]config.Cell_Color_Algorithm{
	.Luminance_split,
	.Two_Means,
	.Kmeans_PP,
	.Otsu,
	.Median_MAD,
	.Outlier,
	.Spatial,
	.Gradient,
	.Adaptive,
}

@(private)
auto_algorithms_for :: proc(
	quality: config.Quality_Mode,
	mode: config.Color_Mode,
) -> []config.Cell_Color_Algorithm {
	switch quality {
	case .Fastest:
		return auto_alg_fastest[:]
	case .Fast:
		return auto_alg_fast[:]
	case .Decent:
		if mode == .True_Color {
			return auto_alg_decent_truecolor[:]
		}
		return auto_alg_decent_palette[:]
	case .Quality:
		if mode == .True_Color {
			return auto_alg_quality_truecolor[:]
		}
		return auto_alg_quality_palette[:]
	case .High_Quality:
		return auto_alg_highquality[:]
	}
	return auto_alg_decent_truecolor[:]
}

@(private)
run_cell_algorithm :: proc(
	algorithm: config.Cell_Color_Algorithm,
	cell: []Cell_Color,
	count: int,
	cell_w, cell_h: int,
) -> (fg, bg: RGB, mask: u16) {
	switch algorithm {
	case .Auto:
		return cell_colors_adaptive(cell, count)
	case .Two_Means:
		return cell_colors_two_means(cell, count)
	case .Kmeans_PP:
		return cell_colors_kmeans_pp(cell, count)
	case .Otsu:
		return cell_colors_otsu(cell, count)
	case .Median_MAD:
		return cell_colors_median_mad(cell, count)
	case .Outlier:
		return cell_colors_outlier(cell, count)
	case .Luminance_split:
		return cell_colors_luminance_split(cell, count)
	case .Spatial:
		return cell_colors_spatial(cell, count, cell_w, cell_h)
	case .Gradient:
		return cell_colors_gradient(cell, count, cell_w, cell_h)
	case .Adaptive:
		return cell_colors_adaptive(cell, count)
	}
	return
}

@(private)
raw_reconstruction_error :: proc(
	cell: []Cell_Color,
	count: int,
	mask: u16,
	fg, bg: RGB,
) -> int {
	fg_lab := rgb_to_oklab(fg)
	bg_lab := rgb_to_oklab(bg)
	total := 0
	for i in 0 ..< count {
		c := bg_lab
		if (mask & (u16(1) << uint(i))) != 0 {
			c = fg_lab
		}
		total += lab_dist2_int(cell[i].lab, c)
	}
	return total
}

// Exhaustively searches every mask in an <= 8-subpixel cell. For each mask,
// the optimal foreground/background colors are the linear-light means of the
// two groups. This is used by highquality truecolor mode.
@(private)
cell_colors_exact_search :: proc(cell: []Cell_Color, count: int) -> (fg, bg: RGB, mask: u16) {
	if count <= 0 {
		return
	}
	if count == 1 {
		return cell[0].rgb, cell[0].rgb, 1
	}

	all_mask := cell_all_mask(count)
	best_error := 1 << 60
	have_best := false

	avg_rgb, avg_lab := cell_average(cell, count)
	avg_error := 0
	for i in 0 ..< count {
		avg_error += cell_dist2(cell[i].lab, avg_lab)
	}

	for m in 0 ..< int(all_mask) + 1 {
		cand_mask := u16(m)
		on_sum, off_sum: [3]f32
		on_count, off_count := 0, 0

		for i in 0 ..< count {
			p := cell[i]
			if (cand_mask & (u16(1) << uint(i))) != 0 {
				on_sum[0] += p.lin[0]
				on_sum[1] += p.lin[1]
				on_sum[2] += p.lin[2]
				on_count += 1
			} else {
				off_sum[0] += p.lin[0]
				off_sum[1] += p.lin[1]
				off_sum[2] += p.lin[2]
				off_count += 1
			}
		}

		cand_fg, cand_bg: RGB
		error := avg_error
		if on_count > 0 && off_count > 0 {
			fg_rgb, fg_lab := cell_color_from_linear_sum(on_sum, on_count)
			bg_rgb, bg_lab := cell_color_from_linear_sum(off_sum, off_count)
			cand_fg, cand_bg = fg_rgb, bg_rgb
			error = 0
			for i in 0 ..< count {
				if (cand_mask & (u16(1) << uint(i))) != 0 {
					error += cell_dist2(cell[i].lab, fg_lab)
				} else {
					error += cell_dist2(cell[i].lab, bg_lab)
				}
			}
		} else {
			cand_fg, cand_bg = avg_rgb, avg_rgb
			cand_mask = 0
		}

		if !have_best || error < best_error {
			best_error = error
			fg, bg, mask = cand_fg, cand_bg, cand_mask
			have_best = true
		}
	}

	if mask != 0 && mask != all_mask {
		on_count := 0
		for i in 0 ..< count {
			if (mask & (u16(1) << uint(i))) != 0 {
				on_count += 1
			}
		}
		if on_count > count - on_count {
			fg, bg = bg, fg
			mask = all_mask ~ mask
		}
	}
	return
}

@(private)
auto_cell_colors_truecolor :: proc(
	cell: []Cell_Color,
	count: int,
	cell_w, cell_h: int,
	quality: config.Quality_Mode,
) -> (fg, bg: RGB, mask: u16) {
	if quality == .High_Quality {
		return cell_colors_exact_search(cell, count)
	}

	best_error := 1 << 60
	have_best := false
	for algorithm in auto_algorithms_for(quality, .True_Color) {
		cand_fg, cand_bg, cand_mask := run_cell_algorithm(algorithm, cell, count, cell_w, cell_h)
		err := raw_reconstruction_error(cell, count, cand_mask, cand_fg, cand_bg)
		if !have_best || err < best_error {
			best_error = err
			fg, bg, mask = cand_fg, cand_bg, cand_mask
			have_best = true
		}
	}
	return
}

@(private)
auto_cell_colors_palette :: proc(
	cell: []Cell_Color,
	count: int,
	cell_w, cell_h: int,
	mode: config.Color_Mode,
	quality: config.Quality_Mode,
	dither: OKLab = {},
) -> (fg_index, bg_index: u8, mask: u16) {
	if quality == .High_Quality {
		return palette_choose_cell(cell, count, mode, dither)
	}

	best_error := 1 << 60
	have_best := false
	for algorithm in auto_algorithms_for(quality, mode) {
		_, _, cand_mask := run_cell_algorithm(algorithm, cell, count, cell_w, cell_h)
		cand_fg_index, cand_bg_index := quantize_cell_palette(
			cell,
			count,
			cand_mask,
			mode,
			dither,
		)
		err := palette_reconstruction_error(
			cell,
			count,
			cand_mask,
			cand_fg_index,
			cand_bg_index,
			mode,
		)
		if !have_best || err < best_error {
			best_error = err
			fg_index = cand_fg_index
			bg_index = cand_bg_index
			mask = cand_mask
			have_best = true
		}
	}
	return
}

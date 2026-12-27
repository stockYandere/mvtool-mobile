//! Hand-drawn partitions, in normalized frame coordinates. A curve is stored as
//! a polyline, so saving, hit testing and exporting use the same boundary.
use serde::{Deserialize, Serialize};

use crate::{Cell, Fit, Motion, Project, Rect, Scene, View};

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct Point {
    pub x: f32,
    pub y: f32,
}

pub type Region = Vec<Point>;
const EPS: f32 = 0.00001;

fn cross(a: Point, b: Point, c: Point) -> f32 {
    (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
}
fn distance2(a: Point, b: Point) -> f32 {
    (a.x - b.x).powi(2) + (a.y - b.y).powi(2)
}
fn lerp(a: Point, b: Point, t: f32) -> Point {
    Point { x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t }
}
fn project(p: Point, a: Point, b: Point) -> Point {
    let d = distance2(a, b);
    let t = if d < EPS * EPS { 0.0 } else { ((p.x - a.x) * (b.x - a.x) + (p.y - a.y) * (b.y - a.y)) / d };
    lerp(a, b, t.clamp(0.0, 1.0))
}
fn edges(p: &[Point]) -> impl Iterator<Item = (Point, Point)> + '_ {
    p.iter().copied().zip(p.iter().copied().cycle().skip(1)).take(p.len())
}

pub fn region_area(p: &[Point]) -> f32 {
    edges(p).map(|(a, b)| a.x * b.y - b.x * a.y).sum::<f32>().abs() / 2.0
}

pub fn region_bounds(p: &[Point]) -> Rect {
    let (mut x0, mut y0, mut x1, mut y1) = (1.0f32, 1.0f32, 0.0f32, 0.0f32);
    for v in p {
        x0 = x0.min(v.x);
        y0 = y0.min(v.y);
        x1 = x1.max(v.x);
        y1 = y1.max(v.y);
    }
    Rect::new(x0, y0, (x1 - x0).max(0.0), (y1 - y0).max(0.0))
}

pub fn region_contains(p: &[Point], q: Point) -> bool {
    let mut inside = false;
    for (a, b) in edges(p) {
        if distance2(q, project(q, a, b)) < EPS * EPS {
            return true;
        }
        if (a.y > q.y) != (b.y > q.y) && q.x < (b.x - a.x) * (q.y - a.y) / (b.y - a.y) + a.x {
            inside = !inside;
        }
    }
    inside
}

fn intersection(a: Point, b: Point, c: Point, d: Point) -> Option<(f32, f32, Point)> {
    let den = (b.x - a.x) * (d.y - c.y) - (b.y - a.y) * (d.x - c.x);
    if den.abs() < EPS * EPS {
        return None;
    }
    let t = ((c.x - a.x) * (d.y - c.y) - (c.y - a.y) * (d.x - c.x)) / den;
    let u = -cross(a, b, c) / den;
    if (-EPS..=1.0 + EPS).contains(&t) && (-EPS..=1.0 + EPS).contains(&u) {
        Some((t.clamp(0.0, 1.0), u.clamp(0.0, 1.0), lerp(a, b, t.clamp(0.0, 1.0))))
    } else {
        None
    }
}

fn clean(mut p: Region) -> Region {
    p.dedup_by(|a, b| distance2(*a, *b) < EPS * EPS);
    if p.len() > 1 && distance2(p[0], *p.last().unwrap()) < EPS * EPS {
        p.pop();
    }
    p
}

fn simple(path: &[Point], closed: bool) -> bool {
    for triple in path.windows(3) {
        let (a, b, c) = (triple[0], triple[1], triple[2]);
        if cross(a, b, c).abs() < EPS * EPS && (b.x - a.x) * (c.x - b.x) + (b.y - a.y) * (c.y - b.y) < 0.0 {
            return false;
        }
    }
    let n = if closed { path.len() } else { path.len().saturating_sub(1) };
    for i in 0..n {
        for j in i + 2..n {
            if closed && i == 0 && j == n - 1 {
                continue;
            }
            let (a, b, c, d) = (path[i], path[(i + 1) % path.len()], path[j], path[(j + 1) % path.len()]);
            if intersection(a, b, c, d).is_some()
                || distance2(a, project(a, c, d)) < EPS * EPS
                || distance2(b, project(b, c, d)) < EPS * EPS
                || distance2(c, project(c, a, b)) < EPS * EPS
                || distance2(d, project(d, a, b)) < EPS * EPS
            {
                return false;
            }
        }
    }
    true
}

/// Splits one simple polygon along a simple stroke. The stroke may start/end
/// outside it, but must cross its boundary exactly twice, without re-entering.
pub fn split_region(region: &[Point], stroke: &[Point]) -> Result<(Region, Region), String> {
    let fail = || "선이 선택한 영역의 가장자리 두 곳을 잇도록 그려 주세요. 선을 교차시키거나 되짚지 마세요.".to_string();
    if stroke.len() < 2 || stroke.len() > 1024 || region.len() < 3 || stroke.iter().any(|p| !p.x.is_finite() || !p.y.is_finite()) {
        return Err(fail());
    }
    let mut stroke = clean(stroke.to_vec());
    if stroke.len() < 2 {
        return Err(fail());
    }
    // Extend only the ends along their tangents. Keep every interior sample:
    // replacing the whole stroke with its chord would destroy the curve.
    let mut extensions = [None, None];
    for (end, k) in [0, stroke.len() - 1].into_iter().enumerate() {
        if region_contains(region, stroke[k]) {
            let nearest = edges(region)
                .map(|(a, b)| project(stroke[k], a, b))
                .min_by(|a, b| distance2(*a, stroke[k]).total_cmp(&distance2(*b, stroke[k])))
                .unwrap();
            if distance2(nearest, stroke[k]) <= EPS * EPS {
                stroke[k] = nearest;
                continue;
            }
            let other = if end == 0 {
                stroke.iter().skip(1).find(|p| distance2(**p, stroke[k]) > 0.02 * 0.02).copied().unwrap_or(stroke[1])
            } else {
                stroke.iter().rev().skip(1).find(|p| distance2(**p, stroke[k]) > 0.02 * 0.02).copied().unwrap_or(stroke[k - 1])
            };
            let length = distance2(stroke[k], other).sqrt();
            let far =
                Point { x: stroke[k].x + (stroke[k].x - other.x) * 4.0 / length, y: stroke[k].y + (stroke[k].y - other.y) * 4.0 / length };
            extensions[end] = edges(region)
                .filter_map(|(a, b)| intersection(stroke[k], far, a, b))
                .filter(|(t, _, _)| *t > EPS)
                .min_by(|a, b| a.0.total_cmp(&b.0))
                .map(|(_, _, p)| p);
        }
    }
    if let Some(p) = extensions[0] {
        stroke.insert(0, p);
    }
    if let Some(p) = extensions[1] {
        stroke.push(p);
    }
    if !simple(&stroke, false) {
        return Err(fail());
    }
    let mut hits = Vec::new();
    for (i, seg) in stroke.windows(2).enumerate() {
        for (j, (a, b)) in edges(region).enumerate() {
            if let Some((t, _, p)) = intersection(seg[0], seg[1], a, b) {
                hits.push((i as f32 + t, j, p));
            }
        }
    }
    hits.sort_by(|a, b| a.0.total_cmp(&b.0));
    hits.dedup_by(|a, b| distance2(a.2, b.2) < EPS * EPS);
    if hits.len() != 2 || distance2(hits[0].2, hits[1].2) < EPS * EPS {
        return Err(fail());
    }
    let (start, a, pa) = hits[0];
    let (end, b, pb) = hits[1];
    let mut cut = vec![pa];
    cut.extend(stroke.iter().enumerate().filter(|(i, _)| (*i as f32) > start + EPS && (*i as f32) < end - EPS).map(|(_, p)| *p));
    cut.push(pb);
    if cut.windows(2).any(|s| !region_contains(region, lerp(s[0], s[1], 0.5))) {
        return Err(fail());
    }
    let boundary = |from: usize, to: usize, first: Point, last: Point| {
        let mut out = vec![first];
        let mut k = (from + 1) % region.len();
        // When both hits are on one edge, only the wrapping side needs vertices.
        while k != (to + 1) % region.len() {
            out.push(region[k]);
            k = (k + 1) % region.len();
        }
        out.push(last);
        out
    };
    let (mut one, mut two) = if a == b {
        let t_a = distance2(region[a], pa);
        let t_b = distance2(region[a], pb);
        let mut wrap = vec![if t_a < t_b { pb } else { pa }];
        for k in 1..=region.len() {
            wrap.push(region[(a + k) % region.len()]);
        }
        wrap.push(if t_a < t_b { pa } else { pb });
        if t_a < t_b { (vec![pa, pb], wrap) } else { (wrap, vec![pb, pa]) }
    } else {
        (boundary(a, b, pa, pb), boundary(b, a, pb, pa))
    };
    one.extend(cut.iter().rev().skip(1).copied());
    two.extend(cut.iter().skip(1).copied());
    let (one, two) = (clean(one), clean(two));
    if region_area(&one) < 0.00001
        || region_area(&two) < 0.00001
        || !simple(&one, true)
        || !simple(&two, true)
        || (region_area(&one) + region_area(&two) - region_area(region)).abs() > 0.0001
    {
        return Err(fail());
    }
    Ok((one, two))
}

impl Scene {
    /// Automatic entrance: 15% of visible duration, at most one second, and
    /// at most half the time to the next distinct entrance. Simultaneous
    /// entrances share the same fade; missing/empty slots do not constrain it.
    pub fn entrance_fade_ms(&self, cell: usize, fps: u32) -> u64 {
        let Some(e) = self.cells.get(cell).and_then(|c| c.entrance) else { return 0 };
        if let Some(ms) = e.fade_ms {
            return ms;
        }
        let Some(start) = e.start_ms else { return 0 };
        let remaining = (i128::from(self.duration_ms) - i128::from(start)).clamp(0, i128::from(u64::MAX)) as u64;
        let frame = 1000 / u64::from(fps.max(1));
        let mut ms = ((remaining as f64 * 0.15).round() as u64).clamp(frame.max(1), 1000).min(remaining);
        if let Some(next) =
            self.cells.iter().filter(|c| c.media.is_some()).filter_map(|c| c.entrance?.start_ms).filter(|&t| t > start).min()
        {
            let gap = (i128::from(next) - i128::from(start)).min(i128::from(u64::MAX)) as u64;
            ms = ms.min((gap / 2).max(1));
        }
        ms
    }

    pub fn init_region_fill(&mut self) {
        if (self.regions.is_empty() && self.template.cell_count() == 1) || self.region_fill_initialized {
            return;
        }
        for cell in &mut self.cells {
            fill_region_cell(cell);
        }
        self.region_fill_initialized = true;
    }

    pub fn regions(&self) -> Vec<Region> {
        if !self.regions.is_empty() {
            return self.regions.clone();
        }
        self.template
            .rects(self.ratio)
            .into_iter()
            .map(|r| {
                vec![
                    Point { x: r.x, y: r.y },
                    Point { x: r.x + r.w, y: r.y },
                    Point { x: r.x + r.w, y: r.y + r.h },
                    Point { x: r.x, y: r.y + r.h },
                ]
            })
            .collect()
    }

    pub fn cell_count(&self) -> usize {
        if self.regions.is_empty() { self.template.cell_count() } else { self.regions.len() }
    }

    pub fn cell_at(&self, x: f32, y: f32) -> Option<usize> {
        self.regions().iter().position(|p| region_contains(p, Point { x, y }))
    }
}

impl Project {
    /// Replaces the selected region by two pieces, each inheriting its
    /// photo, fitted to fill each new shape. Other edited regions stay unchanged.
    pub fn draw_split(&mut self, scene: usize, cell: usize, stroke: &[Point]) -> Result<usize, String> {
        let s = self.scenes.get_mut(scene).ok_or("장면을 찾을 수 없습니다")?;
        let mut regions = s.regions();
        let polygon = regions.get(cell).ok_or("나눌 영역을 선택하세요")?;
        let (one, two) = split_region(polygon, stroke)?;
        let mut original = s.cells.get(cell).cloned().ok_or("사진이 있는 영역을 선택하세요")?;
        if original.media.is_none() {
            return Err("사진이 있는 영역을 선택하세요".into());
        }
        let count = regions.len();
        fill_region_cell(&mut original);
        regions.splice(cell..=cell, [one, two]);
        s.cells.resize_with(count, Cell::default);
        s.cells.splice(cell..=cell, [original.clone(), original]);
        if s.regions.is_empty() {
            s.region_fill_initialized = false;
        }
        s.regions = regions;
        s.init_region_fill();
        self.version = crate::PROJECT_VERSION;
        Ok(cell)
    }
}

fn fill_region_cell(cell: &mut Cell) {
    if cell.full_frame {
        return;
    }
    cell.fit = Fit::Cover;
    cell.zoom = 1.0;
    cell.pan_x = 0.0;
    cell.pan_y = 0.0;
    cell.motion = Motion::None;
    cell.start_view = View::default();
    cell.end_view = View::default();
}

/// Find a sizeable axis-aligned rectangle of the requested normalized aspect
/// entirely inside a region. Whole-photo fitting uses this instead of cropping
/// a picture at diagonal/curved boundaries. Called once per shape/aspect, cached
/// by the renderer. A simple polygon has no holes.
pub fn inner_frame(region: &[Point], aspect: f32) -> Rect {
    let bounds = region_bounds(region);
    let aspect = aspect.max(0.0001);
    let fits = |cx: f32, cy: f32, h: f32| {
        let (hw, hh) = (h * aspect / 2.0, h / 2.0);
        let corners = [
            Point { x: cx - hw, y: cy - hh },
            Point { x: cx + hw, y: cy - hh },
            Point { x: cx + hw, y: cy + hh },
            Point { x: cx - hw, y: cy + hh },
        ];
        if corners.iter().any(|q| !region_contains(region, *q)) {
            return false;
        }
        // Reject concave boundary segments passing through the rectangle.
        for (a, b) in edges(region) {
            let mut ts = vec![0.0, 1.0];
            for (c, d) in edges(&corners) {
                if let Some((t, _, _)) = intersection(a, b, c, d) {
                    ts.push(t);
                }
            }
            ts.sort_by(f32::total_cmp);
            for t in ts.windows(2) {
                let q = lerp(a, b, (t[0] + t[1]) / 2.0);
                if q.x > cx - hw + EPS && q.x < cx + hw - EPS && q.y > cy - hh + EPS && q.y < cy + hh - EPS {
                    return false;
                }
            }
        }
        true
    };
    let mut best = Rect::new(bounds.x, bounds.y, 0.0, 0.0);
    let mut search = bounds;
    // Coarse grid followed by refinement, including narrow and off-centre cells.
    for _ in 0..3 {
        for y in 0..=8 {
            for x in 0..=8 {
                let cx = search.x + search.w * x as f32 / 8.0;
                let cy = search.y + search.h * y as f32 / 8.0;
                if !region_contains(region, Point { x: cx, y: cy }) {
                    continue;
                }
                let (mut lo, mut hi) = (0.0, bounds.h.min(bounds.w / aspect));
                for _ in 0..14 {
                    let h = (lo + hi) / 2.0;
                    if fits(cx, cy, h) {
                        lo = h;
                    } else {
                        hi = h;
                    }
                }
                if lo > best.h {
                    best = Rect::new(cx - lo * aspect / 2.0, cy - lo / 2.0, lo * aspect, lo);
                }
            }
        }
        search = Rect::new(best.x + best.w / 2.0 - search.w / 8.0, best.y + best.h / 2.0 - search.h / 8.0, search.w / 4.0, search.h / 4.0);
    }
    best
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Fit, MediaKind, Template};

    fn pt(x: f32, y: f32) -> Point {
        Point { x, y }
    }
    fn square() -> Region {
        vec![pt(0.0, 0.0), pt(1.0, 0.0), pt(1.0, 1.0), pt(0.0, 1.0)]
    }
    fn conserved(p: &[Point], cut: &[Point]) -> (Region, Region) {
        let (a, b) = split_region(p, cut).unwrap_or_else(|e| panic!("{cut:?}: {e}"));
        assert!((region_area(&a) + region_area(&b) - region_area(p)).abs() < 0.0001);
        for y in 0..20 {
            for x in 0..20 {
                let q = pt((x as f32 + 0.371) / 20.0, (y as f32 + 0.237) / 20.0);
                assert_eq!(region_contains(p, q), region_contains(&a, q) || region_contains(&b, q));
                assert!(!(region_contains(&a, q) && region_contains(&b, q)));
            }
        }
        (a, b)
    }
    #[test]
    fn straight_diagonal_curved_and_same_edge_cuts_partition_without_holes() {
        for cut in [
            vec![pt(-1.0, 0.4), pt(2.0, 0.4)],
            vec![pt(0.0, 0.0), pt(1.0, 1.0)],
            vec![pt(0.0, 0.3), pt(0.2, 0.35), pt(0.5, 0.7), pt(0.8, 0.4), pt(1.0, 0.5)],
            vec![pt(0.0, 0.2), pt(0.4, 0.5), pt(0.0, 0.8)],
            vec![pt(0.0, 0.8), pt(0.4, 0.5), pt(0.0, 0.2)],
        ] {
            conserved(&square(), &cut);
        }
    }
    #[test]
    fn repeat_splitting_and_replacing_keeps_every_other_region_and_timing() {
        let mut p = Project::new(160, 90);
        let id = p.add_media("a", "a", MediaKind::Image, None);
        let b = p.add_media("b", "b", MediaKind::Image, None);
        p.insert_images(0, &[id], Template::Single);
        p.scenes[0].cells[0].fit = Fit::Contain;
        let duration = p.total_ms();
        // 12 cuts, far beyond the fixed layouts, each into an existing region.
        for k in 1..=12 {
            let y = k as f32 / 13.0;
            let cell = p.scenes[0].cell_at(0.5, y + 0.001).unwrap();
            p.draw_split(0, cell, &[pt(-1.0, y), pt(2.0, y)]).unwrap();
            assert_eq!(p.scenes[0].cell_count(), k + 1);
        }
        assert_eq!(p.total_ms(), duration);
        assert!(p.scenes[0].cells.iter().all(|c| c.media == Some(id)));
        assert!(p.scenes[0].cells.iter().all(|c| c.fit == Fit::Cover));
        let before = p.scenes[0].cells.clone();
        assert!(p.place_photo(0, 12, b));
        assert_eq!(p.scenes[0].cells[12].media, Some(b));
        assert_eq!(p.scenes[0].cells[12].fit, Fit::Cover);
        assert_eq!(&p.scenes[0].cells[..12], &before[..12]);
        let restored = crate::io::from_json(&crate::io::to_json(&p)).unwrap();
        assert_eq!(restored, p);
        assert_eq!(restored.scenes[0].cell_count(), 13);
        p.set_template(0, Template::Grid4);
        assert!(p.scenes[0].regions.is_empty());
        p.settings.default_fit = Some(Fit::Contain);
        p.place_photo(0, 1, b);
        p.draw_split(0, 0, &[pt(0.0, 0.25), pt(0.5, 0.25)]).unwrap();
        assert!(p.scenes[0].cells.iter().all(|c| c.fit == Fit::Cover));
    }
    #[test]
    fn curves_keep_their_bend_and_extend_only_the_ends() {
        let cut = [pt(0.08, 0.25), pt(0.25, 0.5), pt(0.5, 0.8), pt(0.75, 0.5), pt(0.92, 0.25)];
        let (a, b) = conserved(&square(), &cut);
        for region in [&a, &b] {
            for sample in cut {
                assert!(region.contains(&sample), "lost curve sample {sample:?}");
            }
        }
        // A chord at y=.25 would put both points on the same side.
        assert_ne!(region_contains(&a, pt(0.5, 0.6)), region_contains(&a, pt(0.5, 0.9)));
        assert_ne!(region_contains(&b, pt(0.5, 0.6)), region_contains(&b, pt(0.5, 0.9)));
    }

    #[test]
    fn legacy_region_fill_migrates_once_and_keeps_later_edits() {
        let mut p = Project::new(160, 90);
        p.settings.default_fit = Some(Fit::Contain);
        let id = p.add_media("a", "a", MediaKind::Image, None);
        p.insert_images(0, &[id, id], Template::Single);
        p.draw_split(0, 0, &[pt(0.0, 0.0), pt(1.0, 1.0)]).unwrap();
        p.scenes[0].region_fill_initialized = false;
        p.scenes[0].cells[0].fit = Fit::Contain;
        p.scenes[0].cells[0].zoom = 3.0;
        for s in &mut p.scenes {
            s.init_region_fill();
        }
        assert_eq!(p.scenes[0].cells[0].fit, Fit::Cover);
        assert_eq!(p.scenes[0].cells[0].zoom, 1.0);
        assert_eq!(p.scenes[1].cells[0].fit, Fit::Contain);
        p.scenes[0].cells[0].zoom = 2.0;
        p.scenes[0].cells[0].pan_x = 0.4;
        let mut restored = crate::io::from_json(&crate::io::to_json(&p)).unwrap();
        for s in &mut restored.scenes {
            s.init_region_fill();
        }
        assert_eq!(restored, p);
    }

    #[test]
    fn invalid_strokes_do_not_change_the_project() {
        let mut p = Project::new(160, 90);
        let id = p.add_media("a", "a", MediaKind::Image, None);
        p.insert_images(0, &[id], Template::Single);
        let before = p.clone();
        for cut in [
            vec![],
            vec![pt(0.5, 0.5)],
            vec![pt(0.0, 0.2), pt(0.8, 0.8), pt(0.2, 0.8), pt(1.0, 0.2)],
            vec![pt(f32::NAN, 0.0), pt(1.0, 1.0)],
        ] {
            assert!(p.draw_split(0, 0, &cut).is_err());
            assert_eq!(p, before);
        }
    }
    #[test]
    fn inner_frame_keeps_the_whole_rectangle_inside_concave_and_diagonal_regions() {
        let (a, b) = split_region(&square(), &[pt(0.0, 0.0), pt(1.0, 1.0)]).unwrap();
        let (c, d) = split_region(&square(), &[pt(0.0, 0.2), pt(0.7, 0.4), pt(0.3, 0.7), pt(1.0, 0.9)]).unwrap();
        for region in [a, b, c, d] {
            for aspect in [0.3, 1.0, 3.0] {
                let r = inner_frame(&region, aspect);
                assert!(r.w * r.h > 0.005, "{r:?}");
                for y in 0..=20 {
                    for x in 0..=20 {
                        assert!(region_contains(&region, pt(r.x + r.w * x as f32 / 20.0, r.y + r.h * y as f32 / 20.0)), "{r:?}");
                    }
                }
            }
        }
    }
}

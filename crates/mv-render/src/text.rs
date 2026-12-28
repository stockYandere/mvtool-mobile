//! Subtitle drawing: glyph outlines turned into vector paths, so the outline
//! stroke and fill stay crisp at any output size.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use ab_glyph::{Font, FontArc, FontVec, GlyphId, OutlineCurve, PxScale, ScaleFont};
use mv_core::{Rgba, SubtitleStyle};
use tiny_skia::{FillRule, LineJoin, Paint, PathBuilder, Pixmap, Rect, Stroke, Transform};

/// Animation state of a text block.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct TextFx {
    /// Scale around the block centre.
    pub scale: f32,
    /// Vertical offset, as a fraction of the frame height.
    pub dy: f32,
    /// Clockwise rotation in degrees.
    pub rotation: f32,
    /// Fraction of the characters shown (typewriter).
    pub reveal: f32,
}

impl Default for TextFx {
    fn default() -> Self {
        TextFx { scale: 1.0, dy: 0.0, rotation: 0.0, reveal: 1.0 }
    }
}

pub struct TextRenderer {
    regular: FontArc,
    bold: FontArc,
    /// Fonts chosen by path, loaded on first use (`None` = failed to load).
    custom: Mutex<HashMap<String, Option<FontArc>>>,
}

/// Loads a TrueType/OpenType font or the first face of a collection (.ttc).
pub fn load_font(path: &Path) -> Option<FontArc> {
    let data = std::fs::read(path).ok()?;
    FontVec::try_from_vec_and_index(data, 0).ok().map(FontArc::new)
}

/// Fonts installed on this computer that can draw Hangul, as `(name, path)`, sorted by name.
pub fn korean_system_fonts() -> Vec<(String, PathBuf)> {
    let mut dirs: Vec<PathBuf> = Vec::new();
    if cfg!(windows) {
        dirs.push(PathBuf::from(std::env::var_os("WINDIR").unwrap_or_else(|| "C:\\Windows".into())).join("Fonts"));
        if let Some(local) = std::env::var_os("LOCALAPPDATA") {
            dirs.push(PathBuf::from(local).join("Microsoft\\Windows\\Fonts"));
        }
    } else if cfg!(target_os = "android") {
        dirs.extend(["/system/fonts", "/product/fonts", "/system/product/fonts"].map(PathBuf::from));
    } else if cfg!(target_os = "macos") {
        dirs.extend(["/Library/Fonts", "/System/Library/Fonts"].map(PathBuf::from));
        if let Some(home) = std::env::var_os("HOME") {
            dirs.push(PathBuf::from(home).join("Library/Fonts"));
        }
    } else {
        dirs.extend(["/usr/share/fonts", "/usr/local/share/fonts"].map(PathBuf::from));
        if let Some(home) = std::env::var_os("HOME") {
            dirs.push(PathBuf::from(home).join(".local/share/fonts"));
        }
    }
    let mut files = Vec::new();
    for d in dirs {
        collect_font_files(&d, &mut files, 0);
    }
    if cfg!(target_os = "android") {
        // Hundreds of system fonts, a few huge: only open the ones named for Korean/CJK.
        files.retain(|p| {
            let name = p.file_name().map(|n| n.to_string_lossy().to_lowercase()).unwrap_or_default();
            ["korean", "cjk", "kr", "hangul", "nanum", "gothic", "myeongjo"].iter().any(|k| name.contains(k))
        });
    }
    let mut out: Vec<(String, PathBuf)> = files.into_iter().filter_map(|p| Some((korean_font_name(&p)?, p))).collect();
    out.sort_by(|a, b| a.0.cmp(&b.0));
    out.dedup_by(|a, b| a.0 == b.0);
    out
}

fn collect_font_files(dir: &Path, out: &mut Vec<PathBuf>, depth: u32) {
    let Ok(entries) = std::fs::read_dir(dir) else { return };
    for e in entries.flatten() {
        let p = e.path();
        if p.is_dir() && depth < 4 {
            collect_font_files(&p, out, depth + 1);
        } else if p.extension().and_then(|x| x.to_str()).is_some_and(|x| ["ttf", "otf", "ttc"].contains(&x.to_ascii_lowercase().as_str())) {
            out.push(p);
        }
    }
}

/// The display name of a font file with Hangul in it (Korean name preferred),
/// or `None` for a file that isn't such a font.
pub fn korean_font_name(path: &Path) -> Option<String> {
    let data = std::fs::read(path).ok()?;
    let face = ttf_parser::Face::parse(&data, 0).ok()?;
    face.glyph_index('가')?;
    let names: Vec<_> = face.names().into_iter().filter(|n| n.name_id == ttf_parser::name_id::FULL_NAME).collect();
    let korean = names.iter().find(|n| n.language() == ttf_parser::Language::Korean_Korea).and_then(|n| n.to_string());
    let english = names.iter().find(|n| n.language() == ttf_parser::Language::English_UnitedStates).and_then(|n| n.to_string());
    korean.or(english).or_else(|| path.file_stem().map(|s| s.to_string_lossy().into_owned()))
}

static REGULAR: &[u8] = include_bytes!("../../../assets/fonts/NanumGothic-Regular.ttf");
static BOLD: &[u8] = include_bytes!("../../../assets/fonts/NanumGothic-Bold.ttf");

pub(crate) fn paint(c: Rgba, alpha: f32) -> Paint<'static> {
    let mut p = Paint::default();
    p.set_color_rgba8(c.0, c.1, c.2, (c.3 as f32 * alpha.clamp(0.0, 1.0)).round() as u8);
    p.anti_alias = true;
    p
}

impl Default for TextRenderer {
    fn default() -> Self {
        TextRenderer {
            regular: FontArc::try_from_slice(REGULAR).expect("bundled font"),
            bold: FontArc::try_from_slice(BOLD).expect("bundled font"),
            custom: Mutex::default(),
        }
    }
}

impl TextRenderer {
    fn font(&self, style: &SubtitleStyle) -> FontArc {
        if let Some(path) = &style.font {
            let mut custom = self.custom.lock().unwrap();
            let font = custom.entry(path.clone()).or_insert_with(|| load_font(Path::new(path)));
            if let Some(f) = font {
                return f.clone();
            }
        }
        if style.bold { self.bold.clone() } else { self.regular.clone() }
    }

    fn width(&self, font: &FontArc, scale: PxScale, text: &str) -> f32 {
        let sf = font.as_scaled(scale);
        let mut prev: Option<GlyphId> = None;
        let mut w = 0.0;
        for c in text.chars() {
            let id = sf.glyph_id(c);
            if let Some(p) = prev {
                w += sf.kern(p, id);
            }
            w += sf.h_advance(id);
            prev = Some(id);
        }
        w
    }

    /// Breaks text into lines no wider than `max`, preferring spaces, else any character.
    fn wrap(&self, font: &FontArc, scale: PxScale, text: &str, max: f32) -> Vec<String> {
        let mut lines = Vec::new();
        for para in text.lines() {
            let mut line = String::new();
            for word in para.split_inclusive(' ') {
                let candidate = format!("{line}{word}");
                if self.width(font, scale, candidate.trim_end()) <= max || line.is_empty() {
                    line = candidate;
                } else {
                    lines.push(line.trim_end().to_string());
                    line = word.to_string();
                }
                // A single word wider than the line: break it by characters.
                while self.width(font, scale, line.trim_end()) > max && line.chars().count() > 1 {
                    let mut cut = String::new();
                    for c in line.chars() {
                        if self.width(font, scale, &format!("{cut}{c}")) > max && !cut.is_empty() {
                            break;
                        }
                        cut.push(c);
                    }
                    let rest = line[cut.len()..].to_string();
                    lines.push(cut);
                    line = rest;
                }
            }
            lines.push(line.trim_end().to_string());
        }
        lines.retain(|l| !l.is_empty());
        lines
    }

    /// Keep authored breaks. For each paragraph, first minimize line count,
    /// then minimize squared unused width including the final line. Use a
    /// fixed scale so preview and export choose the same breaks.
    fn subtitle_lines(&self, font: &FontArc, text: &str, max_em: f32) -> Vec<String> {
        let scale = PxScale::from(100.0);
        let max = max_em * scale.x;
        let mut lines = Vec::new();
        for para in text.lines().map(str::trim).filter(|s| !s.is_empty()) {
            if self.width(font, scale, para) <= max {
                lines.push(para.to_owned());
                continue;
            }
            // Allow breaks inside a word only if it cannot fit on its own.
            let mut cuts = vec![0];
            let mut offset = 0;
            for part in para.split_inclusive(char::is_whitespace) {
                let word = part.trim_end();
                if self.width(font, scale, word) > max {
                    cuts.extend(word.char_indices().skip(1).map(|(i, _)| offset + i));
                }
                offset += part.len();
                if part == word || !para[offset..].starts_with(char::is_whitespace) {
                    cuts.push(offset);
                }
            }
            // (line count, cost, next cut). Search only until the row fills.
            let sf = font.as_scaled(scale);
            let n = cuts.len() - 1;
            let mut best = vec![(0usize, 0.0_f32, n); n + 1];
            for i in (0..n).rev() {
                let mut choice = (usize::MAX, f32::INFINITY, n);
                // Extend each candidate in place instead of remeasuring its prefix.
                let mut pen = 0.0;
                let mut width = 0.0;
                let mut prev = None;
                for j in i + 1..=n {
                    for c in para[cuts[j - 1]..cuts[j]].chars() {
                        let id = sf.glyph_id(c);
                        if let Some(p) = prev {
                            pen += sf.kern(p, id);
                        }
                        pen += sf.h_advance(id);
                        prev = Some(id);
                        if !c.is_whitespace() {
                            width = pen;
                        }
                    }
                    let line = para[cuts[i]..cuts[j]].trim_end();
                    if width > max && j > i + 1 {
                        break;
                    }
                    let (count, cost, _) = best[j];
                    let mut penalty = (max - width).powi(2);
                    // Prefer a natural pause when two splits are close.
                    if j < n && line.ends_with([',', '.', '!', '?', '，', '。', '、', '！', '？']) {
                        penalty -= 0.015 * max * max;
                    }
                    let candidate = (count + 1, cost + penalty, j);
                    if candidate < choice {
                        choice = candidate;
                    }
                }
                best[i] = choice;
            }
            let mut i = 0;
            while i < n {
                let next = best[i].2;
                lines.push(para[cuts[i]..cuts[next]].trim_end().to_owned());
                i = next;
            }
        }
        lines
    }

    fn layout(&self, text: &str, style: &SubtitleStyle, w: f32, h: f32, subtitle: bool) -> (FontArc, f32, Vec<String>) {
        let font = self.font(style);
        let size = (style.size * h).max(4.0);
        let lines =
            if subtitle { self.subtitle_lines(&font, text, 0.9 * w / size) } else { self.wrap(&font, PxScale::from(size), text, w * 0.9) };
        (font, size, lines)
    }

    fn line_path(&self, font: &FontArc, scale: PxScale, text: &str, x: f32, baseline: f32) -> Option<tiny_skia::Path> {
        let sf = font.as_scaled(scale);
        let (sx, sy) = (sf.h_scale_factor(), sf.v_scale_factor());
        let mut pb = PathBuilder::new();
        let mut pen = x;
        let mut prev: Option<GlyphId> = None;
        for c in text.chars() {
            let id = sf.glyph_id(c);
            if let Some(p) = prev {
                pen += sf.kern(p, id);
            }
            if let Some(outline) = font.outline(id) {
                let map = |p: ab_glyph::Point| (pen + p.x * sx, baseline - p.y * sy);
                let mut start: Option<(f32, f32)> = None;
                let mut last: Option<(f32, f32)> = None;
                for curve in &outline.curves {
                    let (p0, end) = match curve {
                        OutlineCurve::Line(a, b) => (map(*a), map(*b)),
                        OutlineCurve::Quad(a, _, c) => (map(*a), map(*c)),
                        OutlineCurve::Cubic(a, _, _, d) => (map(*a), map(*d)),
                    };
                    if last != Some(p0) {
                        pb.move_to(p0.0, p0.1);
                        start = Some(p0);
                    }
                    match curve {
                        OutlineCurve::Line(_, _) => pb.line_to(end.0, end.1),
                        OutlineCurve::Quad(_, b, _) => {
                            let b = map(*b);
                            pb.quad_to(b.0, b.1, end.0, end.1)
                        }
                        OutlineCurve::Cubic(_, b, c, _) => {
                            let (b, c) = (map(*b), map(*c));
                            pb.cubic_to(b.0, b.1, c.0, c.1, end.0, end.1)
                        }
                    }
                    if Some(end) == start {
                        pb.close();
                        last = None;
                    } else {
                        last = Some(end);
                    }
                }
            }
            pen += sf.h_advance(id);
            prev = Some(id);
        }
        pb.finish()
    }

    /// Draws subtitle text centred at `center_x`, its last baseline `bottom` up from the bottom.
    pub fn draw_subtitle(&self, pixmap: &mut Pixmap, text: &str, style: &SubtitleStyle, alpha: f32, fx: TextFx) {
        let (w, h) = (pixmap.width() as f32, pixmap.height() as f32);
        self.draw_lines(
            pixmap,
            self.layout(text, style, w, h, true),
            style,
            w * style.center_x.clamp(0.0, 1.0),
            h * (1.0 - style.bottom),
            alpha,
            fx,
        );
    }

    /// Size of a wrapped text block as `(width, height)` in pixels of a `w`×`h` frame,
    /// measured from the top of the first line to the last baseline.
    pub fn block_size(&self, text: &str, style: &SubtitleStyle, w: f32, h: f32) -> (f32, f32) {
        self.measure(self.layout(text, style, w, h, false))
    }

    pub(crate) fn subtitle_size(&self, text: &str, style: &SubtitleStyle, w: f32, h: f32) -> (f32, f32) {
        self.measure(self.layout(text, style, w, h, true))
    }

    fn measure(&self, (font, size, lines): (FontArc, f32, Vec<String>)) -> (f32, f32) {
        let scale = PxScale::from(size);
        let font = &font;
        let widest = lines.iter().map(|l| self.width(font, scale, l)).fold(0.0, f32::max);
        let height = if lines.is_empty() { 0.0 } else { (lines.len() - 1) as f32 * size * 1.3 + size * 0.95 };
        (widest, height)
    }

    /// Draws wrapped text centred on `cx`, with the last line's baseline at `baseline_y`.
    #[allow(clippy::too_many_arguments)]
    pub fn draw_block(&self, pixmap: &mut Pixmap, text: &str, style: &SubtitleStyle, cx: f32, baseline_y: f32, alpha: f32, fx: TextFx) {
        let (w, h) = (pixmap.width() as f32, pixmap.height() as f32);
        self.draw_lines(pixmap, self.layout(text, style, w, h, false), style, cx, baseline_y, alpha, fx);
    }

    #[allow(clippy::too_many_arguments)]
    fn draw_lines(
        &self,
        pixmap: &mut Pixmap,
        (font, size, lines): (FontArc, f32, Vec<String>),
        style: &SubtitleStyle,
        cx: f32,
        baseline_y: f32,
        alpha: f32,
        fx: TextFx,
    ) {
        let h = pixmap.height() as f32;
        let scale = PxScale::from(size);
        let font = &font;
        if alpha <= 0.0 || lines.is_empty() {
            return;
        }
        let line_h = size * 1.3;
        let last_baseline = baseline_y + fx.dy * h;
        let stroke_w = style.outline_width * size * 2.0;
        // Scale and rotate around the centre of the block.
        let centre_y = last_baseline - ((lines.len() - 1) as f32 * line_h + size * 0.95) / 2.0;
        let ts = Transform::from_translate(cx, centre_y)
            .pre_rotate(fx.rotation)
            .pre_scale(fx.scale.max(0.01), fx.scale.max(0.01))
            .pre_translate(-cx, -centre_y);
        // Typewriter: only the first characters, keeping the full text's line layout.
        let total: usize = lines.iter().map(|l| l.chars().count()).sum();
        let mut budget = (total as f32 * fx.reveal.clamp(0.0, 1.0)).ceil() as usize;

        if let Some(bg) = style.box_color {
            let widest = lines.iter().map(|l| self.width(font, scale, l)).fold(0.0, f32::max);
            let pad = size * 0.35;
            let top = last_baseline - (lines.len() - 1) as f32 * line_h - size * 0.95 - pad;
            let bottom = last_baseline + size * 0.3 + pad;
            if let Some(r) = Rect::from_ltrb(cx - widest / 2.0 - pad, top, cx + widest / 2.0 + pad, bottom) {
                pixmap.fill_rect(r, &paint(bg, alpha), ts, None);
            }
        }

        for (i, line) in lines.iter().enumerate() {
            let baseline = last_baseline - (lines.len() - 1 - i) as f32 * line_h;
            let x = cx - self.width(font, scale, line) / 2.0;
            let shown: String = line.chars().take(budget).collect();
            budget = budget.saturating_sub(line.chars().count());
            let Some(path) = self.line_path(font, scale, &shown, x, baseline) else { continue };
            if stroke_w > 0.0 && style.outline.3 > 0 {
                let stroke = Stroke { width: stroke_w, line_join: LineJoin::Round, ..Stroke::default() };
                pixmap.stroke_path(&path, &paint(style.outline, alpha), &stroke, ts, None);
            }
            pixmap.fill_path(&path, &paint(style.color, alpha), FillRule::Winding, ts, None);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn balances_lyrics_without_changing_words_or_authored_breaks() {
        let r = TextRenderer::default();
        let font = &r.regular;
        let text = "Losing my head, spinnin' 'round and 'round";
        let scale = PxScale::from(100.0);
        let max = r.width(font, scale, "Losing my head, spinnin' 'round and") + 1.0;
        let lines = r.subtitle_lines(font, text, max / 100.0);
        assert_eq!(lines.len(), 2);
        assert_eq!(lines.join(" "), text);
        assert!(lines.iter().all(|l| (max * 0.35..=max).contains(&r.width(font, scale, l))));
        assert_eq!(r.subtitle_lines(font, "한 줄  가사\r\nSecond line", 30.0), ["한 줄  가사", "Second line"]);
        assert_eq!(
            r.subtitle_lines(font, "가 나 다 라 마 바", r.width(font, scale, "가 나 다 라 마") / 100.0 + 0.01),
            ["가 나 다", "라 마 바"]
        );
    }

    #[test]
    fn balances_unspaced_lyrics_across_three_lines_and_matches_preview() {
        let r = TextRenderer::default();
        let text = "가나다라마바사아자차카타";
        let max = r.width(&r.regular, PxScale::from(100.0), "가나다라마") / 100.0 + 0.01;
        assert_eq!(r.subtitle_lines(&r.regular, text, max), ["가나다라", "마바사아", "자차카타"]);
        let style = SubtitleStyle::default();
        assert_eq!(r.layout(text, &style, 360.0, 640.0, true).2, r.layout(text, &style, 1080.0, 1920.0, true).2);
    }

    #[test]
    fn reads_korean_font_names_and_custom_fonts() {
        let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../assets/fonts/NanumGothic-Regular.ttf");
        let name = korean_font_name(&path).unwrap();
        assert!(name.contains("나눔") || name.contains("Nanum"), "{name}");
        let style = SubtitleStyle { font: Some(path.to_string_lossy().into_owned()), ..SubtitleStyle::default() };
        let mut pixmap = tiny_skia::Pixmap::new(320, 180).unwrap();
        TextRenderer::default().draw_subtitle(&mut pixmap, "가나다", &style, 1.0, TextFx::default());
        assert!(pixmap.pixels().iter().any(|p| p.alpha() > 0));
        // A missing font falls back to the bundled one instead of drawing nothing.
        let style = SubtitleStyle { font: Some("/nope.ttf".into()), ..SubtitleStyle::default() };
        let mut pixmap = tiny_skia::Pixmap::new(320, 180).unwrap();
        TextRenderer::default().draw_subtitle(&mut pixmap, "가나다", &style, 1.0, TextFx::default());
        assert!(pixmap.pixels().iter().any(|p| p.alpha() > 0));
    }
}

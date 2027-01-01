//! A layout can be repeated without regrouping pictures or moving an SRT cut.
use super::{arg, file_name, opt};
use mv_core::{MediaKind, Project, Region, Scene, Template};
use serde_json::Value;

pub(super) struct Layout {
    pub template: Template,
    pub regions: Vec<Region>,
    ratio: f32,
}

impl Layout {
    pub fn read(cmd: &Value) -> Result<Self, String> {
        let template: Template = arg(cmd, "template")?;
        let regions: Vec<Region> = if cmd.get("regions").is_some() { arg(cmd, "regions")? } else { vec![] };
        if !regions.is_empty()
            && (regions.len() != template.cell_count() || regions.iter().any(|p| p.len() < 3 || mv_core::regions::region_area(p) < 0.00001))
        {
            return Err("분할 모양을 확인해 주세요".into());
        }
        Ok(Self { template, regions, ratio: template.default_ratio() })
    }

    fn from_scene(s: &Scene) -> Self {
        Self { template: s.template, regions: s.regions.clone(), ratio: s.ratio }
    }

    fn matches(&self, s: &Scene) -> bool {
        if !self.regions.is_empty() {
            return self.regions == s.regions;
        }
        s.regions.is_empty() && self.template == s.template && (!self.template.uses_ratio() || self.ratio == s.ratio)
    }

    fn blank(&self, p: &mut Project) -> Scene {
        let mut s = p.new_scene(self.template, vec![]);
        s.regions.clone_from(&self.regions);
        s.ratio = self.ratio;
        s.init_region_fill();
        s
    }

    // Used after ordinary template edits, including new scenes for overflow.
    pub fn clip(&self, scenes: &mut [Scene]) {
        if !self.regions.is_empty() {
            for s in scenes {
                s.regions.clone_from(&self.regions);
            }
        }
    }

    fn apply(&self, s: &mut Scene) -> Result<(), String> {
        if self.matches(s) {
            return Ok(());
        }
        let count = if self.regions.is_empty() { self.template.cell_count() } else { self.regions.len() };
        // A split view of one photo has a single source.
        if s.cells.iter().all(|c| c.full_frame && c.media == s.cells[0].media) {
            s.cells.truncate(1);
        }
        if s.cells.iter().skip(count).any(|c| c.media.is_some()) {
            return Err("새 배치보다 사진이 많아요. 사진을 먼저 빼거나 ‘사진 다시 묶기’를 선택하세요".into());
        }
        s.cells.truncate(count);
        for c in &mut s.cells {
            c.full_frame = false;
        }
        s.template = self.template;
        s.ratio = self.ratio;
        s.regions.clone_from(&self.regions);
        s.region_fill_initialized = false;
        s.init_region_fill();
        Ok(())
    }
}

pub(super) fn repeat(p: &mut Project, cmd: &Value) -> Result<usize, String> {
    let layout = if let Some(index) = opt::<usize>(cmd, "source") {
        Layout::from_scene(p.scenes.get(index).ok_or("원본 장면이 없어요")?)
    } else {
        Layout::read(cmd)?
    };
    if p.scenes.is_empty() && p.lyric_slots() == 0 {
        let mut scene = layout.blank(p);
        if let Some((_, end)) = p.audio_range() {
            scene.duration_ms = end.max(1);
        }
        p.scenes.push(scene);
    }
    let start = opt(cmd, "start").unwrap_or(0);
    let end = opt(cmd, "end").unwrap_or(p.scenes.len() - 1);
    for s in p.scenes.get_mut(start..=end).ok_or("장면 범위를 확인해 주세요")? {
        layout.apply(s)?;
    }
    Ok(end - start + 1)
}

// None means the first batch determines the number of shots in a blank project.
pub(super) fn vacancies(p: &Project, start: usize, cell: usize) -> Result<Option<Vec<usize>>, String> {
    let first = p.scenes.get(start).ok_or("장면이 없어요")?;
    let empty = |s: &Scene| s.cells.get(cell).is_none_or(|c| c.media.is_none());
    if first.cell_count() < 2 || cell >= first.cell_count() || !empty(first) {
        return Err("분할된 빈칸을 선택해 주세요".into());
    }
    if p.scenes.len() == 1 && first.is_empty() && p.lyrics.is_empty() {
        return Ok(None);
    }
    let layout = Layout::from_scene(first);
    let slots =
        p.scenes.iter().enumerate().skip(start).take_while(|(_, s)| layout.matches(s)).filter_map(|(i, s)| empty(s).then_some(i)).collect();
    Ok(Some(slots))
}

pub(super) fn fill(p: &mut Project, cmd: &Value) -> Result<usize, String> {
    let start = arg(cmd, "scene")?;
    let cell = arg(cmd, "cell")?;
    let paths: Vec<String> = arg(cmd, "paths")?;
    if paths.is_empty() {
        return Err("사진을 선택해 주세요".into());
    }
    let slots = match vacancies(p, start, cell)? {
        Some(indices) => indices,
        None => {
            let layout = Layout::from_scene(&p.scenes[0]);
            let total = p.audio_range().map(|(_, end)| end);
            if total.is_some_and(|ms| ms < paths.len() as u64 * mv_core::MIN_SCENE_MS) {
                return Err("곡 길이에 비해 사진이 많아요. 장수를 줄여 주세요".into());
            }
            for _ in 1..paths.len() {
                let s = layout.blank(p);
                p.scenes.push(s);
            }
            if let Some(ms) = total {
                p.spread_evenly(ms);
            }
            (0..paths.len()).collect()
        }
    };
    if paths.len() > slots.len() {
        return Err(format!("이 구간의 같은 위치에 빈칸이 {}개 있어요", slots.len()));
    }
    for (path, i) in paths.iter().zip(slots) {
        let id = p.add_media(&file_name(path), path, MediaKind::Image, None);
        p.set_cell_media(i, cell, id);
    }
    Ok(paths.len())
}

#[cfg(test)]
mod tests {
    use super::super::Engine;
    use mv_core::{MediaKind, Project};
    use serde_json::{Value, json};

    fn run(e: &Engine, cmd: Value) -> Value {
        let r = e.call(&cmd);
        assert!(r.get("error").is_none(), "{cmd}: {r}");
        r["result"].clone()
    }

    fn name(p: &Project, i: usize, k: usize) -> &str {
        &p.media(p.scenes[i].cells[k].media.unwrap()).unwrap().name
    }

    #[test]
    fn right_first_creates_shots_then_left_is_independent_and_undoable() {
        let e = Engine::default();
        let mut p = Project::default();
        let song = p.add_media("song", "/song", MediaKind::Audio, Some(9001));
        p.set_audio(song);
        e.replace(p);
        run(&e, json!({"op":"repeat_layout","template":"Columns2"}));
        assert_eq!(run(&e, json!({"op":"column_slots","scene":0,"cell":1})), -1);
        run(&e, json!({"op":"fill_column","scene":0,"cell":1,"paths":["r1","r2","r3"]}));
        let right = e.project();
        assert_eq!(right.scenes.len(), 3);
        assert_eq!(right.total_ms(), 9001);
        assert!(right.scenes.iter().all(|s| s.cells[0].media.is_none()));
        run(&e, json!({"op":"fill_column","scene":0,"cell":0,"paths":["l1","l2"]}));
        let both = e.project();
        assert_eq!(name(&both, 1, 0), "l2");
        assert_eq!(name(&both, 1, 1), "r2");
        assert_eq!(name(&both, 2, 1), "r3");
        assert_eq!(both.total_ms(), 9001);
        run(&e, json!({"op":"undo"}));
        assert_eq!(e.project(), right);
        run(&e, json!({"op":"redo"}));
        assert_eq!(e.project(), both);
    }

    #[test]
    fn skip_used_cells_stop_at_layout_change_and_preserve_subsecond_cuts() {
        let e = Engine::default();
        run(&e, json!({"op":"new","width":100,"height":100}));
        run(&e, json!({"op":"set_lyrics","lyrics":[{"start_ms":50,"end_ms":1000,"text":"a"},{"start_ms":1075,"end_ms":2200,"text":"b"}]}));
        run(&e, json!({"op":"repeat_layout","template":"Grid4"}));
        let cuts = |p: &Project| p.scenes.iter().map(|s| (s.id, s.duration_ms)).collect::<Vec<_>>();
        let before = cuts(&e.project());
        assert_eq!(before.len(), 4);
        assert_eq!(before[2].1, 75);
        run(&e, json!({"op":"repeat_layout","template":"Rows2","start":3,"end":3}));
        run(&e, json!({"op":"set_cell_image","scene":1,"cell":2,"path":"existing"}));
        let start = e.project();
        assert_eq!(run(&e, json!({"op":"column_slots","scene":0,"cell":2})), 2);
        let bad = e.call(&json!({"op":"fill_column","scene":0,"cell":2,"paths":["one","two","extra"]}));
        assert!(bad["error"].is_string());
        assert_eq!(e.project(), start);
        run(&e, json!({"op":"fill_column","scene":0,"cell":2,"paths":["one","two"]}));
        let p = e.project();
        assert_eq!(name(&p, 0, 2), "one");
        assert_eq!(name(&p, 1, 2), "existing");
        assert_eq!(name(&p, 2, 2), "two");
        assert!(p.scenes[3].is_empty());
        assert_eq!(cuts(&p), before);
        assert_eq!(p.lyrics, start.lyrics);
    }

    #[test]
    fn custom_mask_survives_creation_copy_save_and_shared_photo_split() {
        let e = Engine::default();
        run(&e, json!({"op":"new","width":100,"height":100}));
        let regions = json!([[{"x":0,"y":0},{"x":1,"y":1},{"x":0,"y":1}],[{"x":0,"y":0},{"x":1,"y":0},{"x":1,"y":1}]]);
        run(&e, json!({"op":"repeat_layout","template":"Columns2","regions":regions}));
        run(&e, json!({"op":"fill_column","scene":0,"cell":0,"paths":["a","b","c"]}));
        run(&e, json!({"op":"set_template","index":0,"template":"Columns2","regions":regions,"full_frame":true}));
        run(&e, json!({"op":"set_template","index":1,"template":"Single"}));
        assert_eq!(run(&e, json!({"op":"column_slots","scene":2,"cell":1})), 1);
        run(&e, json!({"op":"repeat_layout","source":0}));
        let p = mv_core::io::from_json(&mv_core::io::to_json(&e.project())).unwrap();
        assert!(p.scenes[0].cells.iter().all(|c| c.full_frame));
        assert_eq!(name(&p, 1, 0), "b");
        for s in &p.scenes {
            assert_eq!(s.cell_at(0.1, 0.8), Some(0));
            assert_eq!(s.cell_at(0.9, 0.1), Some(1));
        }
    }
}

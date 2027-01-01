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

// Reverse slots, including implicit empty ones. Each photo carries its own
// entrance, framing and animation. The mask and the scene timing stay put.
pub(super) fn reverse_positions(scene: &mut Scene) -> Result<(), String> {
    let capacity = scene.cell_count();
    if capacity < 2 || scene.is_empty() || scene.cells.len() > capacity {
        return Err("사진이 있는 분할 장면을 선택해 주세요".into());
    }
    scene.cells.resize_with(capacity, mv_core::Cell::default);
    scene.cells.reverse();
    Ok(())
}

// A range becomes cumulative split screens. Unlike regroup, every original
// cut is represented by a cell entrance, even if the cut is an SRT boundary.
pub(super) fn timed(p: &mut Project, cmd: &Value) -> Result<usize, String> {
    let start: usize = arg(cmd, "start")?;
    let first = p.scenes.get(start).ok_or("시작 장면을 확인해 주세요")?;
    let single = |s: &Scene| s.cells.iter().filter(|c| c.media.is_some()).count() == 1;
    let (layout, end) = if opt(cmd, "from_next").unwrap_or(false) {
        let count = p.scenes[start..].iter().take(first.cell_count()).take_while(|s| single(s)).count();
        if count < 2 {
            return Err("바로 다음에 사진 한 장이 있는 장면이 필요해요".into());
        }
        (Layout::from_scene(first), start + count - 1)
    } else {
        (Layout::read(cmd)?, arg::<usize>(cmd, "end")?)
    };
    let per = if layout.regions.is_empty() { layout.template.cell_count() } else { layout.regions.len() };
    if end >= p.scenes.len() || end <= start || per < 2 {
        return Err("장면 범위를 확인해 주세요".into());
    }
    // One choice makes one scene. Extra selected shots stay at their original time.
    let end = end.min(start + per - 1);
    let selected = &p.scenes[start..=end];
    if !selected.iter().all(single) {
        return Err("사진이 한 장씩 있는 연속 장면을 선택해 주세요".into());
    }
    let mut scene = first.clone();
    scene.template = layout.template;
    scene.ratio = layout.ratio;
    scene.regions = layout.regions;
    scene.cells.clear();
    scene.duration_ms = 0;
    scene.fade_out_ms = p.scenes[end].fade_out_ms;
    scene.fade_out_photo_only = p.scenes[end].fade_out_photo_only;
    for source in selected {
        let mut cell = source.cells.iter().find(|c| c.media.is_some()).unwrap().clone();
        if cell.look.is_none() && source.look != scene.look {
            cell.look = Some(source.look.unwrap_or(p.settings.look));
        }
        cell.full_frame = false;
        cell.entrance_order = scene.cells.len() as u32;
        cell.entrance = Some(mv_core::CellEntrance { start_ms: Some(scene.duration_ms as i64), fade_ms: Some(0) });
        scene.cells.push(cell);
        scene.duration_ms += source.duration_ms;
    }
    scene.region_fill_initialized = false;
    scene.init_region_fill();
    // Verify each original cut, including the end shared with the untouched suffix.
    let mut expected = 0;
    for (cell, old) in scene.cells.iter().zip(selected) {
        if cell.entrance.and_then(|e| e.start_ms) != Some(expected as i64) || !old.cells.iter().any(|c| c.media == cell.media) {
            return Err("원래 사진의 시작 시간을 유지할 수 없어요".into());
        }
        expected += old.duration_ms;
    }
    if scene.cells.len() != selected.len() || expected != scene.duration_ms {
        return Err("원래 구간 길이를 유지할 수 없어요".into());
    }
    if opt(cmd, "reverse_positions").unwrap_or(false) {
        reverse_positions(&mut scene)?;
    }
    p.scenes.splice(start..=end, [scene]);
    Ok(1)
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

    fn timed_project() -> Engine {
        let e = Engine::default();
        run(&e, json!({"op":"new","width":90,"height":160}));
        let mut p = (*e.project()).clone();
        let mut at = 0;
        for (name, duration) in [("intro", 350), ("a", 500), ("b", 700), ("c", 920), ("next", 2100)] {
            let id = p.add_media(name, name, MediaKind::Image, None);
            let mut scene = p.new_scene(mv_core::Template::Single, vec![p.new_cell(id)]);
            scene.duration_ms = duration;
            p.scenes.push(scene);
            p.lyrics.push(mv_core::Lyric { start_ms: at, end_ms: at + duration, text: name.into() });
            at += duration;
        }
        e.replace(p);
        e
    }

    #[test]
    fn timed_layout_and_next_preserve_srt_cuts_and_undo() {
        for from_next in [false, true] {
            let e = timed_project();
            if from_next {
                run(&e, json!({"op":"set_template","index":1,"template":"Columns3"}));
            }
            let before = e.project();
            let result = run(&e, json!({"op":"timed_layout","start":1,"end":3,"template":"Columns3","from_next":from_next}));
            assert_eq!(result, 1);
            let p = e.project();
            assert_eq!(p.scenes.len(), 3);
            assert_eq!(p.scenes[0], before.scenes[0]);
            assert_eq!(p.scenes[2], before.scenes[4]);
            assert_eq!(p.scene_start_ms(2), before.scene_start_ms(4));
            assert_eq!(p.total_ms(), before.total_ms());
            assert_eq!(p.lyrics, before.lyrics);
            assert_eq!(p.cue_edges(), before.cue_edges());
            let scene = &p.scenes[1];
            assert_eq!(scene.duration_ms, 2120);
            assert_eq!([0, 1, 2].map(|k| name(&p, 1, k)), ["a", "b", "c"]);
            for (k, t) in [0, 500, 1200].into_iter().enumerate() {
                let entrance = scene.cells[k].entrance.unwrap();
                assert_eq!(entrance.start_ms, Some(t));
                assert_eq!(scene.cells[k].entrance_order, k as u32);
                let fade = scene.entrance_fade_ms(k, 30);
                if t > 0 {
                    assert_eq!(entrance.opacity(t as u64 - 1, fade), 0.0);
                }
                assert_eq!(entrance.opacity(t as u64, fade), 1.0);
                assert_eq!(entrance.opacity(2119, fade), 1.0);
            }
            let saved = mv_core::io::from_json(&mv_core::io::to_json(&p)).unwrap();
            assert_eq!(saved.scenes, p.scenes);
            let bad = e.call(&json!({"op":"remove_scenes","indices":[0]}));
            assert!(bad.get("error").is_some());
            assert_eq!(e.project(), p);
            run(&e, json!({"op":"undo"}));
            assert_eq!(e.project(), before);
            run(&e, json!({"op":"redo"}));
            assert_eq!(e.project(), p);
        }
    }

    #[test]
    fn all_split_templates_fill_in_order_for_short_exact_and_long_selections() {
        for template in mv_core::Template::ALL {
            let capacity = template.cell_count();
            if capacity < 2 {
                continue;
            }
            for count in 2..=7 {
                let e = Engine::default();
                let mut p = Project::new(90, 160);
                let mut at = 0;
                for k in 0..8 {
                    let path = format!("{k}.png");
                    let id = p.add_media(&path, &path, MediaKind::Image, None);
                    let mut s = p.new_scene(mv_core::Template::Single, vec![p.new_cell(id)]);
                    s.duration_ms = 125 + k * 51;
                    let end = at + s.duration_ms;
                    p.lyrics.push(mv_core::Lyric { start_ms: at, end_ms: end, text: path });
                    p.scenes.push(s);
                    at = end;
                }
                e.replace(p);
                let before = e.project();
                run(&e, json!({"op":"timed_layout","start":0,"end":count-1,"template":template}));
                let p = e.project();
                let used = capacity.min(count);
                let s = &p.scenes[0];
                assert_eq!(s.cell_count(), capacity);
                assert_eq!(s.cells.len(), used);
                for (i, cell) in s.cells.iter().enumerate() {
                    assert_eq!(cell.media, before.scenes[i].cells[0].media);
                    assert_eq!(cell.entrance_order, i as u32);
                    let entrance = cell.entrance.unwrap();
                    assert_eq!(entrance.start_ms, Some(before.scene_start_ms(i) as i64));
                    assert_eq!(entrance.fade_ms, Some(0));
                }
                assert_eq!(s.duration_ms, before.scene_start_ms(used));
                assert_eq!(p.scenes[1..], before.scenes[used..]);
                assert_eq!(p.lyrics, before.lyrics);
                assert_eq!(p.total_ms(), before.total_ms());
            }
        }
    }

    #[test]
    fn reversed_slots_keep_original_entrances_even_with_blanks_or_excess() {
        for template in mv_core::Template::ALL {
            let capacity = template.cell_count();
            if capacity < 2 {
                continue;
            }
            for count in 2..=4 {
                let e = timed_project();
                let before = e.project();
                let cmd = json!({"op":"timed_layout","start":1,"end":count,"template":template,"reverse_positions":true});
                run(&e, cmd);
                let p = e.project();
                let used = capacity.min(count);
                let s = &p.scenes[1];
                assert_eq!(s.cells.len(), capacity);
                assert!(s.cells[..capacity - used].iter().all(|c| c.media.is_none()));
                for (i, cell) in s.cells.iter().rev().take(used).enumerate() {
                    assert_eq!(cell.media, before.scenes[i + 1].cells[0].media);
                    assert_eq!(cell.entrance_order, i as u32);
                    let t = before.scene_start_ms(i + 1) - before.scene_start_ms(1);
                    assert_eq!(cell.entrance.unwrap().start_ms, Some(t as i64));
                    assert_eq!(cell.entrance.unwrap().fade_ms, Some(0));
                }
                assert_eq!(p.scenes[2..], before.scenes[used + 1..]);
                assert_eq!(p.cue_edges(), before.cue_edges());
                assert_eq!(p.lyrics, before.lyrics);
                assert_eq!(p.total_ms(), before.total_ms());
                run(&e, json!({"op":"undo"}));
                assert_eq!(e.project(), before);
                run(&e, json!({"op":"redo"}));
                assert_eq!(e.project(), p);
            }
        }
    }

    #[test]
    fn reverse_next_and_existing_splits_keep_masks_and_unused_cells() {
        let e = timed_project();
        run(&e, json!({"op":"set_template","index":1,"template":"Grid6"}));
        run(&e, json!({"op":"timed_layout","start":1,"from_next":true,"reverse_positions":true}));
        let reversed = e.project();
        assert_eq!(name(&reversed, 1, 5), "a");
        assert_eq!(name(&reversed, 1, 4), "b");
        assert!(reversed.scenes[1].cells[0].media.is_none());
        assert!(reversed.scenes[1].cells[1].media.is_none());
        run(&e, json!({"op":"reverse_positions","index":1}));
        let forward = e.project();
        assert_eq!(name(&forward, 1, 0), "a");
        assert_eq!(name(&forward, 1, 1), "b");
        assert_eq!(forward.scenes[1].cells[1].entrance.unwrap().start_ms, Some(500));
        run(&e, json!({"op":"reverse_positions","index":1}));
        assert_eq!(e.project(), reversed);
        let restored = mv_core::io::from_json(&mv_core::io::to_json(&reversed)).unwrap();
        assert_eq!(restored.scenes, reversed.scenes);
    }

    #[test]
    fn timed_layout_stops_at_capacity_or_leaves_a_vacancy() {
        let e = timed_project();
        let before = e.project();
        run(&e, json!({"op":"timed_layout","start":1,"end":3,"template":"Rows2"}));
        let two = e.project();
        assert_eq!(two.scenes[1].duration_ms, 1200);
        assert_eq!(two.scenes[2..], before.scenes[3..]);
        assert_eq!(two.scene_start_ms(2), before.scene_start_ms(3));
        run(&e, json!({"op":"undo"}));
        run(&e, json!({"op":"timed_layout","start":1,"end":3,"template":"Grid4"}));
        let four = e.project();
        assert_eq!(four.scenes[1].cell_count(), 4);
        assert_eq!(four.scenes[1].cells.len(), 3);
        assert_eq!(four.scenes[2], before.scenes[4]);
        assert_eq!(four.lyrics, before.lyrics);
        assert_eq!(four.total_ms(), before.total_ms());
        assert_eq!(run(&e, json!({"op":"column_slots","scene":1,"cell":3})), 1);
    }

    #[test]
    fn timed_split_does_not_consume_empty_or_already_grouped_shots() {
        let e = timed_project();
        run(&e, json!({"op":"clear_scenes","indices":[2]}));
        let before = e.project();
        let cmd = json!({"op":"timed_layout","start":1,"end":3,"template":"Rows3"});
        assert!(e.call(&cmd).get("error").is_some());
        assert_eq!(e.project(), before);
        run(&e, json!({"op":"undo"}));
        run(&e, json!({"op":"timed_layout","start":1,"end":2,"template":"Rows2"}));
        let paired = e.project();
        assert!(e.call(&cmd).get("error").is_some());
        assert_eq!(e.project(), paired);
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

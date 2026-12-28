//! The editing session behind the app: the project, its undo history, decoded
//! music and the preview renderer. The app talks to it in JSON commands.

use std::collections::HashSet;
use std::path::Path;
use std::sync::{Arc, Mutex};

use mv_core::{History, MediaKind, Project, Template, srt};
use mv_media::AudioData;
use mv_render::{ImageCache, Quality, Renderer};
use serde::de::DeserializeOwned;
use serde_json::{Value, json};
use tiny_skia::Pixmap;

use crate::audio;

/// Longest side preview pictures are kept at.
const PREVIEW_SIDE: u32 = 1080;
/// Pictures used this far around the previewed time stay loaded.
const PREVIEW_WINDOW_MS: u64 = 6_000;

/// Decoded music of the project's audio track.
pub struct Song {
    pub path: String,
    pub data: AudioData,
}

#[derive(Default)]
struct State {
    project: Arc<Project>,
    history: History,
    song: Option<Arc<Song>>,
}

pub struct Engine {
    state: Mutex<State>,
    renderer: Renderer,
    preview: ImageCache,
}

type Reply = Result<Value, String>;

fn arg<T: DeserializeOwned>(cmd: &Value, key: &str) -> Result<T, String> {
    let v = cmd.get(key).cloned().unwrap_or(Value::Null);
    serde_json::from_value(v).map_err(|e| format!("'{key}': {e}"))
}

fn opt<T: DeserializeOwned>(cmd: &Value, key: &str) -> Option<T> {
    cmd.get(key).cloned().and_then(|v| serde_json::from_value(v).ok())
}

/// Mobile SRT policy. Keep cue starts and the last end intact. Return the
/// original silent intervals so existing projects can repair just those slots.
fn join_short_gaps(lyrics: &mut [mv_core::Lyric]) -> Vec<std::ops::Range<u64>> {
    let mut gaps = Vec::new();
    let mut covered_until = 0;
    for i in 1..lyrics.len() {
        let next = lyrics[i].start_ms;
        let prev = &mut lyrics[i - 1];
        covered_until = covered_until.max(prev.end_ms);
        if prev.start_ms < prev.end_ms && prev.end_ms == covered_until && next > prev.end_ms && next - prev.end_ms <= 1000 {
            gaps.push(prev.end_ms..next);
            prev.end_ms = next;
        }
    }
    gaps
}

/// Never rebuild the track on an existing edit: keep inserted photos, split
/// layouts and cuts. Only absorb slots entirely inside a newly joined gap.
fn bridge_empty_slots(p: &mut Project, gaps: &[std::ops::Range<u64>]) -> usize {
    let mut gaps = gaps.iter().peekable();
    let mut at = 0;
    let mut removed = 0;
    for scene in std::mem::take(&mut p.scenes) {
        let end = at + scene.duration_ms;
        while gaps.peek().is_some_and(|gap| gap.end <= at) {
            gaps.next();
        }
        if scene.is_empty()
            && gaps.peek().is_some_and(|gap| gap.start <= at && end <= gap.end)
            && let Some(previous) = p.scenes.last_mut()
        {
            previous.duration_ms += scene.duration_ms;
            removed += 1;
        } else {
            p.scenes.push(scene);
        }
        at = end;
    }
    removed
}

/// Automatic zoom/pan and crossfades on (for every scene and new photos), or a
/// clean look: still pictures and hard cuts.
fn set_auto_effects(p: &mut Project, on: bool) {
    use mv_core::{Motion, Transition, TransitionKind};
    let motion = if on { Motion::Auto } else { Motion::None };
    let transition = Transition { kind: if on { TransitionKind::Crossfade } else { TransitionKind::None }, duration_ms: 400 };
    p.settings.default_motion = motion;
    p.settings.default_transition = transition;
    for s in &mut p.scenes {
        s.transition = transition;
        for c in &mut s.cells {
            c.motion = motion;
        }
    }
}

/// Upgrade mobile projects once: all scene photos fit inside their cells, and
/// future insertions/replacements inherit that framing. Keep later manual edits.
fn init_photo_framing(p: &mut Project) {
    use mv_core::{Fit, Motion, Rgba, View};
    if p.settings.default_fit.is_some() {
        return;
    }
    p.settings.default_fit = Some(Fit::Contain);
    p.settings.default_motion = Motion::None;
    p.settings.background = Rgba::BLACK;
    for scene in &mut p.scenes {
        scene.region_fill_initialized = false;
    }
    for cell in p.scenes.iter_mut().flat_map(|s| &mut s.cells) {
        cell.fit = Fit::Contain;
        cell.zoom = 1.0;
        cell.pan_x = 0.0;
        cell.pan_y = 0.0;
        cell.motion = Motion::None;
        cell.start_view = View::default();
        cell.end_view = View::default();
    }
}

/// `media`: one photo id or a list of them.
fn media_list(cmd: &Value) -> Result<Vec<u32>, String> {
    match cmd.get("media") {
        Some(Value::Array(_)) => arg(cmd, "media"),
        _ => Ok(vec![arg(cmd, "media")?]),
    }
}

fn file_name(path: &str) -> String {
    Path::new(path).file_name().map_or_else(|| path.to_string(), |n| n.to_string_lossy().into_owned())
}

impl Default for Engine {
    fn default() -> Self {
        Engine { state: Mutex::default(), renderer: Renderer::new(), preview: ImageCache::new(PREVIEW_SIDE) }
    }
}

impl Engine {
    pub fn project(&self) -> Arc<Project> {
        self.state.lock().unwrap().project.clone()
    }

    /// The decoded music of the current audio track, decoding it on first use.
    pub fn song(&self) -> Result<Option<Arc<Song>>, String> {
        let project = self.project();
        let Some((_, media)) = project.audio_track() else { return Ok(None) };
        if let Some(s) = &self.state.lock().unwrap().song
            && s.path == media.path
        {
            return Ok(Some(s.clone()));
        }
        let song = Arc::new(Song { path: media.path.clone(), data: audio::decode(Path::new(&media.path))? });
        self.state.lock().unwrap().song = Some(song.clone());
        Ok(Some(song))
    }

    /// Renders the frame at `t_ms` as `w`×`h` premultiplied RGBA.
    pub fn render(&self, t_ms: u64, w: u32, h: u32) -> Pixmap {
        let project = self.project();
        let need = project.media_between(t_ms.saturating_sub(PREVIEW_WINDOW_MS), t_ms + PREVIEW_WINDOW_MS);
        let now = project.media_between(t_ms.saturating_sub(1000), t_ms + 1000);
        // Drop pictures far away, keep the rest; load only what this frame needs now.
        self.preview.retain(&need);
        self.preview.load(&project, &now);
        self.renderer.frame(&project, &self.preview, t_ms, w, h, Quality::Fast)
    }

    /// Runs one JSON command. The reply has `project` when the project changed.
    pub fn call(&self, cmd: &Value) -> Value {
        match self.dispatch(cmd) {
            Ok(v) => v,
            Err(e) => json!({ "error": e }),
        }
    }

    fn edit(&self, cmd: &Value, f: impl FnOnce(&mut Project) -> Reply) -> Reply {
        let mut st = self.state.lock().unwrap();
        let before = (*st.project).clone();
        let mut project = before.clone();
        let result = f(&mut project)?;
        project.sync_photo_tray(&before);
        let changed = project != before;
        if changed {
            if cmd.get("history").and_then(Value::as_bool) != Some(false) {
                st.history.push(before);
            }
            st.project = Arc::new(project);
        }
        let mut reply = json!({ "result": result });
        if changed {
            reply["project"] = serde_json::to_value(&*st.project).unwrap_or(Value::Null);
        }
        Ok(reply)
    }

    fn whole(&self) -> Value {
        let st = self.state.lock().unwrap();
        json!({ "project": &*st.project, "can_undo": st.history.can_undo(), "can_redo": st.history.can_redo() })
    }

    fn replace(&self, mut project: Project) {
        init_photo_framing(&mut project);
        for scene in &mut project.scenes {
            scene.init_region_fill();
        }
        project.init_photo_tray();
        let mut st = self.state.lock().unwrap();
        st.project = Arc::new(project);
        st.history.clear();
        st.song = None;
        self.preview.retain(&HashSet::new());
    }

    fn dispatch(&self, cmd: &Value) -> Reply {
        let op = cmd.get("op").and_then(Value::as_str).unwrap_or_default();
        match op {
            "new" => {
                let mut p = Project::new(arg(cmd, "width")?, arg(cmd, "height")?);
                p.settings.default_scene_ms = 2500;
                // Photos go in clean: no zoom/pan, hard cuts. Effects are opt-in.
                set_auto_effects(&mut p, false);
                self.replace(p);
                Ok(self.whole())
            }
            "open" => {
                let path: String = arg(cmd, "path")?;
                let p = mv_core::io::load(Path::new(&path)).map_err(|e| e.to_string())?;
                self.replace(p);
                let mut reply = self.whole();
                let missing: Vec<String> = mv_core::io::missing_media(&self.project()).iter().map(|p| p.display().to_string()).collect();
                reply["missing"] = json!(missing);
                Ok(reply)
            }
            "save" => {
                let path: String = arg(cmd, "path")?;
                mv_core::io::save(&self.project(), Path::new(&path)).map_err(|e| e.to_string())?;
                Ok(json!({}))
            }
            "get" => Ok(self.whole()),
            "undo" | "redo" => {
                let mut st = self.state.lock().unwrap();
                let mut p = (*st.project).clone();
                let done = if op == "undo" { st.history.undo(&mut p) } else { st.history.redo(&mut p) };
                st.project = Arc::new(p);
                drop(st);
                let mut reply = self.whole();
                reply["result"] = json!(done);
                Ok(reply)
            }
            "checkpoint" => {
                let mut st = self.state.lock().unwrap();
                let before = (*st.project).clone();
                st.history.push(before);
                Ok(json!({}))
            }
            "subtitle_rect" => {
                // The current lyric's box (or a sample line's) as fractions of the frame.
                let project = self.project();
                let t: u64 = arg(cmd, "t")?;
                let text = project.lyrics_at(t).next().map_or("자막 위치".to_string(), |l| l.text.clone());
                let (w, h) = (project.settings.width as f32, project.settings.height as f32);
                let r = self.renderer.subtitle_bounds(&project, &text, w, h);
                Ok(json!({ "result": [r.x / w, r.y / h, r.w / w, r.h / h] }))
            }
            "srt_text" => Ok(json!({ "result": srt::write_srt(&self.project().lyrics) })),
            "system_fonts" => {
                // Scanning reads font files: once per run is enough.
                static FONTS: std::sync::OnceLock<Vec<(String, std::path::PathBuf)>> = std::sync::OnceLock::new();
                let fonts = FONTS.get_or_init(mv_render::korean_system_fonts);
                Ok(json!({ "result": fonts.iter().map(|(n, p)| json!({ "name": n, "path": p })).collect::<Vec<_>>() }))
            }
            "font_name" => {
                let path: String = arg(cmd, "path")?;
                Ok(json!({ "result": mv_render::korean_font_name(Path::new(&path)) }))
            }
            "audio_info" => {
                let Some(song) = self.song()? else { return Ok(json!({ "duration_ms": 0 })) };
                let peaks: Vec<u8> = song.data.peaks(50).iter().map(|p| (p.clamp(0.0, 1.0) * 255.0) as u8).collect();
                Ok(json!({ "duration_ms": song.data.duration_ms(), "peaks": peaks, "bucket_ms": 50 }))
            }
            "hit" => self.hit(cmd),
            "overlay_rect" => {
                let project = self.project();
                let id: u32 = arg(cmd, "id")?;
                let o = project.overlays.iter().find(|o| o.id == id).ok_or("no overlay")?;
                if o.text.is_none() {
                    self.preview.load(&project, &HashSet::from([o.media]));
                }
                let (w, h) = (project.settings.width as f32, project.settings.height as f32);
                let r = self.renderer.overlay_bounds(&project, &self.preview, o, w, h);
                Ok(json!({ "result": r.map(|r| [r.x / w, r.y / h, r.w / w, r.h / h]) }))
            }
            "cell_rects" => {
                let project = self.project();
                let index: usize = arg(cmd, "scene")?;
                let scene = project.scenes.get(index).ok_or("no scene")?;
                let (w, h) = (project.settings.width as f32, project.settings.height as f32);
                let rects = Renderer::cell_rects(&project, scene, w, h);
                Ok(json!({ "result": rects.iter().map(|r| [r.x / w, r.y / h, r.w / w, r.h / h]).collect::<Vec<_>>() }))
            }
            _ => self.mutate(op, cmd),
        }
    }

    /// Which cell and overlay are under a point (fractions of the frame) at time `t`.
    fn hit(&self, cmd: &Value) -> Reply {
        let project = self.project();
        let t: u64 = arg(cmd, "t")?;
        let (x, y): (f32, f32) = (arg(cmd, "x")?, arg(cmd, "y")?);
        let (w, h) = (project.settings.width as f32, project.settings.height as f32);
        let overlay = project
            .overlays
            .iter()
            .rev()
            .filter(|o| o.start_ms <= t && t < o.end_ms)
            .find(|o| {
                if o.text.is_none() {
                    self.preview.load(&project, &HashSet::from([o.media]));
                }
                self.renderer.overlay_bounds(&project, &self.preview, o, w, h).is_some_and(|r| r.contains(x * w, y * h))
            })
            .map(|o| o.id);
        let (scene, cell) = match project.scene_at(t) {
            Some((i, _)) => {
                let s = &project.scenes[i];
                let cell = if s.regions.is_empty() {
                    Renderer::cell_rects(&project, s, w, h).iter().position(|r| r.contains(x * w, y * h))
                } else {
                    s.cell_at(x, y)
                };
                (Some(i), cell)
            }
            None => (None, None),
        };
        Ok(json!({ "result": { "scene": scene, "cell": cell, "overlay": overlay } }))
    }

    fn mutate(&self, op: &str, cmd: &Value) -> Reply {
        match op {
            "add_images" => {
                let paths: Vec<String> = arg(cmd, "paths")?;
                let template: Template = opt(cmd, "template").unwrap_or_default();
                self.edit(cmd, |p| {
                    let at = opt::<usize>(cmd, "at").unwrap_or(p.scenes.len()).min(p.scenes.len());
                    let ids: Vec<_> = paths.iter().map(|path| p.add_media(&file_name(path), path, MediaKind::Image, None)).collect();
                    let range = p.insert_images(at, &ids, template);
                    Ok(json!([range.start, range.end]))
                })
            }
            "draw_split" => {
                let (scene, cell): (usize, usize) = (arg(cmd, "scene")?, arg(cmd, "cell")?);
                let stroke: Vec<mv_core::Point> = arg(cmd, "stroke")?;
                self.edit(cmd, |p| {
                    if opt(cmd, "full_frame").unwrap_or(false) {
                        let source = p.scenes.get_mut(scene).and_then(|s| s.cells.get_mut(cell)).ok_or("사진이 없습니다")?;
                        source.full_frame = true;
                    }
                    Ok(json!(p.draw_split(scene, cell, &stroke)?))
                })
            }
            "set_cell_image" => {
                let path: String = arg(cmd, "path")?;
                let (index, cell): (usize, usize) = (arg(cmd, "scene")?, arg(cmd, "cell")?);
                self.edit(cmd, |p| {
                    let id = p.add_media(&file_name(&path), &path, MediaKind::Image, None);
                    p.set_cell_media(index, cell, id);
                    Ok(Value::Null)
                })
            }
            "regroup_range" => {
                let (start, end, template): (usize, usize, Template) = (arg(cmd, "start")?, arg(cmd, "end")?, arg(cmd, "template")?);
                self.edit(cmd, |p| {
                    let r = p.regroup_range(start.min(end), start.max(end), template);
                    Ok(json!([r.start, r.end]))
                })
            }
            "set_scenes" => {
                // Several consecutive scenes edited at once (one undo step).
                let from: usize = arg(cmd, "from")?;
                let scenes: Vec<mv_core::Scene> = arg(cmd, "scenes")?;
                self.edit(cmd, |p| {
                    for (k, mut scene) in scenes.into_iter().enumerate() {
                        let old = p.scenes.get_mut(from + k).ok_or("no scene")?;
                        scene.id = old.id;
                        // Preserve exact SRT edges on style-only edits, including tiny gaps.
                        if scene.duration_ms != old.duration_ms {
                            scene.duration_ms = scene.duration_ms.max(mv_core::MIN_SCENE_MS);
                        }
                        *old = scene;
                    }
                    Ok(Value::Null)
                })
            }
            "set_auto_effects" => {
                let on: bool = arg(cmd, "on")?;
                self.edit(cmd, |p| {
                    set_auto_effects(p, on);
                    Ok(Value::Null)
                })
            }
            "audio_split" => {
                let t: u64 = arg(cmd, "t")?;
                self.edit(cmd, |p| Ok(json!(p.split_audio(t))))
            }
            "audio_remove_part" => {
                let index: usize = arg(cmd, "index")?;
                self.edit(cmd, |p| Ok(json!(p.remove_audio_part(index))))
            }
            "audio_trim" => {
                let (start, t): (bool, u64) = (arg(cmd, "start")?, arg(cmd, "t")?);
                self.edit(cmd, |p| Ok(json!(p.trim_audio(start, t))))
            }
            "reorder_photos" => {
                let (from, to): (usize, usize) = (arg(cmd, "from")?, arg(cmd, "to")?);
                let order: Vec<u32> = arg(cmd, "order")?;
                self.edit(cmd, |p| {
                    if !p.reorder_photos(from, to, &order) {
                        return Err("사진 목록이 바뀌었습니다. 다시 열어 주세요".into());
                    }
                    Ok(Value::Null)
                })
            }
            "clear_scenes" => {
                let indices: Vec<usize> = arg(cmd, "indices")?;
                self.edit(cmd, |p| {
                    p.clear_scenes(&indices);
                    Ok(Value::Null)
                })
            }
            "move_cut" => {
                let (cut, t): (usize, u64) = (arg(cmd, "cut")?, arg(cmd, "t")?);
                self.edit(cmd, |p| Ok(json!(p.move_cut(cut, t))))
            }
            "fill_gap" => {
                let index: usize = arg(cmd, "scene")?;
                let paths: Vec<String> = arg(cmd, "paths")?;
                self.edit(cmd, |p| {
                    let ids: Vec<_> = paths.iter().map(|path| p.add_media(&file_name(path), path, MediaKind::Image, None)).collect();
                    let r = p.fill_gap(index, &ids);
                    Ok(json!([r.start, r.end]))
                })
            }
            "fill_empty" => {
                let paths: Vec<String> = arg(cmd, "paths")?;
                self.edit(cmd, |p| {
                    let ids: Vec<_> = paths.iter().map(|path| p.add_media(&file_name(path), path, MediaKind::Image, None)).collect();
                    Ok(json!(p.fill_empty(&ids)))
                })
            }
            "place_lyric_photos" => {
                let first: usize = arg(cmd, "first")?;
                let last: usize = arg(cmd, "last")?;
                let paths: Vec<String> = arg(cmd, "paths")?;
                self.edit(cmd, |p| {
                    let ids: Vec<_> = paths.iter().map(|path| p.add_media(&file_name(path), path, MediaKind::Image, None)).collect();
                    Ok(json!(p.place_lyric_photos(first, last, &ids)?))
                })
            }
            "lyric_slots" => self.edit(cmd, |p| Ok(json!(p.lyric_slots()))),
            "tray_add" => {
                // Photos for the tray only: no scenes are made.
                let paths: Vec<String> = arg(cmd, "paths")?;
                self.edit(cmd, |p| {
                    let ids: Vec<_> = paths.iter().map(|path| p.add_media(&file_name(path), path, MediaKind::Image, None)).collect();
                    p.add_to_photo_tray(&ids);
                    Ok(json!(ids.len()))
                })
            }
            "tray_insert" => {
                // Tray photos dropped on the timeline: one-photo scenes at cut `at`, in order.
                let at: usize = arg(cmd, "at")?;
                let ids = media_list(cmd)?;
                self.edit(cmd, |p| {
                    if ids.iter().any(|&id| p.media(id).is_none()) {
                        return Err("사진을 찾을 수 없습니다".into());
                    }
                    let at = at.min(p.scenes.len());
                    Ok(json!(p.insert_images(at, &ids, Template::Single).start))
                })
            }
            "tray_fill" => {
                // Several tray photos dropped on a cell: that cell first, then the
                // scene's empty cells; the rest become scenes of the same layout after it.
                let (index, first): (usize, usize) = (arg(cmd, "scene")?, arg(cmd, "cell")?);
                let ids = media_list(cmd)?;
                self.edit(cmd, |p| {
                    if ids.iter().any(|&id| p.media(id).is_none()) {
                        return Err("사진을 찾을 수 없습니다".into());
                    }
                    let scene = p.scenes.get(index).ok_or("no scene")?;
                    let (template, duration) = (scene.template, scene.duration_ms);
                    let count = scene.cell_count();
                    let empty = |k: usize| scene.cells.get(k).is_none_or(|c| c.media.is_none());
                    let mut targets: Vec<usize> = (first..count).take(1).collect();
                    targets.extend((0..count).filter(|&k| k != first && empty(k)));
                    let mut rest = ids.into_iter();
                    for (k, id) in targets.into_iter().zip(rest.by_ref()) {
                        p.place_photo(index, k, id);
                    }
                    let rest: Vec<_> = rest.collect();
                    let added = p.insert_images(index + 1, &rest, template);
                    for s in &mut p.scenes[added.clone()] {
                        s.duration_ms = duration;
                    }
                    Ok(json!(added.len()))
                })
            }
            "tray_place" => {
                // A tray photo dropped on a cell: fills it, or replaces its photo
                // (which goes back to the tray).
                let (media, index, cell): (u32, usize, usize) = (arg(cmd, "media")?, arg(cmd, "scene")?, arg(cmd, "cell")?);
                self.edit(cmd, |p| {
                    if p.media(media).is_none() {
                        return Err("사진을 찾을 수 없습니다".into());
                    }
                    Ok(json!(p.place_photo(index, cell, media)))
                })
            }
            "fill_cells" => {
                // Photos for a scene's cells: the tapped cell first, then its empty
                // cells; photos left over become new scenes of the same layout after it.
                let paths: Vec<String> = arg(cmd, "paths")?;
                let index: usize = arg(cmd, "scene")?;
                let first: usize = opt(cmd, "cell").unwrap_or(0);
                self.edit(cmd, |p| {
                    let scene = p.scenes.get(index).ok_or("no scene")?;
                    let template = scene.template;
                    let count = scene.cell_count();
                    let empty = |k: usize| scene.cells.get(k).is_none_or(|c| c.media.is_none());
                    let mut targets: Vec<usize> = (first..count).take(1).collect();
                    targets.extend((0..count).filter(|&k| k != first && empty(k)));
                    let ids: Vec<_> = paths.iter().map(|path| p.add_media(&file_name(path), path, MediaKind::Image, None)).collect();
                    let mut ids = ids.into_iter();
                    for (k, id) in targets.into_iter().zip(ids.by_ref()) {
                        p.set_cell_media(index, k, id);
                    }
                    let rest: Vec<_> = ids.collect();
                    let duration = p.scenes[index].duration_ms;
                    let added = p.insert_images(index + 1, &rest, template);
                    for s in &mut p.scenes[added.clone()] {
                        s.duration_ms = duration;
                    }
                    Ok(json!(added.len()))
                })
            }
            "set_audio" => {
                let path: String = arg(cmd, "path")?;
                let name: String = opt(cmd, "name").unwrap_or_else(|| file_name(&path));
                let data = audio::decode(Path::new(&path))?;
                let duration = data.duration_ms();
                let beat = mv_media::detect_bpm(&data);
                let reply = self.edit(cmd, |p| {
                    // The photos keep their lengths: stretching them to the song is the
                    // explicit "음악 길이에 맞추기" (one photo would fill the whole song).
                    if let Some(old) = p.audio.take() {
                        p.remove_media(old.media);
                    }
                    let id = p.add_media(&name, &path, MediaKind::Audio, Some(duration));
                    p.set_audio(id);
                    p.extend_lyric_timeline();
                    p.beat = beat.map(|(bpm, offset_ms)| mv_core::Beat { bpm, offset_ms });
                    Ok(json!({ "duration_ms": duration, "bpm": beat.map(|b| b.0) }))
                })?;
                self.state.lock().unwrap().song = Some(Arc::new(Song { path, data }));
                Ok(reply)
            }
            "remove_audio" => self.edit(cmd, |p| {
                if let Some(a) = p.audio.take() {
                    p.remove_media(a.media);
                }
                p.beat = None;
                Ok(Value::Null)
            }),
            "detect_beat" => {
                let Some(song) = self.song()? else { return Err("음악을 먼저 넣어 주세요".into()) };
                let beat = mv_media::detect_bpm(&song.data);
                self.edit(cmd, |p| {
                    p.beat = beat.map(|(bpm, offset_ms)| mv_core::Beat { bpm, offset_ms });
                    Ok(json!(beat.map(|b| b.0)))
                })
            }
            "shift_visuals" => {
                let delta: i64 = arg(cmd, "delta_ms")?;
                self.edit(cmd, |p| {
                    p.shift_visuals(delta)?;
                    Ok(json!(delta))
                })
            }
            "align_lyric_scenes" => self.edit(cmd, |p| Ok(json!(p.align_lyric_scenes()?))),
            "join_short_gaps" => self.edit(cmd, |p| {
                let gaps = join_short_gaps(&mut p.lyrics);
                let filled = bridge_empty_slots(p, &gaps);
                Ok(json!({"joined": gaps.len(), "filled": filled}))
            }),
            "import_srt" => {
                let path: String = arg(cmd, "path")?;
                let bytes = std::fs::read(&path).map_err(|e| e.to_string())?;
                let lyrics = srt::parse_srt(&mv_media::decode_text(&bytes)).map_err(|e| e.to_string())?;
                self.edit(cmd, |p| {
                    p.lyrics = lyrics;
                    let joined = join_short_gaps(&mut p.lyrics).len();
                    let count = p.scenes.iter().filter(|s| !s.is_empty()).count();
                    match p.align_lyric_scenes() {
                        Ok(placed) => Ok(json!({"lines": p.lyrics.len(), "joined": joined, "placed": placed, "extra": count - placed})),
                        Err(reason) => {
                            p.lyric_slots();
                            Ok(json!({"lines": p.lyrics.len(), "joined": joined, "warning": reason}))
                        }
                    }
                })
            }
            "lyrics_from_taps" => {
                let lines: Vec<String> = arg(cmd, "lines")?;
                let taps: Vec<u64> = arg(cmd, "taps")?;
                self.edit(cmd, |p| {
                    let last = p.audio_range().map_or(p.total_ms(), |(_, e)| e);
                    p.lyrics = mv_core::lyrics_from_taps(&lines, &taps, last);
                    Ok(json!(p.lyrics.len()))
                })
            }
            "set_lyrics" => {
                let lyrics: Vec<mv_core::Lyric> = arg(cmd, "lyrics")?;
                self.edit(cmd, |p| {
                    p.lyrics = lyrics;
                    p.lyrics.sort_by_key(|l| (l.start_ms, l.end_ms));
                    Ok(Value::Null)
                })
            }
            "fit_audio" => self.edit(cmd, |p| Ok(json!(p.fit_to_audio()))),
            "sync_lyrics" => {
                let first: usize = opt(cmd, "first").unwrap_or(0);
                self.edit(cmd, |p| {
                    let r = p.sync_to_lyrics(first);
                    // More lyrics than photos: the last photo ends with its own line
                    // instead of filling the rest of the song.
                    if r.synced > 0 && r.lyrics_left > 0 {
                        let k = r.synced - 1;
                        let end = p.lyrics.get(first + k).map_or(0, |l| l.end_ms);
                        let start = p.scene_start_ms(k);
                        if end > start {
                            p.set_scene_duration(k, end - start);
                        }
                    }
                    Ok(json!({ "synced": r.synced, "lyrics_left": r.lyrics_left, "scenes_left": r.scenes_left }))
                })
            }
            "sync_beats" => {
                let per: u32 = opt(cmd, "per").unwrap_or(4);
                self.edit(cmd, |p| Ok(json!(p.sync_to_beats(per))))
            }
            "regroup" => {
                let template: Template = arg(cmd, "template")?;
                self.edit(cmd, |p| {
                    p.regroup(template);
                    p.fit_to_audio();
                    Ok(Value::Null)
                })
            }
            "spread" => {
                let total: u64 = arg(cmd, "total_ms")?;
                self.edit(cmd, |p| {
                    p.spread_evenly(total);
                    Ok(Value::Null)
                })
            }
            "remove_scenes" => {
                let indices: Vec<usize> = arg(cmd, "indices")?;
                self.edit(cmd, |p| {
                    p.remove_scenes(&indices);
                    Ok(Value::Null)
                })
            }
            "move_scene" => {
                let (from, to): (usize, usize) = (arg(cmd, "from")?, arg(cmd, "to")?);
                self.edit(cmd, |p| {
                    p.move_scene(from, to);
                    Ok(Value::Null)
                })
            }
            "duplicate" => {
                let index: usize = arg(cmd, "index")?;
                self.edit(cmd, |p| Ok(json!(p.duplicate_scene(index))))
            }
            "split" => {
                let t: u64 = arg(cmd, "t")?;
                self.edit(cmd, |p| Ok(json!(p.split_at(t))))
            }
            "set_duration" => {
                let (index, ms): (usize, u64) = (arg(cmd, "index")?, arg(cmd, "ms")?);
                self.edit(cmd, |p| {
                    p.set_scene_duration(index, ms);
                    Ok(Value::Null)
                })
            }
            "set_template" => {
                let (index, template): (usize, Template) = (arg(cmd, "index")?, arg(cmd, "template")?);
                self.edit(cmd, |p| {
                    if opt(cmd, "full_frame").unwrap_or(false) {
                        p.split_photo(index, template)?;
                    } else {
                        p.set_template(index, template);
                    }
                    Ok(Value::Null)
                })
            }
            "fill_from_next" => {
                let index: usize = arg(cmd, "index")?;
                self.edit(cmd, |p| Ok(json!(p.fill_from_next(index))))
            }
            "set_cell_entrance" => {
                let index: usize = arg(cmd, "scene")?;
                let cell: usize = arg(cmd, "cell")?;
                let entrance: Option<mv_core::CellEntrance> = arg(cmd, "entrance")?;
                self.edit(cmd, |p| {
                    let scene = p.scenes.get_mut(index).ok_or("장면이 없습니다")?;
                    let target = scene.cells.get_mut(cell).ok_or("사진 영역이 없습니다")?;
                    if let Some(e) = entrance
                        && let Some(start) = e.start_ms
                        && (start < 0 || start as u64 >= scene.duration_ms)
                    {
                        return Err("선택한 장면 안에서 등장 시간을 정해 주세요".into());
                    }
                    target.entrance = entrance;
                    Ok(Value::Null)
                })
            }
            "set_scene" => {
                let index: usize = arg(cmd, "index")?;
                let mut scene: mv_core::Scene = arg(cmd, "scene")?;
                self.edit(cmd, |p| {
                    let old = p.scenes.get_mut(index).ok_or("no scene")?;
                    scene.id = old.id;
                    // Preserve exact SRT edges on style-only edits, including tiny gaps.
                    if scene.duration_ms != old.duration_ms {
                        scene.duration_ms = scene.duration_ms.max(mv_core::MIN_SCENE_MS);
                    }
                    *old = scene;
                    Ok(Value::Null)
                })
            }
            "set_all_transitions" => {
                let t: mv_core::Transition = arg(cmd, "transition")?;
                self.edit(cmd, |p| {
                    p.set_all_transitions(t);
                    Ok(Value::Null)
                })
            }
            "set_all_looks" => {
                let look: mv_core::Look = arg(cmd, "look")?;
                self.edit(cmd, |p| {
                    p.settings.look = look;
                    for s in &mut p.scenes {
                        s.look = None;
                    }
                    Ok(Value::Null)
                })
            }
            "set_settings" => {
                let settings: mv_core::Settings = arg(cmd, "settings")?;
                self.edit(cmd, |p| {
                    p.settings = settings;
                    Ok(Value::Null)
                })
            }
            "set_audio_track" => {
                let track: mv_core::AudioTrack = arg(cmd, "track")?;
                self.edit(cmd, |p| {
                    let a = p.audio.as_mut().ok_or("no audio")?;
                    *a = mv_core::AudioTrack { media: a.media, ..track };
                    Ok(Value::Null)
                })
            }
            "set_subtitle" => {
                let style: mv_core::SubtitleStyle = arg(cmd, "style")?;
                self.edit(cmd, |p| {
                    p.subtitle = style;
                    Ok(Value::Null)
                })
            }
            "add_text" => {
                let text: String = arg(cmd, "text")?;
                let (start, dur): (u64, u64) = (arg(cmd, "start")?, opt(cmd, "duration").unwrap_or(3000));
                self.edit(cmd, |p| Ok(json!(p.add_text_overlay(&text, start, dur))))
            }
            "add_sticker" => {
                let path: String = arg(cmd, "path")?;
                let (start, dur): (u64, u64) = (arg(cmd, "start")?, opt(cmd, "duration").unwrap_or(4000));
                self.edit(cmd, |p| {
                    let id = p.add_media(&file_name(&path), &path, MediaKind::Image, None);
                    Ok(json!(p.add_overlay(id, start, dur)))
                })
            }
            "set_overlay" => {
                let o: mv_core::Overlay = arg(cmd, "overlay")?;
                self.edit(cmd, |p| {
                    let i = p.overlay_index(o.id).ok_or("no overlay")?;
                    p.overlays[i] = o;
                    Ok(Value::Null)
                })
            }
            "remove_overlay" => {
                let id: u32 = arg(cmd, "id")?;
                self.edit(cmd, |p| {
                    p.overlays.retain(|o| o.id != id);
                    Ok(Value::Null)
                })
            }
            "overlay_to_front" => {
                let id: u32 = arg(cmd, "id")?;
                self.edit(cmd, |p| {
                    let i = p.overlay_index(id).ok_or("no overlay")?;
                    let o = p.overlays.remove(i);
                    p.overlays.push(o);
                    Ok(Value::Null)
                })
            }
            _ => Err(format!("unknown command '{op}'")),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn run(e: &Engine, cmd: Value) -> Value {
        let r = e.call(&cmd);
        assert!(r.get("error").is_none(), "{cmd}: {r}");
        r
    }

    #[test]
    fn edits_undo_and_report_changes() {
        let e = Engine::default();
        run(&e, json!({ "op": "new", "width": 1080, "height": 1920 }));
        let r = run(&e, json!({ "op": "add_images", "paths": ["/x/a.jpg", "/x/b.jpg", "/x/c.jpg"] }));
        assert_eq!(r["result"], json!([0, 3]));
        assert_eq!(r["project"]["scenes"].as_array().unwrap().len(), 3);
        assert_eq!(r["project"]["media"][0]["name"], "a.jpg");

        let r = run(&e, json!({ "op": "split", "t": 1000 }));
        assert_eq!(r["project"]["scenes"].as_array().unwrap().len(), 4);
        // No change → no project in the reply and no undo step.
        let r = run(&e, json!({ "op": "move_scene", "from": 1, "to": 1 }));
        assert!(r.get("project").is_none());

        let r = run(&e, json!({ "op": "undo" }));
        assert_eq!(r["project"]["scenes"].as_array().unwrap().len(), 3);
        assert_eq!(r["can_redo"], true);
        let r = run(&e, json!({ "op": "redo" }));
        assert_eq!(r["project"]["scenes"].as_array().unwrap().len(), 4);

        // Slider-style edits skip history after one checkpoint.
        run(&e, json!({ "op": "checkpoint" }));
        let mut scene = e.project().scenes[0].clone();
        for ms in [900, 1200, 1500] {
            scene.duration_ms = ms;
            run(&e, json!({ "op": "set_scene", "index": 0, "scene": scene, "history": false }));
        }
        assert_eq!(e.project().scenes[0].duration_ms, 1500);
        run(&e, json!({ "op": "undo" }));
        assert_eq!(e.project().scenes[0].duration_ms, 1000, "one undo reverts the whole drag");

        let r = e.call(&json!({ "op": "nope" }));
        assert!(r["error"].as_str().unwrap().contains("nope"));
    }

    #[test]
    fn fill_cells_tapped_then_empty_then_new_scenes() {
        let e = Engine::default();
        run(&e, json!({ "op": "new", "width": 1080, "height": 1920 }));
        run(&e, json!({ "op": "add_images", "paths": ["/a.jpg"] }));
        run(&e, json!({ "op": "set_template", "index": 0, "template": "Rows3" }));
        let r = run(&e, json!({ "op": "fill_cells", "scene": 0, "cell": 2, "paths": ["/b.jpg", "/c.jpg", "/d.jpg", "/e.jpg"] }));
        assert_eq!(r["result"], 1, "one scene for the leftovers");
        let p = e.project();
        let name = |id: Option<u32>| p.media(id.unwrap()).unwrap().name.clone();
        let cells: Vec<String> = p.scenes[0].cells.iter().map(|c| name(c.media)).collect();
        assert_eq!(cells, ["a.jpg", "c.jpg", "b.jpg"]);
        assert_eq!(p.scenes[1].template, Template::Rows3);
        assert_eq!(p.scenes[1].cells.len(), 2);
        assert_eq!(p.scenes[1].duration_ms, p.scenes[0].duration_ms);
    }

    #[test]
    fn tray_add_place_and_undo() {
        let e = Engine::default();
        run(&e, json!({ "op": "new", "width": 1080, "height": 1920 }));
        run(&e, json!({ "op": "add_images", "paths": ["/a.jpg"] }));
        let r = run(&e, json!({ "op": "tray_add", "paths": ["/b.jpg", "/c.jpg"] }));
        assert_eq!(r["project"]["scenes"].as_array().unwrap().len(), 1, "no scenes made");
        let tray = |e: &Engine| e.project().photo_tray.clone().unwrap();
        let ids = tray(&e);
        assert_eq!(ids.len(), 2);

        let a = e.project().scenes[0].cells[0].media.unwrap();
        run(&e, json!({ "op": "tray_place", "media": ids[0], "scene": 0, "cell": 0 }));
        assert_eq!(e.project().scenes[0].cells[0].media, Some(ids[0]));
        assert_eq!(tray(&e), vec![ids[1], a], "the replaced photo goes back to the end");

        run(&e, json!({ "op": "undo" }));
        assert_eq!(tray(&e), ids, "undo restores cell and tray together");
        run(&e, json!({ "op": "redo" }));
        assert_eq!(tray(&e), vec![ids[1], a]);

        // Deleting the scene returns its photo.
        run(&e, json!({ "op": "remove_scenes", "indices": [0] }));
        assert_eq!(tray(&e), vec![ids[1], a, ids[0]]);
    }

    #[test]
    fn new_projects_are_clean_and_effects_switch() {
        use mv_core::{Motion, TransitionKind};
        let e = Engine::default();
        run(&e, json!({ "op": "new", "width": 1080, "height": 1920 }));
        run(&e, json!({ "op": "add_images", "paths": ["/a.jpg", "/b.jpg", "/c.jpg"] }));
        let p = e.project();
        assert!(p.scenes.iter().all(|s| s.cells[0].motion == Motion::None && s.transition.kind == TransitionKind::None));
        run(&e, json!({ "op": "set_auto_effects", "on": true }));
        assert!(e.project().scenes.iter().all(|s| s.cells[0].motion == Motion::Auto));
        let r = run(&e, json!({ "op": "regroup_range", "start": 2, "end": 1, "template": "Columns2" }));
        assert_eq!(r["result"], json!([1, 2]));
        assert_eq!(e.project().scenes.len(), 2);
    }

    #[test]
    fn one_photo_is_not_stretched_over_the_song_or_lyrics() {
        let e = Engine::default();
        run(&e, json!({ "op": "new", "width": 1080, "height": 1920 }));
        run(&e, json!({ "op": "add_images", "paths": ["/a.jpg"] }));
        let lyrics = json!([
            { "start_ms": 1000, "end_ms": 4000, "text": "하나" },
            { "start_ms": 4000, "end_ms": 8000, "text": "둘" },
        ]);
        run(&e, json!({ "op": "set_lyrics", "lyrics": lyrics }));
        let r = run(&e, json!({ "op": "sync_lyrics" }));
        assert_eq!(r["result"]["lyrics_left"], 1);
        assert_eq!(e.project().scenes[0].duration_ms, 4000, "ends with its own line");

        let ids = {
            run(&e, json!({ "op": "tray_add", "paths": ["/b.jpg"] }));
            e.project().photo_tray.clone().unwrap()
        };
        let r = run(&e, json!({ "op": "tray_insert", "media": ids[0], "at": 0 }));
        assert_eq!(r["result"], 0);
        assert_eq!(e.project().scenes.len(), 2);
        assert!(e.project().photo_tray.clone().unwrap().is_empty());
    }

    #[test]
    fn several_tray_photos_at_once() {
        let e = Engine::default();
        run(&e, json!({ "op": "new", "width": 1080, "height": 1920 }));
        run(&e, json!({ "op": "add_images", "paths": ["/a.jpg"], "template": "Rows3" }));
        run(&e, json!({ "op": "tray_add", "paths": ["/b.jpg", "/c.jpg", "/d.jpg", "/e.jpg", "/f.jpg"] }));
        let ids = e.project().photo_tray.clone().unwrap();
        let r = run(&e, json!({ "op": "tray_fill", "media": [ids[0], ids[1], ids[2]], "scene": 0, "cell": 1 }));
        assert_eq!(r["result"], 1, "the third photo starts a new scene");
        let p = e.project();
        assert_eq!(p.scenes[0].cells.iter().map(|c| c.media).collect::<Vec<_>>(), [p.scenes[0].cells[0].media, Some(ids[0]), Some(ids[1])]);
        assert_eq!(p.scenes[1].cells[0].media, Some(ids[2]));
        run(&e, json!({ "op": "tray_insert", "media": [ids[3], ids[4]], "at": 0 }));
        assert_eq!(e.project().scenes.len(), 4);
        assert!(e.project().photo_tray.clone().unwrap().is_empty());
        run(&e, json!({ "op": "undo" }));
        assert_eq!(e.project().photo_tray.clone().unwrap(), vec![ids[3], ids[4]]);
    }

    #[test]
    fn numbered_lyric_photos_are_atomic_and_undoable() {
        let e = Engine::default();
        run(&e, json!({"op": "new", "width": 100, "height": 100}));
        run(
            &e,
            json!({"op": "set_lyrics", "lyrics": [
                {"start_ms": 1000, "end_ms": 2000, "text": "a"},
                {"start_ms": 3000, "end_ms": 4000, "text": "b"}
            ]}),
        );
        let before = e.project();
        let failed = e.call(&json!({"op": "place_lyric_photos", "first": 0, "last": 1, "paths": ["/a.jpg"]}));
        assert!(failed.get("error").is_some());
        assert_eq!(e.project(), before, "failed request must not add media");
        run(&e, json!({"op": "place_lyric_photos", "first": 0, "last": 1, "paths": ["/a.jpg", "/b.jpg"]}));
        let placed = e.project();
        assert_eq!(placed.scenes.iter().map(|s| s.duration_ms).collect::<Vec<_>>(), [1000, 1000, 1000, 1000]);
        run(&e, json!({"op": "undo"}));
        assert_eq!(e.project(), before);
        run(&e, json!({"op": "redo"}));
        assert_eq!(e.project(), placed);
        run(&e, json!({"op": "clear_scenes", "indices": [0, 1, 2, 3]}));
        assert!(e.project().scenes.iter().all(|s| s.is_empty()));
        assert_eq!(e.project().total_ms(), 4000);
    }

    #[test]
    fn lyrics_round_trip_as_srt() {
        let e = Engine::default();
        run(&e, json!({ "op": "new", "width": 1080, "height": 1920 }));
        let lyrics =
            json!([{ "start_ms": 1500, "end_ms": 4000, "text": "첫 줄" }, { "start_ms": 6000, "end_ms": 9250, "text": "둘째 줄" }]);
        run(&e, json!({ "op": "set_lyrics", "lyrics": lyrics }));
        let text = run(&e, json!({ "op": "srt_text" }))["result"].as_str().unwrap().to_string();
        assert!(text.starts_with("1\n00:00:01,500 --> 00:00:04,000\n첫 줄\n"), "{text}");
        assert_eq!(srt::parse_srt(&text).unwrap(), e.project().lyrics, "a gap between lines survives");
    }

    #[test]
    fn hit_finds_cells_and_text() {
        let e = Engine::default();
        run(&e, json!({ "op": "new", "width": 1000, "height": 1000 }));
        run(&e, json!({ "op": "add_images", "paths": ["/a.jpg", "/b.jpg"], "template": "Columns2" }));
        let r = run(&e, json!({ "op": "hit", "t": 100, "x": 0.75, "y": 0.5 }));
        assert_eq!(r["result"]["scene"], 0);
        assert_eq!(r["result"]["cell"], 1);
        let id = run(&e, json!({ "op": "add_text", "text": "안녕", "start": 0 }))["result"].clone();
        let o = &e.project().overlays[0];
        let r = run(&e, json!({ "op": "hit", "t": 500, "x": o.x, "y": o.y - 0.03 }));
        assert_eq!(r["result"]["overlay"], id);
    }

    #[test]
    fn legacy_mobile_projects_fit_all_photos_once_and_future_photos_too() {
        use mv_core::{Fit, Motion};
        let mut p = Project::new(1920, 1080);
        let id = p.add_media("portrait", "/portrait.png", MediaKind::Image, None);
        p.insert_images(0, &[id, id, id], Template::Columns2);
        for cell in p.scenes.iter_mut().flat_map(|s| &mut s.cells) {
            cell.zoom = 2.0;
            cell.pan_y = 1.0;
            cell.motion = Motion::Custom;
        }
        let duration = p.total_ms();
        // Simulate loading an old file without the new setting.
        let mut saved = serde_json::to_value(&p).unwrap();
        saved["settings"].as_object_mut().unwrap().remove("default_fit");
        let e = Engine::default();
        e.replace(serde_json::from_value(saved).unwrap());
        let mut p = (*e.project()).clone();
        assert_eq!(p.total_ms(), duration);
        assert_eq!(p.settings.background, mv_core::Rgba::BLACK);
        for cell in p.scenes.iter().flat_map(|s| &s.cells) {
            assert_eq!(cell.fit, Fit::Cover);
            assert_eq!(cell.zoom, 1.0);
            assert_eq!(cell.pan_y, 0.0);
            assert_eq!(cell.motion, Motion::None);
        }
        p.insert_images(p.scenes.len(), &[id], Template::Single);
        p.place_photo(0, 0, id);
        assert!(p.scenes[0].cells.iter().all(|c| c.fit == Fit::Cover));
        assert_eq!(p.scenes.last().unwrap().cells[0].fit, Fit::Contain);
        // An explicit per-photo change survives save/reopen after migration.
        p.scenes[0].cells[0].fit = Fit::Cover;
        p.scenes[0].cells[0].zoom = 1.5;
        e.replace(serde_json::from_str(&serde_json::to_string(&p).unwrap()).unwrap());
        assert_eq!(e.project().scenes[0].cells[0].fit, Fit::Cover);
        assert_eq!(e.project().scenes[0].cells[0].zoom, 1.5);
    }

    #[test]
    fn saved_preset_splits_upgrade_once_without_changing_single_photo_framing() {
        use mv_core::Fit;
        let mut p = Project::new(90, 160);
        p.settings.default_fit = Some(Fit::Contain);
        let id = p.add_media("a", "/a.png", MediaKind::Image, None);
        p.insert_images(0, &[id, id], Template::Rows2);
        p.insert_images(1, &[id], Template::Single);
        p.scenes[0].region_fill_initialized = false;
        for c in &mut p.scenes[0].cells {
            c.fit = Fit::Contain;
        }
        let e = Engine::default();
        e.replace(p);
        let mut p = (*e.project()).clone();
        assert!(p.scenes[0].cells.iter().all(|c| c.fit == Fit::Cover));
        assert_eq!(p.scenes[1].cells[0].fit, Fit::Contain);
        p.scenes[0].cells[0].fit = Fit::Contain;
        p.scenes[0].cells[0].zoom = 1.25;
        e.replace(serde_json::from_str(&serde_json::to_string(&p).unwrap()).unwrap());
        assert_eq!(e.project().scenes[0].cells[0].fit, Fit::Contain);
        assert_eq!(e.project().scenes[0].cells[0].zoom, 1.25);
    }

    #[test]
    fn region_entrance_edits_are_atomic_undoable_and_saved() {
        let e = Engine::default();
        run(&e, json!({"op":"new","width":90,"height":160}));
        run(&e, json!({"op":"add_images","paths":["/a.png","/b.png"]}));
        run(&e, json!({"op":"set_template","index":0,"template":"Rows2"}));
        run(&e, json!({"op":"fill_from_next","index":0}));
        let original = e.project();
        run(&e, json!({"op":"set_cell_entrance","scene":0,"cell":1,"entrance":{"start_ms":500,"fade_ms":null}}));
        let edited = e.project();
        assert_eq!(edited.scenes[0].cells[1].entrance.unwrap().start_ms, Some(500));
        assert_eq!(edited.scenes[0].cells[0], original.scenes[0].cells[0]);
        for start in [-1, edited.scenes[0].duration_ms as i64] {
            let reply = e.call(&json!({"op":"set_cell_entrance","scene":0,"cell":1,"entrance":{"start_ms":start,"fade_ms":null}}));
            assert!(reply["error"].is_string());
            assert_eq!(e.project(), edited);
        }
        run(&e, json!({"op":"undo"}));
        assert_eq!(e.project(), original);
        run(&e, json!({"op":"redo"}));
        assert_eq!(e.project(), edited);
        let loaded = mv_core::io::from_json(&mv_core::io::to_json(&edited)).unwrap();
        e.replace(loaded);
        assert_eq!(e.project(), edited);
    }

    #[test]
    fn drawing_keeps_independent_photos_and_is_undoable() {
        let e = Engine::default();
        run(&e, json!({"op":"new", "width":160, "height":90}));
        run(&e, json!({"op":"add_images", "paths":["/a.png"]}));
        let original = e.project();
        run(
            &e,
            json!({"op":"draw_split", "scene":0, "cell":0,
            "stroke":[{"x":0,"y":0},{"x":1,"y":1}]}),
        );
        assert_eq!(e.project().scenes[0].cell_count(), 2);
        let split = e.project();
        run(&e, json!({"op":"undo"}));
        assert_eq!(e.project(), original);
        run(&e, json!({"op":"redo"}));
        assert_eq!(e.project(), split);
        let hit = run(&e, json!({"op":"hit", "t":1000, "x":0.8, "y":0.2}));
        let target = hit["result"]["cell"].as_u64().unwrap() as usize;
        run(&e, json!({"op":"set_cell_image", "scene":0, "cell":target, "path":"/b.png"}));
        assert_ne!(e.project().scenes[0].cells[0].media, e.project().scenes[0].cells[1].media);
        let before = e.project();
        let failed = e.call(&json!({"op":"draw_split", "scene":0, "cell":target,
            "stroke":[{"x":0.3,"y":0.3}]}));
        assert!(failed.get("error").is_some());
        assert_eq!(e.project(), before);
    }

    #[test]
    fn portrait_in_landscape_keeps_top_and_bottom_with_black_sides() {
        let dir = std::env::temp_dir().join("mv-mobile-portrait-fit-test");
        std::fs::create_dir_all(&dir).unwrap();
        let img = dir.join("portrait.png");
        let mut portrait = Pixmap::new(90, 160).unwrap();
        portrait.fill(tiny_skia::Color::from_rgba8(255, 0, 0, 255));
        portrait.save_png(&img).unwrap();
        let e = Engine::default();
        run(&e, json!({"op": "new", "width": 160, "height": 90}));
        run(&e, json!({"op": "add_images", "paths": [img.to_string_lossy()]}));
        for t in [0, 1000, 2499] {
            let frame = e.render(t, 160, 90);
            for (x, y) in [(80, 0), (80, 89)] {
                let c = frame.pixel(x, y).unwrap();
                assert_eq!((c.red(), c.green(), c.blue()), (255, 0, 0));
            }
            for x in [0, 159] {
                let c = frame.pixel(x, 45).unwrap();
                assert_eq!((c.red(), c.green(), c.blue()), (0, 0, 0));
            }
        }
        let mut export = crate::export::Export::new(e.project(), None, 320, 180, 1).unwrap();
        while let Some((_, frame)) = export.next_frame().unwrap() {
            for (x, y) in [(160, 0), (160, 179)] {
                let c = frame.pixel(x, y).unwrap();
                assert_eq!((c.red(), c.green(), c.blue()), (255, 0, 0));
            }
            for x in [0, 319] {
                let c = frame.pixel(x, 90).unwrap();
                assert_eq!((c.red(), c.green(), c.blue()), (0, 0, 0));
            }
        }
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn renders_preview_frames() {
        let dir = std::env::temp_dir().join("mv-mobile-render-test");
        std::fs::create_dir_all(&dir).unwrap();
        let img = dir.join("red.png");
        let mut p = Pixmap::new(40, 30).unwrap();
        p.fill(tiny_skia::Color::from_rgba8(255, 0, 0, 255));
        p.save_png(&img).unwrap();
        let e = Engine::default();
        run(&e, json!({ "op": "new", "width": 400, "height": 300 }));
        run(&e, json!({ "op": "add_images", "paths": [img.to_string_lossy()] }));
        let frame = e.render(1000, 80, 60);
        let c = frame.pixel(40, 30).unwrap();
        assert_eq!((c.red(), c.green(), c.blue()), (255, 0, 0));
    }

    #[test]
    fn srt_first_joins_up_to_one_second_before_numbered_placement() {
        let e = Engine::default();
        run(&e, json!({"op":"new","width":90,"height":160}));
        let file = std::env::temp_dir().join(format!("mv-gaps-{}.srt", std::process::id()));
        let original = "1\n00:00:00,500 --> 00:00:01,800\na\n\n2\n00:00:02,000 --> 00:00:03,000\nb\n\n3\n00:00:04,000 --> 00:00:05,000\nc\n\n4\n00:00:06,001 --> 00:00:07,000\nd\n";
        std::fs::write(&file, original).unwrap();
        let r = run(&e, json!({"op":"import_srt","path":file}));
        assert_eq!(std::fs::read_to_string(&file).unwrap(), original);
        std::fs::remove_file(file).unwrap();
        assert_eq!(r["result"]["joined"], 2);
        run(&e, json!({"op":"place_lyric_photos","first":0,"last":3,"paths":["a.jpg","b.jpg","c.jpg","d.jpg"]}));
        let p = e.project();
        assert_eq!(
            p.lyrics.iter().map(|l| (l.start_ms, l.end_ms)).collect::<Vec<_>>(),
            [(500, 2000), (2000, 4000), (4000, 5000), (6001, 7000)]
        );
        assert_eq!(p.scenes.iter().map(|s| s.duration_ms).collect::<Vec<_>>(), [500, 1500, 2000, 1000, 1001, 999]);
        assert!(p.scenes[0].is_empty() && p.scenes[4].is_empty());
        assert_eq!(p.total_ms(), 7000);
    }

    #[test]
    fn existing_gaps_preserve_inserted_photos_and_undo_in_one_step() {
        let e = Engine::default();
        run(&e, json!({"op":"new","width":90,"height":160}));
        run(
            &e,
            json!({"op":"set_lyrics","lyrics":[
                {"start_ms":200,"end_ms":1000,"text":"a"},
                {"start_ms":1050,"end_ms":3000,"text":"b"},
                {"start_ms":3200,"end_ms":4000,"text":"c"},
                {"start_ms":5000,"end_ms":5900,"text":"d"}
            ]}),
        );
        run(&e, json!({"op":"place_lyric_photos","first":0,"last":3,"paths":["a.jpg","b.jpg","c.jpg","d.jpg"]}));
        run(&e, json!({"op":"fill_gap","scene":4,"paths":["insert.jpg"]}));
        run(&e, json!({"op":"set_template","index":1,"template":"Rows2","full_frame":true}));
        let before = e.project();
        let r = run(&e, json!({"op":"join_short_gaps"}));
        assert_eq!(r["result"], json!({"joined":3,"filled":2}));
        let after = e.project();
        assert_eq!(after.total_ms(), before.total_ms());
        assert_eq!(after.scenes.iter().map(|s| s.duration_ms).collect::<Vec<_>>(), [200, 850, 1950, 200, 1800, 900]);
        assert_eq!(after.scenes[1].cells, before.scenes[1].cells);
        assert_eq!(after.scenes[3], before.scenes[4]);
        assert_eq!(after.scenes[5], before.scenes[7]);
        assert_eq!(after.lyrics[0].end_ms, 1050);
        assert_eq!(after.lyrics[2].end_ms, 5000);
        assert!(run(&e, json!({"op":"join_short_gaps"})).get("project").is_none());
        run(&e, json!({"op":"undo"}));
        assert_eq!(e.project(), before);
        run(&e, json!({"op":"redo"}));
        assert_eq!(e.project(), after);
    }

    #[test]
    fn srt_after_photos_is_a_single_edit_with_extras_in_the_tray() {
        let e = Engine::default();
        run(&e, json!({"op":"new","width":90,"height":160}));
        run(&e, json!({"op":"add_images","paths":["a.jpg","b.jpg","c.jpg"]}));
        run(&e, json!({"op":"set_template","index":0,"template":"Rows2","full_frame":true}));
        let before = e.project();
        let file = std::env::temp_dir().join(format!("mv-align-{}.srt", std::process::id()));
        std::fs::write(&file, "1\n00:00:01,000 --> 00:00:02,000\na\n\n2\n00:00:02,100 --> 00:00:04,000\nb\n").unwrap();
        let r = run(&e, json!({"op":"import_srt","path":file}));
        std::fs::remove_file(file).unwrap();
        assert_eq!(r["result"]["placed"], 2);
        let aligned = e.project();
        assert_eq!(r["result"]["joined"], 1);
        assert_eq!(aligned.lyrics[0].end_ms, 2100);
        assert_eq!(aligned.scenes[1].duration_ms, 1100);
        assert_eq!(aligned.scene_start_ms(2), 2100);
        assert!(!aligned.scenes[2].is_empty());
        assert_eq!(aligned.scenes[1].cells, before.scenes[0].cells);
        assert!(aligned.scenes[1].cells.iter().all(|c| c.full_frame));
        assert_eq!(aligned.photo_tray.as_ref().unwrap(), &[before.scenes[2].cells[0].media.unwrap()]);
        run(&e, json!({"op":"shift_visuals","delta_ms":-100}));
        assert_eq!(e.project().scene_start_ms(1), 900);
        run(&e, json!({"op":"undo"}));
        assert_eq!(e.project(), aligned);
        run(&e, json!({"op":"undo"}));
        assert_eq!(e.project(), before);
    }
}

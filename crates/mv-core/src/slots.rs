//! Editing with fixed timing (the MV Pocket way): removing photos leaves an
//! empty slot instead of pulling the rest forward, a cut moves only the two
//! scenes beside it, and lyric lines can be laid out as empty slots that
//! photos then drop into.

use std::ops::Range;

use crate::model::{MIN_SCENE_MS, MediaId, Project, Scene, SceneId, Transition};
use crate::template::Template;

impl Scene {
    /// A slot with no photo in it (shown as the background colour).
    pub fn is_empty(&self) -> bool {
        self.cells.iter().all(|c| c.media.is_none())
    }
}

impl Project {
    fn empty_slot(&mut self, duration_ms: u64) -> Scene {
        let mut s = self.new_scene(Template::Single, Vec::new());
        s.duration_ms = duration_ms.max(MIN_SCENE_MS);
        s.transition = Transition::default();
        s
    }

    /// Takes the photos out of scenes, leaving empty slots of the same length so
    /// nothing after them moves.
    pub fn clear_scenes(&mut self, indices: &[usize]) {
        for &i in indices {
            if let Some(s) = self.scenes.get_mut(i) {
                s.template = Template::Single;
                s.regions.clear();
                s.ratio = Template::Single.default_ratio();
                s.cells = Vec::new();
                s.transition = Transition::default();
                s.look = None;
                s.fade_in_ms = 0;
                s.fade_out_ms = 0;
                s.fade_out_photo_only = true;
            }
        }
    }

    /// Close a genuinely unused interval across tracks. Do not trim a music
    /// source, a subtitle, a sticker or a title when only empty video was selected.
    pub fn close_gap(&mut self, first: usize, last: usize) -> Result<u64, String> {
        let range = self.scenes.get(first..=last).ok_or("빈칸을 다시 선택해 주세요")?;
        if range.is_empty() || range.iter().any(|s| !s.is_empty()) {
            return Err("사진이 없는 빈칸만 선택해 주세요".into());
        }
        let start = self.scene_start_ms(first);
        let length: u64 = range.iter().map(|s| s.duration_ms).sum();
        let end = start + length;
        let overlaps = |a: u64, b: u64| a < end && b > start;
        if let Some(audio) = &self.audio
            && audio.timeline_start_ms < end
            && self.audio_range().is_none_or(|(_, b)| b > start)
        {
            return Err("이 구간에 음악이 있어요. 음악이 시작되기 전 빈칸만 선택해 주세요".into());
        }
        if self.lyrics.iter().any(|l| overlaps(l.start_ms, l.end_ms)) {
            return Err("이 구간에 자막이 있어요. 자막과 겹치지 않는 빈칸을 선택해 주세요".into());
        }
        if self.overlays.iter().any(|o| overlaps(o.start_ms, o.end_ms)) {
            return Err("이 구간에 글자나 스티커가 있어요. 겹치지 않는 빈칸을 선택해 주세요".into());
        }
        self.scenes.drain(first..=last);
        if let Some(a) = &mut self.audio
            && a.timeline_start_ms >= end
        {
            a.timeline_start_ms -= length;
        }
        if let Some(beat) = &mut self.beat
            && beat.offset_ms >= end
        {
            beat.offset_ms -= length;
        }
        for l in self.lyrics.iter_mut().filter(|l| l.start_ms >= end) {
            l.start_ms -= length;
            l.end_ms -= length;
        }
        for o in self.overlays.iter_mut().filter(|o| o.start_ms >= end) {
            o.start_ms -= length;
            o.end_ms -= length;
        }
        Ok(length)
    }

    /// Infer anchors from exact boundaries, including old projects and cues
    /// split into multiple shots. A lone snap to an unrelated line isn't a lock.
    pub fn cue_edges(&self) -> std::collections::HashSet<u64> {
        use std::collections::HashSet;
        if self.lyrics.is_empty() {
            return HashSet::new();
        }
        let mut at = 0;
        let mut cuts = HashSet::from([0]);
        for scene in &self.scenes {
            // A timed split still has the original cuts as per-cell entrances.
            if scene.cell_count() > 1 {
                for t in scene.cells.iter().filter_map(|c| c.entrance?.start_ms) {
                    if t > 0 && (t as u64) < scene.duration_ms {
                        cuts.insert(at + t as u64);
                    }
                }
            }
            at += scene.duration_ms;
            cuts.insert(at);
        }
        self.lyrics.iter().filter(|l| cuts.contains(&l.start_ms) && cuts.contains(&l.end_ms)).flat_map(|l| [l.start_ms, l.end_ms]).collect()
    }

    /// A shot touching a cue from outside can retract into its own interval.
    /// Repeated drag updates keep addressing the same photo, even after a
    /// left-hand spacer changes its index. Reversing to the edge removes it.
    pub fn trim_against_cue(&mut self, id: SceneId, left: bool, edge: u64, t: u64) -> Option<usize> {
        let i = self.scenes.iter().position(|s| s.id == id && !s.is_empty())?;
        let start = self.scene_start_ms(i);
        let end = start + self.scenes[i].duration_ms;
        if !self.cue_edges().contains(&edge) || self.lyrics.iter().any(|l| if left { l.start_ms == edge } else { l.end_ms == edge }) {
            return None;
        }
        let (width, requested, insert, existing) = if left {
            (end.checked_sub(edge)?, t.saturating_sub(edge), i, edge != start)
        } else {
            (edge.checked_sub(start)?, edge.saturating_sub(t), i + 1, edge != end)
        };
        let old_gap = width.checked_sub(self.scenes[i].duration_ms)?;
        let gap = if left { i.saturating_sub(1) } else { i + 1 };
        if existing && !self.scenes.get(gap).is_some_and(|s| s.is_empty() && s.duration_ms == old_gap) {
            return None;
        }
        let spare = requested.min(width.saturating_sub(MIN_SCENE_MS));
        self.scenes[i].duration_ms = width - spare;
        if existing && spare == 0 {
            self.scenes.remove(gap);
            return Some(i - usize::from(left));
        }
        if existing {
            self.scenes[gap].duration_ms = spare;
        } else if spare > 0 {
            let mut slot = self.empty_slot(spare);
            slot.duration_ms = spare;
            self.scenes.insert(insert, slot);
            return Some(i + usize::from(left));
        }
        Some(i)
    }

    /// Local insertions next to an empty instrumental slot occupy that slot.
    /// Never silently discard excess images from a short gap.
    pub fn insert_at_cut(&mut self, at: usize, ids: &[MediaId], template: Template) -> Result<Range<usize>, String> {
        if template == Template::Single && !self.lyrics.is_empty() {
            for i in [Some(at), at.checked_sub(1)].into_iter().flatten() {
                let Some(scene) = self.scenes.get(i).filter(|s| s.is_empty() && s.cell_count() == 1) else { continue };
                let start = self.scene_start_ms(i);
                let end = start + scene.duration_ms;
                if self.lyrics.iter().any(|l| l.start_ms < end && l.end_ms > start) {
                    continue;
                }
                return self.fill_slot(i, ids);
            }
        }
        Ok(self.insert_images(at, ids, template))
    }

    pub fn fill_slot(&mut self, index: usize, ids: &[MediaId]) -> Result<Range<usize>, String> {
        let slot = self.scenes.get(index).filter(|s| s.is_empty()).ok_or("빈칸을 다시 선택해 주세요")?;
        if ids.len() > (slot.duration_ms / MIN_SCENE_MS).max(1) as usize {
            return Err("빈칸이 짧아요. 사진 수를 줄여 주세요".into());
        }
        Ok(self.fill_gap(index, ids))
    }

    /// Repair a shifted run using a user-selected, unambiguous photo/cue pair.
    /// Keep the order and lengths of following edits (including instrumental
    /// shots) until the next intact cue. Never guess a lyric number by count.
    pub fn repair_cue(&mut self, photo: SceneId, line: usize) -> Result<usize, String> {
        let index = self.scenes.iter().position(|s| s.id == photo && !s.is_empty()).ok_or("사진을 다시 선택해 주세요")?;
        let cue = self.lyrics.get(line).ok_or("SRT 번호를 확인해 주세요")?;
        let (start, end) = (cue.start_ms, cue.end_ms);
        if end <= start || self.lyrics.windows(2).any(|l| l[0].end_ms > l[1].start_ms) {
            return Err("자막 시간이 겹쳐서 맞출 수 없어요".into());
        }
        let edges = self.cue_edges();
        let mut at = 0;
        let mut prev = 0;
        let mut next = None;
        for (i, s) in self.scenes.iter().enumerate() {
            if i > index && edges.contains(&at) && self.lyrics.iter().any(|l| l.start_ms == at) {
                next = Some((i, at));
                break;
            }
            at += s.duration_ms;
            if i < index && edges.contains(&at) && self.lyrics.iter().any(|l| l.end_ms == at) {
                prev = at;
            }
        }
        if prev > start || next.is_some_and(|(_, t)| t < end) {
            return Err("이미 맞는 앞뒤 가사와 겹쳐요. SRT 번호를 확인해 주세요".into());
        }
        let mut head = self.scenes[..index].to_vec();
        let mut shot = self.scenes[index].clone();
        let mut tail = self.scenes[index + 1..next.map_or(self.scenes.len(), |(i, _)| i)].to_vec();
        // Only the immediately preceding free time can pay for a late start.
        // Refuse to erase a picture or shorten an earlier locked cue.
        let fit = |scenes: &mut Vec<Scene>, target: u64, floor: u64| -> Result<u64, String> {
            let mut total = scenes.iter().map(|s| s.duration_ms).sum::<u64>();
            while total > target {
                let Some(last) = scenes.last_mut() else { break };
                let from = total - last.duration_ms;
                if from < floor || (!last.is_empty() && target < from + last.duration_ms.min(MIN_SCENE_MS)) {
                    return Err("다른 사진을 지워야 맞출 수 있어요. 겹친 부분을 먼저 정리해 주세요".into());
                }
                if from >= target {
                    scenes.pop();
                    total = from;
                } else {
                    last.duration_ms = target - from;
                    total = target;
                }
            }
            Ok(target - total)
        };
        let pad = fit(&mut head, start, prev)?;
        let trailing = if let Some((_, t)) = next { fit(&mut tail, t - end, 0)? } else { 0 };
        if pad > 0 {
            let mut gap = self.empty_slot(pad);
            gap.duration_ms = pad;
            head.push(gap);
        }
        let pos = head.len();
        shot.duration_ms = end - start;
        head.push(shot);
        head.append(&mut tail);
        if let Some((i, _)) = next {
            if trailing > 0 {
                let mut gap = self.empty_slot(trailing);
                gap.duration_ms = trailing;
                head.push(gap);
            }
            head.extend_from_slice(&self.scenes[i..]);
        }
        self.scenes = head;
        self.extend_lyric_timeline();
        Ok(pos)
    }

    /// Moves cut `cut` (between scene `cut - 1` and `cut`) to time `t`: the two
    /// scenes share their combined length, everything else stays. Cut `n` (the
    /// end) only changes the last scene.
    pub fn move_cut(&mut self, cut: usize, t: u64) -> bool {
        let n = self.scenes.len();
        if cut == 0 || cut > n {
            return false;
        }
        if self.cue_edges().contains(&self.scene_start_ms(cut)) {
            return false;
        }
        let start = self.scene_start_ms(cut - 1);
        if cut == n {
            self.scenes[n - 1].duration_ms = t.saturating_sub(start).max(MIN_SCENE_MS);
            return true;
        }
        let left = self.scenes[cut - 1].duration_ms;
        let right = self.scenes[cut].duration_ms;
        let end = start + left + right;
        // SRT slots may already be shorter than the ordinary trim minimum.
        // Never manufacture time or move the cut backwards at the stop.
        let t = t.clamp(start + left.min(MIN_SCENE_MS), end - right.min(MIN_SCENE_MS));
        self.scenes[cut - 1].duration_ms = t - start;
        self.scenes[cut].duration_ms = end - t;
        true
    }

    /// A deliberate push past a trim stop absorbs only the adjacent empty
    /// slot. Match both IDs so a delayed gesture cannot consume a new neighbor.
    pub fn absorb_gap(&mut self, photo_id: SceneId, gap_id: SceneId) -> Option<usize> {
        let photo = self.scenes.iter().position(|s| s.id == photo_id && !s.is_empty())?;
        let gap = self.scenes.iter().position(|s| s.id == gap_id && s.is_empty())?;
        if photo.abs_diff(gap) != 1 || self.cue_edges().contains(&self.scene_start_ms(photo.max(gap))) {
            return None;
        }
        self.scenes[photo].duration_ms = self.scenes[photo].duration_ms.checked_add(self.scenes[gap].duration_ms)?;
        self.scenes.remove(gap);
        Some(photo.min(gap))
    }

    /// Fills empty slot `index` with photos, one scene each, sharing its length.
    pub fn fill_gap(&mut self, index: usize, photos: &[MediaId]) -> Range<usize> {
        let Some(gap) = self.scenes.get(index).filter(|s| s.is_empty()) else { return index..index };
        let total = gap.duration_ms;
        let n = photos.len().min((total / MIN_SCENE_MS).max(1) as usize);
        if n == 0 {
            return index..index;
        }
        let transition = gap.transition;
        let mut prev = 0;
        let new: Vec<Scene> = photos[..n]
            .iter()
            .enumerate()
            .map(|(k, &id)| {
                let next = total * (k as u64 + 1) / n as u64;
                let cell = self.new_cell(id);
                let mut s = self.new_scene(Template::Single, vec![cell]);
                s.duration_ms = next - prev;
                prev = next;
                if k == 0 {
                    s.transition = transition;
                }
                s
            })
            .collect();
        self.scenes.splice(index..=index, new);
        index..index + n
    }

    /// Puts photos into the empty slots in order, one each; photos left over
    /// become scenes at the end. Returns how many slots were filled.
    pub fn fill_empty(&mut self, photos: &[MediaId]) -> usize {
        let mut photos = photos.iter().copied();
        let mut filled = 0;
        for i in 0..self.scenes.len() {
            if !self.scenes[i].is_empty() {
                continue;
            }
            let Some(id) = photos.next() else { break };
            // Preserve prepared layouts. Each timeline slot consumes one photo.
            self.set_cell_media(i, 0, id);
            filled += 1;
        }
        let rest: Vec<MediaId> = photos.collect();
        let at = self.scenes.len();
        self.insert_images(at, &rest, Template::Single);
        filled
    }

    /// Replace a time interval without moving any material outside it.
    fn replace_timed_slot(&mut self, start: u64, end: u64, scene: Scene) {
        let old = std::mem::take(&mut self.scenes);
        let mut at = 0;
        let mut inserted = false;
        for s in old {
            let next = at + s.duration_ms;
            if at < start {
                let mut left = s.clone();
                left.duration_ms = next.min(start) - at;
                self.scenes.push(left);
            }
            if !inserted && next >= start {
                let covered = self.total_ms();
                if covered < start {
                    let mut gap = self.empty_slot(start - covered);
                    gap.duration_ms = start - covered;
                    self.scenes.push(gap);
                }
                self.scenes.push(scene.clone());
                inserted = true;
            }
            if next > end {
                let mut right = s;
                // A split scene needs a distinct identity.
                if at < end {
                    right.id = self.new_scene(right.template, Vec::new()).id;
                }
                right.duration_ms = next - at.max(end);
                self.scenes.push(right);
            }
            at = next;
        }
        if !inserted {
            if at < start {
                let mut gap = self.empty_slot(start - at);
                gap.duration_ms = start - at;
                self.scenes.push(gap);
            }
            self.scenes.push(scene);
        }
    }

    /// One photo per numbered lyric, strictly inside the SRT interval.
    /// All other times (including filled instrumental sections) stay fixed.
    pub fn place_lyric_photos(&mut self, first: usize, last: usize, photos: &[MediaId]) -> Result<usize, String> {
        if first > last || last >= self.lyrics.len() {
            return Err("SRT 시작·끝 번호를 확인해 주세요".into());
        }
        if photos.len() != last - first + 1 {
            return Err(format!("사진을 정확히 {}장 선택해 주세요", last - first + 1));
        }
        // Overlapping subtitles cannot each own a separate picture on one track.
        if self.lyrics.iter().any(|l| l.end_ms <= l.start_ms) || self.lyrics.windows(2).any(|w| w[0].end_ms > w[1].start_ms) {
            return Err("SRT 시간이 겹치거나 시작·끝 시간이 잘못되었습니다".into());
        }
        self.lyric_slots();
        for (i, &id) in (first..=last).zip(photos) {
            let l = &self.lyrics[i];
            let (start, end) = (l.start_ms, l.end_ms);
            let cell = self.new_cell(id);
            let mut scene = self.new_scene(Template::Single, vec![cell]);
            scene.duration_ms = end - start;
            scene.transition = Transition::default();
            self.replace_timed_slot(start, end, scene);
        }
        self.extend_lyric_timeline();
        Ok(photos.len())
    }

    /// Rebuild the track from cue boundaries in one undoable operation. A
    /// composed scene stays together. Unused images return via sync_photo_tray.
    pub fn align_lyric_scenes(&mut self) -> Result<usize, String> {
        if self.lyrics.is_empty() {
            return Err("가사를 먼저 넣어 주세요".into());
        }
        if self.lyrics.iter().any(|l| l.end_ms <= l.start_ms) || self.lyrics.windows(2).any(|w| w[0].end_ms > w[1].start_ms) {
            return Err("겹치는 자막은 사진을 한 장씩 배치할 수 없어요".into());
        }
        let mut photos = std::mem::take(&mut self.scenes).into_iter().filter(|s| !s.is_empty());
        self.lyric_slots();
        let mut time = 0;
        let mut placed = 0;
        for slot in &mut self.scenes {
            let duration = slot.duration_ms;
            if self.lyrics.get(placed).is_some_and(|l| l.start_ms == time) {
                let Some(mut scene) = photos.next() else { break };
                if duration < scene.duration_ms {
                    for cell in &mut scene.cells {
                        if let Some(e) = &mut cell.entrance
                            && let Some(start) = &mut e.start_ms
                            && *start >= 0
                        {
                            *start = ((*start as u128 * duration as u128 / scene.duration_ms as u128) as i64).min(duration as i64 - 1);
                        }
                    }
                }
                scene.duration_ms = duration;
                *slot = scene;
                placed += 1;
            }
            time += duration;
        }
        Ok(placed)
    }

    /// Move visual edits relative to the fixed soundtrack. Only the part
    /// before time zero is cropped, never erase a whole photo or cue.
    pub fn shift_visuals(&mut self, delta: i64) -> Result<(), String> {
        if delta == 0 {
            return Ok(());
        }
        let cut = if delta < 0 { delta.unsigned_abs() } else { 0 };
        if self.lyrics.iter().any(|l| l.end_ms <= cut) || self.overlays.iter().any(|o| o.end_ms <= cut) {
            return Err("자막이나 레이어가 통째로 사라져요. 더 조금만 당겨 주세요".into());
        }
        let mut remaining = cut;
        let mut skip = 0;
        for s in &self.scenes {
            if s.duration_ms > remaining {
                break;
            }
            if !s.is_empty() {
                return Err("첫 사진이 통째로 사라져요. 더 조금만 당겨 주세요".into());
            }
            remaining -= s.duration_ms;
            skip += 1;
        }
        if delta > 0 {
            if let Some(head) = self.scenes.first_mut().filter(|s| s.is_empty()) {
                head.duration_ms += delta as u64;
            } else {
                let mut gap = self.empty_slot(delta as u64);
                gap.duration_ms = delta as u64;
                self.scenes.insert(0, gap);
            }
        } else {
            self.scenes.drain(..skip);
            if remaining > 0
                && let Some(head) = self.scenes.first_mut()
            {
                for cell in &mut head.cells {
                    if let Some(e) = &mut cell.entrance
                        && let Some(t) = &mut e.start_ms
                    {
                        *t = t.saturating_sub(remaining as i64);
                    }
                }
                head.duration_ms -= remaining;
            }
        }
        for l in &mut self.lyrics {
            l.start_ms = l.start_ms.saturating_add_signed(delta);
            l.end_ms = l.end_ms.saturating_add_signed(delta);
        }
        for o in &mut self.overlays {
            o.start_ms = o.start_ms.saturating_add_signed(delta);
            o.end_ms = o.end_ms.saturating_add_signed(delta);
        }
        // Export takes its duration from scenes. Keep the complete audio and
        // the last cue, absorbing a delay in unused outro time when possible.
        let audio_end = self.audio_range().map_or(0, |(_, end)| end);
        let required = self.lyrics.iter().map(|l| l.end_ms).chain(self.overlays.iter().map(|o| o.end_ms)).fold(audio_end, u64::max);
        let total = self.total_ms();
        if total < required {
            let mut gap = self.empty_slot(required - total);
            gap.duration_ms = required - total;
            self.scenes.push(gap);
        } else if delta > 0
            && audio_end > 0
            && total > required
            && let Some(last) = self.scenes.last_mut().filter(|s| s.is_empty())
        {
            last.duration_ms = last.duration_ms.saturating_sub((total - required).min(delta as u64));
            if last.duration_ms == 0 {
                self.scenes.pop();
            }
        }
        Ok(())
    }

    /// A song imported after the photos still gets an independent outro slot.
    pub fn extend_lyric_timeline(&mut self) {
        if self.lyrics.is_empty() {
            return;
        }
        let end = self.audio_range().map_or(0, |(_, end)| end).max(self.lyrics.iter().map(|l| l.end_ms).max().unwrap_or(0));
        let total = self.total_ms();
        if total < end {
            let mut gap = self.empty_slot(end - total);
            gap.duration_ms = end - total;
            self.scenes.push(gap);
        }
    }

    /// Exact SRT boundaries, with separate empty slots for instrumental time.
    pub fn lyric_slots(&mut self) -> usize {
        if self.lyrics.is_empty() || self.scenes.iter().any(|s| !s.is_empty()) {
            return 0;
        }
        let end =
            self.total_ms().max(self.audio_range().map_or(0, |(_, e)| e)).max(self.lyrics.iter().map(|l| l.end_ms).max().unwrap_or(0));
        let mut bounds = vec![0, end];
        for l in &self.lyrics {
            bounds.extend([l.start_ms, l.end_ms]);
        }
        bounds.sort_unstable();
        bounds.dedup();
        self.scenes.clear();
        for w in bounds.windows(2) {
            let mut slot = self.empty_slot(w[1] - w[0]);
            slot.duration_ms = w[1] - w[0];
            self.scenes.push(slot);
        }
        self.scenes.len()
    }
}

#[cfg(test)]
mod tests {
    use crate::{Lyric, MediaKind, Project, Template};

    fn photos(p: &mut Project, n: usize) -> Vec<u32> {
        (0..n).map(|i| p.add_media(&format!("{i}"), &format!("/{i}.jpg"), MediaKind::Image, None)).collect()
    }

    fn durations(p: &Project) -> Vec<u64> {
        p.scenes.iter().map(|s| s.duration_ms).collect()
    }

    #[test]
    fn clearing_keeps_time_and_a_cut_moves_two_scenes() {
        let mut p = Project::new(100, 100);
        let ids = photos(&mut p, 3);
        p.insert_images(0, &ids, Template::Single);
        p.clear_scenes(&[1]);
        assert!(p.scenes[1].is_empty());
        assert_eq!(durations(&p), [3000, 3000, 3000], "nothing moved");
        assert!(p.move_cut(1, 4000));
        assert_eq!(durations(&p), [4000, 2000, 3000], "the next scene gave its time");
        assert!(p.move_cut(2, 100_000));
        assert_eq!(durations(&p), [4000, 4900, 100], "clamped inside the pair");
        assert!(p.move_cut(3, 10_000));
        assert_eq!(durations(&p), [4000, 4900, 1100], "the end just changes the last one");
        assert!(!p.move_cut(0, 10));
    }

    #[test]
    fn gap_push_never_removes_a_photo_or_a_non_neighbor() {
        let mut p = Project::new(100, 100);
        let ids = photos(&mut p, 4);
        p.insert_images(0, &ids, Template::Single);
        p.clear_scenes(&[2, 3]);
        let before = p.clone();
        let id = |i: usize| before.scenes[i].id;
        assert_eq!(p.absorb_gap(id(0), id(1)), None);
        assert_eq!(p.absorb_gap(id(0), id(2)), None);
        assert_eq!(p.absorb_gap(id(2), id(3)), None);
        assert_eq!(p, before);
        assert_eq!(p.absorb_gap(id(1), id(2)), Some(1));
        assert_eq!(durations(&p), [3000, 6000, 3000]);
        assert_eq!(p.scenes[2], before.scenes[3]);
    }

    #[test]
    fn numbered_photos_preserve_instrumentals_and_exact_sub_100ms_gaps() {
        let mut p = Project::new(100, 100);
        p.lyrics = vec![Lyric { start_ms: 2000, end_ms: 4000, text: "a".into() }, Lyric { start_ms: 4050, end_ms: 7000, text: "b".into() }];
        let ids = photos(&mut p, 5);
        p.insert_images(0, &ids[..1], Template::Single);
        p.scenes[0].duration_ms = 9000;
        let original = p.scenes[0].cells[0].media;
        p.place_lyric_photos(0, 1, &ids[1..3]).unwrap();
        assert_eq!(durations(&p), [2000, 2000, 50, 2950, 2000]);
        assert_eq!(p.total_ms(), 9000);
        assert_eq!(p.scenes[0].cells[0].media, original);
        assert_eq!(p.scenes[2].cells[0].media, original);
        assert_eq!(p.scenes[4].cells[0].media, original);
        assert_eq!(p.scenes[1].cells[0].media, Some(ids[1]));
        assert_eq!(p.scenes[3].cells[0].media, Some(ids[2]));
        let unique: std::collections::HashSet<_> = p.scenes.iter().map(|s| s.id).collect();
        assert_eq!(unique.len(), p.scenes.len());
        // Replacing a subset does not consume or shift an earlier lyric's photo.
        p.place_lyric_photos(1, 1, &ids[3..4]).unwrap();
        assert_eq!(p.scenes[1].cells[0].media, Some(ids[1]));
        assert_eq!(p.scenes[3].cells[0].media, Some(ids[3]));
        assert_eq!(durations(&p), [2000, 2000, 50, 2950, 2000]);
        let before = p.clone();
        assert!(p.place_lyric_photos(0, 1, &ids[..1]).is_err());
        assert_eq!(p, before);
        assert!(p.place_lyric_photos(1, 0, &[]).is_err());
        p.lyrics[1].start_ms = 3999;
        assert!(p.place_lyric_photos(0, 1, &ids[..2]).is_err());
    }

    #[test]
    fn empty_project_keeps_intro_and_gap_fill_does_not_shift_lyrics() {
        let mut p = Project::new(100, 100);
        p.lyrics = vec![Lyric { start_ms: 2000, end_ms: 5000, text: "a".into() }];
        let ids = photos(&mut p, 4);
        p.place_lyric_photos(0, 0, &ids[..1]).unwrap();
        assert_eq!(durations(&p), [2000, 3000]);
        assert!(p.scenes[0].is_empty());
        assert_eq!(p.fill_gap(0, &ids[1..]), 0..3);
        assert_eq!(p.scene_start_ms(3), 2000);
        assert_eq!(p.scenes[3].cells[0].media, Some(ids[0]));
        assert_eq!(p.total_ms(), 5000);
    }

    #[test]
    fn later_audio_adds_outro_and_partial_number_range_keeps_other_lyric_slots() {
        let mut p = Project::new(100, 100);
        p.lyrics = vec![Lyric { start_ms: 1000, end_ms: 2000, text: "a".into() }, Lyric { start_ms: 3000, end_ms: 4000, text: "b".into() }];
        let ids = photos(&mut p, 1);
        p.place_lyric_photos(1, 1, &ids).unwrap();
        assert_eq!(durations(&p), [1000, 1000, 1000, 1000]);
        assert!(p.scenes[1].is_empty());
        assert_eq!(p.scenes[3].cells[0].media, Some(ids[0]));
        let audio = p.add_media("song", "/song.wav", MediaKind::Audio, Some(6000));
        p.set_audio(audio);
        p.extend_lyric_timeline();
        assert_eq!(durations(&p), [1000, 1000, 1000, 1000, 2000]);
        assert!(p.scenes[4].is_empty());
        assert_eq!(p.scene_start_ms(3), 3000);
        p.clear_scenes(&[3]);
        p.scenes.last_mut().unwrap().duration_ms = 5000;
        let total = p.total_ms();
        p.place_lyric_photos(0, 0, &ids).unwrap();
        assert_eq!(p.total_ms(), total, "existing empty tail also survives");
    }

    #[test]
    fn lyric_slots_then_photos_drop_in() {
        let mut p = Project::new(100, 100);
        p.lyrics = vec![
            Lyric { start_ms: 2000, end_ms: 4000, text: "a".into() },
            Lyric { start_ms: 5000, end_ms: 7000, text: "b".into() },
            Lyric { start_ms: 8000, end_ms: 9500, text: "c".into() },
        ];
        assert_eq!(p.lyric_slots(), 6);
        assert_eq!(durations(&p), [2000, 2000, 1000, 2000, 1000, 1500], "SRT boundaries and instrumental gaps");
        let ids = photos(&mut p, 2);
        assert_eq!(p.fill_empty(&ids), 2);
        assert!(!p.scenes[0].is_empty() && !p.scenes[1].is_empty() && p.scenes[2].is_empty(), "remaining slots are empty");
        let more = photos(&mut p, 3);
        assert_eq!(p.fill_gap(2, &more[1..]), 2..4);
        assert_eq!(durations(&p), [2000, 2000, 500, 500, 2000, 1000, 1500], "the gap's time shared");
        assert_eq!(p.lyric_slots(), 0, "never over photos");
    }
    #[test]
    fn photos_first_align_and_shift_preserving_the_song() {
        let mut p = Project::new(100, 100);
        let song = p.add_media("song", "song", MediaKind::Audio, Some(8000));
        p.set_audio(song);
        let ids = photos(&mut p, 2);
        p.insert_images(0, &ids, Template::Single);
        p.scenes[0].cells[0].zoom = 1.7;
        p.lyrics = vec![
            Lyric { start_ms: 200, end_ms: 2500, text: "a".into() },
            Lyric { start_ms: 2530, end_ms: 5000, text: "b".into() },
            Lyric { start_ms: 6000, end_ms: 6500, text: "c".into() },
        ];
        assert_eq!(p.align_lyric_scenes(), Ok(2));
        assert_eq!(durations(&p), [200, 2300, 30, 2470, 1000, 500, 1500]);
        assert_eq!(p.scenes[1].cells[0].zoom, 1.7);
        assert_eq!(p.scenes[3].cells[0].media, Some(ids[1]));
        assert!(p.scenes[5].is_empty());
        let audio = p.audio.clone();
        p.shift_visuals(110).unwrap();
        assert_eq!(p.scene_start_ms(3), 2640);
        assert_eq!(p.lyrics[1].start_ms, 2640);
        assert_eq!(p.total_ms(), 8000);
        p.shift_visuals(-410).unwrap();
        assert_eq!(p.lyrics[0].start_ms, 0);
        assert_eq!(p.scene_start_ms(2), 2230);
        assert_eq!(p.lyrics[1].start_ms, 2230);
        assert_eq!(p.audio, audio);
        assert_eq!(p.total_ms(), 8000);
        let before = p.clone();
        assert!(p.shift_visuals(-3000).is_err());
        assert_eq!(p, before);
    }
}

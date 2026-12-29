//! The photo tray: pictures that belong to the project but sit in no cell, kept
//! in arrival order. Only project data; rendering never looks at it.

use std::collections::HashSet;

use crate::model::{Cell, MIN_SCENE_MS, MediaId, MediaKind, Project, SceneId};
use crate::template::Template;

impl Project {
    fn cell_media(&self) -> HashSet<MediaId> {
        self.scenes.iter().flat_map(|s| s.cells.iter().filter_map(|c| c.media)).collect()
    }

    fn sticker_media(&self) -> HashSet<MediaId> {
        self.overlays.iter().filter(|o| o.text.is_none()).map(|o| o.media).collect()
    }

    /// Can sit in the tray: an existing photo that is neither in a cell nor a sticker.
    fn trayable(&self, id: MediaId, cells: &HashSet<MediaId>, stickers: &HashSet<MediaId>) -> bool {
        !cells.contains(&id) && !stickers.contains(&id) && self.media(id).is_some_and(|m| m.kind == MediaKind::Image)
    }

    /// Starts the tray of a project that has none: every unused photo, in the
    /// order they were added to the project.
    pub fn init_photo_tray(&mut self) {
        if self.photo_tray.is_some() {
            return;
        }
        let (cells, stickers) = (self.cell_media(), self.sticker_media());
        let tray = self.media.iter().map(|m| m.id).filter(|&id| self.trayable(id, &cells, &stickers)).collect();
        self.photo_tray = Some(tray);
    }

    /// Keeps the tray in step after an edit: photos now in a cell leave it, photos
    /// that left the cells during the edit (replaced, scene deleted) join at the end.
    pub fn sync_photo_tray(&mut self, before: &Project) {
        self.init_photo_tray();
        let (cells, stickers) = (self.cell_media(), self.sticker_media());
        let mut tray = self.photo_tray.take().unwrap_or_default();
        tray.retain(|&id| self.trayable(id, &cells, &stickers));
        for s in &before.scenes {
            for id in s.cells.iter().filter_map(|c| c.media) {
                if !tray.contains(&id) && self.trayable(id, &cells, &stickers) {
                    tray.push(id);
                }
            }
        }
        self.photo_tray = Some(tray);
    }

    /// Adds photos to the end of the tray (those not already used or waiting).
    pub fn add_to_photo_tray(&mut self, ids: &[MediaId]) {
        self.init_photo_tray();
        let (cells, stickers) = (self.cell_media(), self.sticker_media());
        let mut tray = self.photo_tray.take().unwrap_or_default();
        for &id in ids {
            if !tray.contains(&id) && self.trayable(id, &cells, &stickers) {
                tray.push(id);
            }
        }
        self.photo_tray = Some(tray);
    }

    /// A timeline drag moves the picture and its composition. The time,
    /// identity, transition and final fade of each destination stay in place.
    pub fn drop_shot(&mut self, from: SceneId, onto: SceneId, side: i8) -> Result<usize, String> {
        let src = self.scenes.iter().position(|s| s.id == from && !s.is_empty()).ok_or("옮길 사진이 없어요")?;
        let target = self.scenes.iter().position(|s| s.id == onto).ok_or("위치를 다시 골라 주세요")?;
        if src == target {
            return Ok(src);
        }
        let mut order: Vec<usize> = (src.min(target)..=src.max(target)).filter(|&i| !self.scenes[i].is_empty()).collect();
        if side == 0 || self.scenes[target].is_empty() {
            order = vec![src, target];
        } else if (src < target && side < 0) || (src > target && side > 0) {
            order.retain(|&i| i != target);
        }
        let dest = if order[0] == src { *order.last().unwrap() } else { order[0] };
        let mut shots: Vec<_> = order.iter().map(|&i| self.scenes[i].clone()).collect();
        if src < target {
            shots.rotate_left(1);
        } else {
            shots.rotate_right(1);
        }
        for (i, mut shot) in order.into_iter().zip(shots) {
            let slot = &self.scenes[i];
            if slot.duration_ms < shot.duration_ms {
                for cell in &mut shot.cells {
                    if let Some(entrance) = &mut cell.entrance
                        && let Some(start) = &mut entrance.start_ms
                        && *start >= 0
                    {
                        *start = (*start as u128 * slot.duration_ms as u128 / shot.duration_ms as u128) as i64;
                    }
                }
            }
            shot.id = slot.id;
            shot.duration_ms = slot.duration_ms;
            shot.transition = slot.transition;
            shot.fade_in_ms = slot.fade_in_ms;
            shot.fade_out_ms = slot.fade_out_ms;
            shot.fade_out_photo_only = slot.fade_out_photo_only;
            self.scenes[i] = shot;
        }
        Ok(dest)
    }

    /// Explicit tray drop. Take adjacent instrumental space first. When cues
    /// are locked and there's no space, subdivide the touched shot only.
    pub fn drop_tray(&mut self, target: SceneId, after: bool, ids: &[MediaId]) -> Result<usize, String> {
        let i = self.scenes.iter().position(|s| s.id == target).ok_or("넣을 위치를 다시 골라 주세요")?;
        if ids.is_empty() || ids.iter().any(|&id| self.media(id).is_none_or(|m| m.kind != MediaKind::Image)) {
            return Err("사진을 찾을 수 없어요".into());
        }
        if self.scenes[i].is_empty() && self.scenes[i].cell_count() == 1 {
            return Ok(self.fill_slot(i, ids)?.start);
        }
        let cut = i + usize::from(after);
        let neighbor = if after { Some(i + 1) } else { i.checked_sub(1) };
        if let Some(k) = neighbor
            && let Some(gap) = self.scenes.get(k).filter(|s| s.is_empty() && s.cell_count() == 1)
        {
            let start = self.scene_start_ms(k);
            if !self.lyrics.iter().any(|l| l.start_ms < start + gap.duration_ms && l.end_ms > start) {
                return Ok(self.fill_slot(k, ids)?.start);
            }
        }
        if self.cue_edges().is_empty() {
            return Ok(self.insert_images(cut, ids, Template::Single).start);
        }
        let width = self.scenes[i].duration_ms;
        let parts = ids.len() as u64 + 1;
        if width / parts < MIN_SCENE_MS {
            return Err("이 구간이 너무 짧아요. 사진 수를 줄여 주세요".into());
        }
        let added = self.insert_images(cut, ids, Template::Single);
        let mut elapsed = 0;
        for k in 0..parts {
            let end = width * (k + 1) / parts;
            self.scenes[i + k as usize].duration_ms = end - elapsed;
            elapsed = end;
        }
        if after {
            let last = added.end - 1;
            self.scenes[last].fade_out_ms = self.scenes[i].fade_out_ms;
            self.scenes[last].fade_out_photo_only = self.scenes[i].fade_out_photo_only;
            self.scenes[i].fade_out_ms = 0;
        } else {
            let old = added.end;
            self.scenes[i].fade_in_ms = self.scenes[old].fade_in_ms;
            self.scenes[old].fade_in_ms = 0;
            self.scenes[i].transition = self.scenes[old].transition;
            self.scenes[old].transition = Default::default();
        }
        Ok(added.start)
    }

    /// Puts a photo into a cell with the default framing (fill, no zoom, centred,
    /// the project's default motion), replacing whatever was there.
    pub fn place_photo(&mut self, index: usize, cell: usize, media: MediaId) -> bool {
        let mut fresh = self.new_cell(media);
        let Some(scene) = self.scenes.get_mut(index) else { return false };
        if cell >= scene.cell_count() {
            return false;
        }
        if scene.cells.len() <= cell {
            scene.cells.resize_with(cell + 1, Cell::default);
        }
        if scene.cell_count() > 1 {
            fresh.fit = crate::Fit::Cover;
        }
        fresh.entrance = scene.cells[cell].entrance;
        fresh.entrance_order = scene.cells[cell].entrance_order;
        scene.cells[cell] = fresh;
        true
    }
}

#[cfg(test)]
mod tests {
    use crate::{MediaKind, Project, Template};

    fn photos(p: &mut Project, names: &[&str]) -> Vec<u32> {
        names.iter().map(|n| p.add_media(n, &format!("/{n}"), MediaKind::Image, None)).collect()
    }

    fn edit(p: &mut Project, f: impl FnOnce(&mut Project)) {
        let before = p.clone();
        f(p);
        p.sync_photo_tray(&before);
    }

    #[test]
    fn old_projects_start_with_their_unused_photos() {
        let mut p = Project::new(100, 100);
        let ids = photos(&mut p, &["a", "b", "c", "sticker"]);
        p.insert_images(0, &[ids[1]], Template::Single);
        p.add_overlay(ids[3], 0, 1000);
        p.init_photo_tray();
        assert_eq!(p.photo_tray, Some(vec![ids[0], ids[2]]), "unused photos, not the sticker");
    }

    #[test]
    fn placing_replacing_and_deleting_move_photos_in_and_out() {
        let mut p = Project::new(100, 100);
        p.photo_tray = Some(vec![]);
        let ids = photos(&mut p, &["a", "b", "c", "d"]);
        edit(&mut p, |p| {
            p.insert_images(0, &ids[..2], Template::Single);
        });
        edit(&mut p, |p| p.add_to_photo_tray(&ids[2..]));
        assert_eq!(p.photo_tray, Some(vec![ids[2], ids[3]]));

        // Placed: leaves the tray; the replaced photo comes back at the end.
        edit(&mut p, |p| {
            assert!(p.place_photo(0, 0, ids[2]));
        });
        assert_eq!(p.photo_tray, Some(vec![ids[3], ids[0]]));
        assert_eq!(p.scenes[0].cells[0].zoom, 1.0);

        // A deleted scene's photo returns, unless another scene still uses it.
        edit(&mut p, |p| {
            p.split_at(1000);
        });
        edit(&mut p, |p| p.remove_scenes(&[0]));
        assert_eq!(p.photo_tray, Some(vec![ids[3], ids[0]]), "c is still in the other half");
        edit(&mut p, |p| p.remove_scenes(&[1]));
        assert_eq!(p.photo_tray, Some(vec![ids[3], ids[0], ids[1]]));

        // Already used or waiting photos aren't added twice; cells beyond the layout are refused.
        edit(&mut p, |p| p.add_to_photo_tray(&[ids[2], ids[3]]));
        assert_eq!(p.photo_tray, Some(vec![ids[3], ids[0], ids[1]]));
        assert!(!p.place_photo(0, 1, ids[3]));
    }

    #[test]
    fn regroup_range_keeps_the_rest_and_the_timing() {
        let mut p = Project::new(100, 100);
        p.settings.default_motion = crate::Motion::None;
        let ids = photos(&mut p, &["a", "b", "c", "d", "e"]);
        p.insert_images(0, &ids, Template::Single);
        assert!(p.scenes.iter().all(|s| s.cells[0].motion == crate::Motion::None), "new photos use the default motion");
        for (i, ms) in [1000, 1000, 1000, 1500, 2000].into_iter().enumerate() {
            p.set_scene_duration(i, ms);
        }
        let r = p.regroup_range(1, 3, Template::Rows3);
        assert_eq!(r, 1..2);
        assert_eq!(p.scenes.len(), 3);
        assert_eq!(p.scenes[1].cells.iter().map(|c| c.media.unwrap()).collect::<Vec<_>>(), &ids[1..4]);
        assert_eq!(p.scenes[1].duration_ms, 3500, "the range keeps its length");
        assert_eq!(p.scenes[0].template, Template::Single);
        assert_eq!(p.scenes[2].template, Template::Single);
        assert_eq!(p.scene_start_ms(2), 4500, "later scenes keep their timing");
    }
}

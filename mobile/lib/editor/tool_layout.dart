import 'package:flutter/material.dart';

import '../model.dart';

// IDs are persisted instead of display text (e.g. the multi-delete count changes).
enum ToolCode {
  fill(Icons.add_photo_alternate_outlined, '사진 넣기'),
  replace(Icons.image_outlined, '사진 교체'),
  delete(Icons.delete_outline, '삭제'),
  split(Icons.content_cut, '분할'),
  duration(Icons.timer_outlined, '길이'),
  repairCue(Icons.sync, 'SRT 복구'),
  layout(Icons.dashboard_outlined, '배치'),
  entrance(Icons.slow_motion_video, '등장'),
  motion(Icons.open_with, '움직임'),
  fit(Icons.crop, '채우기/맞춤'),
  rotate(Icons.rotate_90_degrees_cw_outlined, '회전'),
  reset(Icons.center_focus_strong_outlined, '위치 초기화'),
  look(Icons.auto_awesome_outlined, '필터'),
  transition(Icons.compare_arrows, '전환'),
  fadeOut(Icons.gradient, '페이드아웃'),
  duplicate(Icons.copy_outlined, '복제'),
  earlier(Icons.arrow_back, '앞으로'),
  later(Icons.arrow_forward, '뒤로'),
  gapDelete(Icons.delete_outline, '빈 곳 없애기'),
  pullOut(Icons.vertical_align_center, '당겨서 삭제'),
  all(Icons.select_all, '전체 선택'),
  cancel(Icons.close, '선택 해제'),
  order(Icons.swap_horiz, '순서'),
  rangeTransition(Icons.compare_arrows, '선택 전환'),
  clearEffects(Icons.layers_clear_outlined, '효과 없애기'),
  removePart(Icons.remove_circle_outline, '구간 삭제'),
  volume(Icons.volume_up_outlined, '볼륨'),
  fades(Icons.trending_down, '페이드'),
  start(Icons.start, '시작 지점'),
  beat(Icons.graphic_eq, '박자 찾기'),
  musicReplace(Icons.library_music_outlined, '교체'),
  remove(Icons.music_off_outlined, '음악 빼기'),
  edit(Icons.edit_outlined, '수정'),
  color(Icons.palette_outlined, '색'),
  font(Icons.font_download_outlined, '글씨체'),
  animation(Icons.animation, '등장'),
  bounce(Icons.music_note_outlined, '박자 통통'),
  flip(Icons.flip, '좌우 반전'),
  textStart(Icons.vertical_align_center, '여기부터'),
  end(Icons.last_page, '끝까지'),
  front(Icons.flip_to_front, '맨 앞으로'),
  sync(Icons.av_timer, '전체 싱크'),
  lyricsStart(Icons.first_page, '여기서 시작'),
  lyricsEnd(Icons.last_page, '여기서 끝'),
  style(Icons.text_fields, '자막 모양'),
  lyrics(Icons.list_alt, '가사 목록'),
  photos(Icons.add_photo_alternate_outlined, '사진'),
  music(Icons.music_note_outlined, '음악'),
  mainLyrics(Icons.lyrics_outlined, '가사'),
  autoSync(Icons.auto_fix_high, '자동 맞춤'),
  text(Icons.text_fields, '텍스트'),
  sticker(Icons.emoji_emotions_outlined, '스티커'),
  transitions(Icons.all_inclusive, '전체 전환'),
  frame(Icons.aspect_ratio, '화면'),
  mainStyle(Icons.subtitles_outlined, '자막 모양');

  const ToolCode(this.icon, this.label);
  final IconData icon;
  final String label;
}

enum ToolGroup {
  photo('사진', [
    ToolCode.replace,
    ToolCode.delete,
    ToolCode.split,
    ToolCode.duration,
    ToolCode.layout,
    ToolCode.entrance,
    ToolCode.motion,
    ToolCode.fit,
    ToolCode.rotate,
    ToolCode.reset,
    ToolCode.look,
    ToolCode.transition,
    ToolCode.fadeOut,
    ToolCode.duplicate,
    ToolCode.earlier,
    ToolCode.later,
    ToolCode.pullOut,
    ToolCode.repairCue,
  ]),
  gap('빈칸', [
    ToolCode.fill,
    ToolCode.split,
    ToolCode.layout,
    ToolCode.gapDelete,
  ]),
  range('다중 선택', [
    ToolCode.all,
    ToolCode.delete,
    ToolCode.cancel,
    ToolCode.layout,
    ToolCode.order,
    ToolCode.duration,
    ToolCode.motion,
    ToolCode.rangeTransition,
    ToolCode.look,
    ToolCode.clearEffects,
    ToolCode.pullOut,
  ]),
  music('음악', [
    ToolCode.split,
    ToolCode.removePart,
    ToolCode.volume,
    ToolCode.fades,
    ToolCode.start,
    ToolCode.beat,
    ToolCode.musicReplace,
    ToolCode.remove,
  ]),
  lyrics('자막', [
    ToolCode.edit,
    ToolCode.sync,
    ToolCode.lyricsStart,
    ToolCode.lyricsEnd,
    ToolCode.style,
    ToolCode.lyrics,
    ToolCode.delete,
  ]),
  text('글자', [
    ToolCode.edit,
    ToolCode.color,
    ToolCode.font,
    ToolCode.animation,
    ToolCode.bounce,
    ToolCode.textStart,
    ToolCode.end,
    ToolCode.front,
    ToolCode.delete,
  ]),
  sticker('스티커', [
    ToolCode.animation,
    ToolCode.bounce,
    ToolCode.flip,
    ToolCode.textStart,
    ToolCode.end,
    ToolCode.front,
    ToolCode.delete,
  ]),
  main('기본', [
    ToolCode.photos,
    ToolCode.music,
    ToolCode.mainLyrics,
    ToolCode.sync,
    ToolCode.autoSync,
    ToolCode.layout,
    ToolCode.order,
    ToolCode.text,
    ToolCode.sticker,
    ToolCode.look,
    ToolCode.transitions,
    ToolCode.frame,
    ToolCode.mainStyle,
    ToolCode.font,
  ]);

  const ToolGroup(this.title, this.defaults);
  final String title;
  final List<ToolCode> defaults;
}

class ToolLayout {
  ToolLayout(this.visible, this.stored);
  final List<ToolCode> visible;
  final List<ToolCode> stored;

  // Keep new tools available after upgrades. Ignore obsolete or repeated IDs.
  factory ToolLayout.read(ToolGroup group, Json settings) {
    final raw = settings[group.name];
    final remaining = {for (final code in group.defaults) code.name: code};
    List<ToolCode> take(String key) {
      final ids = raw is Map ? raw[key] : null;
      if (ids is! List) return [];
      // Old gap layouts may have kept only the single-photo replacement.
      return [
        for (final id in ids)
          ?remaining.remove(group == ToolGroup.gap && id == 'replace' ? 'fill' : id),
      ];
    }

    final visible = take('visible');
    final stored = take('stored');
    return ToolLayout(visible..addAll(remaining.values), stored);
  }

  Json toJson() => {
    'visible': [for (final code in visible) code.name],
    'stored': [for (final code in stored) code.name],
  };
}

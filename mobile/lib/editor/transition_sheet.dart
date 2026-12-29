// Scene connections and photo fades are independent. Only single-photo edits
// expose internal effects. Whole-project and range edits still change cuts only.
import 'package:flutter/material.dart';

import '../model.dart';

typedef TransitionEdit = ({Json changes, bool entrances});

Future<Json?> pickTransition(BuildContext context, Json current, String title, {required String applyLabel}) async {
  final edit = await _show(context, current, title, applyLabel);
  return edit?.changes['transition'] as Json?;
}

Future<TransitionEdit?> editTransitions(BuildContext context, Json scene, int index) {
  return _show(context, scene['transition'] as Json? ?? {}, '장면 연결 전환', '이곳만 적용', scene: scene, index: index);
}

Future<TransitionEdit?> _show(BuildContext context, Json current, String title, String applyLabel, {Json? scene, int? index}) {
  final original = current['kind'] as String? ?? 'None';
  var kind = original;
  final duration = current['duration_ms'] as int? ?? 0;
  final initial = duration <= 0 ? 400 : duration.clamp(100, 2000);
  var ms = initial;
  final length = scene?['duration_ms'] as int? ?? 1;
  final start = (scene?['fade_in_ms'] as int? ?? 0).clamp(0, length);
  final end = (scene?['fade_out_ms'] as int? ?? 0).clamp(0, length);
  var fadeIn = start;
  var fadeOut = end;
  final legacy = end > 0 && scene?['fade_out_photo_only'] != true;
  var keepLegacy = legacy;

  return showModalBottomSheet<TransitionEdit>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheet) => StatefulBuilder(
      builder: (_, set) {
        final changes = <String, dynamic>{
          if (scene == null || (index != 0 && (kind != original || ms != initial))) 'transition': {'kind': kind, 'duration_ms': ms},
          if (fadeIn != start) 'fade_in_ms': fadeIn,
          if (fadeOut != end || keepLegacy != legacy) ...{'fade_out_ms': fadeOut, 'fade_out_photo_only': true},
        };
        void finish(bool entrances) => Navigator.pop(sheet, (changes: changes, entrances: entrances));
        const heading = TextStyle(fontSize: 16, fontWeight: FontWeight.w600);
        const muted = TextStyle(fontSize: 12, color: Colors.white70);
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: heading),
                        if (index != null)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Text(index == 0 ? '첫 사진은 이전 장면이 없어요' : '$index번 → ${index + 1}번 장면 전환', style: muted),
                          ),
                        if (index != 0) ...[
                          Wrap(
                            spacing: 6,
                            children: [
                              for (final e in transitions.entries)
                                ChoiceChip(label: Text(e.value), selected: e.key == kind, showCheckmark: false, onSelected: (_) => set(() => kind = e.key)),
                            ],
                          ),
                          if (kind != 'None')
                            Row(
                              children: [
                                const Text('길이'),
                                Expanded(
                                  child: Slider(
                                    value: ms.toDouble(),
                                    min: 100,
                                    max: 2000,
                                    divisions: 19,
                                    label: formatSeconds(ms),
                                    onChanged: (v) => set(() => ms = v.round()),
                                  ),
                                ),
                                Text(formatSeconds(ms)),
                              ],
                            ),
                        ],
                        if (scene != null) ...[
                          const Divider(height: 20),
                          const Text('사진 내부 전환', style: heading),
                          if (keepLegacy)
                            TextButton(onPressed: () => set(() => keepLegacy = false), child: const Text('기존 페이드아웃은 자막 포함 · 사진만으로 변경'))
                          else
                            const Text('사진만 변하고 자막과 음악은 그대로예요', style: muted),
                          _FadeControl(label: '페이드인', value: fadeIn, length: length, onChange: (v) => set(() => fadeIn = v)),
                          _FadeControl(
                            label: '페이드아웃',
                            value: fadeOut,
                            length: length,
                            onChange: (v) => set(() {
                              fadeOut = v;
                              keepLegacy = false;
                            }),
                          ),
                          SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              onPressed: () => finish(true),
                              icon: const Icon(Icons.slow_motion_video, size: 19),
                              label: Text(changes.isEmpty ? '등장 순서·시간 설정' : '적용 후 등장 순서·시간 설정'),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                FilledButton(onPressed: () => finish(false), child: Text(applyLabel)),
              ],
            ),
          ),
        );
      },
    ),
  );
}

class _FadeControl extends StatelessWidget {
  const _FadeControl({required this.label, required this.value, required this.length, required this.onChange});
  final String label;
  final int value;
  final int length;
  final ValueChanged<int> onChange;

  @override
  Widget build(BuildContext context) {
    final active = value > 0;
    return Row(
      children: [
        SizedBox(
          width: 96,
          child: FilterChip(
            label: Text(label, style: const TextStyle(fontSize: 13)),
            selected: active,
            showCheckmark: false,
            onSelected: (on) => onChange(on ? 500.clamp(0, length) : 0),
          ),
        ),
        Expanded(
          child: Slider(
            value: value.toDouble(),
            max: length.toDouble(),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
            semanticFormatterCallback: (v) => '$label ${(v / 1000).toStringAsFixed(2)}초',
            onChanged: (v) => onChange(v == length ? length : ((v / 50).round() * 50).clamp(0, length)),
          ),
        ),
        PopupMenuButton<int>(
          tooltip: '$label 길이',
          onSelected: onChange,
          itemBuilder: (_) => [
            for (final n in {0, 300, 500, 1000, 2000, length}.where((n) => n <= length))
              PopupMenuItem(
                value: n,
                child: Text(
                  n == 0
                      ? '없음'
                      : n == length
                      ? '장면 전체'
                      : formatSeconds(n),
                ),
              ),
          ],
          child: SizedBox(
            width: 72,
            height: 44,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(children: [Text(active ? '${(value / 1000).toStringAsFixed(2)}초' : '끔'), const Icon(Icons.arrow_drop_down, size: 18)]),
            ),
          ),
        ),
      ],
    );
  }
}

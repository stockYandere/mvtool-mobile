import 'dart:async';

import 'package:flutter/material.dart';

import 'update_center.dart';
import 'update_release.dart';

final _updates = UpdateCenter(UpdateService());

/// Called once from the home screen. Manual refreshes and installer returns
/// must never start a second installation.
Future<void> checkAtLaunch(BuildContext context, {required bool Function() canPrompt, UpdateCenter? center}) async {
  final c = center ?? _updates;
  if (c.busy) return;
  await c.refresh();
  if (!context.mounted || c.busy || c.available.isEmpty) return;
  if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed || !canPrompt()) return;
  if (ModalRoute.isCurrentOf(context) != true) return;
  _show(context, c, null);
}

// This existing shortcut is deliberately limited to MVTool in the editor.
class UpdateButton extends StatelessWidget {
  const UpdateButton({super.key, required this.beforeInstall, required this.enabled});
  final Future<void> Function() beforeInstall;
  final bool enabled;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _updates,
    builder: (context, _) => !_updates.available.containsKey(LinkedApp.tool)
        ? const SizedBox.shrink()
        : TextButton(
            style: TextButton.styleFrom(foregroundColor: Colors.amber, padding: const EdgeInsets.symmetric(horizontal: 6)),
            onPressed: !enabled || _updates.busy ? null : () => _show(context, _updates, beforeInstall),
            child: const Text('업데이트'),
          ),
  );
}

class LinkedUpdates extends StatelessWidget {
  const LinkedUpdates({super.key, this.center});
  final UpdateCenter? center;

  @override
  Widget build(BuildContext context) {
    final c = center ?? _updates;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final count = c.available.length;
        final status = c.checking
            ? '확인 중…'
            : count > 0
            ? '$count개'
            : c.errors.isNotEmpty
            ? '확인 실패'
            : '최신';
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 12, 12),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: c.busy ? null : () => _show(context, c, null),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: count > 0 ? Colors.amber : Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.system_update, size: 19),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text('연계 앱 전체 업데이트')),
                      ),
                      const SizedBox(width: 6),
                      Text(status, style: const TextStyle(fontSize: 12)),
                    ],
                  ),
                ),
              ),
              IconButton(tooltip: '업데이트 다시 확인', onPressed: c.busy ? null : c.refresh, icon: const Icon(Icons.refresh, size: 21)),
            ],
          ),
        );
      },
    );
  }
}

void _show(BuildContext context, UpdateCenter c, Future<void> Function()? saveEditor) {
  final apps = saveEditor == null ? LinkedApp.values : [LinkedApp.tool];
  if (c.available.isNotEmpty) {
    unawaited(c.run(saveEditor: saveEditor));
  } else {
    unawaited(c.refresh());
  }
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (dialog) => ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final active = c.active;
        final progress = c.progress;
        final pending = apps.any(c.available.containsKey);
        final failed = apps.any(c.errors.containsKey);
        return PopScope(
          canPop: !c.busy,
          child: AlertDialog(
            scrollable: true,
            insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
            title: Text(saveEditor == null ? '연계 앱 업데이트' : 'MVTool 업데이트', style: const TextStyle(fontSize: 19)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final app in apps) _AppRow(app, c),
                if (c.running || c.checking) ...[
                  const SizedBox(height: 8),
                  LinearProgressIndicator(value: progress == null ? null : progress / 100),
                  const SizedBox(height: 10),
                  Text(
                    c.checking
                        ? '새 버전 확인 중…'
                        : c.stopping
                        ? '취소 중…'
                        : active == null
                        ? '설정이 열리면 ‘이 출처 허용’을 켜고 돌아오세요.'
                        : progress == null
                        ? '${active.label} · 파일 검증 및 설치 중…'
                        : '${active.label} · 다운로드 $progress%',
                    style: const TextStyle(fontSize: 13),
                  ),
                ] else if (c.message != null)
                  Text(c.message!)
                else if (!pending && !failed)
                  Text(c.completed.isNotEmpty ? '업데이트를 완료했어요.' : '설치된 앱이 모두 최신 버전이에요.'),
              ],
            ),
            actions: [
              if (c.canCancel) TextButton(onPressed: c.cancel, child: const Text('취소')),
              if (!c.busy) ...[
                TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('닫기')),
                if (failed) TextButton(onPressed: c.refresh, child: const Text('다시 확인')),
                if (pending)
                  FilledButton(
                    onPressed: () => c.run(saveEditor: saveEditor),
                    child: Text(saveEditor == null ? '전체 업데이트' : '업데이트'),
                  ),
              ],
            ],
          ),
        );
      },
    ),
  );
}

class _AppRow extends StatelessWidget {
  const _AppRow(this.app, this.center);
  final LinkedApp app;
  final UpdateCenter center;

  @override
  Widget build(BuildContext context) {
    final current = center.versions[app];
    final release = center.available[app];
    final error = center.errors[app];
    final state = center.checking
        ? '확인 중'
        : error ??
              (current == null
                  ? '미설치'
                  : center.completed.contains(app)
                  ? '완료'
                  : center.active == app
                  ? '진행 중'
                  : release == null
                  ? '최신'
                  : '대기');
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(app.label, style: const TextStyle(fontWeight: FontWeight.w600)),
                if (current != null)
                  Text(release == null ? current : '$current → ${release.version}', style: const TextStyle(fontSize: 12, color: Colors.white70)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              state,
              textAlign: TextAlign.end,
              style: TextStyle(
                fontSize: 13,
                color: error != null
                    ? Colors.orange
                    : center.active == app
                    ? Colors.amber
                    : Colors.white70,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

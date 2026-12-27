import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'platform.dart';
import 'theme.dart';
import 'update_release.dart';

const _channel = MethodChannel('mvtool/platform');
final _available = ValueNotifier<UpdateRelease?>(null);
Future<String>? _checking;

/// A cold launch may immediately restore an editor above HomePage. Both
/// screens observe the same result without interrupting playback or import.
Future<String> _check() => _checking ??= _fetch().whenComplete(() => _checking = null);

Future<String> _fetch() async {
  try {
    final installed = (await _channel.invokeMethod<String>('appVersion'))!;
    _available.value = await UpdateRelease.latest(installed);
    return _available.value == null ? '현재 버전 $installed · 최신 버전입니다' : '새 버전 ${_available.value!.version}을 설치할 수 있어요.';
  } catch (_) {
    return '업데이트를 확인하지 못했어요. 잠시 후 다시 시도해 주세요.';
  }
}

void checkAtLaunch() {
  if (Native.android) unawaited(_check());
}

class UpdateButton extends StatelessWidget {
  const UpdateButton({super.key, this.beforeInstall, this.enabled = true});
  final Future<void> Function()? beforeInstall;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    if (!Native.android) return const SizedBox.shrink();
    return ValueListenableBuilder<UpdateRelease?>(
      valueListenable: _available,
      builder: (context, update, _) {
        if (update == null) {
          if (beforeInstall != null) return const SizedBox.shrink();
          return IconButton(
            tooltip: '업데이트 확인',
            icon: const Icon(Icons.system_update),
            onPressed: () async {
              final status = await _check();
              if (context.mounted) toast(context, status);
            },
          );
        }
        return TextButton(
          style: TextButton.styleFrom(foregroundColor: Colors.amber, padding: const EdgeInsets.symmetric(horizontal: 6)),
          onPressed: !enabled
              ? null
              : () => showDialog<void>(
                  context: context,
                  barrierDismissible: false,
                  builder: (_) => _Download(release: update, beforeInstall: beforeInstall),
                ),
          child: const Text('업데이트'),
        );
      },
    );
  }
}

class _Download extends StatefulWidget {
  const _Download({required this.release, required this.beforeInstall});
  final UpdateRelease release;
  final Future<void> Function()? beforeInstall;

  @override
  State<_Download> createState() => _DownloadState();
}

class _DownloadState extends State<_Download> {
  final _http = UpdateRelease.client();
  int? progress;
  String? error;
  bool cancelled = false;
  bool installing = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    File? file;
    try {
      await widget.beforeInstall?.call();
    } catch (_) {
      if (mounted) setState(() => error = '프로젝트를 저장하지 못해 업데이트를 중단했어요.');
      return;
    }
    try {
      if (cancelled || !mounted) return;
      final path = (await _channel.invokeMethod<String>('updatePath'))!;
      if (cancelled || !mounted) return;
      file = File(path);
      await widget.release.download(_http, file, (value) {
        if (mounted && !cancelled) setState(() => progress = value);
      });
      if (!mounted || cancelled) return;
      await _channel.invokeMethod<bool>('verifyUpdate', {'version': widget.release.version, 'digest': widget.release.digest});
      if (!mounted || cancelled) return;
      setState(() => installing = true);
      await _channel.invokeMethod<void>('installUpdate');
      if (mounted) Navigator.pop(context);
    } on PlatformException catch (e) {
      if (mounted) setState(() => error = e.message ?? '설치 화면을 열지 못했어요.');
    } on FileSystemException {
      if (mounted) setState(() => error = '설치 파일을 저장하지 못했어요. 저장 공간을 확인해 주세요.');
    } catch (_) {
      if (mounted) setState(() => error = '다운로드에 실패했어요. 연결 상태를 확인하고 다시 시도해 주세요.');
    } finally {
      _http.close(force: true);
      if (file != null) {
        try {
          if (await file.exists()) await file.delete();
        } on FileSystemException {
          // A later download replaces this private temporary file.
        }
      }
      if (mounted && cancelled) Navigator.pop(context);
    }
  }

  @override
  void dispose() {
    _http.close(force: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: error != null,
    child: AlertDialog(
      title: Text('MV Tool ${widget.release.version}'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (error != null)
            Text(error!)
          else ...[
            Text(
              cancelled
                  ? '취소 중…'
                  : installing
                  ? '설치 화면 여는 중…'
                  : progress == 100
                  ? '설치 파일 확인 중…'
                  : '다운로드 중 · ${progress ?? 0}%',
            ),
            const SizedBox(height: 10),
            LinearProgressIndicator(value: (progress ?? 0) / 100),
            const SizedBox(height: 12),
            const Text('처음 설치할 때 권한 설정이 열리면 ‘이 출처 허용’을 켜고 돌아오세요.', style: TextStyle(fontSize: 13)),
          ],
        ],
      ),
      actions: [
        if (error != null)
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('닫기'))
        else if (!installing)
          TextButton(
            onPressed: cancelled
                ? null
                : () {
                    setState(() => cancelled = true);
                    _http.close(force: true);
                  },
            child: const Text('취소'),
          ),
      ],
    ),
  );
}

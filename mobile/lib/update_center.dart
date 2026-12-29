import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'update_release.dart';

const _channel = MethodChannel('mvtool/platform');

/// One staging file and one pending Android installer session at a time.
class UpdateService {
  HttpClient? _http;

  Future<Map> versions() async => (await _channel.invokeMapMethod('updateVersions'))!;

  Future<UpdateRelease?> check(LinkedApp app, String name, int code) => UpdateRelease.latest(name, app: app, installedCode: code);

  Future<bool> allow() async => await _channel.invokeMethod<bool>('allowUpdates') == true;

  Future<void> install(UpdateRelease release, void Function(int?) progress) async {
    final http = _http = UpdateRelease.client();
    File? file;
    try {
      file = File((await _channel.invokeMethod<String>('updatePath'))!);
      await release.download(http, file, progress);
      if (_http != http) return;
      progress(null);
      final installed = await _channel.invokeMethod<bool>('installUpdate', {
        'package': release.app.package,
        'version': release.version,
        'code': release.code,
        'digest': release.digest,
      });
      if (installed != true) throw PlatformException(code: 'failed', message: '설치 결과를 확인하지 못했어요.');
    } finally {
      http.close(force: true);
      _http = null;
      try {
        if (file != null && await file.exists()) await file.delete();
      } on FileSystemException {
        // The next download replaces the private staging file.
      }
    }
  }

  void cancel() {
    _http?.close(force: true);
    _http = null;
  }
}

class UpdateCenter extends ChangeNotifier {
  UpdateCenter(this.service);

  final UpdateService service;
  final versions = <LinkedApp, String>{};
  final available = <LinkedApp, UpdateRelease>{};
  final errors = <LinkedApp, String>{};
  final completed = <LinkedApp>{};
  bool checking = false;
  bool running = false;
  bool stopping = false;
  LinkedApp? active;
  int? progress;
  String? message;

  bool get busy => checking || running;
  bool get canCancel => running && !stopping && progress != null;

  Future<void> refresh() async {
    if (busy) return;
    checking = true;
    message = null;
    completed.clear();
    errors.clear();
    available.clear();
    versions.clear();
    notifyListeners();
    try {
      final packages = await service.versions();
      await Future.wait(
        LinkedApp.values.map((app) async {
          try {
            final info = packages[app.package] as Map?;
            if (info == null) return;
            final name = versions[app] = info['name'] as String;
            final update = await service.check(app, name, info['code'] as int);
            if (update != null) available[app] = update;
          } catch (_) {
            errors[app] = '확인 실패';
          }
        }),
      );
    } catch (_) {
      for (final app in LinkedApp.values) {
        errors[app] = '설치 버전 확인 실패';
      }
    } finally {
      checking = false;
      notifyListeners();
    }
  }

  void cancel() {
    if (!canCancel) return;
    stopping = true;
    service.cancel();
    notifyListeners();
  }

  Future<void> run({Future<void> Function()? saveEditor}) async {
    if (busy) return;
    // The editor shortcut only updates MVTool, after saving the current project.
    final queue = [
      for (final app in LinkedApp.values)
        if (available.containsKey(app) && (saveEditor == null || app == LinkedApp.tool)) app,
    ];
    if (queue.isEmpty) return;
    running = true;
    stopping = false;
    message = null;
    notifyListeners();
    try {
      if (saveEditor != null) {
        try {
          await saveEditor();
        } catch (_) {
          message = '프로젝트를 저장하지 못해 업데이트를 중단했어요.';
          return;
        }
      }
      if (!await service.allow()) {
        message = 'MV Tool의 ‘이 출처 허용’을 켠 뒤 다시 시도해 주세요.';
        return;
      }
      for (final app in queue) {
        final release = available[app]!;
        active = app;
        errors.remove(app);
        progress = 0;
        notifyListeners();
        try {
          await service.install(release, (value) {
            progress = value;
            notifyListeners();
          });
          if (!stopping) {
            versions[app] = release.version;
            available.remove(app);
            completed.add(app);
          }
        } on PlatformException catch (e) {
          if (e.code == 'cancelled' || e.code == 'blocked' || e.code == 'timeout') {
            message = e.message ?? '업데이트를 중단했어요.';
            break;
          }
          errors[app] = e.message ?? '설치 실패';
        } on FileSystemException {
          if (!stopping) errors[app] = '저장 공간과 연결 상태를 확인해 주세요.';
        } catch (_) {
          if (!stopping) errors[app] = '다운로드 실패';
        }
        if (stopping) {
          message = '남은 업데이트를 취소했어요.';
          break;
        }
      }
    } catch (_) {
      message = '설치 권한을 확인하지 못했어요.';
    } finally {
      active = null;
      progress = null;
      stopping = false;
      running = false;
      notifyListeners();
    }
  }
}

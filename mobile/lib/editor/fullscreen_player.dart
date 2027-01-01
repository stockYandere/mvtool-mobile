import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../model.dart';

/// Keep the picture at the same size whether the transport is visible or hidden.
class FullscreenPlayer extends StatefulWidget {
  const FullscreenPlayer({
    super.key,
    required this.playing,
    required this.playhead,
    required this.durationMs,
    required this.onToggle,
    required this.onSeek,
    required this.onExit,
    required this.child,
  });

  final bool playing;
  final ValueListenable<int> playhead;
  final int durationMs;
  final VoidCallback onToggle;
  final ValueChanged<int> onSeek;
  final VoidCallback onExit;
  final Widget child;

  @override
  State<FullscreenPlayer> createState() => _FullscreenPlayerState();
}

class _FullscreenPlayerState extends State<FullscreenPlayer> {
  bool _visible = false;
  Timer? _hide;

  void _restartTimer() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 3), () => setState(() => _visible = false));
  }

  void _toggleControls() {
    _hide?.cancel();
    setState(() => _visible = !_visible);
    if (_visible) _restartTimer();
  }

  @override
  void dispose() {
    _hide?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.durationMs;
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(behavior: HitTestBehavior.opaque, onTap: _toggleControls, child: widget.child),
          if (_visible)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: SafeArea(
                top: false,
                child: SizedBox(
                  height: 48,
                  child: ColoredBox(
                    color: Colors.black54,
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: widget.playing ? '일시정지' : '재생',
                          onPressed: () {
                            _restartTimer();
                            widget.onToggle();
                          },
                          icon: Icon(widget.playing ? Icons.pause : Icons.play_arrow),
                        ),
                        Expanded(
                          child: ValueListenableBuilder<int>(
                            valueListenable: widget.playhead,
                            builder: (_, t, _) => Slider(
                              max: total > 0 ? total.toDouble() : 1.0,
                              value: t.clamp(0, total).toDouble(),
                              onChangeStart: (_) => _hide?.cancel(),
                              onChanged: (v) => widget.onSeek(v.round()),
                              onChangeEnd: (_) => _restartTimer(),
                            ),
                          ),
                        ),
                        ValueListenableBuilder<int>(valueListenable: widget.playhead, builder: (_, t, _) => Text(formatTime(t))),
                        IconButton(tooltip: '편집기로 돌아가기', onPressed: widget.onExit, icon: const Icon(Icons.fullscreen_exit)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// Dark editor look and small shared dialogs.

import 'dart:async';

import 'package:flutter/material.dart';

const accent = Color(0xFF7C5CFF);
const panel = Color(0xFF1E1F24);
const bg = Color(0xFF121316);
const sceneColor = Color(0xFF2B2D35);
const audioColor = Color(0xFF1F6F5C);
const lyricColor = Color(0xFF8A5A14);
const overlayColor = Color(0xFF7A2E6B);

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(seedColor: accent, brightness: Brightness.dark, surface: bg, primary: accent);
  return ThemeData(
    colorScheme: scheme,
    scaffoldBackgroundColor: bg,
    appBarTheme: const AppBarTheme(backgroundColor: bg, elevation: 0, scrolledUnderElevation: 0),
    bottomSheetTheme: const BottomSheetThemeData(backgroundColor: panel, showDragHandle: true),
    sliderTheme: const SliderThemeData(showValueIndicator: ShowValueIndicator.onDrag),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    useMaterial3: true,
  );
}

// Keep errors and requested results readable without intercepting tool taps.
OverlayEntry? _notice;
Timer? _expiry;

void toast(BuildContext context, String text) {
  if (!context.mounted) return;
  _expiry?.cancel();
  _notice?.remove();
  final entry = OverlayEntry(
    builder: (_) => Positioned(
      top: 0,
      left: 16,
      right: 16,
      child: IgnorePointer(
        child: SafeArea(
          bottom: false,
          child: Center(
            child: Material(
              color: const Color(0xF02B2D35),
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Text(text, style: const TextStyle(color: Colors.white, fontSize: 13)),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  Overlay.of(context, rootOverlay: true).insert(entry);
  _notice = entry;
  _expiry = Timer(const Duration(seconds: 3), () {
    entry.remove();
    _notice = null;
  });
}

Future<String?> askText(BuildContext context, String title, [String initial = '', bool multiline = false]) {
  final c = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: c,
        autofocus: true,
        minLines: multiline ? 3 : 1,
        maxLines: multiline ? 8 : 1,
        onSubmitted: multiline ? null : (v) => Navigator.pop(context, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('취소')),
        FilledButton(onPressed: () => Navigator.pop(context, c.text), child: const Text('확인')),
      ],
    ),
  );
}

Future<bool> confirm(BuildContext context, String text, String yes) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      content: Text(text),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('취소')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(yes)),
      ],
    ),
  );
  return r ?? false;
}

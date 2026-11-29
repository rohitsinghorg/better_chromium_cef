import 'package:flutter/services.dart';

/// DOM key description used for CDP `Input.dispatchKeyEvent`.
class DomKey {
  const DomKey(this.key, this.code, this.keyCode, {this.text});

  /// DOM `KeyboardEvent.key`, e.g. `Enter`, `a`, `ArrowLeft`.
  final String key;

  /// DOM `KeyboardEvent.code`, e.g. `Enter`, `KeyA`, `ArrowLeft`.
  final String code;

  /// Windows virtual-key code (`windowsVirtualKeyCode`).
  final int keyCode;

  /// Text the key inserts, if any.
  final String? text;
}

/// CDP modifier bits.
abstract final class CdpModifiers {
  static const alt = 1;
  static const control = 2;
  static const meta = 4;
  static const shift = 8;
}

/// CEF `EVENTFLAG_*` bits used for native mouse events.
abstract final class CefEventFlags {
  static const capsLock = 1 << 0;
  static const shift = 1 << 1;
  static const control = 1 << 2;
  static const alt = 1 << 3;
  static const leftButton = 1 << 4;
  static const middleButton = 1 << 5;
  static const rightButton = 1 << 6;
  static const command = 1 << 7;

  /// Deltas are pixel-precise (trackpads): Chromium scrolls 1:1 without
  /// wheel-tick animation, which feels like native scrolling.
  static const precisionScrollingDelta = 1 << 14;
}

const Map<String, DomKey> _named = {
  'Enter': DomKey('Enter', 'Enter', 13, text: '\r'),
  'Tab': DomKey('Tab', 'Tab', 9),
  'Backspace': DomKey('Backspace', 'Backspace', 8),
  'Escape': DomKey('Escape', 'Escape', 27),
  'Delete': DomKey('Delete', 'Delete', 46),
  'Insert': DomKey('Insert', 'Insert', 45),
  'Home': DomKey('Home', 'Home', 36),
  'End': DomKey('End', 'End', 35),
  'PageUp': DomKey('PageUp', 'PageUp', 33),
  'PageDown': DomKey('PageDown', 'PageDown', 34),
  'ArrowLeft': DomKey('ArrowLeft', 'ArrowLeft', 37),
  'ArrowUp': DomKey('ArrowUp', 'ArrowUp', 38),
  'ArrowRight': DomKey('ArrowRight', 'ArrowRight', 39),
  'ArrowDown': DomKey('ArrowDown', 'ArrowDown', 40),
  'Shift': DomKey('Shift', 'ShiftLeft', 16),
  'Control': DomKey('Control', 'ControlLeft', 17),
  'Alt': DomKey('Alt', 'AltLeft', 18),
  'Meta': DomKey('Meta', 'MetaLeft', 91),
  'CapsLock': DomKey('CapsLock', 'CapsLock', 20),
  'ContextMenu': DomKey('ContextMenu', 'ContextMenu', 93),
  ' ': DomKey(' ', 'Space', 32, text: ' '),
  'Space': DomKey(' ', 'Space', 32, text: ' '),
};

const Map<String, (String, int)> _punctuation = {
  ';': ('Semicolon', 186),
  ':': ('Semicolon', 186),
  '=': ('Equal', 187),
  '+': ('Equal', 187),
  ',': ('Comma', 188),
  '<': ('Comma', 188),
  '-': ('Minus', 189),
  '_': ('Minus', 189),
  '.': ('Period', 190),
  '>': ('Period', 190),
  '/': ('Slash', 191),
  '?': ('Slash', 191),
  '`': ('Backquote', 192),
  '~': ('Backquote', 192),
  '[': ('BracketLeft', 219),
  '{': ('BracketLeft', 219),
  '\\': ('Backslash', 220),
  '|': ('Backslash', 220),
  ']': ('BracketRight', 221),
  '}': ('BracketRight', 221),
  "'": ('Quote', 222),
  '"': ('Quote', 222),
  '!': ('Digit1', 49),
  '@': ('Digit2', 50),
  '#': ('Digit3', 51),
  r'$': ('Digit4', 52),
  '%': ('Digit5', 53),
  '^': ('Digit6', 54),
  '&': ('Digit7', 55),
  '*': ('Digit8', 56),
  '(': ('Digit9', 57),
  ')': ('Digit0', 48),
};

/// Resolves a key name as used by automation (`'Enter'`, `'a'`, `'F5'`,
/// `'ArrowDown'`) to its DOM/VK description.
DomKey domKeyForName(String name) {
  final named = _named[name];
  if (named != null) return named;
  final f = RegExp(r'^F(\d{1,2})$').firstMatch(name);
  if (f != null) {
    final n = int.parse(f.group(1)!);
    return DomKey(name, name, 111 + n);
  }
  if (name.length == 1) return domKeyForCharacter(name);
  return DomKey(name, name, 0);
}

/// DOM/VK description of a single printable character.
DomKey domKeyForCharacter(String char) {
  final c = char.codeUnitAt(0);
  if (c >= 0x61 && c <= 0x7a) {
    final upper = char.toUpperCase();
    return DomKey(char, 'Key$upper', upper.codeUnitAt(0), text: char);
  }
  if (c >= 0x41 && c <= 0x5a) {
    return DomKey(char, 'Key$char', c, text: char);
  }
  if (c >= 0x30 && c <= 0x39) {
    return DomKey(char, 'Digit$char', c, text: char);
  }
  if (char == ' ') return _named[' ']!;
  final p = _punctuation[char];
  if (p != null) return DomKey(char, p.$1, p.$2, text: char);
  return DomKey(char, '', 0, text: char);
}

final Map<LogicalKeyboardKey, String> _logicalNames = {
  LogicalKeyboardKey.enter: 'Enter',
  LogicalKeyboardKey.numpadEnter: 'Enter',
  LogicalKeyboardKey.tab: 'Tab',
  LogicalKeyboardKey.backspace: 'Backspace',
  LogicalKeyboardKey.escape: 'Escape',
  LogicalKeyboardKey.delete: 'Delete',
  LogicalKeyboardKey.insert: 'Insert',
  LogicalKeyboardKey.home: 'Home',
  LogicalKeyboardKey.end: 'End',
  LogicalKeyboardKey.pageUp: 'PageUp',
  LogicalKeyboardKey.pageDown: 'PageDown',
  LogicalKeyboardKey.arrowLeft: 'ArrowLeft',
  LogicalKeyboardKey.arrowUp: 'ArrowUp',
  LogicalKeyboardKey.arrowRight: 'ArrowRight',
  LogicalKeyboardKey.arrowDown: 'ArrowDown',
  LogicalKeyboardKey.shiftLeft: 'Shift',
  LogicalKeyboardKey.shiftRight: 'Shift',
  LogicalKeyboardKey.controlLeft: 'Control',
  LogicalKeyboardKey.controlRight: 'Control',
  LogicalKeyboardKey.altLeft: 'Alt',
  LogicalKeyboardKey.altRight: 'Alt',
  LogicalKeyboardKey.metaLeft: 'Meta',
  LogicalKeyboardKey.metaRight: 'Meta',
  LogicalKeyboardKey.capsLock: 'CapsLock',
  LogicalKeyboardKey.contextMenu: 'ContextMenu',
  LogicalKeyboardKey.space: ' ',
  for (var i = 1; i <= 12; i++)
    LogicalKeyboardKey(LogicalKeyboardKey.f1.keyId + i - 1): 'F$i',
};

/// Maps a Flutter key event to a DOM key. Returns null for keys that cannot
/// be expressed (e.g. media keys).
DomKey? domKeyForEvent(KeyEvent event) {
  final name = _logicalNames[event.logicalKey];
  if (name != null) return domKeyForName(name);
  final character = event.character;
  if (character != null && character.isNotEmpty) {
    final rune = character.runes.first;
    if (rune >= 0x20 && rune != 0x7f) {
      final base = domKeyForCharacter(character);
      return DomKey(character, base.code, base.keyCode, text: character);
    }
  }
  final label = event.logicalKey.keyLabel;
  if (label.length == 1) {
    final base = domKeyForCharacter(label.toLowerCase());
    return DomKey(label.toLowerCase(), base.code, base.keyCode);
  }
  return null;
}

/// CDP modifier mask for the keys currently held down.
int currentCdpModifiers() {
  final k = HardwareKeyboard.instance;
  return (k.isAltPressed ? CdpModifiers.alt : 0) |
      (k.isControlPressed ? CdpModifiers.control : 0) |
      (k.isMetaPressed ? CdpModifiers.meta : 0) |
      (k.isShiftPressed ? CdpModifiers.shift : 0);
}

/// CEF event-flag mask for the keys currently held down.
int currentCefModifiers() {
  final k = HardwareKeyboard.instance;
  return (k.isShiftPressed ? CefEventFlags.shift : 0) |
      (k.isControlPressed ? CefEventFlags.control : 0) |
      (k.isAltPressed ? CefEventFlags.alt : 0) |
      (k.isMetaPressed ? CefEventFlags.command : 0) |
      (k.lockModesEnabled.contains(KeyboardLockMode.capsLock)
          ? CefEventFlags.capsLock
          : 0);
}

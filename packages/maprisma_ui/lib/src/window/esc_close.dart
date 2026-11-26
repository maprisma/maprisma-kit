import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// What an unhandled Esc does (Maprisma layout rule 5a: close the innermost layer first).
enum EscStep {
  /// A dialog, menu, drop-down, or sheet is open: leave Esc to it.
  none,

  /// Keyboard focus is in a text field: unfocus it; the next Esc continues outward.
  leaveField,

  /// A side page is open: navigate back.
  back,

  /// Main page with nothing open: close or hide the window.
  close,
}

/// Computes the Esc action given popup, text-field focus, and side-page state.
EscStep escStep({required bool overPage, required bool inField, required bool sidePage}) {
  if (overPage) return EscStep.none;
  if (inField) return EscStep.leaveField;
  if (sidePage) return EscStep.back;
  return EscStep.close;
}

/// Fallback Esc handler following Maprisma layout rule 5a:
/// 1. Closes any open registered [MenuAnchor] in [menus].
/// 2. Leaves popup routes (`!PageRoute`) to handle Esc themselves.
/// 3. Unfocuses an active text field on the page.
/// 4. Pops a stacked page route or invokes [onBack] for an app-managed [sidePage].
/// 5. Invokes [onClose] on the main page.
final class EscFallback extends NavigatorObserver {
  EscFallback({required this.onClose, this.sidePage, this.onBack});

  /// Close or hide the window.
  final VoidCallback onClose;

  /// App-managed side page predicate and back handler (mutable so shells below MaterialApp can wire them).
  bool Function()? sidePage;
  VoidCallback? onBack;

  /// Non-route [MenuAnchor] controllers: any open menu closes first regardless of focus.
  static final menus = <MenuController>{};

  final _routes = <Route<dynamic>>[];

  bool get _overPage => _routes.isNotEmpty && _routes.last is! PageRoute;
  bool get _routePage => _routes.length > 1;

  void attach() => FocusManager.instance.addLateKeyEventHandler(handle);
  void detach() => FocusManager.instance.removeLateKeyEventHandler(handle);

  /// Wraps the navigator child (`MaterialApp(builder: (context, child) => esc.wrap(child!))`).
  Widget wrap(Widget child) =>
      Focus(canRequestFocus: false, skipTraversal: true, onKeyEvent: (_, event) => handle(event), child: child);

  static bool _inField(FocusNode? focus) {
    final context = focus?.context;
    if (context == null) return false;
    if (context.widget is EditableText) return true;
    return context.findAncestorStateOfType<EditableTextState>() != null;
  }

  KeyEventResult handle(KeyEvent event) {
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.escape) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isAltPressed || keys.isMetaPressed || keys.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final open = [
      for (final m in menus)
        if (m.isOpen) m,
    ];
    if (open.isNotEmpty) {
      for (final m in open) {
        m.close();
      }
      return KeyEventResult.handled;
    }
    final focus = FocusManager.instance.primaryFocus;
    final step = escStep(
      overPage: _overPage,
      inField: _inField(focus),
      sidePage: _routePage || (sidePage?.call() ?? false),
    );
    switch (step) {
      case EscStep.none:
        return KeyEventResult.ignored;
      case EscStep.leaveField:
        focus?.unfocus();
      case EscStep.back:
        if (_routePage) {
          navigator?.maybePop();
        } else {
          onBack?.call();
        }
      case EscStep.close:
        onClose();
    }
    return KeyEventResult.handled;
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _routes.add(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _routes.remove(route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => _routes.remove(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final i = oldRoute == null ? -1 : _routes.indexOf(oldRoute);
    if (newRoute == null) return;
    if (i < 0) {
      _routes.add(newRoute);
    } else {
      _routes[i] = newRoute;
    }
  }
}

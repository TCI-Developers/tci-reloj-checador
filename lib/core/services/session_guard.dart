import 'package:flutter/material.dart';
import '../../features/auth/login_screen.dart';
import 'auth_service.dart';

class SessionGuard {
  static final GlobalKey< NavigatorState > navigatorKey =
      GlobalKey< NavigatorState >();

  static bool _isRedirecting = false;

  /// Limpia credenciales locales y redirige al Login limpiando el stack
  static Future< void > forceLogout({
    String message = 'Tu sesión expiró. Inicia sesión nuevamente.',
  }) async {
    if (_isRedirecting) return;
    _isRedirecting = true;

    try {
      await AuthService().logout();

      final NavigatorState? navigator = navigatorKey.currentState;
      if (navigator != null) {
        navigator.pushAndRemoveUntil(
          MaterialPageRoute< void >(builder: (_) => const LoginScreen()),
          (Route< dynamic > route) => false,
        );

        final BuildContext? ctx = navigator.context;
        if (ctx != null && ctx.mounted) {
          ScaffoldMessenger.of(ctx).showSnackBar(
            SnackBar(
              content: Text(message),
              backgroundColor: Colors.red.shade700,
            ),
          );
        }
      }
    } finally {
      _isRedirecting = false;
    }
  }
}
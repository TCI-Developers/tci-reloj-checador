import 'package:flutter/material.dart';
import 'core/models/session_model.dart';
import 'core/services/auth_service.dart';
import 'core/services/session_guard.dart';
import 'core/theme/app_theme.dart';
import 'features/auth/login_screen.dart';
import 'features/home/home_screen.dart';

void main() {
  runApp(const TimeGateApp());
}

class TimeGateApp extends StatelessWidget {
  const TimeGateApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: SessionGuard.navigatorKey,
      title: 'TIME GATE',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      home: const SplashGate(),
    );
  }
}

class SplashGate extends StatefulWidget {
  const SplashGate({super.key});

  @override
  State< SplashGate > createState() => _SplashGateState();
}

class _SplashGateState extends State< SplashGate > {
  @override
  void initState() {
    super.initState();
    _checkSession();
  }

  Future< void > _checkSession() async {
    final authService = AuthService();
    final token = await authService.getToken();
    final SessionModel? session = await authService.getSavedSession();

    await Future.delayed(const Duration(milliseconds: 800));
    if (!mounted) return;

    if (token != null && session != null) {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => HomeScreen(session: session)),
      );
    } else {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const LoginScreen()),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.surfaceWhite,
      body: Center(
        child: Image.asset(
          'assets/images/logo_tci_checkin.png',
          width: 240,
        ),
      ),
    );
  }
}
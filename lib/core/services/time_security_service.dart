import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

class TimeValidationResult {
  final bool isValid;
  final String? errorMessage;
  final DateTime? verifiedDateTime;

  const TimeValidationResult({
    required this.isValid,
    this.errorMessage,
    this.verifiedDateTime,
  });
}

class TimeSecurityService {
  static const MethodChannel _channel = MethodChannel('timegate/device_time');

  static const String _keyAnchorServerMs = 'time_anchor_server_ms';
  static const String _keyAnchorUptimeMs = 'time_anchor_uptime_ms';
  static const String _keyLastValidDeviceMs = 'time_last_valid_device_ms';

  // Tolerancia máxima permitida entre el reloj del dispositivo y el tiempo real (2 minutos)
  static const int _maxDriftMs = 2 * 60 * 1000;

  /// Ancla la hora oficial del servidor con el cronómetro interno del dispositivo.
  static Future<void> anchorServerTime(DateTime serverTime) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final Map<dynamic, dynamic>? state =
        await _channel.invokeMapMethod<String, dynamic>('getTimeSecurityState');

    final int serverMs = serverTime.toUtc().millisecondsSinceEpoch;
    final int? uptimeMs = state?['uptimeMs'] as int?;

    await prefs.setInt(_keyAnchorServerMs, serverMs);
    await prefs.setInt(_keyLastValidDeviceMs, serverMs);
    if (uptimeMs != null) {
      await prefs.setInt(_keyAnchorUptimeMs, uptimeMs);
    }
  }

  /// Valida el reloj antes de abrir la cámara o registrar una checada (online u offline).
  static Future<TimeValidationResult> validateDeviceClock() async {
    final Map<dynamic, dynamic>? state =
        await _channel.invokeMethod('getTimeSecurityState');

    if (state == null) {
      return const TimeValidationResult(
        isValid: false,
        errorMessage: 'No se pudo verificar el reloj del dispositivo.',
      );
    }

    final bool autoTimeEnabled = state['autoTimeEnabled'] as bool? ?? false;
    final bool autoTimeZoneEnabled =
        state['autoTimeZoneEnabled'] as bool? ?? false;
    final int currentUptimeMs = state['uptimeMs'] as int? ?? 0;

    // 1. Bloqueo inmediato en Android si apagaron fecha/hora o zona horaria automática
    if (!autoTimeEnabled || !autoTimeZoneEnabled) {
      return const TimeValidationResult(
        isValid: false,
        errorMessage:
            'Activa la "Fecha y hora automáticas" y "Zona horaria automática" en los Ajustes del teléfono para poder checar.',
      );
    }

    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final int nowDeviceMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final int? anchorServerMs = prefs.getInt(_keyAnchorServerMs);
    final int? anchorUptimeMs = prefs.getInt(_keyAnchorUptimeMs);
    final int? lastValidDeviceMs = prefs.getInt(_keyLastValidDeviceMs);

    // 2. Chequeo de retroceso de fecha (cubre reinicios sin SIM/Wi-Fi que vuelven a 1970)
    if (lastValidDeviceMs != null && (nowDeviceMs + _maxDriftMs) < lastValidDeviceMs) {
      return const TimeValidationResult(
        isValid: false,
        errorMessage:
            'El reloj del dispositivo está atrasado respecto a la última sincronización. Conéctate a Wi-Fi o datos móviles para actualizar la hora.',
      );
    }

    // 3. Chequeo contra cronómetro interno (cubre manipulación manual en iOS y Android)
    if (anchorServerMs != null &&
        anchorUptimeMs != null &&
        currentUptimeMs >= anchorUptimeMs) {
      final int elapsedSinceSyncMs = currentUptimeMs - anchorUptimeMs;
      final int expectedServerMs = anchorServerMs + elapsedSinceSyncMs;
      final int driftMs = (nowDeviceMs - expectedServerMs).abs();

      if (driftMs > _maxDriftMs) {
        return const TimeValidationResult(
          isValid: false,
          errorMessage:
              'La hora del dispositivo no coincide con el tiempo real. Activa el ajuste automático de fecha y hora o sincroniza con internet.',
        );
      }

      await prefs.setInt(_keyLastValidDeviceMs, expectedServerMs);
      return TimeValidationResult(
        isValid: true,
        verifiedDateTime:
            DateTime.fromMillisecondsSinceEpoch(expectedServerMs, isUtc: true).toLocal(),
      );
    }

    // Si el dispositivo se reinició desde la última sincronización pero mantiene fecha válida
    await prefs.setInt(_keyLastValidDeviceMs, nowDeviceMs);
    return TimeValidationResult(
      isValid: true,
      verifiedDateTime: DateTime.now(),
    );
  }

  /// Abre los ajustes de Fecha y Hora del teléfono (Android e iOS).
  static Future<void> openDateSettings() async {
    await _channel.invokeMethod('openDateSettings');
  }
}
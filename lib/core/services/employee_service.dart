import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import '../models/employee_model.dart';
import '../models/session_model.dart';
import 'auth_service.dart';
import 'session_guard.dart';
import 'time_security_service.dart';

typedef ApiResult = Map<String, dynamic>;
typedef HeadersMap = Map<String, String>;

class EmployeeService {
  final AuthService _authService = AuthService();

  Future<void> _syncServerAnchorFromResponse(http.Response response) async {
    try {
      final String? httpDate = response.headers['date'];
      if (httpDate != null && httpDate.isNotEmpty) {
        final DateTime serverUtc = HttpDate.parse(httpDate);
        await TimeSecurityService.anchorServerTime(serverUtc);
      }
    } catch (_) {}
  }

  String _safeTenantKey(SessionModel session) {
    final String raw =
        session.tenant.trim().isNotEmpty ? session.tenant.trim() : 'default';
    return raw.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_-]'), '_');
  }

  String _resolveTenantBaseUrl(SessionModel session) {
    final String tenantUrl = session.normalizedApiUrl;
    if (tenantUrl.isNotEmpty) return tenantUrl;
    return AuthService.baseUrl;
  }

  Future<HeadersMap> _getHeaders() async {
    final String? token = await _authService.getToken();
    return <String, String>{
      'Accept': 'application/json',
      'Content-Type': 'application/json',
      'ngrok-skip-browser-warning': 'true',
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
  }

  Future<Directory> _getPersistentDir() async {
    return await getApplicationDocumentsDirectory();
  }

  Future<File> _getCacheFile(SessionModel session) async {
    final Directory dir = await _getPersistentDir();
    final String tenantKey = _safeTenantKey(session);
    return File('${dir.path}/timegate_cache_${tenantKey}_${session.idSucursal}.json');
  }

  Future<File> _getPendingChecksFile(SessionModel session) async {
    final Directory dir = await _getPersistentDir();
    final String tenantKey = _safeTenantKey(session);
    return File('${dir.path}/pending_checks_${tenantKey}_${session.idSucursal}.json');
  }

  Future<void> _saveEmployeesToCache(
      SessionModel session, List<EmployeeModel> employees) async {
    final File file = await _getCacheFile(session);
    final List<ApiResult> jsonList =
        employees.map((EmployeeModel e) => e.toJson()).toList();
    await file.writeAsString(jsonEncode(jsonList));
  }

  Future<List<EmployeeModel>?> getCachedEmployees(SessionModel session) async {
    try {
      final File file = await _getCacheFile(session);
      if (!await file.exists()) return null;

      final String raw = await file.readAsString();
      if (raw.isEmpty) return null;

      final List<dynamic> decoded = jsonDecode(raw) as List<dynamic>;
      return decoded
          .map((dynamic item) =>
              EmployeeModel.fromJson(ApiResult.from(item as Map)))
          .toList();
    } catch (_) {
      return null;
    }
  }

  Future<List<ApiResult>> _readPendingQueue(SessionModel session) async {
    try {
      final File file = await _getPendingChecksFile(session);
      if (!await file.exists()) return <ApiResult>[];

      final String raw = await file.readAsString();
      if (raw.isEmpty) return <ApiResult>[];

      final List<dynamic> decoded = jsonDecode(raw) as List<dynamic>;
      return decoded
          .map((dynamic item) => ApiResult.from(item as Map))
          .toList();
    } catch (_) {
      return <ApiResult>[];
    }
  }

  Future<void> _writePendingQueue(
      SessionModel session, List<ApiResult> queue) async {
    final File file = await _getPendingChecksFile(session);
    if (queue.isEmpty) {
      if (await file.exists()) {
        await file.delete();
      }
      return;
    }
    await file.writeAsString(jsonEncode(queue));
  }

  Future<int> _enqueuePendingCheck(
      SessionModel session, ApiResult payload) async {
    final List<ApiResult> queue = await _readPendingQueue(session);
    queue.add(payload);
    await _writePendingQueue(session, queue);
    return queue.length;
  }

  Future<int> getPendingChecksCount() async {
    final SessionModel? session = await _authService.getSavedSession();
    if (session == null) return 0;
    final List<ApiResult> queue = await _readPendingQueue(session);
    return queue.length;
  }

  bool _isDefinitiveServerRejection(int statusCode, ApiResult data) {
    final String statusStr = data['status']?.toString().toLowerCase() ?? '';
    final String messageStr = data['message']?.toString().toLowerCase() ?? '';

    if (statusStr == 'error' || data['status'] == false) {
      return true;
    }

    if (messageStr.contains('ya existe check in activo') ||
        messageStr.contains('ya existe check out') ||
        messageStr.contains('ya tiene entrada') ||
        messageStr.contains('ya tiene salida')) {
      return true;
    }

    if (statusCode == 400 || statusCode == 409 || statusCode == 422) {
      return true;
    }

    return false;
  }

  Future<ApiResult> syncPendingAttendances() async {
    final SessionModel? session = await _authService.getSavedSession();
    if (session == null) {
      return <String, dynamic>{
        'success': false,
        'synced': 0,
        'discarded': 0,
        'remaining': 0,
        'message': 'No hay una sesión de sucursal activa',
      };
    }

    final List<ApiResult> queue = await _readPendingQueue(session);
    if (queue.isEmpty) {
      return <String, dynamic>{
        'success': true,
        'synced': 0,
        'discarded': 0,
        'remaining': 0,
      };
    }

    final String baseUrl = _resolveTenantBaseUrl(session);
    final Uri url = Uri.parse('$baseUrl/checks');
    final HeadersMap headers = await _getHeaders();
    int syncedCount = 0;
    int discardedCount = 0;

    final List<ApiResult> remainingQueue = List<ApiResult>.from(queue);

    for (final ApiResult item in queue) {
      try {
        final http.Response response = await http
            .post(
              url,
              headers: headers,
              body: jsonEncode(item),
            )
            .timeout(const Duration(seconds: 12));

        await _syncServerAnchorFromResponse(response);

        if (response.statusCode == 401) {
          await _writePendingQueue(session, remainingQueue);
          await SessionGuard.forceLogout();
          return <String, dynamic>{
            'success': false,
            'synced': syncedCount,
            'discarded': discardedCount,
            'remaining': remainingQueue.length,
            'message': 'Sesión expirada. Inicia sesión nuevamente.',
          };
        }

        if (response.statusCode >= 500) {
          await _writePendingQueue(session, remainingQueue);
          return <String, dynamic>{
            'success': false,
            'synced': syncedCount,
            'discarded': discardedCount,
            'remaining': remainingQueue.length,
            'message':
                'Servidor temporalmente no disponible (${response.statusCode})',
          };
        }

        ApiResult data = <String, dynamic>{};
        try {
          if (response.body.isNotEmpty) {
            final dynamic decoded = jsonDecode(response.body);
            if (decoded is Map) {
              data = ApiResult.from(decoded);
            }
          }
        } catch (_) {
          await _writePendingQueue(session, remainingQueue);
          return <String, dynamic>{
            'success': false,
            'synced': syncedCount,
            'discarded': discardedCount,
            'remaining': remainingQueue.length,
            'message': 'Respuesta inválida del servidor al sincronizar',
          };
        }

        final bool isRejectedByBusiness =
            _isDefinitiveServerRejection(response.statusCode, data);

        final bool isOkStatus = data['status'] == true ||
            data['status']?.toString().toLowerCase() == 'ok' ||
            data['status']?.toString().toLowerCase() == 'success';

        if (!isRejectedByBusiness &&
            (response.statusCode == 200 || response.statusCode == 201) &&
            (isOkStatus || data['status'] == null)) {
          if (remainingQueue.isNotEmpty) {
            remainingQueue.removeAt(0);
          }
          syncedCount++;
          await _writePendingQueue(session, remainingQueue);
        } else if (isRejectedByBusiness) {
          if (remainingQueue.isNotEmpty) {
            remainingQueue.removeAt(0);
          }
          discardedCount++;
          await _writePendingQueue(session, remainingQueue);
        } else {
          await _writePendingQueue(session, remainingQueue);
          return <String, dynamic>{
            'success': false,
            'synced': syncedCount,
            'discarded': discardedCount,
            'remaining': remainingQueue.length,
            'message': (data['message'] as String?) ??
                'Error HTTP ${response.statusCode} al sincronizar checadas',
          };
        }
      } on SocketException {
        await _writePendingQueue(session, remainingQueue);
        return <String, dynamic>{
          'success': false,
          'synced': syncedCount,
          'discarded': discardedCount,
          'remaining': remainingQueue.length,
          'message': 'Sin conexión a internet',
        };
      } on TimeoutException {
        await _writePendingQueue(session, remainingQueue);
        return <String, dynamic>{
          'success': false,
          'synced': syncedCount,
          'discarded': discardedCount,
          'remaining': remainingQueue.length,
          'message': 'Tiempo de espera agotado al sincronizar',
        };
      } on http.ClientException {
        await _writePendingQueue(session, remainingQueue);
        return <String, dynamic>{
          'success': false,
          'synced': syncedCount,
          'discarded': discardedCount,
          'remaining': remainingQueue.length,
          'message': 'Sin conexión con el servidor',
        };
      } on HandshakeException {
        await _writePendingQueue(session, remainingQueue);
        return <String, dynamic>{
          'success': false,
          'synced': syncedCount,
          'discarded': discardedCount,
          'remaining': remainingQueue.length,
          'message': 'Error de conexión segura con el servidor',
        };
      } on OSError {
        await _writePendingQueue(session, remainingQueue);
        return <String, dynamic>{
          'success': false,
          'synced': syncedCount,
          'discarded': discardedCount,
          'remaining': remainingQueue.length,
          'message': 'Red no disponible en el dispositivo',
        };
      } catch (e) {
        await _writePendingQueue(session, remainingQueue);
        return <String, dynamic>{
          'success': false,
          'synced': syncedCount,
          'discarded': discardedCount,
          'remaining': remainingQueue.length,
          'message': e.toString().replaceFirst('Exception: ', ''),
        };
      }
    }

    return <String, dynamic>{
      'success': true,
      'synced': syncedCount,
      'discarded': discardedCount,
      'remaining': remainingQueue.length,
    };
  }

  Future<ApiResult> getEmployeesByBranch({bool forceRefresh = false}) async {
    final SessionModel? session = await _authService.getSavedSession();
    if (session == null) {
      await SessionGuard.forceLogout();
      return <String, dynamic>{
        'success': false,
        'message': 'No hay una sesión de sucursal activa',
      };
    }

    if (!forceRefresh) {
      final List<EmployeeModel>? cached = await getCachedEmployees(session);
      if (cached != null && cached.isNotEmpty) {
        return <String, dynamic>{
          'success': true,
          'employees': cached,
          'from_cache': true,
        };
      }
    }

    final String baseUrl = _resolveTenantBaseUrl(session);
    final Uri url = Uri.parse('$baseUrl/sucursal-users/${session.idSucursal}');

    try {
      final http.Response response = await http
          .get(
            url,
            headers: await _getHeaders(),
          )
          .timeout(const Duration(seconds: 12));

      await _syncServerAnchorFromResponse(response);

      if (response.statusCode == 401) {
        await SessionGuard.forceLogout();
        return <String, dynamic>{
          'success': false,
          'message': 'Sesión expirada. Inicia sesión nuevamente.',
        };
      }

      final ApiResult data = jsonDecode(response.body) as ApiResult;

      if (response.statusCode == 200 && data['status'] == true) {
        final dynamic rawSource =
            data['users'] ?? data['empleados'] ?? data['data'] ?? <dynamic>[];
        final List<dynamic> rawList =
            rawSource is List ? rawSource : <dynamic>[];

        final List<EmployeeModel> employees = rawList
            .map((dynamic item) =>
                EmployeeModel.fromJson(ApiResult.from(item as Map)))
            .toList();

        await _saveEmployeesToCache(session, employees);

        return <String, dynamic>{
          'success': true,
          'employees': employees,
          'from_cache': false,
        };
      } else {
        return <String, dynamic>{
          'success': false,
          'message': (data['message'] as String?) ??
              'No se pudieron cargar los usuarios de la sucursal',
        };
      }
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'message': 'Error de conexión: $e',
      };
    }
  }

  Future<ApiResult> registerFaceEmbedding({
    required int userId,
    required List<List<double>> embeddings,
  }) async {
    final SessionModel? session = await _authService.getSavedSession();
    if (session == null) {
      await SessionGuard.forceLogout();
      return <String, dynamic>{
        'success': false,
        'message': 'No hay una sesión de sucursal activa',
      };
    }

    final String baseUrl = _resolveTenantBaseUrl(session);
    final Uri url = Uri.parse('$baseUrl/registro-facial');

    try {
      final http.Response response = await http
          .post(
            url,
            headers: await _getHeaders(),
            body: jsonEncode(<String, dynamic>{
              'user_id': userId,
              'id_sucursal': session.idSucursal,
              'face_embedding': embeddings,
            }),
          )
          .timeout(const Duration(seconds: 15));

      await _syncServerAnchorFromResponse(response);

      if (response.statusCode == 401) {
        await SessionGuard.forceLogout();
        return <String, dynamic>{
          'success': false,
          'message': 'Sesión expirada. Inicia sesión nuevamente.',
        };
      }

      final ApiResult data = jsonDecode(response.body) as ApiResult;

      if ((response.statusCode == 200 || response.statusCode == 201) &&
          data['status'] == true) {
        await getEmployeesByBranch(forceRefresh: true);

        return <String, dynamic>{
          'success': true,
          'message': (data['message'] as String?) ??
              'Rostro registrado correctamente',
        };
      } else {
        String errorMsg = (data['message'] as String?) ??
            'Error HTTP ${response.statusCode} al guardar el rostro';

        if (data['errors'] != null && data['errors'] is Map) {
          final Map errors = data['errors'] as Map;
          if (errors.isNotEmpty) {
            final dynamic firstError = errors.values.first;
            if (firstError is List && firstError.isNotEmpty) {
              errorMsg = firstError.first.toString();
            }
          }
        }

        return <String, dynamic>{
          'success': false,
          'message': errorMsg,
        };
      }
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'message': 'Error de conexión: $e',
      };
    }
  }

  Future<String> fetchLiveCoordinates() async {
    final bool serviceEnabled =
        await Geolocator.isLocationServiceEnabled().timeout(
      const Duration(seconds: 2),
      onTimeout: () => false,
    );

    if (!serviceEnabled) {
      throw Exception(
        'La ubicación del dispositivo está desactivada. Actívala para checar.',
      );
    }

    LocationPermission permission =
        await Geolocator.checkPermission().timeout(
      const Duration(seconds: 2),
      onTimeout: () => LocationPermission.denied,
    );

    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission().timeout(
        const Duration(seconds: 15),
        onTimeout: () => LocationPermission.denied,
      );
    }

    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      throw Exception(
        'Permiso de ubicación denegado. Habilítalo en los ajustes.',
      );
    }

    try {
      final Position position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
        ),
      ).timeout(const Duration(milliseconds: 1200));

      return '${position.latitude.toStringAsFixed(6)},'
          '${position.longitude.toStringAsFixed(6)}';
    } catch (_) {
      try {
        final Position? lastPosition =
            await Geolocator.getLastKnownPosition().timeout(
          const Duration(seconds: 1),
          onTimeout: () => null,
        );

        if (lastPosition != null) {
          return '${lastPosition.latitude.toStringAsFixed(6)},'
              '${lastPosition.longitude.toStringAsFixed(6)}';
        }
      } catch (_) {}

      return '0.000000,0.000000';
    }
  }

  Future<ApiResult> _saveOfflineAndBuildResult({
    required SessionModel session,
    required ApiResult payload,
    required bool isCheckIn,
    required String timestamp,
    required String coordinates,
  }) async {
    final int pendingTotal = await _enqueuePendingCheck(session, payload);
    return <String, dynamic>{
      'success': true,
      'offline': true,
      'pending_count': pendingTotal,
      'message': isCheckIn
          ? 'Entrada guardada offline ($pendingTotal pendientes)'
          : 'Salida guardada offline ($pendingTotal pendientes)',
      'timestamp': timestamp,
      'location': coordinates,
    };
  }

  Future<ApiResult> registerAttendance({
    required int userId,
    required bool isCheckIn,
    String? preFetchedCoordinates,
  }) async {
    final TimeValidationResult timeCheck =
        await TimeSecurityService.validateDeviceClock();
    if (!timeCheck.isValid) {
      return <String, dynamic>{
        'success': false,
        'time_invalid': true,
        'message': timeCheck.errorMessage ??
            'La hora del dispositivo no es válida. Activa la fecha y hora automáticas.',
      };
    }

    final SessionModel? session = await _authService.getSavedSession();
    if (session == null) {
      await SessionGuard.forceLogout();
      return <String, dynamic>{
        'success': false,
        'message': 'No hay una sesión de sucursal activa',
      };
    }

    late final String coordinates;
    try {
      coordinates = preFetchedCoordinates ?? await fetchLiveCoordinates();
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'message': e.toString().replaceFirst('Exception: ', ''),
      };
    }

    final DateTime verifiedNow = timeCheck.verifiedDateTime ?? DateTime.now();
    final String nowFormatted =
        DateFormat('yyyy-MM-dd HH:mm:ss').format(verifiedNow);

    final ApiResult payload = <String, dynamic>{
      'user_id': userId,
      'data': <String, dynamic>{
        if (isCheckIn) 'check_in': nowFormatted else 'check_out': nowFormatted,
        'location': coordinates,
      },
    };

    final int pendingInDisk = await getPendingChecksCount();
    int syncedPrevious = 0;

    if (pendingInDisk > 0) {
      final ApiResult preSync = await syncPendingAttendances();
      syncedPrevious = (preSync['synced'] as int?) ?? 0;
      final int remainingBeforeCurrent = (preSync['remaining'] as int?) ?? 0;

      if (remainingBeforeCurrent > 0) {
        return await _saveOfflineAndBuildResult(
          session: session,
          payload: payload,
          isCheckIn: isCheckIn,
          timestamp: nowFormatted,
          coordinates: coordinates,
        );
      }
    }

    final String baseUrl = _resolveTenantBaseUrl(session);
    final Uri url = Uri.parse('$baseUrl/checks');

    try {
      final http.Response response = await http
          .post(
            url,
            headers: await _getHeaders(),
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 12));

      await _syncServerAnchorFromResponse(response);

      if (response.statusCode == 401) {
        await SessionGuard.forceLogout();
        return <String, dynamic>{
          'success': false,
          'message': 'Sesión expirada. Inicia sesión nuevamente.',
        };
      }

      if (response.statusCode >= 500) {
        return await _saveOfflineAndBuildResult(
          session: session,
          payload: payload,
          isCheckIn: isCheckIn,
          timestamp: nowFormatted,
          coordinates: coordinates,
        );
      }

      ApiResult data = <String, dynamic>{};
      try {
        if (response.body.isNotEmpty) {
          final dynamic decoded = jsonDecode(response.body);
          if (decoded is Map) {
            data = ApiResult.from(decoded);
          }
        }
      } catch (_) {
        return await _saveOfflineAndBuildResult(
          session: session,
          payload: payload,
          isCheckIn: isCheckIn,
          timestamp: nowFormatted,
          coordinates: coordinates,
        );
      }

      final bool isRejectedByBusiness =
          _isDefinitiveServerRejection(response.statusCode, data);

      final bool isOkStatus = data['status'] == true ||
          data['status']?.toString().toLowerCase() == 'ok' ||
          data['status']?.toString().toLowerCase() == 'success';

      if (!isRejectedByBusiness &&
          (response.statusCode == 200 || response.statusCode == 201) &&
          (isOkStatus || data['status'] == null)) {
        return <String, dynamic>{
          'success': true,
          'offline': false,
          'synced_previous': syncedPrevious,
          'message': (data['message'] as String?) ??
              (isCheckIn ? 'Entrada registrada' : 'Salida registrada'),
          'timestamp': nowFormatted,
          'location': coordinates,
        };
      } else {
        String errorMsg = (data['message'] as String?) ??
            'Error HTTP ${response.statusCode} al registrar checada';

        if (data['errors'] != null && data['errors'] is Map) {
          final Map errors = data['errors'] as Map;
          if (errors.isNotEmpty) {
            final dynamic firstError = errors.values.first;
            if (firstError is List && firstError.isNotEmpty) {
              errorMsg = firstError.first.toString();
            }
          }
        }

        return <String, dynamic>{
          'success': false,
          'message': errorMsg,
        };
      }
    } on SocketException {
      return await _saveOfflineAndBuildResult(
        session: session,
        payload: payload,
        isCheckIn: isCheckIn,
        timestamp: nowFormatted,
        coordinates: coordinates,
      );
    } on TimeoutException {
      return await _saveOfflineAndBuildResult(
        session: session,
        payload: payload,
        isCheckIn: isCheckIn,
        timestamp: nowFormatted,
        coordinates: coordinates,
      );
    } on http.ClientException {
      return await _saveOfflineAndBuildResult(
        session: session,
        payload: payload,
        isCheckIn: isCheckIn,
        timestamp: nowFormatted,
        coordinates: coordinates,
      );
    } on HandshakeException {
      return await _saveOfflineAndBuildResult(
        session: session,
        payload: payload,
        isCheckIn: isCheckIn,
        timestamp: nowFormatted,
        coordinates: coordinates,
      );
    } on OSError {
      return await _saveOfflineAndBuildResult(
        session: session,
        payload: payload,
        isCheckIn: isCheckIn,
        timestamp: nowFormatted,
        coordinates: coordinates,
      );
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'message': e.toString().replaceFirst('Exception: ', ''),
      };
    }
  }
}
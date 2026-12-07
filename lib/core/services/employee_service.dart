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

typedef ApiResult = Map<String, dynamic>;

class EmployeeService {
  final AuthService _authService = AuthService();

  Future<Map<String, String>> _getHeaders() async  {
    final String? token = await _authService.getToken();
    return <String, String>{
      'Accept': 'application/json',
      'Content-Type': 'application/json',
      'ngrok-skip-browser-warning': 'true',
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
  }

  /// Directorio persistente privado de la app (Android no lo borra al limpiar caché)
  Future<Directory> _getPersistentDir() async {
    return await getApplicationDocumentsDirectory();
  }

  /// Archivo local de caché de empleados por sucursal
  Future<File> _getCacheFile(int sucursalId) async {
    final Directory dir = await _getPersistentDir();
    return File('${dir.path}/timegate_cache_$sucursalId.json');
  }

  /// Archivo local de cola de checadas pendientes por sucursal
  Future<File> _getPendingChecksFile(int sucursalId) async {
    final Directory dir = await _getPersistentDir();
    return File('${dir.path}/pending_checks_$sucursalId.json');
  }

  /// Guarda la lista de empleados en caché local persistente
  Future<void> _saveEmployeesToCache(
      int sucursalId, List<EmployeeModel> employees) async {
    final File file = await _getCacheFile(sucursalId);
    final List<ApiResult> jsonList =
        employees.map((EmployeeModel e) => e.toJson()).toList();
    await file.writeAsString(jsonEncode(jsonList));
  }

  /// Lee los empleados desde la caché local (si existe)
  Future<List<EmployeeModel>?> getCachedEmployees(int sucursalId) async {
    try {
      final File file = await _getCacheFile(sucursalId);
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

  /// Lee el arreglo de checadas pendientes guardadas localmente
  Future<List<ApiResult>> _readPendingQueue(int sucursalId) async {
    try {
      final File file = await _getPendingChecksFile(sucursalId);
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

  /// Sobrescribe o borra el archivo de cola pendiente según queden registros
  Future<void> _writePendingQueue(
      int sucursalId, List<ApiResult> queue) async {
    final File file = await _getPendingChecksFile(sucursalId);
    if (queue.isEmpty) {
      if (await file.exists()) {
        await file.delete();
      }
      return;
    }
    await file.writeAsString(jsonEncode(queue));
  }

  /// Agrega una checada al final de la cola offline
  Future<int> _enqueuePendingCheck(int sucursalId, ApiResult payload) async {
    final List<ApiResult> queue = await _readPendingQueue(sucursalId);
    queue.add(payload);
    await _writePendingQueue(sucursalId, queue);
    return queue.length;
  }

  /// Devuelve cuántas checadas están pendientes de sincronizar en la sucursal actual
  Future<int> getPendingChecksCount() async {
    final SessionModel? session = await _authService.getSavedSession();
    if (session == null) return 0;
    final List<ApiResult> queue = await _readPendingQueue(session.idSucursal);
    return queue.length;
  }

  /// Determina si la respuesta del backend indica un rechazo definitivo de negocio
  /// (por ejemplo: HTTP 200 con {"status": "error", "message": "Ya existe Check In activo"})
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

    // Errores de validación o conflicto de negocio (400, 409, 422)
    if (statusCode == 400 || statusCode == 409 || statusCode == 422) {
      return true;
    }

    return false;
  }

  /// Sube todas las checadas pendientes en orden y las borra del almacenamiento local.
  /// Descarta definitivamente las rechazadas por reglas del backend (ej. duplicadas)
  /// y conserva las que fallen por error temporal de conexión.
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

    final List<ApiResult> queue = await _readPendingQueue(session.idSucursal);
    if (queue.isEmpty) {
      return <String, dynamic>{
        'success': true,
        'synced': 0,
        'discarded': 0,
        'remaining': 0,
      };
    }

    final Uri url = Uri.parse('${AuthService.baseUrl}/checks');
    final Map<String, String> headers = await _getHeaders();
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

        if (response.statusCode == 401) {
          await _writePendingQueue(session.idSucursal, remainingQueue);
          await SessionGuard.forceLogout();
          return <String, dynamic>{
            'success': false,
            'synced': syncedCount,
            'discarded': discardedCount,
            'remaining': remainingQueue.length,
            'message': 'Sesión expirada. Inicia sesión nuevamente.',
          };
        }

        // Error temporal del servidor (5xx) o túnel ngrok caído: conservar en cola
        if (response.statusCode >= 500) {
          await _writePendingQueue(session.idSucursal, remainingQueue);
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
          // Si no es JSON válido en un 200/502 de proxy, conservar para reintento
          await _writePendingQueue(session.idSucursal, remainingQueue);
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
          // Confirmada en base de datos: eliminar de la cola local
          if (remainingQueue.isNotEmpty) {
            remainingQueue.removeAt(0);
          }
          syncedCount++;
          await _writePendingQueue(session.idSucursal, remainingQueue);
        } else if (isRejectedByBusiness) {
          // Rechazada definitivamente por el servidor (ej. "Ya existe Check In activo"):
          // se elimina de la cola para no bloquear futuros registros
          if (remainingQueue.isNotEmpty) {
            remainingQueue.removeAt(0);
          }
          discardedCount++;
          await _writePendingQueue(session.idSucursal, remainingQueue);
        } else {
          // Otro código HTTP inesperado (ej. 404/429): conservar en cola
          await _writePendingQueue(session.idSucursal, remainingQueue);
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
        await _writePendingQueue(session.idSucursal, remainingQueue);
        return <String, dynamic>{
          'success': false,
          'synced': syncedCount,
          'discarded': discardedCount,
          'remaining': remainingQueue.length,
          'message': 'Sin conexión a internet',
        };
      } on TimeoutException {
        await _writePendingQueue(session.idSucursal, remainingQueue);
        return <String, dynamic>{
          'success': false,
          'synced': syncedCount,
          'discarded': discardedCount,
          'remaining': remainingQueue.length,
          'message': 'Tiempo de espera agotado al sincronizar',
        };
      } on http.ClientException {
        await _writePendingQueue(session.idSucursal, remainingQueue);
        return <String, dynamic>{
          'success': false,
          'synced': syncedCount,
          'discarded': discardedCount,
          'remaining': remainingQueue.length,
          'message': 'Sin conexión con el servidor',
        };
      } on HandshakeException {
        await _writePendingQueue(session.idSucursal, remainingQueue);
        return <String, dynamic>{
          'success': false,
          'synced': syncedCount,
          'discarded': discardedCount,
          'remaining': remainingQueue.length,
          'message': 'Error de conexión segura con el servidor',
        };
      } on OSError {
        await _writePendingQueue(session.idSucursal, remainingQueue);
        return <String, dynamic>{
          'success': false,
          'synced': syncedCount,
          'discarded': discardedCount,
          'remaining': remainingQueue.length,
          'message': 'Red no disponible en el dispositivo',
        };
      } catch (e) {
        await _writePendingQueue(session.idSucursal, remainingQueue);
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

  /// Obtiene empleados usando caché local primero, o forzando descarga desde Laravel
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
      final List<EmployeeModel>? cached =
          await getCachedEmployees(session.idSucursal);
      if (cached != null && cached.isNotEmpty) {
        return <String, dynamic>{
          'success': true,
          'employees': cached,
          'from_cache': true,
        };
      }
    }

    final Uri url = Uri.parse(
      '${AuthService.baseUrl}/sucursal-users/${session.idSucursal}',
    );

    try {
      final http.Response response = await http
          .get(
            url,
            headers: await _getHeaders(),
          )
          .timeout(const Duration(seconds: 12));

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

        await _saveEmployeesToCache(session.idSucursal, employees);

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

  /// POST /api/registro-facial y actualiza la caché local automáticamente
  Future<ApiResult> registerFaceEmbedding({
    required int userId,
    required List<double> embedding,
  }) async {
    final SessionModel? session = await _authService.getSavedSession();
    if (session == null) {
      await SessionGuard.forceLogout();
      return <String, dynamic>{
        'success': false,
        'message': 'No hay una sesión de sucursal activa',
      };
    }

    final Uri url = Uri.parse('${AuthService.baseUrl}/registro-facial');

    try {
      final http.Response response = await http
          .post(
            url,
            headers: await _getHeaders(),
            body: jsonEncode(<String, dynamic>{
              'user_id': userId,
              'id_sucursal': session.idSucursal,
              'face_embedding': embedding,
            }),
          )
          .timeout(const Duration(seconds: 15));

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

  /// Obtiene las coordenadas actuales como "lat,lng" (6 decimales).
  /// En modo avión o sin asistencia de red, captura cualquier timeout o
  /// excepción nativa de Geolocator ("Future not completed") y recurre a
  /// getLastKnownPosition() o coordenadas de respaldo offline.
  Future<String> _getCurrentCoordinates() async {
    final bool serviceEnabled =
        await Geolocator.isLocationServiceEnabled().timeout(
      const Duration(seconds: 4),
      onTimeout: () => false,
    );

    if (!serviceEnabled) {
      throw Exception(
        'La ubicación del dispositivo está desactivada. Actívala para checar.',
      );
    }

    LocationPermission permission =
        await Geolocator.checkPermission().timeout(
      const Duration(seconds: 4),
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

    // 1. Intentar posición actual con ventana corta (en modo avión el GPS puro
    //    puede tardar o lanzar "Future not completed" desde el plugin nativo).
    try {
      final Position position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
        ),
      ).timeout(const Duration(seconds: 5));

      return '${position.latitude.toStringAsFixed(6)},'
          '${position.longitude.toStringAsFixed(6)}';
    } catch (_) {
      // 2. Fallback: última ubicación conocida en caché del SO (instantánea y offline)
      try {
        final Position? lastPosition =
            await Geolocator.getLastKnownPosition().timeout(
          const Duration(seconds: 3),
          onTimeout: () => null,
        );

        if (lastPosition != null) {
          return '${lastPosition.latitude.toStringAsFixed(6)},'
              '${lastPosition.longitude.toStringAsFixed(6)}';
        }
      } catch (_) {
        // Ignorar fallo en getLastKnownPosition y usar respaldo offline
      }

      // 3. Respaldo offline para evitar bloquear la checada en modo avión
      //    cuando el dispositivo no tiene caché previa de ubicación.
      return '0.000000,0.000000';
    }
  }

  /// Helper para construir la respuesta estándar cuando la checada se guarda offline
  Future<ApiResult> _saveOfflineAndBuildResult({
    required int sucursalId,
    required ApiResult payload,
    required bool isCheckIn,
    required String timestamp,
    required String coordinates,
  }) async {
    final int pendingTotal = await _enqueuePendingCheck(sucursalId, payload);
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

  /// Registra Entrada (isCheckIn = true) o Salida (isCheckIn = false).
  /// Si no hay internet, guarda la checada en almacenamiento local persistente
  /// y sincroniza automáticamente las pendientes en cuanto haya red.
  Future<ApiResult> registerAttendance({
    required int userId,
    required bool isCheckIn,
  }) async {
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
      coordinates = await _getCurrentCoordinates();
    } catch (e) {
      return <String, dynamic>{
        'success': false,
        'message': e.toString().replaceFirst('Exception: ', ''),
      };
    }

    final String nowFormatted =
        DateFormat('yyyy-MM-dd HH:mm:ss').format(DateTime.now());

    final ApiResult payload = <String, dynamic>{
      'user_id': userId,
      'data': <String, dynamic>{
        if (isCheckIn) 'check_in': nowFormatted else 'check_out': nowFormatted,
        'location': coordinates,
      },
    };

    // 1. Intentar sincronizar primero las checadas pendientes anteriores.
    //    Si alguna fue rechazada definitivamente (ej. "Ya existe Check In activo"),
    //    syncPendingAttendances() la descarta y deja remaining == 0.
    final ApiResult preSync = await syncPendingAttendances();
    final int remainingBeforeCurrent = (preSync['remaining'] as int?) ?? 0;

    // Si aún quedan pendientes en cola, significa que no hubo conexión con el servidor:
    // encolamos también la checada actual sin perder el orden FIFO.
    if (remainingBeforeCurrent > 0) {
      return await _saveOfflineAndBuildResult(
        sucursalId: session.idSucursal,
        payload: payload,
        isCheckIn: isCheckIn,
        timestamp: nowFormatted,
        coordinates: coordinates,
      );
    }

    // 2. Intentar enviar la checada actual directamente a Laravel
    final Uri url = Uri.parse('${AuthService.baseUrl}/checks');

    try {
      final http.Response response = await http
          .post(
            url,
            headers: await _getHeaders(),
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 12));

      if (response.statusCode == 401) {
        await SessionGuard.forceLogout();
        return <String, dynamic>{
          'success': false,
          'message': 'Sesión expirada. Inicia sesión nuevamente.',
        };
      }

      // Error temporal del servidor (5xx): guardar offline para no perder la checada
      if (response.statusCode >= 500) {
        return await _saveOfflineAndBuildResult(
          sucursalId: session.idSucursal,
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
          sucursalId: session.idSucursal,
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
        final int syncedPrevious = (preSync['synced'] as int?) ?? 0;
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
        sucursalId: session.idSucursal,
        payload: payload,
        isCheckIn: isCheckIn,
        timestamp: nowFormatted,
        coordinates: coordinates,
      );
    } on TimeoutException {
      return await _saveOfflineAndBuildResult(
        sucursalId: session.idSucursal,
        payload: payload,
        isCheckIn: isCheckIn,
        timestamp: nowFormatted,
        coordinates: coordinates,
      );
    } on http.ClientException {
      return await _saveOfflineAndBuildResult(
        sucursalId: session.idSucursal,
        payload: payload,
        isCheckIn: isCheckIn,
        timestamp: nowFormatted,
        coordinates: coordinates,
      );
    } on HandshakeException {
      return await _saveOfflineAndBuildResult(
        sucursalId: session.idSucursal,
        payload: payload,
        isCheckIn: isCheckIn,
        timestamp: nowFormatted,
        coordinates: coordinates,
      );
    } on OSError {
      return await _saveOfflineAndBuildResult(
        sucursalId: session.idSucursal,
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
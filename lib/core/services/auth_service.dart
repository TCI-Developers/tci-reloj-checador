import 'dart:async';
import 'dart:convert';
import 'package:checador_timegate/core/models/session_model.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;


typedef LoginResult = Map< String, dynamic >;

class AuthService {
  static const String baseUrl =
      'https://edb2-187-142-108-25.ngrok-free.app/api';

  final FlutterSecureStorage _storage = const FlutterSecureStorage();

  static const String _tokenKey = 'auth_token';
  static const String _sessionKey = 'auth_session';

  Future< LoginResult > login(String email, String password) async {
    final Uri url = Uri.parse('$baseUrl/tenant-login');

    try {
      final http.Response response = await http.post(
        url,
        headers: const < String, String >{
          'Accept': 'application/json',
          'Content-Type': 'application/json',
          'ngrok-skip-browser-warning': 'true',
        },
        body: jsonEncode(< String, String >{
          'email': email.trim(),
          'password': password,
        }),
      );

      final LoginResult data = jsonDecode(response.body) as LoginResult;

      if (response.statusCode == 200 && data['status'] == true) {
        final String token = data['token'] as String;
        final SessionModel session = SessionModel.fromJson(data);

        await _storage.write(key: _tokenKey, value: token);
        await _storage.write(
          key: _sessionKey,
          value: session.toRawJson(),
        );

        return < String, dynamic >{
          'success': true,
          'message': data['message'] ?? 'Login exitoso',
          'session': session,
        };
      } else {
        String errorMsg =
            (data['message'] as String?) ?? 'Error al iniciar sesión';

        if (data['errors'] != null && data['errors'] is Map) {
          final Map errors = data['errors'] as Map;

          if (errors.isNotEmpty) {
            final dynamic firstError = errors.values.first;

            if (firstError is List && firstError.isNotEmpty) {
              errorMsg = firstError.first.toString();
            }
          }
        }

        return < String, dynamic >{
          'success': false,
          'message': errorMsg,
        };
      }
    } catch (e) {
      return < String, dynamic >{
        'success': false,
        'message': 'No se pudo conectar con el servidor: $e',
      };
    }
  }

  Future< String? > getToken() async {
    return await _storage.read(key: _tokenKey);
  }

  Future< SessionModel? > getSavedSession() async {
    final String? rawSession = await _storage.read(key: _sessionKey);

    if (rawSession == null) return null;

    return SessionModel.fromRawJson(rawSession);
  }

  Future< void > logout() async {
    await _storage.delete(key: _tokenKey);
    await _storage.delete(key: _sessionKey);
  }
}
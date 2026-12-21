import 'dart:convert';

typedef JsonMap = Map<String, dynamic>;

class SessionModel {
  final int idSucursal;
  final String nombreSucursal;
  final int? userId;
  final String? userName;
  final String apiBaseUrl;
  final String tenant;
  final String empresa;

  SessionModel({
    required this.idSucursal,
    required this.nombreSucursal,
    this.userId,
    this.userName,
    this.apiBaseUrl = '',
    this.tenant = '',
    this.empresa = '',
  });

  /// Devuelve la URL base limpia terminando en `/api` sin diagonales duplicadas.
  /// Ejemplo: `https://tci-check.tcisolutions.mx` -> `https://tci-check.tcisolutions.mx/api`
  String get normalizedApiUrl {
    String clean = apiBaseUrl.trim();
    while (clean.endsWith('/')) {
      clean = clean.substring(0, clean.length - 1);
    }
    if (clean.isEmpty) return '';
    if (clean.endsWith('/api')) return clean;
    return '$clean/api';
  }

  factory SessionModel.fromJson(JsonMap json) {
    // Soporta tanto el objeto anidado 'sucursal' como el formato guardado localmente
    final JsonMap? sucursalMap = json['sucursal'] is Map
        ? Map<String, dynamic>.from(json['sucursal'] as Map)
        : null;

    final JsonMap? userMap = json['user'] is Map
        ? Map<String, dynamic>.from(json['user'] as Map)
        : null;

    return SessionModel(
      idSucursal: sucursalMap != null
          ? (int.tryParse(sucursalMap['id'].toString()) ?? 0)
          : (int.tryParse((json['id_sucursal'] ?? 0).toString()) ?? 0),
      nombreSucursal: sucursalMap != null
          ? (sucursalMap['nombre'] ?? '').toString()
          : (json['nombre_sucursal'] ?? '').toString(),
      userId: userMap != null
          ? int.tryParse(userMap['id'].toString())
          : (json['user_id'] != null
              ? int.tryParse(json['user_id'].toString())
              : null),
      userName: userMap != null
          ? userMap['name']?.toString()
          : json['user_name']?.toString(),
      apiBaseUrl: (json['api_base_url'] ?? '').toString().trim(),
      tenant: (json['tenant'] ?? '').toString().trim(),
      empresa: (json['empresa'] ?? '').toString().trim(),
    );
  }

  JsonMap toJson() {
    return <String, dynamic>{
      'id_sucursal': idSucursal,
      'nombre_sucursal': nombreSucursal,
      if (userId != null) 'user_id': userId,
      if (userName != null) 'user_name': userName,
      if (apiBaseUrl.isNotEmpty) 'api_base_url': apiBaseUrl,
      if (tenant.isNotEmpty) 'tenant': tenant,
      if (empresa.isNotEmpty) 'empresa': empresa,
    };
  }

  String toRawJson() => jsonEncode(toJson());

  factory SessionModel.fromRawJson(String str) =>
      SessionModel.fromJson(jsonDecode(str) as JsonMap);
}
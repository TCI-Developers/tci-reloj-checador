import 'dart:convert';

typedef JsonMap = Map< String, dynamic >;

class SessionModel {
  final int idSucursal;
  final String nombreSucursal;
  final int? userId;
  final String? userName;

  SessionModel({
    required this.idSucursal,
    required this.nombreSucursal,
    this.userId,
    this.userName,
  });

  factory SessionModel.fromJson(JsonMap json) {
    // Soporta tanto el objeto anidado 'sucursal' como el formato guardado localmente
    final JsonMap? sucursalMap = json['sucursal'] is Map
        ? Map< String, dynamic >.from(json['sucursal'] as Map)
        : null;

    final JsonMap? userMap = json['user'] is Map
        ? Map< String, dynamic >.from(json['user'] as Map)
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
    );
  }

  JsonMap toJson() {
    return < String, dynamic >{
      'id_sucursal': idSucursal,
      'nombre_sucursal': nombreSucursal,
      if (userId != null) 'user_id': userId,
      if (userName != null) 'user_name': userName,
    };
  }

  String toRawJson() => jsonEncode(toJson());

  factory SessionModel.fromRawJson(String str) =>
      SessionModel.fromJson(jsonDecode(str) as JsonMap);
}
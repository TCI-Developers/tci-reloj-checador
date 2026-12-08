import 'dart:convert';

typedef JsonMap = Map<String, dynamic>;

class EmployeeModel {
  final int id;
  final String idEmpleado;
  final String name;
  final bool tieneRostro;
  final List<List<double>>? faceEmbeddings;

  EmployeeModel({
    required this.id,
    required this.idEmpleado,
    required this.name,
    this.tieneRostro = false,
    this.faceEmbeddings,
  });

  factory EmployeeModel.fromJson(JsonMap json) {
    List<List<double>>? parsedEmbeddings;
    final dynamic rawEmbedding = json['face_embedding'];

    if (rawEmbedding != null) {
      dynamic decoded = rawEmbedding;
      if (rawEmbedding is String && rawEmbedding.isNotEmpty) {
        try {
          decoded = jsonDecode(rawEmbedding);
        } catch (_) {
          decoded = null;
        }
      }

      if (decoded is List && decoded.isNotEmpty) {
        if (decoded.first is List) {
          // Formato nuevo: lista de 5 vectores [[...], [...], ...]
          parsedEmbeddings = decoded
              .whereType<List>()
              .map(
                (List vec) => vec
                    .map((dynamic e) => double.tryParse(e.toString()) ?? 0.0)
                    .toList(),
              )
              .toList();
        } else {
          // Compatibilidad legado: 1 solo vector plano [...]
          parsedEmbeddings = <List<double>>[
            decoded
                .map((dynamic e) => double.tryParse(e.toString()) ?? 0.0)
                .toList(),
          ];
        }
      }
    }

    return EmployeeModel(
      id: int.tryParse(json['id'].toString()) ?? 0,
      idEmpleado: (json['id_empleado'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      tieneRostro: json['tiene_rostro'] == true || json['tiene_rostro'] == 1,
      faceEmbeddings: parsedEmbeddings,
    );
  }

  JsonMap toJson() {
    return <String, dynamic>{
      'id': id,
      'id_empleado': idEmpleado,
      'name': name,
      'tiene_rostro': tieneRostro,
      'face_embedding': faceEmbeddings,
    };
  }
}
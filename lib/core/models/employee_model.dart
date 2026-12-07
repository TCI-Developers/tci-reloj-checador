typedef JsonMap = Map< String, dynamic >;

class EmployeeModel {
  final int id;
  final String idEmpleado;
  final String name;
  final bool tieneRostro;
  final List< double >? faceEmbedding;

  EmployeeModel({
    required this.id,
    required this.idEmpleado,
    required this.name,
    this.tieneRostro = false,
    this.faceEmbedding,
  });

  factory EmployeeModel.fromJson(JsonMap json) {
    List< double >? parsedEmbedding;
    if (json['face_embedding'] != null && json['face_embedding'] is List) {
      parsedEmbedding = (json['face_embedding'] as List)
          .map((dynamic e) => double.tryParse(e.toString()) ?? 0.0)
          .toList();
    }

    return EmployeeModel(
      id: int.tryParse(json['id'].toString()) ?? 0,
      idEmpleado: (json['id_empleado'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      tieneRostro: json['tiene_rostro'] == true || json['tiene_rostro'] == 1,
      faceEmbedding: parsedEmbedding,
    );
  }

  JsonMap toJson() {
    return < String, dynamic >{
      'id': id,
      'id_empleado': idEmpleado,
      'name': name,
      'tiene_rostro': tieneRostro,
      'face_embedding': faceEmbedding,
    };
  }
}
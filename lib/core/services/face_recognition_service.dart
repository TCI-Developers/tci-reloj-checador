import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';

typedef EmbeddingResult = Map<String, dynamic>;

enum FaceRegistrationStep {
  centro('1/5: Mira de frente al centro'),
  arriba('2/5: Levanta un poco la mirada'),
  abajo('3/5: Baja un poco la mirada'),
  izquierda('4/5: Gira levemente a la izquierda'),
  derecha('5/5: Gira levemente a la derecha');

  final String instruction;
  const FaceRegistrationStep(this.instruction);
}

class FaceRecognitionService {
  Interpreter? _interpreter;
  IsolateInterpreter? _isolateInterpreter;

  final FaceDetector _faceDetector = FaceDetector(
    options: FaceDetectorOptions(
      performanceMode: FaceDetectorMode.accurate,
      enableLandmarks: false,
      enableClassification: false,
    ),
  );

  static const int inputSize = 112;
  static const int embeddingSize = 192;
  static const double threshold = 0.65;

  Future<void> loadModel() async {
    if (_interpreter != null && _isolateInterpreter != null) return;
    final InterpreterOptions options = InterpreterOptions()..threads = 4;
    _interpreter = await Interpreter.fromAsset(
      'assets/models/mobilefacenet.tflite',
      options: options,
    );
    _isolateInterpreter = await IsolateInterpreter.create(
      address: _interpreter!.address,
    );
  }

  /// Si [requiredStep] se envía (pantalla de registro), valida que el ángulo
  /// de la cabeza corresponda al paso actual antes de extraer el vector.
  Future<EmbeddingResult> extractEmbeddingFromFile(
    File imageFile, {
    FaceRegistrationStep? requiredStep,
  }) async {
    try {
      await loadModel();

      final InputImage inputImage = InputImage.fromFile(imageFile);
      final List<Face> faces = await _faceDetector.processImage(inputImage);

      if (faces.isEmpty) {
        return <String, dynamic>{
          'success': false,
          'message': 'No se detectó ningún rostro. Mira hacia la cámara.',
        };
      }

      if (faces.length > 1) {
        return <String, dynamic>{
          'success': false,
          'message': 'Se detectó más de un rostro. Solo debe haber una persona.',
        };
      }

      final Face face = faces.first;

      if (requiredStep != null) {
        final String? angleError = _validateStepAngle(face, requiredStep);
        if (angleError != null) {
          return <String, dynamic>{
            'success': false,
            'message': angleError,
          };
        }
      }

      final int left = face.boundingBox.left.toInt();
      final int top = face.boundingBox.top.toInt();
      final int width = face.boundingBox.width.toInt();
      final int height = face.boundingBox.height.toInt();
      final String imagePath = imageFile.path;

      final List<List<List<List<double>>>>? inputTensor = await Isolate.run(
        () => _preprocessFaceFromPath(
          imagePath: imagePath,
          left: left,
          top: top,
          boxWidth: width,
          boxHeight: height,
          targetSize: inputSize,
        ),
      );

      if (inputTensor == null) {
        return <String, dynamic>{
          'success': false,
          'message': 'No se pudo procesar la imagen de la cámara.',
        };
      }

      // Lista 2D explícita para que IsolateInterpreter escriba los valores de vuelta
      final List<List<double>> output = List<List<double>>.generate(
        1,
        (_) => List<double>.filled(embeddingSize, 0.0),
      );

      await _isolateInterpreter!.run(inputTensor, output);

      final List<double> rawEmbedding = output[0];
      final List<double>? embedding = _l2Normalize(rawEmbedding);

      if (embedding == null) {
        return <String, dynamic>{
          'success': false,
          'message': 'Error interno al generar vector facial (salida vacía).',
        };
      }

      return <String, dynamic>{
        'success': true,
        'embedding': embedding,
      };
    } finally {
      try {
        if (await imageFile.exists()) {
          await imageFile.delete();
        }
      } catch (_) {}
    }
  }

  String? _validateStepAngle(Face face, FaceRegistrationStep step) {
    final double pitch = face.headEulerAngleX ?? 0.0; // + arriba, - abajo
    final double yaw = face.headEulerAngleY ?? 0.0; // giro horizontal
    final double roll = face.headEulerAngleZ ?? 0.0; // inclinación lateral

    if (roll.abs() > 15.0) {
      return 'Mantén la cabeza derecha sin ladearla.';
    }

    switch (step) {
      case FaceRegistrationStep.centro:
        if (pitch.abs() > 9.0 || yaw.abs() > 9.0) {
          return 'Mira directamente al centro de la cámara.';
        }
        return null;

      case FaceRegistrationStep.arriba:
        if (pitch < 9.0) {
          return 'Levanta un poco más la barbilla hacia arriba.';
        }
        if (pitch > 26.0 || yaw.abs() > 12.0) {
          return 'No subas tanto la cabeza y mantén la vista al centro.';
        }
        return null;

      case FaceRegistrationStep.abajo:
        if (pitch > -9.0) {
          return 'Baja un poco más la mirada hacia abajo.';
        }
        if (pitch < -26.0 || yaw.abs() > 12.0) {
          return 'No bajes tanto la cabeza y mantén la vista al centro.';
        }
        return null;

      case FaceRegistrationStep.izquierda:
        if (yaw < 10.0) {
          return 'Gira un poco más tu rostro hacia la izquierda.';
        }
        if (yaw > 28.0 || pitch.abs() > 12.0) {
          return 'Gira solo levemente a la izquierda sin subir ni bajar.';
        }
        return null;

      case FaceRegistrationStep.derecha:
        if (yaw > -10.0) {
          return 'Gira un poco más tu rostro hacia la derecha.';
        }
        if (yaw < -28.0 || pitch.abs() > 12.0) {
          return 'Gira solo levemente a la derecha sin subir ni bajar.';
        }
        return null;
    }
  }

  static List<List<List<List<double>>>>? _preprocessFaceFromPath({
    required String imagePath,
    required int left,
    required int top,
    required int boxWidth,
    required int boxHeight,
    required int targetSize,
  }) {
    final File file = File(imagePath);
    if (!file.existsSync()) return null;

    final Uint8List bytes = file.readAsBytesSync();
    final img.Image? originalImage = img.decodeImage(bytes);
    if (originalImage == null) return null;

    final img.Image orientedImage = img.bakeOrientation(originalImage);

    // Recorte cuadrado 1:1 basado en el lado mayor + 15% de margen
    // Evita deformaciones verticales al mirar desde arriba o abajo
    final double centerX = left + (boxWidth / 2.0);
    final double centerY = top + (boxHeight / 2.0);
    final int squareSide = (max(boxWidth, boxHeight) * 1.15).round();
    final int halfSide = (squareSide / 2.0).round();

    final int x = max(0, (centerX - halfSide).round());
    final int y = max(0, (centerY - halfSide).round());
    final int w = min(orientedImage.width - x, squareSide);
    final int h = min(orientedImage.height - y, squareSide);

    if (w <= 0 || h <= 0) return null;

    final img.Image croppedFace = img.copyCrop(
      orientedImage,
      x: x,
      y: y,
      width: w,
      height: h,
    );

    final img.Image resizedFace = img.copyResize(
      croppedFace,
      width: targetSize,
      height: targetSize,
      interpolation: img.Interpolation.cubic,
    );

    return <List<List<List<double>>>>[
      List<List<List<double>>>.generate(
        targetSize,
        (int py) => List<List<double>>.generate(
          targetSize,
          (int px) {
            final img.Pixel pixel = resizedFace.getPixel(px, py);
            return <double>[
              (pixel.r - 127.5) / 128.0,
              (pixel.g - 127.5) / 128.0,
              (pixel.b - 127.5) / 128.0,
            ];
          },
          growable: false,
        ),
        growable: false,
      ),
    ];
  }

  List<double>? _l2Normalize(List<double> vector) {
    double sum = 0.0;
    for (final double val in vector) {
      if (val.isNaN || val.isInfinite) return null;
      sum += val * val;
    }
    final double norm = sqrt(sum);
    if (norm < 0.0001) {
      return null;
    }
    return List<double>.generate(
      vector.length,
      (int i) => vector[i] / norm,
      growable: false,
    );
  }

  double calculateDistance(List<double> emb1, List<double> emb2) {
    if (emb1.length != emb2.length || emb1.isEmpty) {
      return double.infinity;
    }
    double sum = 0.0;
    for (int i = 0; i < emb1.length; i++) {
      final double diff = emb1[i] - emb2[i];
      sum += diff * diff;
    }
    return sqrt(sum);
  }

  /// Compara el rostro actual contra todos los ángulos registrados del empleado
  /// y retorna la menor distancia encontrada.
  double calculateMinDistance(
    List<double> currentEmb,
    List<List<double>> registeredEmbeddings,
  ) {
    double minDistance = double.infinity;
    for (final List<double> registered in registeredEmbeddings) {
      final double dist = calculateDistance(currentEmb, registered);
      if (dist < minDistance) {
        minDistance = dist;
      }
    }
    return minDistance;
  }

  void dispose() {
    _faceDetector.close();
    _isolateInterpreter?.close();
    _interpreter?.close();
  }
}
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';

typedef EmbeddingResult = Map<String, dynamic>;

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
  static const double threshold = 0.62;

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

  Future<EmbeddingResult> extractEmbeddingFromFile(File imageFile) async {
    try {
      await loadModel();

      final InputImage inputImage = InputImage.fromFile(imageFile);
      final List<Face> faces = await _faceDetector.processImage(inputImage);

      if (faces.isEmpty) {
        return <String, dynamic>{
          'success': false,
          'message': 'No se detectó ningún rostro. Mira de frente a la cámara.',
        };
      }

      if (faces.length > 1) {
        return <String, dynamic>{
          'success': false,
          'message': 'Se detectó más de un rostro. Solo debe haber una persona.',
        };
      }

      final Face face = faces.first;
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

    // 15% de margen alrededor del rostro para capturar contorno completo
    final int padX = (boxWidth * 0.15).round();
    final int padY = (boxHeight * 0.15).round();

    final int x = max(0, left - padX);
    final int y = max(0, top - padY);
    final int w = min(orientedImage.width - x, boxWidth + (padX * 2));
    final int h = min(orientedImage.height - y, boxHeight + (padY * 2));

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

  void dispose() {
    _faceDetector.close();
    _isolateInterpreter?.close();
    _interpreter?.close();
  }
}
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';

typedef EmbeddingResult = Map< String, dynamic >;

class FaceRecognitionService {
  Interpreter? _interpreter;

  final FaceDetector _faceDetector = FaceDetector(
    options: FaceDetectorOptions(
      performanceMode: FaceDetectorMode.accurate,
      enableLandmarks: false,
      enableClassification: false,
    ),
  );

  static const int inputSize = 112;
  static const double threshold = 0.85;

  Future< void > loadModel() async {
    if (_interpreter != null) return;
    _interpreter = await Interpreter.fromAsset('assets/models/mobilefacenet.tflite');
  }

  Future< EmbeddingResult > extractEmbeddingFromFile(File imageFile) async {
    await loadModel();

    final InputImage inputImage = InputImage.fromFile(imageFile);
    final List< Face > faces = await _faceDetector.processImage(inputImage);

    if (faces.isEmpty) {
      return < String, dynamic >{
        'success': false,
        'message': 'No se detectó ningún rostro. Mira de frente a la cámara.',
      };
    }

    if (faces.length > 1) {
      return < String, dynamic >{
        'success': false,
        'message': 'Se detectó más de un rostro. Solo debe haber una persona.',
      };
    }

    final Uint8List bytes = await imageFile.readAsBytes();
    final img.Image? originalImage = img.decodeImage(bytes);

    if (originalImage == null) {
      return < String, dynamic >{
        'success': false,
        'message': 'No se pudo procesar la imagen de la cámara.',
      };
    }

    final img.Image orientedImage = img.bakeOrientation(originalImage);
    final Face face = faces.first;

    final int x = max(0, face.boundingBox.left.toInt());
    final int y = max(0, face.boundingBox.top.toInt());
    final int w = min(orientedImage.width - x, face.boundingBox.width.toInt());
    final int h = min(orientedImage.height - y, face.boundingBox.height.toInt());

    final img.Image croppedFace = img.copyCrop(
      orientedImage,
      x: x,
      y: y,
      width: w,
      height: h,
    );

    final img.Image resizedFace = img.copyResize(
      croppedFace,
      width: inputSize,
      height: inputSize,
    );

    final List< List< List< List< double > > > > input = _imageToMatrix(resizedFace);

    final List< List< double > > output = List< List< double > >.generate(
      1,
      (_) => List< double >.filled(192, 0.0),
    );

    _interpreter!.run(input, output);

    final List< double > embedding = _l2Normalize(output[0]);

    return < String, dynamic >{
      'success': true,
      'embedding': embedding,
    };
  }

  List< List< List< List< double > > > > _imageToMatrix(img.Image image) {
    return List< List< List< List< double > > > >.generate(
      1,
      (_) => List< List< List< double > > >.generate(
        inputSize,
        (int y) => List< List< double > >.generate(
          inputSize,
          (int x) {
            final img.Pixel pixel = image.getPixel(x, y);
            return < double >[
              (pixel.r - 127.5) / 128.0,
              (pixel.g - 127.5) / 128.0,
              (pixel.b - 127.5) / 128.0,
            ];
          },
        ),
      ),
    );
  }

  List< double > _l2Normalize(List< double > vector) {
    double sum = 0.0;
    for (final double val in vector) {
      sum += val * val;
    }
    final double norm = sqrt(sum);
    if (norm == 0) return vector;
    return vector.map((double val) => val / norm).toList();
  }

  double calculateDistance(List< double > emb1, List< double > emb2) {
    double sum = 0.0;
    for (int i = 0; i < emb1.length; i++) {
      final double diff = emb1[i] - emb2[i];
      sum += diff * diff;
    }
    return sqrt(sum);
  }

  void dispose() {
    _faceDetector.close();
    _interpreter?.close();
  }
}
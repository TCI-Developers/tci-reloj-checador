import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui';
import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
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
      enableLandmarks: true,
      enableClassification: false,
    ),
  );

  static const int inputSize = 112;
  static const int embeddingSize = 512;
  static const double threshold = 1.00;

  Future<void> loadModel() async {
    if (_interpreter != null && _isolateInterpreter != null) return;
    final InterpreterOptions options = InterpreterOptions()..threads = 4;
    _interpreter = await Interpreter.fromAsset(
      'assets/models/arcface_512.tflite',
      options: options,
    );
    _isolateInterpreter = await IsolateInterpreter.create(
      address: _interpreter!.address,
    );

    debugPrint(
      '[TimeGate] ArcFace cargado | Input: ${_interpreter!.getInputTensor(0).shape} | Output: ${_interpreter!.getOutputTensor(0).shape}',
    );
  }

  /// Procesa un frame en vivo de la cámara únicamente si el rostro está dentro del óvalo.
  Future<EmbeddingResult> extractEmbeddingFromCameraImage({
    required CameraImage cameraImage,
    required CameraDescription cameraDescription,
    required DeviceOrientation deviceOrientation,
    FaceRegistrationStep? requiredStep,
  }) async {
    await loadModel();

    final InputImageRotation? rotation = _getInputImageRotation(
      cameraDescription: cameraDescription,
      deviceOrientation: deviceOrientation,
    );
    if (rotation == null) {
      return <String, dynamic>{
        'success': false,
        'validAngle': false,
        'message': 'Orientación de cámara no soportada.',
      };
    }

    final InputImage? inputImage = _buildInputImage(cameraImage, rotation);
    if (inputImage == null) {
      return <String, dynamic>{
        'success': false,
        'validAngle': false,
        'message': 'Formato de frame no compatible.',
      };
    }

    final List<Face> faces = await _faceDetector.processImage(inputImage);

    if (faces.isEmpty) {
      return <String, dynamic>{
        'success': false,
        'validAngle': false,
        'message': 'Coloca tu rostro dentro del óvalo.',
      };
    }

    if (faces.length > 1) {
      return <String, dynamic>{
        'success': false,
        'validAngle': false,
        'message': 'Solo debe haber una persona frente a la cámara.',
      };
    }

    final Face face = faces.first;
    final int rotationDegrees = _rotationToDegrees(rotation);

    final bool isRotated = rotationDegrees == 90 || rotationDegrees == 270;
    final double orientedWidth =
        (isRotated ? cameraImage.height : cameraImage.width).toDouble();
    final double orientedHeight =
        (isRotated ? cameraImage.width : cameraImage.height).toDouble();

    final String? ovalError = _validateInsideOval(
      face: face,
      orientedWidth: orientedWidth,
      orientedHeight: orientedHeight,
    );
    if (ovalError != null) {
      return <String, dynamic>{
        'success': false,
        'validAngle': false,
        'message': ovalError,
      };
    }

    final String? angleError = requiredStep != null
        ? _validateStepAngle(face, requiredStep)
        : _validateCheckInPose(face);

    if (angleError != null) {
      return <String, dynamic>{
        'success': false,
        'validAngle': false,
        'message': angleError,
      };
    }

    final Rect cropRect = _computeAlignedCropRect(face);

    final int imgWidth = cameraImage.width;
    final int imgHeight = cameraImage.height;
    final bool isBgra = cameraImage.format.group == ImageFormatGroup.bgra8888;

    final List<Uint8List> planesBytes = cameraImage.planes
        .map((Plane p) => Uint8List.fromList(p.bytes))
        .toList(growable: false);
    final List<int> planesBytesPerRow = cameraImage.planes
        .map((Plane p) => p.bytesPerRow)
        .toList(growable: false);
    final List<int?> planesBytesPerPixel = cameraImage.planes
        .map((Plane p) => p.bytesPerPixel)
        .toList(growable: false);

    final List<List<List<List<double>>>>? inputTensor = await Isolate.run(
      () => _preprocessCameraFrame(
        planesBytes: planesBytes,
        planesBytesPerRow: planesBytesPerRow,
        planesBytesPerPixel: planesBytesPerPixel,
        imgWidth: imgWidth,
        imgHeight: imgHeight,
        isBgra: isBgra,
        rotationDegrees: rotationDegrees,
        left: cropRect.left.toInt(),
        top: cropRect.top.toInt(),
        boxWidth: cropRect.width.toInt(),
        boxHeight: cropRect.height.toInt(),
        targetSize: inputSize,
      ),
    );

    if (inputTensor == null) {
      return <String, dynamic>{
        'success': false,
        'validAngle': false,
        'message': 'No se pudo procesar el cuadro de video.',
      };
    }

    final List<List<double>> output = List<List<double>>.generate(
      1,
      (_) => List<double>.filled(embeddingSize, 0.0),
    );

    await _isolateInterpreter!.run(inputTensor, output);

    final List<double>? embedding = _l2Normalize(output[0]);
    if (embedding == null) {
      return <String, dynamic>{
        'success': false,
        'validAngle': false,
        'message': 'Error al generar vector facial.',
      };
    }

    return <String, dynamic>{
      'success': true,
      'validAngle': true,
      'embedding': embedding,
    };
  }

  Rect _computeAlignedCropRect(Face face) {
    final FaceLandmark? leftEye = face.landmarks[FaceLandmarkType.leftEye];
    final FaceLandmark? rightEye = face.landmarks[FaceLandmarkType.rightEye];

    if (leftEye != null && rightEye != null) {
      final double eyeCenterX =
          (leftEye.position.x + rightEye.position.x) / 2.0;
      final double eyeCenterY =
          (leftEye.position.y + rightEye.position.y) / 2.0;

      final double dx =
          (rightEye.position.x - leftEye.position.x).toDouble();
      final double dy =
          (rightEye.position.y - leftEye.position.y).toDouble();
      final double eyeDistance = sqrt(dx * dx + dy * dy);

      if (eyeDistance > 15.0) {
        final double side = eyeDistance * 2.75;
        final double faceCenterY = eyeCenterY + (eyeDistance * 0.32);

        return Rect.fromCenter(
          center: Offset(eyeCenterX, faceCenterY),
          width: side,
          height: side,
        );
      }
    }

    final Rect box = face.boundingBox;
    final double side = max(box.width, box.height) * 1.15;
    return Rect.fromCenter(
      center: box.center,
      width: side,
      height: side,
    );
  }

  String? _validateInsideOval({
    required Face face,
    required double orientedWidth,
    required double orientedHeight,
  }) {
    final Rect box = face.boundingBox;

    final double normCenterX = box.center.dx / orientedWidth;
    final double normCenterY = box.center.dy / orientedHeight;
    final double normWidth = box.width / orientedWidth;
    final double normHeight = box.height / orientedHeight;

    if ((normCenterX - 0.5).abs() > 0.16 || (normCenterY - 0.5).abs() > 0.18) {
      return 'Centra tu rostro dentro del óvalo.';
    }

    if (normWidth < 0.16 || normHeight < 0.14) {
      return 'Acércate un poco más a la cámara.';
    }

    if (normWidth > 0.72 || normHeight > 0.80) {
      return 'Aléjate un poco para encajar en el óvalo.';
    }

    return null;
  }

  String? _validateCheckInPose(Face face) {
    final double pitch = face.headEulerAngleX ?? 0.0;
    final double yaw = face.headEulerAngleY ?? 0.0;
    final double roll = face.headEulerAngleZ ?? 0.0;

    if (roll.abs() > 20.0) {
      return 'Endereza un poco la cabeza.';
    }
    if (pitch.abs() > 26.0 || yaw.abs() > 26.0) {
      return 'Mira hacia la cámara.';
    }
    return null;
  }

  String? _validateStepAngle(Face face, FaceRegistrationStep step) {
    final double pitch = face.headEulerAngleX ?? 0.0;
    final double yaw = face.headEulerAngleY ?? 0.0;
    final double roll = face.headEulerAngleZ ?? 0.0;

    if (roll.abs() > 18.0) {
      return 'Mantén la cabeza derecha sin ladearla.';
    }

    switch (step) {
      case FaceRegistrationStep.centro:
        if (pitch.abs() > 10.0 || yaw.abs() > 10.0) {
          return 'Mira directamente al centro de la cámara.';
        }
        return null;

      case FaceRegistrationStep.arriba:
        if (pitch < 8.0) {
          return 'Levanta un poco más la mirada hacia arriba.';
        }
        if (pitch > 28.0 || yaw.abs() > 14.0) {
          return 'No subas tanto la cabeza y mantén la vista al centro.';
        }
        return null;

      case FaceRegistrationStep.abajo:
        if (pitch > -8.0) {
          return 'Baja un poco más la mirada hacia abajo.';
        }
        if (pitch < -28.0 || yaw.abs() > 14.0) {
          return 'No bajes tanto la cabeza y mantén la vista al centro.';
        }
        return null;

      case FaceRegistrationStep.izquierda:
        if (yaw < 9.0) {
          return 'Gira un poco más tu rostro hacia la izquierda.';
        }
        if (yaw > 28.0 || pitch.abs() > 14.0) {
          return 'Gira solo levemente a la izquierda sin subir ni bajar.';
        }
        return null;

      case FaceRegistrationStep.derecha:
        if (yaw > -9.0) {
          return 'Gira un poco más tu rostro hacia la derecha.';
        }
        if (yaw < -28.0 || pitch.abs() > 14.0) {
          return 'Gira solo levemente a la derecha sin subir ni bajar.';
        }
        return null;
    }
  }

  InputImageRotation? _getInputImageRotation({
    required CameraDescription cameraDescription,
    required DeviceOrientation deviceOrientation,
  }) {
    final int sensorOrientation = cameraDescription.sensorOrientation;
    if (Platform.isIOS) {
      return InputImageRotationValue.fromRawValue(sensorOrientation);
    }

    const Map<DeviceOrientation, int> orientations = <DeviceOrientation, int>{
      DeviceOrientation.portraitUp: 0,
      DeviceOrientation.landscapeLeft: 90,
      DeviceOrientation.portraitDown: 180,
      DeviceOrientation.landscapeRight: 270,
    };

    final int? rotationCompensation = orientations[deviceOrientation];
    if (rotationCompensation == null) return null;

    int finalRotation;
    if (cameraDescription.lensDirection == CameraLensDirection.front) {
      finalRotation = (sensorOrientation + rotationCompensation) % 360;
    } else {
      finalRotation = (sensorOrientation - rotationCompensation + 360) % 360;
    }
    return InputImageRotationValue.fromRawValue(finalRotation);
  }

  int _rotationToDegrees(InputImageRotation rotation) {
    switch (rotation) {
      case InputImageRotation.rotation90deg:
        return 90;
      case InputImageRotation.rotation180deg:
        return 180;
      case InputImageRotation.rotation270deg:
        return 270;
      case InputImageRotation.rotation0deg:
        return 0;
    }
  }

  InputImage? _buildInputImage(
    CameraImage image,
    InputImageRotation rotation,
  ) {
    final InputImageFormat? format =
        InputImageFormatValue.fromRawValue(image.format.raw as int);
    if (format == null) return null;

    if (Platform.isAndroid &&
        format != InputImageFormat.nv21 &&
        format != InputImageFormat.yuv_420_888) {
      return null;
    }
    if (Platform.isIOS && format != InputImageFormat.bgra8888) {
      return null;
    }

    final Uint8List bytes;
    final InputImageFormat targetFormat;
    final int bytesPerRow;

    if (Platform.isAndroid && image.planes.length >= 3) {
      bytes = _yuv420ToNv21(image);
      targetFormat = InputImageFormat.nv21;
      bytesPerRow = image.width;
    } else {
      if (image.planes.isEmpty) return null;
      bytes = image.planes.first.bytes;
      targetFormat = format;
      bytesPerRow = image.planes.first.bytesPerRow;
    }

    return InputImage.fromBytes(
      bytes: bytes,
      metadata: InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: rotation,
        format: targetFormat,
        bytesPerRow: bytesPerRow,
      ),
    );
  }

  static Uint8List _yuv420ToNv21(CameraImage image) {
    final int width = image.width;
    final int height = image.height;
    final Plane yPlane = image.planes[0];
    final Plane uPlane = image.planes[1];
    final Plane vPlane = image.planes[2];

    final Uint8List nv21 = Uint8List(width * height + (width * height ~/ 2));
    int pos = 0;

    for (int row = 0; row < height; row++) {
      final int yRowStart = row * yPlane.bytesPerRow;
      nv21.setRange(pos, pos + width, yPlane.bytes, yRowStart);
      pos += width;
    }

    final int uvHeight = height ~/ 2;
    final int uvWidth = width ~/ 2;
    final int uPixelStride = uPlane.bytesPerPixel ?? 1;
    final int vPixelStride = vPlane.bytesPerPixel ?? 1;

    for (int row = 0; row < uvHeight; row++) {
      final int uRowStart = row * uPlane.bytesPerRow;
      final int vRowStart = row * vPlane.bytesPerRow;
      for (int col = 0; col < uvWidth; col++) {
        nv21[pos++] = vPlane.bytes[vRowStart + col * vPixelStride];
        nv21[pos++] = uPlane.bytes[uRowStart + col * uPixelStride];
      }
    }

    return nv21;
  }

  static List<List<List<List<double>>>>? _preprocessCameraFrame({
    required List<Uint8List> planesBytes,
    required List<int> planesBytesPerRow,
    required List<int?> planesBytesPerPixel,
    required int imgWidth,
    required int imgHeight,
    required bool isBgra,
    required int rotationDegrees,
    required int left,
    required int top,
    required int boxWidth,
    required int boxHeight,
    required int targetSize,
  }) {
    img.Image? decoded;

    if (isBgra && planesBytes.isNotEmpty) {
      decoded = img.Image.fromBytes(
        width: imgWidth,
        height: imgHeight,
        bytes: planesBytes[0].buffer,
        rowStride: planesBytesPerRow[0],
        numChannels: 4,
        order: img.ChannelOrder.bgra,
      );
    } else if (planesBytes.length >= 3) {
      decoded = _decodeYuv420ToImage(
        yBytes: planesBytes[0],
        uBytes: planesBytes[1],
        vBytes: planesBytes[2],
        yRowStride: planesBytesPerRow[0],
        uvRowStride: planesBytesPerRow[1],
        uvPixelStride: planesBytesPerPixel[1] ?? 1,
        width: imgWidth,
        height: imgHeight,
      );
    }

    if (decoded == null) return null;

    final img.Image orientedImage = rotationDegrees != 0
        ? img.copyRotate(decoded, angle: rotationDegrees)
        : decoded;

    return _cropSquareAndNormalize(
      orientedImage: orientedImage,
      left: left,
      top: top,
      boxWidth: boxWidth,
      boxHeight: boxHeight,
      targetSize: targetSize,
    );
  }

  static img.Image _decodeYuv420ToImage({
    required Uint8List yBytes,
    required Uint8List uBytes,
    required Uint8List vBytes,
    required int yRowStride,
    required int uvRowStride,
    required int uvPixelStride,
    required int width,
    required int height,
  }) {
    final img.Image image = img.Image(width: width, height: height);

    for (int y = 0; y < height; y++) {
      final int yRow = y * yRowStride;
      final int uvRow = (y >> 1) * uvRowStride;
      for (int x = 0; x < width; x++) {
        final int uvIndex = uvRow + (x >> 1) * uvPixelStride;
        final int yp = yBytes[yRow + x];
        final int up = uBytes[uvIndex] - 128;
        final int vp = vBytes[uvIndex] - 128;

        int r = (yp + ((1436 * vp) >> 10)).clamp(0, 255);
        int g = (yp - ((352 * up + 731 * vp) >> 10)).clamp(0, 255);
        int b = (yp + ((1814 * up) >> 10)).clamp(0, 255);

        image.setPixelRgb(x, y, r, g, b);
      }
    }

    return image;
  }

  static List<List<List<List<double>>>>? _cropSquareAndNormalize({
    required img.Image orientedImage,
    required int left,
    required int top,
    required int boxWidth,
    required int boxHeight,
    required int targetSize,
  }) {
    final int x = max(0, left);
    final int y = max(0, top);
    final int w = min(orientedImage.width - x, boxWidth);
    final int h = min(orientedImage.height - y, boxHeight);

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
              (pixel.r - 127.5) / 127.5,
              (pixel.g - 127.5) / 127.5,
              (pixel.b - 127.5) / 127.5,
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
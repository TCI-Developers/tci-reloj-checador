import 'dart:io';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import '../../core/models/employee_model.dart';
import '../../core/services/employee_service.dart';
import '../../core/services/face_recognition_service.dart';
import '../../core/theme/app_theme.dart';

class RegisterFaceScreen extends StatefulWidget {
  const RegisterFaceScreen({super.key});

  @override
  State<RegisterFaceScreen> createState() => _RegisterFaceScreenState();
}

class _RegisterFaceScreenState extends State<RegisterFaceScreen> {
  final EmployeeService _employeeService = EmployeeService();
  final FaceRecognitionService _faceService = FaceRecognitionService();

  CameraController? _cameraController;
  List<CameraDescription> _cameras = <CameraDescription>[];
  CameraLensDirection _currentDirection = CameraLensDirection.front;

  bool _isCameraReady = false;
  bool _isLoadingEmployees = true;
  bool _isProcessing = false;

  List<EmployeeModel> _employees = <EmployeeModel>[];
  EmployeeModel? _selectedEmployee;

  // Control de captura en 5 ángulos
  final List<List<double>> _capturedEmbeddings = <List<double>>[];
  bool _overwriteConfirmedForCurrent = false;

  FaceRegistrationStep get _currentStep =>
      FaceRegistrationStep.values[_capturedEmbeddings.length];

  @override
  void initState() {
    super.initState();
    _initCamera();
    _loadEmployees();
  }

  void _resetCaptureProgress() {
    _capturedEmbeddings.clear();
    _overwriteConfirmedForCurrent = false;
  }

  Future<void> _initCamera() async {
    try {
      _cameras = await availableCameras();
      await _faceService.loadModel();
      await _startCameraWithDirection(_currentDirection);
    } catch (e) {
      if (!mounted) return;
      _showSnackBar('Error al iniciar cámara: $e', isError: true);
    }
  }

  Future<void> _startCameraWithDirection(
      CameraLensDirection direction) async {
    if (_cameras.isEmpty) return;

    setState(() => _isCameraReady = false);

    if (_cameraController != null) {
      await _cameraController!.dispose();
      _cameraController = null;
    }

    final CameraDescription selectedCamera = _cameras.firstWhere(
      (CameraDescription c) => c.lensDirection == direction,
      orElse: () => _cameras.first,
    );

    final CameraController controller = CameraController(
      selectedCamera,
      ResolutionPreset.medium,
      enableAudio: false,
    );

    await controller.initialize();

    if (!mounted) {
      await controller.dispose();
      return;
    }

    setState(() {
      _cameraController = controller;
      _currentDirection = selectedCamera.lensDirection;
      _isCameraReady = true;
    });
  }

  Future<void> _toggleCamera() async {
    if (_isProcessing || _cameras.length < 2) return;

    final CameraLensDirection nextDirection =
        _currentDirection == CameraLensDirection.front
            ? CameraLensDirection.back
            : CameraLensDirection.front;

    try {
      await _startCameraWithDirection(nextDirection);
    } catch (e) {
      if (!mounted) return;
      _showSnackBar('Error al cambiar cámara: $e', isError: true);
    }
  }

  Future<void> _loadEmployees() async {
    setState(() {
      _isLoadingEmployees = true;
      _resetCaptureProgress();
    });
    final result =
        await _employeeService.getEmployeesByBranch(forceRefresh: true);

    if (!mounted) return;
    setState(() => _isLoadingEmployees = false);

    if (result['success'] == true) {
      final List<EmployeeModel> loaded =
          result['employees'] as List<EmployeeModel>;
      setState(() {
        _employees = loaded;
        if (_employees.isNotEmpty) {
          _selectedEmployee = _employees.firstWhere(
            (EmployeeModel e) => !e.tieneRostro,
            orElse: () => _employees.first,
          );
        } else {
          _selectedEmployee = null;
        }
      });
    } else {
      _showSnackBar(result['message'].toString(), isError: true);
    }
  }

  Future<bool> _confirmOverwriteDialog(EmployeeModel employee) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          icon: const Icon(
            Icons.warning_amber_rounded,
            color: AppTheme.accentAmber,
            size: 56,
          ),
          title: const Text(
            'Rostro ya registrado',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.w900,
              color: AppTheme.primaryNavy,
            ),
          ),
          content: Text(
            'El empleado ${employee.idEmpleado} - ${employee.name} ya tiene un rostro registrado.\n\n¿Estás seguro de que deseas sobrescribirlo con esta nueva captura?',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 15),
          ),
          actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          actions: [
            SizedBox(
              width: double.infinity,
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppTheme.primaryNavy,
                        side: const BorderSide(
                            color: AppTheme.primaryNavy, width: 1.5),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: () => Navigator.of(dialogContext).pop(false),
                      child: const FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          'CANCELAR',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.accentAmber,
                        foregroundColor: AppTheme.primaryNavy,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: () => Navigator.of(dialogContext).pop(true),
                      child: const FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          'SÍ, SOBRESCRIBIR',
                          style: TextStyle(fontWeight: FontWeight.w900),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );

    return confirmed ?? false;
  }

  Future<void> _showSuccessDialog(EmployeeModel registeredEmployee) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          icon: const Icon(
            Icons.check_circle_rounded,
            color: Colors.green,
            size: 56,
          ),
          title: const Text(
            '¡Rostro Registrado!',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.w900,
              color: AppTheme.primaryNavy,
            ),
          ),
          content: Text(
            'Los 5 ángulos de ${registeredEmployee.idEmpleado} - ${registeredEmployee.name} se guardaron correctamente.',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 15),
          ),
          actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          actions: [
            SizedBox(
              width: double.infinity,
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppTheme.primaryNavy,
                        side: const BorderSide(
                            color: AppTheme.primaryNavy, width: 1.5),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: () {
                        Navigator.of(dialogContext).pop();
                        Navigator.of(context).pop();
                      },
                      icon: const Icon(Icons.home_rounded, size: 18),
                      label: const FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          'SALIR',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.accentAmber,
                        foregroundColor: AppTheme.primaryNavy,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: () async {
                        Navigator.of(dialogContext).pop();
                        await _loadEmployees();
                      },
                      icon:
                          const Icon(Icons.person_add_alt_1_rounded, size: 18),
                      label: const FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          'REGISTRAR NUEVO',
                          style: TextStyle(fontWeight: FontWeight.w900),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _captureAndRegister() async {
    if (_selectedEmployee == null) {
      _showSnackBar('Selecciona un empleado primero', isError: true);
      return;
    }
    if (_cameraController == null || !_cameraController!.value.isInitialized) {
      return;
    }

    final EmployeeModel targetEmployee = _selectedEmployee!;

    // Pedir confirmación solo en el primer paso si ya existe un rostro guardado
    if (targetEmployee.tieneRostro && !_overwriteConfirmedForCurrent) {
      final bool shouldOverwrite = await _confirmOverwriteDialog(targetEmployee);
      if (!shouldOverwrite || !mounted) return;
      _overwriteConfirmedForCurrent = true;
    }

    setState(() => _isProcessing = true);

    try {
      final XFile picture = await _cameraController!.takePicture();
      final File imageFile = File(picture.path);

      final embeddingResult = await _faceService.extractEmbeddingFromFile(
        imageFile,
        requiredStep: _currentStep,
      );

      if (embeddingResult['success'] != true) {
        if (!mounted) return;
        setState(() => _isProcessing = false);
        _showSnackBar(embeddingResult['message'].toString(), isError: true);
        return;
      }

      final List<double> embedding =
          embeddingResult['embedding'] as List<double>;

      _capturedEmbeddings.add(embedding);

      // Si aún faltan ángulos por capturar, avanzar al siguiente paso
      if (_capturedEmbeddings.length < FaceRegistrationStep.values.length) {
        if (!mounted) return;
        setState(() => _isProcessing = false);
        _showSnackBar(
          'Ángulo ${_capturedEmbeddings.length}/5 capturado. Ahora: ${_currentStep.instruction}',
          isError: false,
        );
        return;
      }

      // Ya tenemos los 5 ángulos: enviar al servidor
      final apiResult = await _employeeService.registerFaceEmbedding(
        userId: targetEmployee.id,
        embeddings: List<List<double>>.from(_capturedEmbeddings),
      );

      if (!mounted) return;
      setState(() => _isProcessing = false);

      if (apiResult['success'] == true) {
        _resetCaptureProgress();
        await _showSuccessDialog(targetEmployee);
      } else {
        // Si falló la red, conservamos los 5 vectores capturados para reintentar
        _capturedEmbeddings.removeLast();
        _showSnackBar(apiResult['message'].toString(), isError: true);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isProcessing = false);
      _showSnackBar('Error inesperado: $e', isError: true);
    }
  }

  void _showSnackBar(String message, {required bool isError}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? Colors.red.shade700 : Colors.green.shade700,
      ),
    );
  }

  /// Selector de empleado de la sucursal
  Widget _buildEmployeeSelector() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          '1. Selecciona el empleado de esta sucursal:',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: AppTheme.primaryNavy,
            fontSize: 15,
          ),
        ),
        const SizedBox(height: 8),
        _isLoadingEmployees
            ? const Center(
                child: Padding(
                  padding: EdgeInsets.all(12.0),
                  child: CircularProgressIndicator(color: AppTheme.primaryNavy),
                ),
              )
            : DropdownButtonFormField<EmployeeModel>(
                value: _selectedEmployee,
                isExpanded: true,
                decoration: const InputDecoration(
                  prefixIcon:
                      Icon(Icons.badge_outlined, color: AppTheme.primaryNavy),
                ),
                hint: const Text('Elige un empleado'),
                items: _employees.map((EmployeeModel emp) {
                  return DropdownMenuItem<EmployeeModel>(
                    value: emp,
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${emp.idEmpleado} - ${emp.name}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Icon(
                          emp.tieneRostro
                              ? Icons.check_circle
                              : Icons.pending_outlined,
                          size: 18,
                          color: emp.tieneRostro
                              ? Colors.green
                              : AppTheme.accentAmber,
                        ),
                      ],
                    ),
                  );
                }).toList(),
                onChanged: _isProcessing
                    ? null
                    : (EmployeeModel? val) {
                        setState(() {
                          _selectedEmployee = val;
                          _resetCaptureProgress();
                        });
                      },
              ),
      ],
    );
  }

  /// Indicador visual de progreso de los 5 ángulos
  Widget _buildAngleProgressIndicator() {
    const int totalSteps = 5;
    final int completed = _capturedEmbeddings.length;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: AppTheme.primaryNavy.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: AppTheme.primaryNavy.withValues(alpha: 0.2),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                Icons.face_retouching_natural_rounded,
                color: AppTheme.primaryNavy,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _currentStep.instruction,
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    color: AppTheme.primaryNavy,
                    fontSize: 14,
                  ),
                ),
              ),
              if (completed > 0 && !_isProcessing)
                TextButton(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () {
                    setState(() => _resetCaptureProgress());
                  },
                  child: const Text(
                    'Reiniciar',
                    style: TextStyle(
                      color: Colors.red,
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: List<Widget>.generate(totalSteps, (int index) {
              final bool isDone = index < completed;
              final bool isCurrent = index == completed;
              return Expanded(
                child: Container(
                  height: 6,
                  margin: EdgeInsets.only(right: index < totalSteps - 1 ? 6 : 0),
                  decoration: BoxDecoration(
                    color: isDone
                        ? Colors.green
                        : isCurrent
                            ? AppTheme.accentAmber
                            : Colors.grey.shade300,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              );
            }),
          ),
        ],
      ),
    );
  }

  /// Visor de cámara con óvalo proporcional al contenedor
  Widget _buildCameraViewport(bool hasMultipleCameras) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: Container(
        color: AppTheme.primaryNavy,
        child: _isCameraReady && _cameraController != null
            ? Stack(
                fit: StackFit.expand,
                children: [
                  CameraPreview(_cameraController!),
                  LayoutBuilder(
                    builder: (BuildContext context, BoxConstraints constraints) {
                      final double ovalWidth =
                          (constraints.maxWidth * 0.55).clamp(150.0, 280.0);
                      final double ovalHeight =
                          (constraints.maxHeight * 0.72).clamp(190.0, 360.0);

                      return Center(
                        child: Container(
                          width: ovalWidth,
                          height: ovalHeight,
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: AppTheme.accentAmber,
                              width: 3.5,
                            ),
                            borderRadius: BorderRadius.circular(ovalHeight / 2),
                          ),
                        ),
                      );
                    },
                  ),
                  Positioned(
                    bottom: 14,
                    left: 16,
                    right: 16,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.primaryNavy.withValues(alpha: 0.88),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        _currentStep.instruction,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ),
                  if (hasMultipleCameras)
                    Positioned(
                      top: 12,
                      right: 12,
                      child: Material(
                        color: AppTheme.primaryNavy.withValues(alpha: 0.85),
                        borderRadius: BorderRadius.circular(30),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(30),
                          onTap: _isProcessing ? null : _toggleCamera,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.cameraswitch_rounded,
                                  color: AppTheme.accentAmber,
                                  size: 20,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  _currentDirection == CameraLensDirection.front
                                      ? 'Frontal'
                                      : 'Trasera',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              )
            : const Center(
                child: CircularProgressIndicator(
                  color: AppTheme.accentAmber,
                ),
              ),
      ),
    );
  }

  /// Botón Capturar Ángulo / Guardar Registro
  Widget _buildCaptureButton() {
    final int currentStepNumber = _capturedEmbeddings.length + 1;
    final bool isLastStep =
        currentStepNumber == FaceRegistrationStep.values.length;

    return ElevatedButton.icon(
      style: ElevatedButton.styleFrom(
        backgroundColor: AppTheme.accentAmber,
        foregroundColor: AppTheme.primaryNavy,
        minimumSize: const Size(double.infinity, 58),
      ),
      onPressed:
          (_isProcessing || !_isCameraReady || _selectedEmployee == null)
              ? null
              : _captureAndRegister,
      icon: _isProcessing
          ? const SizedBox(
              height: 22,
              width: 22,
              child: CircularProgressIndicator(
                color: AppTheme.primaryNavy,
                strokeWidth: 2.5,
              ),
            )
          : const Icon(Icons.camera_alt_rounded, size: 26),
      label: Text(
        _isProcessing
            ? 'PROCESANDO ÁNGULO...'
            : isLastStep
                ? 'CAPTURAR 5/5 Y GUARDAR'
                : 'CAPTURAR ÁNGULO $currentStepNumber/5',
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
      ),
    );
  }

  @override
  void dispose() {
    _cameraController?.dispose();
    _faceService.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool hasMultipleCameras = _cameras.length > 1;

    return Scaffold(
      appBar: AppBar(
        title: const Text('REGISTRAR ROSTRO'),
      ),
      body: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final bool isTablet = constraints.maxWidth >= 700;

          if (isTablet) {
            return Padding(
              padding: const EdgeInsets.all(24.0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    flex: 6,
                    child: _buildCameraViewport(hasMultipleCameras),
                  ),
                  const SizedBox(width: 24),
                  Expanded(
                    flex: 5,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildEmployeeSelector(),
                        const SizedBox(height: 16),
                        _buildAngleProgressIndicator(),
                        const Spacer(),
                        _buildCaptureButton(),
                      ],
                    ),
                  ),
                ],
              ),
            );
          }

          return Padding(
            padding: const EdgeInsets.all(20.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildEmployeeSelector(),
                const SizedBox(height: 12),
                _buildAngleProgressIndicator(),
                const SizedBox(height: 12),
                Expanded(
                  child: _buildCameraViewport(hasMultipleCameras),
                ),
                const SizedBox(height: 14),
                _buildCaptureButton(),
              ],
            ),
          );
        },
      ),
    );
  }
}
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

  @override
  void initState() {
    super.initState();
    _initCamera();
    _loadEmployees();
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
    setState(() => _isLoadingEmployees = true);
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
            'El rostro de ${registeredEmployee.idEmpleado} - ${registeredEmployee.name} se guardó correctamente.',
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

    // Si el empleado ya tiene rostro registrado, pedir confirmación antes de sobrescribir
    if (targetEmployee.tieneRostro) {
      final bool shouldOverwrite = await _confirmOverwriteDialog(targetEmployee);
      if (!shouldOverwrite || !mounted) return;
    }

    setState(() => _isProcessing = true);

    try {
      final XFile picture = await _cameraController!.takePicture();
      final File imageFile = File(picture.path);

      final embeddingResult =
          await _faceService.extractEmbeddingFromFile(imageFile);

      if (embeddingResult['success'] != true) {
        if (!mounted) return;
        setState(() => _isProcessing = false);
        _showSnackBar(embeddingResult['message'].toString(), isError: true);
        return;
      }

      final List<double> embedding =
          embeddingResult['embedding'] as List<double>;

      final apiResult = await _employeeService.registerFaceEmbedding(
        userId: targetEmployee.id,
        embedding: embedding,
      );

      if (!mounted) return;
      setState(() => _isProcessing = false);

      if (apiResult['success'] == true) {
        await _showSuccessDialog(targetEmployee);
      } else {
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
                        setState(() => _selectedEmployee = val);
                      },
              ),
      ],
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

  /// Botón Capturar y Guardar
  Widget _buildCaptureButton() {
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
        _isProcessing ? 'PROCESANDO ROSTRO...' : 'CAPTURAR Y REGISTRAR',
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
                const SizedBox(height: 16),
                const Text(
                  '2. Centra el rostro dentro del marco:',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: AppTheme.primaryNavy,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: _buildCameraViewport(hasMultipleCameras),
                ),
                const SizedBox(height: 16),
                _buildCaptureButton(),
              ],
            ),
          );
        },
      ),
    );
  }
}
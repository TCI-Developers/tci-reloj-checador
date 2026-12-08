import 'dart:io';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  bool _isScanning = false;
  bool _isSavingToServer = false;
  bool _isProcessingFrame = false;

  List<EmployeeModel> _employees = <EmployeeModel>[];
  EmployeeModel? _selectedEmployee;

  // Progreso estilo Face ID (3 ángulos automáticos)
  final List<List<double>> _capturedEmbeddings = <List<double>>[];
  int _consecutiveValidFrames = 0;
  static const int _requiredStableFrames = 3;
  String _liveGuidance = 'Selecciona un empleado y presiona Iniciar';
  bool _isCurrentAngleValid = false;

  FaceRegistrationStep get _currentStep =>
      FaceRegistrationStep.values[_capturedEmbeddings.length];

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

    await _stopLiveScan();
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
      imageFormatGroup: Platform.isAndroid
          ? ImageFormatGroup.yuv420
          : ImageFormatGroup.bgra8888,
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
    if (_isScanning || _isSavingToServer || _cameras.length < 2) return;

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
      _resetScanState();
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

  void _resetScanState() {
    _capturedEmbeddings.clear();
    _consecutiveValidFrames = 0;
    _isCurrentAngleValid = false;
    _liveGuidance = 'Presiona "Iniciar registro" y mira a la cámara';
  }

  Future<void> _stopLiveScan() async {
    if (_cameraController != null &&
        _cameraController!.value.isStreamingImages) {
      try {
        await _cameraController!.stopImageStream();
      } catch (_) {}
    }
    if (mounted) {
      setState(() {
        _isScanning = false;
        _isProcessingFrame = false;
      });
    }
  }

  Future<void> _startAutomaticRegistration() async {
    if (_selectedEmployee == null) {
      _showSnackBar('Selecciona un empleado primero', isError: true);
      return;
    }
    if (_cameraController == null || !_cameraController!.value.isInitialized) {
      return;
    }

    final EmployeeModel targetEmployee = _selectedEmployee!;

    if (targetEmployee.tieneRostro) {
      final bool shouldOverwrite = await _confirmOverwriteDialog(targetEmployee);
      if (!shouldOverwrite || !mounted) return;
    }

    setState(() {
      _resetScanState();
      _isScanning = true;
      _liveGuidance = _currentStep.instruction;
    });

    await _cameraController!.startImageStream((CameraImage frame) async {
      if (!_isScanning || _isProcessingFrame || !mounted) return;
      _isProcessingFrame = true;

      try {
        final EmbeddingResult result =
            await _faceService.extractEmbeddingFromCameraImage(
          cameraImage: frame,
          cameraDescription: _cameraController!.description,
          deviceOrientation: _cameraController!.value.deviceOrientation,
          requiredStep: _currentStep,
        );

        if (!mounted || !_isScanning) return;

        if (result['success'] == true) {
          _consecutiveValidFrames++;
          setState(() {
            _isCurrentAngleValid = true;
            _liveGuidance =
                'Mantente quieto... ($_consecutiveValidFrames/$_requiredStableFrames)';
          });

          if (_consecutiveValidFrames >= _requiredStableFrames) {
            final List<double> embedding =
                result['embedding'] as List<double>;
            _capturedEmbeddings.add(embedding);
            _consecutiveValidFrames = 0;
            _isCurrentAngleValid = false;

            await HapticFeedback.mediumImpact();

            if (_capturedEmbeddings.length <
                FaceRegistrationStep.values.length) {
              setState(() {
                _liveGuidance = _currentStep.instruction;
              });
            } else {
              // Se completaron los 3 ángulos automáticamente
              await _stopLiveScan();
              await _saveCapturedEmbeddings(targetEmployee);
            }
          }
        } else {
          _consecutiveValidFrames = 0;
          setState(() {
            _isCurrentAngleValid = false;
            _liveGuidance = result['message'].toString();
          });
        }
      } catch (_) {
        _consecutiveValidFrames = 0;
      } finally {
        _isProcessingFrame = false;
      }
    });
  }

  Future<void> _saveCapturedEmbeddings(EmployeeModel targetEmployee) async {
    setState(() => _isSavingToServer = true);

    try {
      final apiResult = await _employeeService.registerFaceEmbedding(
        userId: targetEmployee.id,
        embeddings: List<List<double>>.from(_capturedEmbeddings),
      );

      if (!mounted) return;
      setState(() => _isSavingToServer = false);

      if (apiResult['success'] == true) {
        await HapticFeedback.heavyImpact();
        _resetScanState();
        await _showSuccessDialog(targetEmployee);
      } else {
        _resetScanState();
        _showSnackBar(apiResult['message'].toString(), isError: true);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSavingToServer = false);
      _resetScanState();
      _showSnackBar('Error al guardar rostro: $e', isError: true);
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
            'El empleado ${employee.idEmpleado} - ${employee.name} ya tiene un rostro registrado.\n\n¿Deseas reemplazarlo con un nuevo escaneo?',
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
                          'SÍ, REEMPLAZAR',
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
            'El rostro de ${registeredEmployee.idEmpleado} - ${registeredEmployee.name} se registró correctamente.',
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

  void _showSnackBar(String message, {required bool isError}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? Colors.red.shade700 : Colors.green.shade700,
      ),
    );
  }

  Widget _buildEmployeeSelector() {
    final bool isBusy = _isScanning || _isSavingToServer;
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
                onChanged: isBusy
                    ? null
                    : (EmployeeModel? val) {
                        setState(() {
                          _selectedEmployee = val;
                          _resetScanState();
                        });
                      },
              ),
      ],
    );
  }

  Widget _buildProgressCard() {
    final int totalSteps = FaceRegistrationStep.values.length;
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
              Icon(
                _isScanning
                    ? Icons.face_retouching_natural_rounded
                    : Icons.info_outline_rounded,
                color: AppTheme.primaryNavy,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _isSavingToServer
                      ? 'Guardando biometría en el servidor...'
                      : _liveGuidance,
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    color: AppTheme.primaryNavy,
                    fontSize: 14,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: List<Widget>.generate(totalSteps, (int index) {
              final bool isDone = index < completed;
              final bool isCurrent = _isScanning && index == completed;
              return Expanded(
                child: Container(
                  height: 7,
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

  Widget _buildCameraViewport(bool hasMultipleCameras) {
    final Color ovalColor = !_isScanning
        ? AppTheme.accentAmber
        : (_isCurrentAngleValid ? Colors.greenAccent : Colors.white);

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
                    builder:
                        (BuildContext context, BoxConstraints constraints) {
                      final double ovalWidth =
                          (constraints.maxWidth * 0.55).clamp(150.0, 280.0);
                      final double ovalHeight =
                          (constraints.maxHeight * 0.72).clamp(190.0, 360.0);

                      return Center(
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          width: ovalWidth,
                          height: ovalHeight,
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: ovalColor,
                              width: _isCurrentAngleValid ? 5.0 : 3.5,
                            ),
                            borderRadius: BorderRadius.circular(ovalHeight / 2),
                          ),
                        ),
                      );
                    },
                  ),
                  if (_isScanning)
                    Positioned(
                      bottom: 14,
                      left: 16,
                      right: 16,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: _isCurrentAngleValid
                              ? Colors.green.shade800.withValues(alpha: 0.92)
                              : AppTheme.primaryNavy.withValues(alpha: 0.90),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          _liveGuidance,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                          ),
                        ),
                      ),
                    ),
                  if (hasMultipleCameras && !_isScanning && !_isSavingToServer)
                    Positioned(
                      top: 12,
                      right: 12,
                      child: Material(
                        color: AppTheme.primaryNavy.withValues(alpha: 0.85),
                        borderRadius: BorderRadius.circular(30),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(30),
                          onTap: _toggleCamera,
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
                  if (_isSavingToServer)
                    Container(
                      color: Colors.black54,
                      child: const Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CircularProgressIndicator(
                              color: AppTheme.accentAmber,
                            ),
                            SizedBox(height: 12),
                            Text(
                              'GUARDANDO REGISTRO...',
                              style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 1.1,
                              ),
                            ),
                          ],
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

  Widget _buildActionButton() {
    if (_isScanning) {
      return OutlinedButton.icon(
        style: OutlinedButton.styleFrom(
          foregroundColor: Colors.red.shade700,
          side: BorderSide(color: Colors.red.shade700, width: 2),
          minimumSize: const Size(double.infinity, 58),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
        onPressed: () async {
          await _stopLiveScan();
          setState(() => _resetScanState());
        },
        icon: const Icon(Icons.stop_circle_outlined, size: 26),
        label: const Text(
          'CANCELAR ESCANEO',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
        ),
      );
    }

    return ElevatedButton.icon(
      style: ElevatedButton.styleFrom(
        backgroundColor: AppTheme.accentAmber,
        foregroundColor: AppTheme.primaryNavy,
        minimumSize: const Size(double.infinity, 58),
      ),
      onPressed:
          (_isSavingToServer || !_isCameraReady || _selectedEmployee == null)
              ? null
              : _startAutomaticRegistration,
      icon: _isSavingToServer
          ? const SizedBox(
              height: 22,
              width: 22,
              child: CircularProgressIndicator(
                color: AppTheme.primaryNavy,
                strokeWidth: 2.5,
              ),
            )
          : const Icon(Icons.face_retouching_natural_rounded, size: 26),
      label: Text(
        _isSavingToServer ? 'GUARDANDO...' : 'INICIAR REGISTRO FACIAL',
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
      ),
    );
  }

  @override
  void dispose() {
    if (_cameraController != null &&
        _cameraController!.value.isStreamingImages) {
      _cameraController!.stopImageStream();
    }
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
                        _buildProgressCard(),
                        const Spacer(),
                        _buildActionButton(),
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
                _buildProgressCard(),
                const SizedBox(height: 12),
                Expanded(
                  child: _buildCameraViewport(hasMultipleCameras),
                ),
                const SizedBox(height: 14),
                _buildActionButton(),
              ],
            ),
          );
        },
      ),
    );
  }
}
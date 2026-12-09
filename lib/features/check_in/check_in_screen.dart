import 'dart:async';
import 'dart:io';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/models/employee_model.dart';
import '../../core/services/employee_service.dart';
import '../../core/services/face_recognition_service.dart';
import '../../core/services/time_security_service.dart';
import '../../core/theme/app_theme.dart';

class CheckInScreen extends StatefulWidget {
  const CheckInScreen({super.key});

  @override
  State<CheckInScreen> createState() => _CheckInScreenState();
}

class _CheckInScreenState extends State<CheckInScreen>
    with WidgetsBindingObserver {
  final EmployeeService _employeeService = EmployeeService();
  final FaceRecognitionService _faceService = FaceRecognitionService();

  CameraController? _cameraController;
  List<CameraDescription> _cameras = <CameraDescription>[];
  CameraLensDirection _currentDirection = CameraLensDirection.front;

  bool _isCameraReady = false;
  bool _isLoadingCache = true;
  bool _isProcessingAttendance = false;
  bool _isProcessingFrame = false;
  bool _isCooldownActive = false;
  bool _isCheckIn = true; // true = ENTRADA (check_in), false = SALIDA (check_out)
  bool _isTimeValid = false;
  bool _isTimeDialogOpen = false;

  int _pendingChecksCount = 0;
  List<EmployeeModel> _registeredEmployees = <EmployeeModel>[];
  Map<String, dynamic>? _feedbackBanner;
  Timer? _bannerTimer;
  Timer? _cooldownTimer;

  // Control de detección continua manos libres
  int _consecutiveValidFrames = 0;
  int _consecutiveUnknownMatches = 0;
  static const int _requiredStableFrames = 2;
  String _liveStatusText = 'Coloca tu rostro dentro del óvalo';
  bool _isFaceAligned = false;

  static const double _strictThreshold = FaceRecognitionService.threshold;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initScreenWithTimeGuard();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _recheckTimeOnResume();
    }
  }

  Future<void> _initScreenWithTimeGuard() async {
    await _initDataAndSync();
    final bool valid = await _ensureValidDeviceClock();
    if (!mounted || !valid) return;
    await _initCamera();
  }

  Future<void> _recheckTimeOnResume() async {
    final bool valid = await _ensureValidDeviceClock();
    if (!mounted) return;
    if (valid && !_isCameraReady) {
      await _initCamera();
    }
  }

  Future<bool> _ensureValidDeviceClock() async {
    final TimeValidationResult timeCheck =
        await TimeSecurityService.validateDeviceClock();

    if (!mounted) return false;

    if (!timeCheck.isValid) {
      setState(() {
        _isTimeValid = false;
        _liveStatusText = 'Reloj del dispositivo no verificado';
      });
      await _stopLiveStream();
      await _showInvalidTimeDialog(
        timeCheck.errorMessage ??
            'Activa la "Fecha y hora automáticas" en Ajustes para poder checar.',
      );
      return false;
    }

    if (!_isTimeValid) {
      setState(() {
        _isTimeValid = true;
        _liveStatusText = 'Coloca tu rostro dentro del óvalo';
      });
    }
    return true;
  }

  Future<void> _showInvalidTimeDialog(String message) async {
    if (_isTimeDialogOpen || !mounted) return;
    _isTimeDialogOpen = true;

    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext ctx) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.access_time_filled_rounded, color: Colors.red),
              SizedBox(width: 8),
              Expanded(child: Text('Hora manual detectada')),
            ],
          ),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.of(ctx).pop();
                _recheckTimeOnResume();
              },
              child: const Text('Ya la activé'),
            ),
            ElevatedButton(
              onPressed: () {
                Navigator.of(ctx).pop();
                TimeSecurityService.openDateSettings();
              },
              child: const Text('Ir a Ajustes'),
            ),
          ],
        ),
      );
    } finally {
      _isTimeDialogOpen = false;
    }
  }

  Future<void> _initDataAndSync() async {
    await _refreshPendingCount();
    final ApiResult syncResult =
        await _employeeService.syncPendingAttendances();
    if (!mounted) return;
    setState(() {
      _pendingChecksCount = (syncResult['remaining'] as int?) ?? 0;
    });
    await _loadEmployeesCache();
  }

  Future<void> _refreshPendingCount() async {
    final int count = await _employeeService.getPendingChecksCount();
    if (!mounted) return;
    setState(() => _pendingChecksCount = count);
  }

  Future<void> _initCamera() async {
    try {
      _cameras = await availableCameras();
      await _faceService.loadModel();
      await _startCameraWithDirection(_currentDirection);
    } catch (e) {
      if (!mounted) return;
      _showFeedbackBanner(
        isSuccess: false,
        title: 'ERROR DE CÁMARA',
        subtitle: 'No se pudo iniciar la cámara: $e',
      );
    }
  }

  Future<void> _stopLiveStream() async {
    if (_cameraController != null &&
        _cameraController!.value.isStreamingImages) {
      try {
        await _cameraController!.stopImageStream();
      } catch (_) {}
    }
    _isProcessingFrame = false;
  }

  Future<void> _startCameraWithDirection(
      CameraLensDirection direction) async {
    if (_cameras.isEmpty) return;

    await _stopLiveStream();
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

    try {
      await controller.setFlashMode(FlashMode.off);
    } catch (_) {}

    if (!mounted) {
      await controller.dispose();
      return;
    }

    setState(() {
      _cameraController = controller;
      _currentDirection = selectedCamera.lensDirection;
      _isCameraReady = true;
    });

    await _startAutoRecognitionStream();
  }

  Future<void> _startAutoRecognitionStream() async {
    if (_cameraController == null ||
        !_cameraController!.value.isInitialized ||
        _cameraController!.value.isStreamingImages) {
      return;
    }

    await _cameraController!.startImageStream((CameraImage frame) async {
      if (!mounted ||
          !_isTimeValid ||
          _isProcessingFrame ||
          _isProcessingAttendance ||
          _isCooldownActive ||
          _isLoadingCache ||
          _registeredEmployees.isEmpty) {
        return;
      }

      _isProcessingFrame = true;

      try {
        final EmbeddingResult result =
            await _faceService.extractEmbeddingFromCameraImage(
          cameraImage: frame,
          cameraDescription: _cameraController!.description,
          deviceOrientation: _cameraController!.value.deviceOrientation,
        );

        if (!mounted || _isProcessingAttendance || _isCooldownActive) return;

        if (result['success'] == true) {
          _consecutiveValidFrames++;
          setState(() {
            _isFaceAligned = true;
            _liveStatusText = 'Identificando...';
          });

          if (_consecutiveValidFrames >= _requiredStableFrames) {
            _consecutiveValidFrames = 0;
            final List<double> capturedEmbedding =
                result['embedding'] as List<double>;
            await _processMatchedFace(capturedEmbedding);
          }
        } else {
          _consecutiveValidFrames = 0;
          _consecutiveUnknownMatches = 0;
          if (_isFaceAligned ||
              _liveStatusText != result['message'].toString()) {
            setState(() {
              _isFaceAligned = false;
              _liveStatusText = result['message'].toString();
            });
          }
        }
      } catch (_) {
        _consecutiveValidFrames = 0;
      } finally {
        _isProcessingFrame = false;
      }
    });
  }

  void _startCooldown({Duration duration = const Duration(seconds: 3)}) {
    _cooldownTimer?.cancel();
    setState(() {
      _isCooldownActive = true;
      _isFaceAligned = false;
      _consecutiveValidFrames = 0;
    });

    _cooldownTimer = Timer(duration, () {
      if (!mounted) return;
      setState(() {
        _isCooldownActive = false;
        _consecutiveUnknownMatches = 0;
        _liveStatusText = 'Coloca tu rostro dentro del óvalo';
      });
    });
  }

  Future<void> _processMatchedFace(List<double> capturedEmbedding) async {
    final bool clockOk = await _ensureValidDeviceClock();
    if (!clockOk || !mounted) return;

    final EmployeeModel? matchedEmployee = _findBestMatch(capturedEmbedding);

    if (matchedEmployee == null) {
      _consecutiveUnknownMatches++;
      if (_consecutiveUnknownMatches >= 3) {
        _consecutiveUnknownMatches = 0;
        await HapticFeedback.vibrate();
        _showFeedbackBanner(
          isSuccess: false,
          title: 'ROSTRO NO RECONOCIDO',
          subtitle:
              'Usuario no registrado en esta sucursal. Acércate e intenta de nuevo.',
        );
        _startCooldown(duration: const Duration(milliseconds: 2500));
      }
      return;
    }

    _consecutiveUnknownMatches = 0;
    setState(() {
      _isProcessingAttendance = true;
      _feedbackBanner = null;
      _liveStatusText = 'Registrando asistencia...';
    });

    try {
      String? liveCoords;
      try {
        liveCoords = await _employeeService.fetchLiveCoordinates();
      } catch (_) {
        liveCoords = null;
      }

      final apiResult = await _employeeService.registerAttendance(
        userId: matchedEmployee.id,
        isCheckIn: _isCheckIn,
        preFetchedCoordinates: liveCoords,
      );

      if (!mounted) return;
      setState(() => _isProcessingAttendance = false);

      if (apiResult['time_invalid'] == true) {
        setState(() => _isTimeValid = false);
        await _showInvalidTimeDialog(apiResult['message'].toString());
        return;
      }

      if (apiResult['success'] == true) {
        await HapticFeedback.mediumImpact();
        final bool isOffline = apiResult['offline'] == true;
        final int syncedPrevious = (apiResult['synced_previous'] as int?) ?? 0;

        if (isOffline) {
          final int pendingTotal = (apiResult['pending_count'] as int?) ?? 1;
          _showFeedbackBanner(
            isSuccess: true,
            isOffline: true,
            title: '${matchedEmployee.idEmpleado} - ${matchedEmployee.name}',
            subtitle:
                '${_isCheckIn ? 'ENTRADA' : 'SALIDA'} GUARDADA OFFLINE • ${apiResult['timestamp']} ($pendingTotal en cola)',
          );
        } else {
          final String extraSync = syncedPrevious > 0
              ? ' (+$syncedPrevious pendientes sincronizadas)'
              : '';
          _showFeedbackBanner(
            isSuccess: true,
            title: '${matchedEmployee.idEmpleado} - ${matchedEmployee.name}',
            subtitle:
                '${_isCheckIn ? 'ENTRADA' : 'SALIDA'} REGISTRADA • ${apiResult['timestamp']}$extraSync',
          );
        }
      } else {
        await HapticFeedback.vibrate();
        _showFeedbackBanner(
          isSuccess: false,
          title: 'NO SE PUDO REGISTRAR CHECADA',
          subtitle: apiResult['message'].toString(),
        );
      }

      await _refreshPendingCount();
      _startCooldown(duration: const Duration(milliseconds: 3500));
    } catch (e) {
      if (!mounted) return;
      setState(() => _isProcessingAttendance = false);
      _showFeedbackBanner(
        isSuccess: false,
        title: 'ERROR INESPERADO',
        subtitle: e.toString(),
      );
      _startCooldown(duration: const Duration(seconds: 3));
    }
  }

  Future<void> _toggleCamera() async {
    if (_isProcessingAttendance || _cameras.length < 2) return;

    final CameraLensDirection nextDirection =
        _currentDirection == CameraLensDirection.front
            ? CameraLensDirection.back
            : CameraLensDirection.front;

    try {
      await _startCameraWithDirection(nextDirection);
    } catch (e) {
      if (!mounted) return;
      _showFeedbackBanner(
        isSuccess: false,
        title: 'ERROR AL CAMBIAR CÁMARA',
        subtitle: e.toString(),
      );
    }
  }

  void _showFeedbackBanner({
    required bool isSuccess,
    required String title,
    required String subtitle,
    bool isOffline = false,
  }) {
    _bannerTimer?.cancel();
    setState(() {
      _feedbackBanner = <String, dynamic>{
        'isSuccess': isSuccess,
        'isOffline': isOffline,
        'title': title,
        'subtitle': subtitle,
      };
    });

    _bannerTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted) return;
      setState(() => _feedbackBanner = null);
    });
  }

  Future<void> _loadEmployeesCache({bool forceRefresh = false}) async {
    setState(() => _isLoadingCache = true);

    int syncedNow = 0;
    int discardedNow = 0;
    int remainingNow = _pendingChecksCount;

    if (forceRefresh) {
      final ApiResult syncResult =
          await _employeeService.syncPendingAttendances();
      syncedNow = (syncResult['synced'] as int?) ?? 0;
      discardedNow = (syncResult['discarded'] as int?) ?? 0;
      remainingNow = (syncResult['remaining'] as int?) ?? 0;
      if (mounted) {
        setState(() => _pendingChecksCount = remainingNow);
      }
    }

    final result = await _employeeService.getEmployeesByBranch(
      forceRefresh: forceRefresh,
    );

    if (!mounted) return;
    setState(() => _isLoadingCache = false);

    if (result['success'] == true) {
      final List<EmployeeModel> all =
          result['employees'] as List<EmployeeModel>;
      final List<EmployeeModel> withFaces = all
          .where((EmployeeModel e) =>
              e.faceEmbeddings != null && e.faceEmbeddings!.isNotEmpty)
          .toList();

      setState(() {
        _registeredEmployees = withFaces;
      });

      if (forceRefresh) {
        final List<String> details = <String>[
          '${withFaces.length} rostros listos',
          if (syncedNow > 0) '$syncedNow pendientes subidas',
          if (discardedNow > 0) '$discardedNow duplicadas descartadas',
        ];
        _showFeedbackBanner(
          isSuccess: true,
          title: 'SINCRONIZACIÓN COMPLETA',
          subtitle: details.join(' • '),
        );
      }
    } else {
      _showFeedbackBanner(
        isSuccess: false,
        title: 'SIN CONEXIÓN AL SERVIDOR',
        subtitle: remainingNow > 0
            ? 'Siguen $remainingNow checada${remainingNow == 1 ? '' : 's'} pendiente${remainingNow == 1 ? '' : 's'} en cola local'
            : result['message'].toString(),
      );
    }
  }

  EmployeeModel? _findBestMatch(List<double> capturedEmbedding) {
    EmployeeModel? bestMatch;
    double lowestDistance = double.infinity;
    double secondLowestDistance = double.infinity;

    for (final EmployeeModel emp in _registeredEmployees) {
      if (emp.faceEmbeddings == null || emp.faceEmbeddings!.isEmpty) continue;

      final double distance = _faceService.calculateMinDistance(
        capturedEmbedding,
        emp.faceEmbeddings!,
      );

      if (distance < lowestDistance) {
        secondLowestDistance = lowestDistance;
        lowestDistance = distance;
        bestMatch = emp;
      } else if (distance < secondLowestDistance) {
        secondLowestDistance = distance;
      }
    }

    debugPrint(
      '[TimeGate] Mejor match: ${bestMatch?.name ?? "ninguno"} | distancia: ${lowestDistance.toStringAsFixed(4)} (umbral: $_strictThreshold)',
    );

    if (bestMatch != null && lowestDistance <= _strictThreshold) {
      if (_registeredEmployees.length > 1 &&
          (secondLowestDistance - lowestDistance) < 0.08) {
        return null;
      }
      return bestMatch;
    }
    return null;
  }

  Color _getOvalBorderColor() {
    if (_isProcessingAttendance) return Colors.white;
    if (_feedbackBanner != null) {
      if (_feedbackBanner!['isOffline'] == true) return Colors.amberAccent;
      return _feedbackBanner!['isSuccess'] == true
          ? Colors.greenAccent
          : Colors.redAccent;
    }
    if (_isFaceAligned) return Colors.greenAccent;
    return AppTheme.accentAmber;
  }

  Widget _buildModeAndCacheHeader() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: _ModeButton(
                label: 'ENTRADA',
                icon: Icons.login_rounded,
                isSelected: _isCheckIn,
                onTap: _isProcessingAttendance
                    ? null
                    : () => setState(() => _isCheckIn = true),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _ModeButton(
                label: 'SALIDA',
                icon: Icons.logout_rounded,
                isSelected: !_isCheckIn,
                onTap: _isProcessingAttendance
                    ? null
                    : () => setState(() => _isCheckIn = false),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                _isLoadingCache
                    ? 'Cargando base biométrica...'
                    : 'Rostros activos: ${_registeredEmployees.length}',
                style: const TextStyle(
                  fontSize: 13,
                  color: AppTheme.textMuted,
                  fontWeight: FontWeight.w600,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (_pendingChecksCount > 0)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.amber.shade100,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.amber.shade700),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.cloud_off_rounded,
                        size: 14, color: Colors.amber.shade900),
                    const SizedBox(width: 4),
                    Text(
                      '$_pendingChecksCount pendiente${_pendingChecksCount == 1 ? '' : 's'}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: Colors.amber.shade900,
                      ),
                    ),
                  ],
                ),
              ),
            if (_isLoadingCache)
              const Padding(
                padding: EdgeInsets.only(left: 8),
                child: SizedBox(
                  height: 14,
                  width: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildCameraViewport(bool hasMultipleCameras) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: Container(
        color: AppTheme.primaryNavy,
        child: !_isTimeValid
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24.0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.access_time_filled_rounded,
                        color: AppTheme.accentAmber,
                        size: 52,
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'RELOJ NO VERIFICADO',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'Activa la fecha y hora automáticas en Ajustes para habilitar la cámara.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 16),
                      ElevatedButton.icon(
                        onPressed: () => TimeSecurityService.openDateSettings(),
                        icon: const Icon(Icons.settings_rounded),
                        label: const Text('Abrir Ajustes'),
                      ),
                    ],
                  ),
                ),
              )
            : (_isCameraReady && _cameraController != null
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
                              (constraints.maxHeight * 0.72)
                                  .clamp(190.0, 360.0);

                          return Center(
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 220),
                              width: ovalWidth,
                              height: ovalHeight,
                              decoration: BoxDecoration(
                                border: Border.all(
                                  color: _getOvalBorderColor(),
                                  width: _isFaceAligned ? 5.0 : 4.0,
                                ),
                                borderRadius:
                                    BorderRadius.circular(ovalHeight / 2),
                              ),
                            ),
                          );
                        },
                      ),
                      if (!_isProcessingAttendance)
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
                              color: _isFaceAligned
                                  ? Colors.green.shade800.withValues(alpha: 0.92)
                                  : AppTheme.primaryNavy.withValues(alpha: 0.88),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              _registeredEmployees.isEmpty && !_isLoadingCache
                                  ? 'Sin rostros registrados en esta sucursal'
                                  : (_isCooldownActive
                                      ? 'Listo para el siguiente empleado...'
                                      : _liveStatusText),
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
                              onTap: _isProcessingAttendance
                                  ? null
                                  : _toggleCamera,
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
                                      _currentDirection ==
                                              CameraLensDirection.front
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
                      if (_isProcessingAttendance)
                        Container(
                          color: Colors.black45,
                          child: const Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                CircularProgressIndicator(
                                  color: AppTheme.accentAmber,
                                ),
                                SizedBox(height: 12),
                                Text(
                                  'REGISTRANDO ASISTENCIA...',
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
                  )),
      ),
    );
  }

  Widget _buildFeedbackStatus(bool hasSuccessBanner) {
    if (_feedbackBanner != null) {
      final bool isOfflineBanner = _feedbackBanner!['isOffline'] == true;

      final Color bgColor = isOfflineBanner
          ? Colors.amber.shade50
          : (hasSuccessBanner ? Colors.green.shade50 : Colors.red.shade50);
      final Color borderColor = isOfflineBanner
          ? Colors.amber.shade700
          : (hasSuccessBanner ? Colors.green.shade600 : Colors.red.shade600);
      final Color titleColor = isOfflineBanner
          ? Colors.amber.shade900
          : (hasSuccessBanner ? Colors.green.shade900 : Colors.red.shade900);
      final Color subColor = isOfflineBanner
          ? Colors.amber.shade900
          : (hasSuccessBanner ? Colors.green.shade800 : Colors.red.shade800);
      final IconData bannerIcon = isOfflineBanner
          ? Icons.cloud_upload_rounded
          : (hasSuccessBanner
              ? Icons.check_circle_rounded
              : Icons.error_rounded);

      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: borderColor,
            width: 2,
          ),
        ),
        child: Row(
          children: [
            Icon(
              bannerIcon,
              color: borderColor,
              size: 34,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _feedbackBanner!['title'].toString(),
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 15,
                      color: titleColor,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    _feedbackBanner!['subtitle'].toString(),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: subColor,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: AppTheme.primaryNavy.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: AppTheme.primaryNavy.withValues(alpha: 0.15),
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(
            Icons.face_retouching_natural_rounded,
            color: AppTheme.primaryNavy,
            size: 22,
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              'DETECCIÓN AUTOMÁTICA DE ${_isCheckIn ? 'ENTRADA' : 'SALIDA'} ACTIVA',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: AppTheme.primaryNavy,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _bannerTimer?.cancel();
    _cooldownTimer?.cancel();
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
    final bool hasSuccessBanner =
        _feedbackBanner != null && _feedbackBanner!['isSuccess'] == true;
    final bool hasMultipleCameras = _cameras.length > 1;

    return Scaffold(
      appBar: AppBar(
        title: const Text('CHECADA FACIAL'),
        actions: [
          IconButton(
            tooltip: 'Sincronizar checadas pendientes y rostros',
            onPressed: _isLoadingCache || _isProcessingAttendance
                ? null
                : () async {
                    await _loadEmployeesCache(forceRefresh: true);
                    await _recheckTimeOnResume();
                  },
            icon: const Icon(Icons.sync_rounded),
          ),
        ],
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
                        _buildModeAndCacheHeader(),
                        const Spacer(),
                        _buildFeedbackStatus(hasSuccessBanner),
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
                _buildModeAndCacheHeader(),
                const SizedBox(height: 12),
                Expanded(
                  child: _buildCameraViewport(hasMultipleCameras),
                ),
                const SizedBox(height: 14),
                _buildFeedbackStatus(hasSuccessBanner),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _ModeButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool isSelected;
  final VoidCallback? onTap;

  const _ModeButton({
    required this.label,
    required this.icon,
    required this.isSelected,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 14),
        decoration: BoxDecoration(
          color: isSelected ? AppTheme.primaryNavy : Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? AppTheme.primaryNavy : Colors.grey.shade300,
            width: 1.5,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 20,
              color: isSelected ? AppTheme.accentAmber : AppTheme.textMuted,
            ),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 14,
                color: isSelected ? Colors.white : AppTheme.primaryNavy,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
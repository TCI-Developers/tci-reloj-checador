import 'dart:async';
import 'dart:io';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import '../../core/models/employee_model.dart';
import '../../core/services/employee_service.dart';
import '../../core/services/face_recognition_service.dart';
import '../../core/theme/app_theme.dart';

class CheckInScreen extends StatefulWidget {
  const CheckInScreen({super.key});

  @override
  State<CheckInScreen> createState() => _CheckInScreenState();
}

class _CheckInScreenState extends State<CheckInScreen> {
  final EmployeeService _employeeService = EmployeeService();
  final FaceRecognitionService _faceService = FaceRecognitionService();

  CameraController? _cameraController;
  List<CameraDescription> _cameras = <CameraDescription>[];
  CameraLensDirection _currentDirection = CameraLensDirection.front;

  bool _isCameraReady = false;
  bool _isLoadingCache = true;
  bool _isProcessing = false;
  bool _isCheckIn = true; // true = ENTRADA (check_in), false = SALIDA (check_out)

  int _pendingChecksCount = 0;
  List<EmployeeModel> _registeredEmployees = <EmployeeModel>[];
  Map<String, dynamic>? _feedbackBanner;
  Timer? _bannerTimer;

  // Umbral estricto para MobileFaceNet (L2): < 0.58 misma persona, > 0.65 persona distinta
  static const double _strictThreshold = 0.62;

  @override
  void initState() {
    super.initState();
    _initCamera();
    _initDataAndSync();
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
              e.faceEmbedding != null && e.faceEmbedding!.isNotEmpty)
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
      if (emp.faceEmbedding == null || emp.faceEmbedding!.isEmpty) continue;

      final double distance = _faceService.calculateDistance(
        capturedEmbedding,
        emp.faceEmbedding!,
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

  Future<void> _captureAndCheck() async {
    if (_registeredEmployees.isEmpty) {
      _showFeedbackBanner(
        isSuccess: false,
        title: 'SIN EMPLEADOS REGISTRADOS',
        subtitle: 'Registra rostros o presiona el botón de sincronizar arriba.',
      );
      return;
    }
    if (_cameraController == null || !_cameraController!.value.isInitialized) {
      return;
    }

    _bannerTimer?.cancel();
    setState(() {
      _isProcessing = true;
      _feedbackBanner = null;
    });

    final Future<String?> liveCoordsFuture = _employeeService
        .fetchLiveCoordinates()
        .then<String?>((String value) => value)
        .catchError((_) => null);

    try {
      final XFile picture = await _cameraController!.takePicture();
      final File imageFile = File(picture.path);

      final embeddingResult =
          await _faceService.extractEmbeddingFromFile(imageFile);

      if (embeddingResult['success'] != true) {
        if (!mounted) return;
        setState(() => _isProcessing = false);
        _showFeedbackBanner(
          isSuccess: false,
          title: 'NO SE DETECTÓ ROSTRO',
          subtitle: embeddingResult['message'].toString(),
        );
        return;
      }

      final List<double> capturedEmbedding =
          embeddingResult['embedding'] as List<double>;

      final EmployeeModel? matchedEmployee = _findBestMatch(capturedEmbedding);

      if (matchedEmployee == null) {
        if (!mounted) return;
        setState(() => _isProcessing = false);
        _showFeedbackBanner(
          isSuccess: false,
          title: 'ROSTRO NO RECONOCIDO',
          subtitle:
              'Usuario no registrado en esta sucursal. Acércate e intenta de nuevo.',
        );
        return;
      }

      final String? preFetchedCoords = await liveCoordsFuture;

      final apiResult = await _employeeService.registerAttendance(
        userId: matchedEmployee.id,
        isCheckIn: _isCheckIn,
        preFetchedCoordinates: preFetchedCoords,
      );

      if (!mounted) return;
      setState(() => _isProcessing = false);

      if (apiResult['success'] == true) {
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
        _showFeedbackBanner(
          isSuccess: false,
          title: 'NO SE PUDO REGISTRAR CHECADA',
          subtitle: apiResult['message'].toString(),
        );
      }

      await _refreshPendingCount();
    } catch (e) {
      if (!mounted) return;
      setState(() => _isProcessing = false);
      _showFeedbackBanner(
        isSuccess: false,
        title: 'ERROR INESPERADO',
        subtitle: e.toString(),
      );
    }
  }

  Color _getOvalBorderColor() {
    if (_isProcessing) return Colors.white;
    if (_feedbackBanner != null) {
      if (_feedbackBanner!['isOffline'] == true) return Colors.amberAccent;
      return _feedbackBanner!['isSuccess'] == true
          ? Colors.greenAccent
          : Colors.redAccent;
    }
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
                onTap: _isProcessing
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
                onTap: _isProcessing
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
                          duration: const Duration(milliseconds: 250),
                          width: ovalWidth,
                          height: ovalHeight,
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: _getOvalBorderColor(),
                              width: 4.0,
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
                  if (_isProcessing)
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
                              'IDENTIFICANDO ROSTRO...',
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

  Widget _buildFeedbackAndActionButton(bool hasSuccessBanner) {
    final bool isOfflineBanner =
        _feedbackBanner != null && _feedbackBanner!['isOffline'] == true;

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
        : (hasSuccessBanner ? Icons.check_circle_rounded : Icons.error_rounded);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_feedbackBanner != null) ...[
          Container(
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
          ),
          const SizedBox(height: 16),
        ],
        ElevatedButton.icon(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppTheme.accentAmber,
            foregroundColor: AppTheme.primaryNavy,
            minimumSize: const Size(double.infinity, 58),
          ),
          onPressed: (_isProcessing || !_isCameraReady || _isLoadingCache)
              ? null
              : _captureAndCheck,
          icon: _isProcessing
              ? const SizedBox(
                  height: 22,
                  width: 22,
                  child: CircularProgressIndicator(
                    color: AppTheme.primaryNavy,
                    strokeWidth: 2.5,
                  ),
                )
              : const Icon(Icons.face_retouching_natural, size: 26),
          label: Text(
            _isProcessing
                ? 'VERIFICANDO...'
                : 'CHECAR ${_isCheckIn ? 'ENTRADA' : 'SALIDA'}',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
          ),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _bannerTimer?.cancel();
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
            onPressed: _isLoadingCache || _isProcessing
                ? null
                : () => _loadEmployeesCache(forceRefresh: true),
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
                        _buildFeedbackAndActionButton(hasSuccessBanner),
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
                _buildFeedbackAndActionButton(hasSuccessBanner),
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
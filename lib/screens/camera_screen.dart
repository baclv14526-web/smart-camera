// Import các thư viện cần thiết
import 'dart:async'; // Xử lý async/await và Timer
import 'dart:io'; // Xử lý file và directory
import 'dart:ui' as ui; // Xử lý ảnh và canvas
import 'package:flutter/foundation.dart'; // Isolate compute() để encode ảnh trên background thread
import 'package:flutter/material.dart'; // UI Flutter
import 'package:flutter/services.dart'; // HapticFeedback và system services
import 'package:camera/camera.dart'; // Camera Flutter
import 'package:path_provider/path_provider.dart'; // Lấy đường dẫn thư mục hệ thống
import 'package:path/path.dart' as path; // Xử lý đường dẫn file
import 'package:permission_handler/permission_handler.dart'; // Yêu cầu quyền truy cập
import 'package:wakelock_plus/wakelock_plus.dart'; // Giữ màn hình không tắt
import '../widgets/timer_selector.dart'; // Widget chọn timer
import '../widgets/quality_selector.dart'; // Widget chọn chất lượng
import '../widgets/storage_selector.dart'; // Widget chọn bộ nhớ
import '../widgets/storage_status_popup.dart'; // Popup thông báo dung lượng bộ nhớ hiện đại
import '../widgets/timestamp_selector.dart'; // Widget chọn timestamp
import '../widgets/gps_watermark_selector.dart'; // Widget chọn GPS watermark
import '../widgets/auto_enhance_selector.dart'; // Widget chọn Tự động cân bằng màu & ánh sáng
import '../widgets/hdr_selector.dart'; // Widget chọn HDR
import '../widgets/filter_selector.dart'; // Widget chọn filter
import '../widgets/stabilization_selector.dart'; // Widget chọn chống rung
import '../widgets/zoom_selector.dart'; // Widget chọn zoom
import '../widgets/capture_sound_selector.dart'; // Widget âm thanh chụp/quay
import '../services/capture_sound_service.dart'; // Phát tiếng tách tách / mp3
import 'package:shared_preferences/shared_preferences.dart'; // Lưu trữ cấu hình người dùng
import 'preview_screen.dart'; // Màn hình xem ảnh/video
// ─── EXIF METADATA IMPORTS ───────────────────────────────────────────────────
import 'package:native_exif/native_exif.dart'; // Ghi EXIF metadata vào file JPEG
import 'package:geolocator/geolocator.dart'; // Lấy tọa độ GPS để nhúng vào EXIF
import 'package:image/image.dart' as img; // Encode JPEG (thay thế PNG) để hỗ trợ EXIF

// Enum chế độ camera: chụp ảnh hoặc quay video
enum CameraMode { photo, video }

// Widget chính của màn hình camera
class CameraScreen extends StatefulWidget {
  final List<CameraDescription> cameras; // Danh sách camera có sẵn trên thiết bị
  const CameraScreen({super.key, required this.cameras});

  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

// State của màn hình camera, theo dõi lifecycle của app
class _CameraScreenState extends State<CameraScreen>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  // ── Controller & Camera ──────────────────────────────────────────────────────────────
  CameraController? _controller; // Controller điều khiển camera
  int _cameraIndex = 0; // Index của camera đang dùng (0: sau, 1: trước)
  ResolutionPreset _resolution = ResolutionPreset.veryHigh; // Chất lượng camera

  // ── Chế độ hoạt động ────────────────────────────────────────────────────────────────────
  CameraMode _mode = CameraMode.photo; // Chế độ: chụp ảnh hoặc quay video

  // ── Zoom (0.5x, 1x, 2x, 4x, 10x - Mặc định 1x) ──────────────────────────────
  double _currentZoom = 1.0; // Mức zoom hiện tại
  double _minAvailableZoom = 1.0; // Zoom tối thiểu do hardware hỗ trợ
  double _maxAvailableZoom = 10.0; // Zoom tối đa (giới hạn ở 10x)
  double _baseScale = 1.0; // Scale cơ bản cho gesture pinch zoom

  // ── Timer chụp ảnh ─────────────────────────────────────────────────────────────
  final List<String> _photoTimerOptions = ['Tắt', '3s', '5s', '10s', '15s']; // Các tùy chọn timer
  String _selectedPhotoTimer = 'Tắt'; // Timer đang chọn
  Timer? _photoCountdownTimer; // Timer đếm ngược
  int _photoCountdown = 0; // Số giây đếm ngược
  bool _isPhotoCountingDown = false; // Đang đếm ngược hay không

  // ── Chụp liên tiếp (Burst mode) ──────────────────────────────────────────────
  final List<int> _burstOptions = [0, 3, 5, 7, 9, 15]; // Số tấm chụp liên tiếp (0 = tắt)
  int _burstCount = 0; // Số tấm đã chọn (0 = tắt)
  bool _isBursting = false; // Đang chụp liên tiếp hay không
  int _burstProgress = 0; // Số tấm đã chụp trong burst hiện tại
  int _burstTotal = 0;    // Tổng số tấm cần chụp trong burst hiện tại

  // ── Tự động chụp theo khoảng (20 giây × 15 tấm / 5 phút) ──────────────────
  static const int _autoIntervalSeconds = 20; // Khoảng cách giữa các tấm
  static const int _autoIntervalPhotoCount = 15; // Số tấm trong 5 phút
  bool _autoIntervalEnabled = false; // Bật kiểu chụp tự động trong cài đặt
  bool _isAutoIntervalCapturing = false; // Đang chạy phiên tự động
  int _autoIntervalProgress = 0; // Số tấm đã chụp trong phiên
  Timer? _autoIntervalWaitTimer; // Timer chờ đến mốc 20 giây tiếp theo
  Completer<void>? _autoIntervalWait; // Hoàn tất sớm khi người dùng dừng phiên

  // ── Tự động chụp ảnh / quay video liên hoàn (10s chờ -> 10 ảnh hoặc 2 phút video -> lặp lại) ──
  static const int _autoCycleDelaySeconds = 10; // Thời gian đếm ngược trước khi bắt đầu & giữa các chu kỳ
  static const int _autoCyclePhotoCount = 10;   // Số ảnh chụp liên tiếp mỗi chu kỳ
  static const int _autoCycleVideoSeconds = 120; // Thời lượng quay video mỗi chu kỳ (2 phút)
  bool _autoCycleEnabled = false;       // Nút gạt bật/tắt trong Cài đặt
  bool _isAutoCycleCountingDown = false; // Đang đếm ngược 10 giây
  int _autoCycleCountdown = 0;          // Số giây đếm ngược còn lại
  bool _isAutoCycleRunning = false;     // Đang thực hiện chụp 10 ảnh hoặc quay 2 phút
  Timer? _autoCycleTimer;               // Timer đếm ngược 10 giây
  Timer? _autoCycleVideoStopTimer;      // Timer dừng quay video sau 2 phút

  // ── Thời lượng quay video ───────────────────────────────────────────────────────────
  final List<String> _videoDurationOptions = [
    'Tắt', '15s', '30s', '1 phút', '3 phút', '5 phút', '10 phút',
  ];
  String _selectedVideoDuration = 'Tắt'; // Thời lượng tự động dừng quay

  // ── Trạng thái quay video ──────────────────────────────────────────────────────────
  bool _isRecording = false; // Đang quay video hay không
  int _recordingElapsed = 0; // Số giây đã quay
  Timer? _recordingTimer; // Timer đếm thời gian quay
  Timer? _autoStopTimer; // Timer tự động dừng quay

  // ── Trạng thái UI ─────────────────────────────────────────────────────────────────
  bool _isInitializing = true; // Đang khởi tạo camera hay không
  String? _cameraError; // Thông báo lỗi phần cứng / khởi tạo camera khi không hiển thị được preview
  bool _showSettings = false; // Hiển thị panel cài đặt hay không
  bool _showGrid = false; // Hiển thị lưới 9 ô hay không
  bool _showFilterBar = false; // Hiển thị thanh filter hay không
  bool _isTakingPhoto = false; // Đang chụp ảnh hay không
  String? _lastSavedPath; // Đường dẫn file ảnh/video gần nhất
  bool _lastSavedIsVideo = false; // File gần nhất là video hay ảnh

  // ── Filter màu & Làm đẹp ───────────────────────────────────────────────────
  CameraFilter _selectedFilter = CameraFilter.none; // Filter đang chọn

  // ── Chống rung (OIS / EIS / Super Steady) ───────────────────────────
  StabilizationMode _stabilizationMode = StabilizationMode.standard; // Chế độ chống rung

  // ── Vị trí lưu file ──────────────────────────────────────────────────────────
  StorageLocation _storageLocation = StorageLocation.phone; // Lưu vào điện thoại hay SD card
  bool _sdcardAvailable = false; // Có thẻ SD hay không
  String? _sdcardAppPath; // Đường dẫn app trên SD card
  String? _sdcardRootPath; // Đường dẫn gốc SD card
  String? _cachedPhotoSaveDir; // Cache đường dẫn lưu ảnh để tăng tốc độ chụp burst
  String? _cachedVideoSaveDir; // Cache đường dẫn lưu video
  bool _storageCheckedOnStartup = false; // Đảm bảo chỉ kiểm tra & thông báo dung lượng 1 lần khi mở app

  /// Xóa cache đường dẫn lưu file khi đổi cấu hình lưu trữ
  void _clearSaveDirCache() {
    _cachedPhotoSaveDir = null;
    _cachedVideoSaveDir = null;
  }

  // ── Timestamp & GPS watermark ────────────────────────────────────────────────
  bool _showTimestamp = true; // Hiển thị timestamp trên ảnh hay không
  bool _showGpsWatermark = true; // Hiển thị tọa độ GPS trên ảnh hay không (phía trên timestamp, không nền)

  // ── Tự động tối ưu màu sắc & ánh sáng (Auto Enhance AI) ────────────────────
  bool _autoEnhance = true; // Tự động cân bằng màu sắc & ánh sáng đẹp nhất cho camera trước & sau

  /// Ma trận màu tối ưu ánh sáng & màu sắc cho Camera sau (Phong cảnh, chân dung ngoại cảnh, vật thể)
  /// - Cân bằng phơi sáng & mở rộng dải tương phản nhẹ
  /// - Tăng độ rực màu tự nhiên (vibrance: tăng nhẹ kênh màu để ảnh trong trẻo, không bị ám vàng/xám)
  /// - Tăng nhẹ độ sáng shadow để chi tiết vùng tối rõ nét hơn
  static const List<double> _rearAutoEnhanceMatrix = <double>[
    1.08, -0.02, -0.01, 0.0, 4.0,  // Red: Tăng độ tương phản & độ sâu
    -0.01, 1.08, -0.01, 0.0, 4.0,  // Green: Cân bằng màu lá cây/thiên nhiên tươi tắn
    -0.01, -0.01, 1.10, 0.0, 6.0,  // Blue: Bầu trời & nước trong xanh hơn
    0.0,   0.0,   0.0,  1.0, 0.0,  // Alpha
  ];

  /// Ma trận màu tối ưu ánh sáng & màu sắc cho Camera trước (Selfie / Chân dung tự sướng)
  /// - Làm sáng nhẹ tông da tự nhiên, xóa bỏ vùng tối dưới mắt/khuất sáng (+10 level sáng)
  /// - Bổ sung sắc hồng đào nhẹ nhàng (rosy warm skin tone) giúp khuôn mặt rạng rỡ, hồng hào
  /// - Giảm độ gắt vùng cháy sáng để khuôn mặt mềm mại, mịn màng hơn
  static const List<double> _frontAutoEnhanceMatrix = <double>[
    1.06, 0.01, 0.01, 0.0, 10.0,  // Red: Tông hồng hào rạng rỡ
    0.01, 1.04, 0.01, 0.0, 8.0,   // Green: Tự nhiên, sáng sủa
    0.01, 0.01, 1.02, 0.0, 10.0,  // Blue: Trắng sáng nhẹ, không bị vàng vọt
    0.0,  0.0,  0.0,  1.0, 0.0,   // Alpha
  ];

  /// Lấy ma trận Auto Enhance tương ứng với camera trước hoặc sau
  List<double> get _currentAutoEnhanceMatrix =>
      _isFrontCamera ? _frontAutoEnhanceMatrix : _rearAutoEnhanceMatrix;

  // ── Chế độ HDR ─────────────────────────────────────────────────────────────────
  HdrMode _hdrMode = HdrMode.auto; // Chế độ HDR (tắt, bật, auto)

  // ── Lật ảnh selfie (camera trước) ─────────────────────────────────────
  /// Lật ảnh ngang khi dùng camera trước. Mặc định tắt khi chụp bằng camera trước.
  bool _mirrorFrontCamera = false;

  // ── Âm thanh chụp ảnh / bắt đầu quay ─────────────────────────────────
  final CaptureSoundService _captureSound = CaptureSoundService.instance;

  // Helper: Kiểm tra camera hiện tại có phải camera trước (selfie) không?
  bool get _isFrontCamera =>
      widget.cameras.isNotEmpty &&
      _cameraIndex < widget.cameras.length &&
      widget.cameras[_cameraIndex].lensDirection == CameraLensDirection.front;

  // ── Flash ────────────────────────────────────────────────────────────────────
  FlashMode _flashMode = FlashMode.off; // Chế độ flash (tắt, auto, luôn, torch)

  // ── Device info cho EXIF ───────────────────────────────────────────────────
  String _deviceManufacturer = Platform.isAndroid ? 'Android' : 'Apple';
  String _deviceModel = 'Camera';

  Future<void> _fetchDeviceInfo() async {
    if (!Platform.isAndroid) return;
    try {
      final info = await _mediaScannerChannel.invokeMapMethod<String, dynamic>('getDeviceInfo');
      if (info != null) {
        final manu = (info['manufacturer'] ?? info['brand'] ?? 'Android').toString();
        final mdl = (info['model'] ?? info['device'] ?? 'Device').toString();
        _deviceManufacturer = manu[0].toUpperCase() + manu.substring(1);
        _deviceModel = mdl;
        debugPrint('EXIF Device Info fetched: Make=$_deviceManufacturer, Model=$_deviceModel');
      }
    } catch (e) {
      debugPrint('getDeviceInfo error: $e');
    }
  }

  // ── EXIF / GPS ───────────────────────────────────────────────────────────────
  // Tọa độ vị trí gần nhất để ghi vào EXIF khi chụp ảnh (null nếu chưa sẵn sàng)
  Position? _lastGpsPosition;
  // Cờ cho biết dịch vụ vị trí có được bật và có quyền không
  bool _gpsEnabled = false;
  // Stream subscription theo dõi vị trí liên tục (GPS / Mạng / WiFi)
  StreamSubscription<Position>? _gpsSubscription;
  // Nguồn xác định vị trí: 'GPS', 'NETWORK', 'WIFI' (dùng ghi vào GPSProcessingMethod EXIF)
  String _locationProvider = 'GPS';

  // ── Tap to Focus & Exposure Ring ───────────────────────────────────────────────
  Offset? _focusPointScreen; // Tọa độ pixel trên màn hình để vẽ focus ring
  late AnimationController _focusAnimController; // Controller điều khiển hiệu ứng scale & fade
  late Animation<double> _focusScaleAnim;
  late Animation<double> _focusOpacityAnim;
  Timer? _focusHideTimer; // Timer ẩn vòng tròn lấy nét sau 1.5s

  Future<void>? _prefsLoadedFuture; // Đảm bảo tải xong cấu hình trước khi khởi tạo camera
  Timer? _zoomSaveTimer; // Debounce lưu mức zoom khi người dùng pinch zoom

  // ── Lifecycle methods ────────────────────────────────────────────────────────────────────
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this); // Đăng ký observer để theo dõi lifecycle
    
    // Khởi tạo AnimationController cho Focus Ring
    _focusAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );
    _focusScaleAnim = Tween<double>(begin: 1.5, end: 1.0).animate(
      CurvedAnimation(parent: _focusAnimController, curve: Curves.easeOutBack),
    );
    _focusOpacityAnim = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _focusAnimController, curve: Curves.easeIn),
    );

    _captureSound.init().then((_) {
      if (mounted) setState(() {});
    });
    _fetchDeviceInfo(); // Lấy thông tin thiết bị thực tế để ghi Make & Model vào EXIF
    _prefsLoadedFuture = _loadSavedPreferences(); // Khôi phục các cài đặt đã lưu của người dùng
    _requestPermissions(); // Yêu cầu quyền truy cập camera, microphone, storage
    // Khởi động GPS stream sau khi đã xin quyền location (gọi sau _requestPermissions)
    // _initGps() sẽ được gọi bên trong _requestPermissions() sau khi có đủ quyền
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Xử lý khi app chuyển trạng thái (background/foreground)
    if (_controller == null || !_controller!.value.isInitialized) return;
    if (state == AppLifecycleState.inactive) {
      _stopAutoIntervalCapture();
      _pauseAutoCycle();
      _controller?.dispose(); // Khi app vào background, giải phóng camera
    } else if (state == AppLifecycleState.resumed) {
      _initCamera(); // Khi app trở lại foreground, khởi tạo lại camera
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this); // Hủy đăng ký observer
    _photoCountdownTimer?.cancel(); // Hủy timer đếm ngược
    _autoIntervalWaitTimer?.cancel();
    _autoCycleTimer?.cancel();
    _autoCycleVideoStopTimer?.cancel();
    _zoomSaveTimer?.cancel();
    _recordingTimer?.cancel(); // Hủy timer đếm thời gian quay
    _autoStopTimer?.cancel(); // Hủy timer tự động dừng
    _focusHideTimer?.cancel(); // Hủy timer focus ring
    _focusAnimController.dispose(); // Giải phóng animation controller
    _controller?.dispose(); // Giải phóng camera controller
    WakelockPlus.disable(); // Tắt chế độ giữ màn hình
    // Hủy GPS stream subscription để tránh memory leak
    _gpsSubscription?.cancel();
    super.dispose();
  }

  // ── Khôi phục & Lưu cài đặt người dùng (SharedPreferences) ───────────────────
  Future<void> _loadSavedPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      setState(() {
        // Filter
        final filterIdx = prefs.getInt('pref_selected_filter');
        if (filterIdx != null && filterIdx >= 0 && filterIdx < CameraFilter.values.length) {
          _selectedFilter = CameraFilter.values[filterIdx];
        }
        // Stabilization
        final stabIdx = prefs.getInt('pref_stabilization_mode');
        if (stabIdx != null && stabIdx >= 0 && stabIdx < StabilizationMode.values.length) {
          _stabilizationMode = StabilizationMode.values[stabIdx];
        }
        // HDR
        final hdrIdx = prefs.getInt('pref_hdr_mode');
        if (hdrIdx != null && hdrIdx >= 0 && hdrIdx < HdrMode.values.length) {
          _hdrMode = HdrMode.values[hdrIdx];
        }
        // Grid
        _showGrid = prefs.getBool('pref_show_grid') ?? _showGrid;
        // Timestamp
        _showTimestamp = prefs.getBool('pref_show_timestamp') ?? _showTimestamp;
        // GPS Watermark
        _showGpsWatermark = prefs.getBool('pref_show_gps_watermark') ?? _showGpsWatermark;
        // Auto Enhance AI
        _autoEnhance = prefs.getBool('pref_auto_enhance') ?? _autoEnhance;
        // Mirror Front Camera
        _mirrorFrontCamera = prefs.getBool('pref_mirror_front_camera') ?? _mirrorFrontCamera;
        // Photo Timer
        _selectedPhotoTimer = prefs.getString('pref_photo_timer') ?? _selectedPhotoTimer;
        // Video Duration
        _selectedVideoDuration = prefs.getString('pref_video_duration') ?? _selectedVideoDuration;
        // Storage Location
        final storageIdx = prefs.getInt('pref_storage_location');
        if (storageIdx != null && storageIdx >= 0 && storageIdx < StorageLocation.values.length) {
          _storageLocation = StorageLocation.values[storageIdx];
        }
        // Burst Count
        _burstCount = prefs.getInt('pref_burst_count') ?? _burstCount;
        // Auto Interval
        _autoIntervalEnabled = prefs.getBool('pref_auto_interval') ?? _autoIntervalEnabled;
        // Chế độ tự động chụp 10 ảnh / quay 2 phút liên hoàn
        _autoCycleEnabled = prefs.getBool('pref_auto_cycle_enabled') ?? _autoCycleEnabled;
        // Độ phân giải camera (HD / Full HD)
        final resolutionKey = prefs.getString('pref_resolution');
        if (resolutionKey == 'high') {
          _resolution = ResolutionPreset.high; // HD 720p
        } else if (resolutionKey == 'veryHigh') {
          _resolution = ResolutionPreset.veryHigh; // Full HD 1080p
        }
        // Camera trước / sau
        final isFront = prefs.getBool('pref_is_front_camera');
        if (isFront != null && widget.cameras.isNotEmpty) {
          final targetDirection = isFront
              ? CameraLensDirection.front
              : CameraLensDirection.back;
          final idx = widget.cameras.indexWhere(
            (cam) => cam.lensDirection == targetDirection,
          );
          if (idx != -1) {
            _cameraIndex = idx;
          } else if (isFront && widget.cameras.length > 1) {
            _cameraIndex = 1;
          } else {
            _cameraIndex = 0;
          }
        }
        // Chế độ chụp ảnh / quay video
        final modeIdx = prefs.getInt('pref_camera_mode');
        if (modeIdx != null && modeIdx >= 0 && modeIdx < CameraMode.values.length) {
          _mode = CameraMode.values[modeIdx];
        }
        // Chế độ Flash
        final flashIdx = prefs.getInt('pref_flash_mode');
        if (flashIdx != null && flashIdx >= 0 && flashIdx < FlashMode.values.length) {
          _flashMode = FlashMode.values[flashIdx];
        }
        // Mức Zoom
        final savedZoom = prefs.getDouble('pref_zoom_level');
        if (savedZoom != null && savedZoom > 0) {
          _currentZoom = savedZoom;
        }
      });
    } catch (e) {
      debugPrint('Load preferences error: $e');
    }
  }

  Future<void> _savePreference<T>(String key, T value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (value is bool) {
        await prefs.setBool(key, value);
      } else if (value is int) {
        await prefs.setInt(key, value);
      } else if (value is String) {
        await prefs.setString(key, value);
      } else if (value is double) {
        await prefs.setDouble(key, value);
      }
    } catch (e) {
      debugPrint('Save preference $key error: $e');
    }
  }

  // ── MediaStore Scanner: Quét và đồng bộ file vào Gallery hệ thống ───────────
  static const MethodChannel _mediaScannerChannel =
      MethodChannel('com.example.camera_app/media_scanner');

  /// Kích hoạt MediaScannerConnection để Gallery / Photos nhận diện file ngay lập tức
  static Future<void> _scanMediaFile(String filePath) async {
    if (!Platform.isAndroid) return;
    try {
      await _mediaScannerChannel.invokeMethod('scanFile', {'path': filePath});
      debugPrint('MediaScanner: Đã đồng bộ file vào Gallery: $filePath');
    } catch (e) {
      debugPrint('MediaScanner error: $e');
    }
  }

  // ── Phát hiện thẻ SD Card ────────────────────────────────────────────────────────
  /// Quét các đường dẫn mount để tìm thẻ SD card vật lý
  Future<void> _detectSdCard() async {
    if (!Platform.isAndroid) return; // Chỉ Android mới có SD card
    try {
      final sdRoots = <String>{}; // Set lưu các đường dẫn SD card tìm được

      // 1. Quét trực tiếp thư mục /storage (tìm thẻ SD vật lý thật)
      try {
        final storageDir = Directory('/storage');
        if (storageDir.existsSync()) {
          for (final entity in storageDir.listSync()) {
            if (entity is Directory) {
              final name = path.basename(entity.path);
              // Loại trừ các đường dẫn ảo (emulated, self, knox, container)
              if (name != 'emulated' &&
                  name != 'self' &&
                  name != 'knox' &&
                  name != 'container' &&
                  !name.startsWith('.')) {
                sdRoots.add(entity.path);
              }
            }
          }
        }
      } catch (e) {
        debugPrint('/storage mount scan: $e');
      }

      // 2. Query path_provider external storage directories
      try {
        final picDirs = await getExternalStorageDirectories(type: StorageDirectory.pictures);
        if (picDirs != null) {
          for (final dir in picDirs) {
            // Chỉ lấy thư mục không nằm trong /emulated/0 (bộ nhớ trong)
            if (!dir.path.contains('/emulated/0')) {
              _sdcardAppPath = dir.path;
              final root = dir.path.split('Android').first;
              if (root.isNotEmpty) {
                sdRoots.add(root.endsWith('/') ? root.substring(0, root.length - 1) : root);
              }
            }
          }
        }
      } catch (_) {}

      try {
        final rawDirs = await getExternalStorageDirectories();
        if (rawDirs != null && rawDirs.length > 1) {
          final sdDir = rawDirs[1]; // Thư mục thứ 2 thường là SD card
          _sdcardAppPath ??= sdDir.path;
          final root = sdDir.path.split('Android').first;
          if (root.isNotEmpty) {
            sdRoots.add(root.endsWith('/') ? root.substring(0, root.length - 1) : root);
          }
        }
      } catch (_) {}

      // Nếu tìm thấy SD card
      if (sdRoots.isNotEmpty) {
        _sdcardRootPath = sdRoots.first;
        setState(() {
          _sdcardAvailable = true;
        });
        _clearSaveDirCache();
        debugPrint('SD Card detected: root=$_sdcardRootPath, appPath=$_sdcardAppPath');
        return;
      }
    } catch (e) {
      debugPrint('SD Card detection error: $e');
    }

    // Không tìm thấy SD card
    setState(() {
      _sdcardAvailable = false;
      _sdcardAppPath = null;
      _sdcardRootPath = null;
      // Nếu trước đó đang chọn SD card, chuyển về bộ nhớ trong
      if (_storageLocation == StorageLocation.sdcard) {
        _storageLocation = StorageLocation.phone;
      }
    });
    _clearSaveDirCache();
  }

  // ── Kiểm tra dung lượng bộ nhớ & SD/MicroSD khi mở app lần đầu ────────────
  static const int _lowStorageThresholdBytes = 500 * 1024 * 1024; // 500 MB

  Future<({int availableBytes, int totalBytes})?> _queryStorageSpace(String? targetPath) async {
    if (!Platform.isAndroid) return null;
    try {
      final res = await _mediaScannerChannel.invokeMapMethod<String, dynamic>(
        'getStorageSpace',
        {'path': targetPath},
      );
      if (res == null) return null;
      final avail = (res['availableBytes'] as num?)?.toInt();
      final total = (res['totalBytes'] as num?)?.toInt();
      if (avail == null || total == null) return null;
      return (availableBytes: avail, totalBytes: total);
    } catch (e) {
      debugPrint('Query storage space error ($targetPath): $e');
      return null;
    }
  }

  String _formatStorageBytes(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB';
  }

  /// Quét, kiểm tra dung lượng bộ nhớ trong & thẻ SD/MicroSD và chuẩn bị thư mục lưu trữ
  Future<void> _checkAndPrepareStorageOnStartup() async {
    if (!Platform.isAndroid || _storageCheckedOnStartup) return;
    _storageCheckedOnStartup = true;

    try {
      // 1. Kiểm tra dung lượng bộ nhớ trong (Internal Storage)
      final internalSpace = await _queryStorageSpace('/storage/emulated/0') ??
          await _queryStorageSpace(null);

      // 2. Kiểm tra dung lượng thẻ nhớ SD/MicroSD nếu có
      ({int availableBytes, int totalBytes})? sdSpace;
      if (_sdcardAvailable) {
        sdSpace = await _queryStorageSpace(_sdcardRootPath ?? _sdcardAppPath);
      }

      // 3. Chuẩn bị trước thư mục lưu ảnh/video để tránh crash khi chụp/quay
      bool sdFallbackOccurred = false;
      try {
        await _getSaveDir(false);
        await _getSaveDir(true);
      } catch (e) {
        debugPrint('Prepare save dir error: $e');
        if (_storageLocation == StorageLocation.sdcard) {
          sdFallbackOccurred = true;
          if (mounted) {
            setState(() => _storageLocation = StorageLocation.phone);
          }
          _savePreference('pref_storage_location', StorageLocation.phone.index);
          _clearSaveDirCache();
          try {
            await _getSaveDir(false);
            await _getSaveDir(true);
          } catch (_) {}
        }
      }

      if (!mounted) return;

      // 4. Đánh giá dung lượng và hiển thị popup bo góc hiện đại
      final usingSd = _storageLocation == StorageLocation.sdcard && sdSpace != null;
      final activeSpace = usingSd ? sdSpace : internalSpace;
      final activeLabel = usingSd ? 'thẻ nhớ SD/MicroSD' : 'bộ nhớ máy';

      if (sdFallbackOccurred) {
        final machineFree = internalSpace != null
            ? _formatStorageBytes(internalSpace.availableBytes)
            : 'không rõ';
        unawaited(
          showStorageStatusPopup(
            context: context,
            level: StoragePopupLevel.fallback,
            title: 'Đã chuyển về bộ nhớ máy',
            message:
                'Không thể truy cập thẻ SD/MicroSD. Ứng dụng đã tự động chuyển vị trí lưu về bộ nhớ máy (còn $machineFree trống).',
            internalAvailableBytes: internalSpace?.availableBytes,
            internalTotalBytes: internalSpace?.totalBytes,
            sdAvailableBytes: sdSpace?.availableBytes,
            sdTotalBytes: sdSpace?.totalBytes,
            usingSdCard: false,
          ),
        );
        return;
      }

      if (activeSpace != null && activeSpace.availableBytes < _lowStorageThresholdBytes) {
        final freeStr = _formatStorageBytes(activeSpace.availableBytes);
        unawaited(
          showStorageStatusPopup(
            context: context,
            level: StoragePopupLevel.warning,
            title: 'Thiếu bộ nhớ cần chú ý',
            message:
                'Bộ nhớ $activeLabel chỉ còn $freeStr trống. Hãy giải phóng dung lượng để tránh lỗi khi chụp ảnh hoặc quay video.',
            internalAvailableBytes: internalSpace?.availableBytes,
            internalTotalBytes: internalSpace?.totalBytes,
            sdAvailableBytes: sdSpace?.availableBytes,
            sdTotalBytes: sdSpace?.totalBytes,
            usingSdCard: usingSd,
          ),
        );
      } else if (internalSpace != null) {
        unawaited(
          showStorageStatusPopup(
            context: context,
            level: StoragePopupLevel.ok,
            title: 'Bộ nhớ sẵn sàng',
            message: 'Đủ bộ nhớ để hoạt động tốt. Thư mục lưu ảnh và video đã được chuẩn bị.',
            internalAvailableBytes: internalSpace.availableBytes,
            internalTotalBytes: internalSpace.totalBytes,
            sdAvailableBytes: sdSpace?.availableBytes,
            sdTotalBytes: sdSpace?.totalBytes,
            usingSdCard: usingSd,
            autoDismissDuration: const Duration(seconds: 4),
          ),
        );
      }
    } catch (e) {
      debugPrint('Startup storage check error: $e');
    }
  }

  // ── Yêu cầu quyền truy cập ──────────────────────────────────────────────────────────────
  /// Yêu cầu các quyền cần thiết: camera, microphone, storage, photos, videos, manage external storage, location
  Future<void> _requestPermissions() async {
    await [
      Permission.camera, // Quyền camera
      Permission.microphone, // Quyền microphone (cho video)
      Permission.storage, // Quyền truy cập storage
      Permission.photos, // Quyền truy cập ảnh
      Permission.videos, // Quyền truy cập video
      Permission.audio, // Quyền đọc file mp3 cấu hình âm thanh chụp
      Permission.manageExternalStorage, // Quyền quản lý storage bên ngoài (Android 11+)
      Permission.location, // Quyền GPS – để ghi tọa độ vào EXIF metadata ảnh chụp
    ].request();

    final camOk = await Permission.camera.isGranted;
    final micOk = await Permission.microphone.isGranted;

    if (camOk && micOk) {
      if (_prefsLoadedFuture != null) {
        await _prefsLoadedFuture; // Đảm bảo khôi phục toàn bộ cấu hình trước khi khởi tạo camera
      }
      _initCamera(); // Nếu có đủ quyền, khởi tạo camera
      await _detectSdCard(); // Quét & phát hiện thẻ SD/MicroSD
      await _checkAndPrepareStorageOnStartup(); // Kiểm tra dung lượng & chuẩn bị thư mục lưu trữ trước khi chạy
      // Khởi động GPS sau khi đã xin quyền location
      _initGps();
    } else {
      setState(() => _isInitializing = false);
      if (mounted) {
        _showSnackbar('Cần cấp quyền Camera và Microphone', Colors.red);
      }
    }
  }

  // ── Khởi động dịch vụ vị trí: GPS + Mạng viễn thông + WiFi ─────────────────
  /// Dùng Fused Location Provider (Android) để lấy vị trí từ nguồn tốt nhất:
  /// - GPS vệ tinh: chính xác nhất khi ngoài trời
  /// - Mạng viễn thông (Cell tower): hoạt động trong nhà, tốc độ cao
  /// - WiFi: chính xác ~15-30m khi kết nối WiFi
  /// Android tự chọn nguồn nhanh nhất và chính xác nhất tại thời điểm đó.
  Future<void> _initGps() async {
    try {
      // Kiểm tra dịch vụ vị trí có được bật trên thiết bị không
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        debugPrint('Vị trí: Dịch vụ bị tắt, không ghi GPS vào EXIF');
        return;
      }

      // Kiểm tra và xin quyền vị trí
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        debugPrint('Vị trí: Quyền bị từ chối, không ghi GPS vào EXIF');
        return;
      }

      _gpsEnabled = true;

      // Cấu hình Fused Location Provider cho Android
      // forceLocationManager: false → dùng Google Play Services (GPS + Mạng + WiFi tích hợp)
      // LocationAccuracy.medium → ~100m, kích hoạt cả GPS lẫn network provider
      final androidSettings = AndroidSettings(
        accuracy: LocationAccuracy.medium,
        distanceFilter: 10,              // Cập nhật khi di chuyển ≥ 10 mét
        forceLocationManager: false,     // Dùng Fused (GPS + mạng + WiFi), KHÔNG chỉ GPS thuần
        intervalDuration: const Duration(seconds: 5), // Cập nhật tối đa mỗi 5 giây
        // Cho phép dùng WiFi scanning để xác định vị trí
        foregroundNotificationConfig: null,
      );
      final appleSettings = AppleSettings(
        accuracy: LocationAccuracy.medium,
        distanceFilter: 10,
        activityType: ActivityType.other,
        pauseLocationUpdatesAutomatically: true,
      );

      // 1. Thử lấy vị trí cache để có kết quả ngay lập tức
      try {
        final lastKnown = await Geolocator.getLastKnownPosition();
        if (lastKnown != null) {
          _lastGpsPosition = lastKnown;
          _locationProvider = _detectProvider(lastKnown.accuracy);
          debugPrint('Vị trí cached: ${lastKnown.latitude}, ${lastKnown.longitude} (±${lastKnown.accuracy.toStringAsFixed(0)}m)');
        }
      } catch (e) {
        debugPrint('Vị trí cached lỗi: $e');
      }

      // 2. Lấy vị trí hiện tại với Fused Location (timeout 8s)
      // Fused tự fallback: GPS → Mạng → WiFi tùy nguồn nào sẵn sàng
      try {
        final pos = await Geolocator.getCurrentPosition(
          locationSettings: Platform.isAndroid
              ? AndroidSettings(
                  accuracy: LocationAccuracy.medium,
                  forceLocationManager: false, // Fused Location Provider
                  timeLimit: const Duration(seconds: 8),
                )
              : const LocationSettings(
                  accuracy: LocationAccuracy.medium,
                  timeLimit: Duration(seconds: 8),
                ),
        );
        _lastGpsPosition = pos;
        _locationProvider = _detectProvider(pos.accuracy);
        debugPrint('Vị trí hiện tại: ${pos.latitude}, ${pos.longitude} ($_locationProvider, ±${pos.accuracy.toStringAsFixed(0)}m)');
      } catch (e) {
        debugPrint('Vị trí getCurrentPosition lỗi/timeout: $e');
      }

      // 3. Stream cập nhật vị trí liên tục (GPS + Mạng + WiFi)
      _gpsSubscription = Geolocator.getPositionStream(
        locationSettings: Platform.isAndroid ? androidSettings : appleSettings,
      ).listen(
        (Position pos) {
          _lastGpsPosition = pos;
          _locationProvider = _detectProvider(pos.accuracy);
          debugPrint('Vị trí cập nhật: ${pos.latitude}, ${pos.longitude} ($_locationProvider, ±${pos.accuracy.toStringAsFixed(0)}m)');
        },
        onError: (e) => debugPrint('Vị trí stream lỗi: $e'),
      );
    } catch (e) {
      debugPrint('Vị trí init lỗi: $e');
    }
  }

  /// Phân loại nguồn vị trí dựa trên độ chính xác (accuracy tính bằng mét):
  /// - GPS vệ tinh: < 20m
  /// - WiFi: 20–100m
  /// - Mạng viễn thông (Cell tower): > 100m
  String _detectProvider(double accuracyMeters) {
    if (accuracyMeters < 20) return 'GPS';
    if (accuracyMeters < 100) return 'NETWORK'; // WiFi thường 15–50m
    return 'NETWORK'; // Cell tower thường 100–1000m
  }

  // ── Ghi EXIF metadata vào file JPEG sau khi chụp ─────────────────────────────
  /// Ghi đầy đủ các EXIF tags vào file JPEG bao gồm:
  /// - Thời gian: DateTimeOriginal, DateTimeDigitized, DateTime (chuẩn EXIF)
  /// - Thiết bị: Make, Model, Software, Orientation
  /// - Thông số quang học: FocalLength, FNumber, FocalLengthIn35mm (động theo camera trước/sau)
  /// - Phơi sáng: ISO, ExposureTime, ExposureProgram, MeteringMode, WhiteBalance, Flash
  /// - Zoom: DigitalZoomRatio (zoom hiện tại của người dùng)
  /// - Kích thước ảnh: PixelXDimension, PixelYDimension (theo ResolutionPreset)
  /// - Cảnh chụp: SceneCaptureType, SubjectDistanceRange, LightSource
  /// - GPS: ghi qua native ExifInterface.setLatLong() (chuẩn xác, Google Photos đọc được)
  Future<void> _writeExifMetadata(String filePath) async {
    try {
      final exif = await Exif.fromPath(filePath);
      final now = DateTime.now();

      // ── 1. THỜI GIAN (chuẩn EXIF: "yyyy:MM:dd HH:mm:ss") ────────────────────
      final exifDateStr =
          '${now.year}:${now.month.toString().padLeft(2, '0')}:${now.day.toString().padLeft(2, '0')} '
          '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
      await exif.writeAttribute('DateTimeOriginal', exifDateStr);
      await exif.writeAttribute('DateTimeDigitized', exifDateStr);
      await exif.writeAttribute('DateTime', exifDateStr);

      // ── 2. THÔNG TIN THIẾT BỊ ────────────────────────────────────────────────
      final cameraFacing = _isFrontCamera ? 'Front Camera' : 'Rear Camera';
      await exif.writeAttribute('Make', _deviceManufacturer);
      await exif.writeAttribute('Model', '$_deviceModel ($cameraFacing)');
      await exif.writeAttribute('Software', 'CameraApp2026 v1.0.0');
      await exif.writeAttribute('Orientation', '1'); // App đã xử lý đúng chiều

      // ── 3. THÔNG SỐ QUANG HỌC (FocalLength, FNumber, FocalLengthIn35mm) ────
      // Camera trước (selfie): tiêu cự ngắn hơn ~2.5mm, khẩu độ rộng hơn f/2.0
      // Camera sau (chính):    tiêu cự ~4.3mm, khẩu độ f/1.8
      // Các giá trị này điển hình cho smartphone; camera thực tế sẽ có EXIF gốc
      // nhưng sau khi re-encode qua canvas, ta ghi lại giá trị đặc trưng.
      if (_isFrontCamera) {
        await exif.writeAttribute('FocalLength', '25/10');     // 2.5mm front camera
        await exif.writeAttribute('FNumber', '2/1');           // f/2.0 front camera
        await exif.writeAttribute('FocalLengthIn35mmFilm', '24'); // ~24mm 35mm equiv
      } else {
        await exif.writeAttribute('FocalLength', '43/10');     // 4.3mm rear camera
        await exif.writeAttribute('FNumber', '9/5');           // f/1.8 rear camera
        await exif.writeAttribute('FocalLengthIn35mmFilm', '26'); // ~26mm 35mm equiv
      }

      // SensingMethod: 2 = One-chip color area sensor (CMOS smartphone)
      await exif.writeAttribute('SensingMethod', '2');

      // ── 4. THÔNG SỐ PHƠI SÁNG ────────────────────────────────────────────────
      // ISO: 100 (điều kiện ánh sáng tốt) — camera tự điều chỉnh, đây là giá trị điển hình
      // App không có API đọc ISO thực tế từ flutter camera package, nên ghi giá trị tiêu biểu
      await exif.writeAttribute('ISOSpeedRatings', '100');

      // ExposureTime: 1/60s điển hình (dạng rational "1/60")
      await exif.writeAttribute('ExposureTime', '1/60');

      // ExposureBiasValue: 0 (không bù phơi sáng, auto exposure)
      await exif.writeAttribute('ExposureBiasValue', '0/1');

      // ExposureProgram: 2 = Normal program (auto)
      await exif.writeAttribute('ExposureProgram', '2');

      // MeteringMode: 5 = Pattern (matrix metering toàn khung hình)
      await exif.writeAttribute('MeteringMode', '5');

      // WhiteBalance: 0 = Auto white balance
      await exif.writeAttribute('WhiteBalance', '0');

      // LightSource: 0 = Unknown / Auto (camera tự điều chỉnh)
      await exif.writeAttribute('LightSource', '0');

      // Flash: 1 = fired, 0 = không bật
      final flashFired = (_flashMode == FlashMode.always || _flashMode == FlashMode.torch) ? '1' : '0';
      await exif.writeAttribute('Flash', flashFired);

      // ColorSpace: 1 = sRGB
      await exif.writeAttribute('ColorSpace', '1');

      // ── 5. ZOOM & KÍCH THƯỚC ẢNH ─────────────────────────────────────────────
      // DigitalZoomRatio: mức zoom số hiện tại (1.0 = không zoom, 2.0 = 2x zoom...)
      // Dạng rational: "numerator/1000" → "1000/1000" = 1.0x, "2000/1000" = 2.0x
      final zoomNum = (_currentZoom * 1000).round();
      await exif.writeAttribute('DigitalZoomRatio', '$zoomNum/1000');

      // Kích thước ảnh theo ResolutionPreset (pixel width × height)
      // veryHigh = Full HD 1080p (~3840×2160 hoặc 4032×3024 tùy sensor)
      // high     = HD 720p (~1920×1080 hoặc 2592×1944 tùy sensor)
      // Ta ghi kích thước điển hình để ứng dụng xem ảnh hiển thị đúng
      final isFullHD = _resolution == ResolutionPreset.veryHigh;
      await exif.writeAttribute('PixelXDimension', isFullHD ? '4032' : '2592');
      await exif.writeAttribute('PixelYDimension', isFullHD ? '3024' : '1944');

      // ── 6. LOẠI CẢNH & CHỦ THỂ ─────────────────────────────────────────────
      // SceneCaptureType: 0 = Standard, 1 = Landscape, 2 = Portrait, 3 = Night
      // Camera trước thường chụp chân dung (selfie)
      final sceneType = _isFrontCamera ? '2' : '0'; // Portrait hoặc Standard
      await exif.writeAttribute('SceneCaptureType', sceneType);

      // SubjectDistanceRange: 0 = Unknown, 1 = Macro, 2 = Close, 3 = Distant
      await exif.writeAttribute('SubjectDistanceRange', '0');

      // ── 7. ĐỘ PHÂN GIẢI (X/Y Resolution) ──────────────────────────────────
      await exif.writeAttribute('XResolution', '72/1'); // 72 DPI tiêu chuẩn
      await exif.writeAttribute('YResolution', '72/1');
      await exif.writeAttribute('ResolutionUnit', '2'); // 2 = inch

      // ── LƯU VÀ ĐÓNG ─────────────────────────────────────────────────────────
      await exif.close();
      debugPrint('EXIF: Ghi metadata thành công ($cameraFacing, zoom=${_currentZoom}x, ${isFullHD ? "FullHD" : "HD"})');
    } catch (e) {
      debugPrint('EXIF write error (non-fatal): $e');
    }

    // ── 6. GPS COORDINATES qua Native Android ExifInterface.setLatLong() ────────
    // Dùng Platform Channel gọi native Kotlin để ghi GPS bằng ExifInterface.setLatLong()
    // - Chuẩn xác 100%: Android tự handle format DMS rational chuẩn EXIF
    // - Google Photos, Files, Maps đều đọc được vị trí từ field này
    Position? gpsPos = _lastGpsPosition;
    if (gpsPos == null && _gpsEnabled) {
      try {
        gpsPos = await Geolocator.getLastKnownPosition();
        if (gpsPos != null) _lastGpsPosition = gpsPos;
      } catch (_) {}
    }

    if (gpsPos != null) {
      try {
        await _mediaScannerChannel.invokeMethod('writeGpsToExif', {
          'path': filePath,
          'latitude': gpsPos.latitude,
          'longitude': gpsPos.longitude,
          'altitude': gpsPos.altitude,
          'provider': _locationProvider, // 'GPS' hoặc 'NETWORK' (mạng viễn thông / WiFi)
        });
        debugPrint('Vị trí EXIF (native/$_locationProvider): ${gpsPos.latitude}, ${gpsPos.longitude}, ${gpsPos.altitude}m → ghi vào $filePath');
      } catch (e) {
        debugPrint('Vị trí EXIF native ghi lỗi (non-fatal): $e');
      }
    }
  }



  /// Định dạng thông báo lỗi phần cứng camera dễ hiểu cho người dùng
  String _formatCameraHardwareError(Object error) {
    if (error is CameraException) {
      final code = error.code.toLowerCase();
      if (code.contains('accessdenied') || code.contains('permission')) {
        return 'Quyền truy cập camera bị từ chối hoặc chưa được cấp.';
      }
      if (code.contains('inuse') || code.contains('maxcameras')) {
        return 'Camera đang được sử dụng bởi ứng dụng khác.';
      }
      if (code.contains('disconnected')) {
        return 'Mất kết nối với cảm biến phần cứng camera.';
      }
      return 'Lỗi phần cứng camera (${error.code}): ${error.description ?? "Không thể hiển thị ảnh preview."}';
    }
    return 'Không thể hiển thị ảnh preview từ phần cứng camera: $error';
  }

  // ── Khởi tạo camera ───────────────────────────────────────────────────────────────
  /// Khởi tạo camera controller với các thông số và khả năng zoom
  Future<void> _initCamera() async {
    if (widget.cameras.isEmpty) {
      setState(() {
        _isInitializing = false;
        _cameraError = 'Không tìm thấy phần cứng camera trên thiết bị.';
      });
      return;
    }
    if (mounted) {
      setState(() {
        _cameraError = null;
      });
    }
    await _controller?.dispose(); // Giải phóng controller cũ nếu có

    final controller = CameraController(
      widget.cameras[_cameraIndex], // Camera đang chọn
      _resolution, // Chất lượng video/ảnh
      enableAudio: true, // Bật âm thanh cho video
      imageFormatGroup: ImageFormatGroup.jpeg, // Định dạng ảnh JPEG
    );
    _controller = controller;
    controller.addListener(() {
      if (!mounted) return;
      if (controller.value.hasError && _cameraError == null) {
        setState(() {
          _cameraError =
              'Lỗi phần cứng camera: ${controller.value.errorDescription ?? "Không thể hiển thị ảnh preview."}';
        });
      }
    });

    try {
      await controller.initialize(); // Khởi tạo camera
      try {
        await controller.setFlashMode(_flashMode); // Đặt chế độ flash
      } catch (e) {
        debugPrint('Set flash mode error: $e');
      }

      // Query khả năng zoom của hardware (giữ nguyên mức zoom đã chọn nếu hợp lệ)
      try {
        final minZ = await controller.getMinZoomLevel(); // Zoom tối thiểu hardware
        final maxZ = await controller.getMaxZoomLevel(); // Zoom tối đa hardware
        _minAvailableZoom = minZ;
        _maxAvailableZoom = maxZ.clamp(1.0, 10.0); // Giới hạn tối đa 10x
        _currentZoom = _currentZoom.clamp(minZ, _maxAvailableZoom);
        await controller.setZoomLevel(_currentZoom);
      } catch (e) {
        debugPrint('Zoom level query error: $e');
      }

      // Cấu hình tự động đo sáng (Auto Exposure) và tự động lấy nét (Auto Focus)
      // giúp cân bằng ánh sáng và màu sắc tối ưu nhất ngay khi khởi động camera trước & sau
      try {
        await controller.setFocusMode(FocusMode.auto);
        await controller.setExposureMode(ExposureMode.auto);
      } catch (e) {
        debugPrint('Auto focus/exposure init error: $e');
      }

      if (mounted) {
        setState(() => _isInitializing = false);
        // Nếu chế độ tự động chụp/quay liên hoàn đang bật, bắt đầu đếm ngược 10 giây
        if (_autoCycleEnabled && !_isRecording && !_isBursting) {
          _startAutoCycleCountdown();
        }
      }
    } on CameraException catch (e) {
      debugPrint('Camera init error: $e');
      if (mounted) {
        setState(() {
          _isInitializing = false;
          _cameraError = _formatCameraHardwareError(e);
        });
      }
    } catch (e) {
      debugPrint('Camera init unexpected error: $e');
      if (mounted) {
        setState(() {
          _isInitializing = false;
          _cameraError = _formatCameraHardwareError(e);
        });
      }
    }
  }

  // ── Chạm để lấy nét & đo sáng (Tap to Focus & Exposure) ─────────────────────
  /// Đặt điểm lấy nét (Focus point) và điểm đo sáng (Exposure point) theo tọa độ chạm của người dùng
  Future<void> _onTapToFocus(TapDownDetails details, BoxConstraints constraints) async {
    if (_controller == null || !_controller!.value.isInitialized) return;

    final screenOffset = details.localPosition;
    final double xRatio = (screenOffset.dx / constraints.maxWidth).clamp(0.0, 1.0);
    final double yRatio = (screenOffset.dy / constraints.maxHeight).clamp(0.0, 1.0);
    final relativePoint = Offset(xRatio, yRatio);

    // Kích hoạt rung phản hồi nhẹ
    HapticFeedback.lightImpact();

    // Hiển thị vòng tròn lấy nét màu vàng
    setState(() {
      _focusPointScreen = screenOffset;
    });

    _focusAnimController.forward(from: 0.0);
    _focusHideTimer?.cancel();
    _focusHideTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) {
        _focusAnimController.reverse().then((_) {
          if (mounted) setState(() => _focusPointScreen = null);
        });
      }
    });

    try {
      // Đặt điểm lấy nét & chế độ auto focus
      if (_controller!.value.focusPointSupported) {
        await _controller!.setFocusPoint(relativePoint);
      }
      await _controller!.setFocusMode(FocusMode.auto);

      // Đặt điểm đo sáng & chế độ auto exposure
      if (_controller!.value.exposurePointSupported) {
        await _controller!.setExposurePoint(relativePoint);
      }
      await _controller!.setExposureMode(ExposureMode.auto);
    } catch (e) {
      debugPrint('Set focus/exposure point error: $e');
    }
  }

  // ── Đặt mức zoom (0.5x, 1x, 2x, 4x, 10x) ──────────────────────────────────
  /// Thay đổi mức zoom, clamp trong khoảng cho phép
  Future<void> _setZoom(double zoom) async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    final targetZoom = zoom.clamp(_minAvailableZoom, _maxAvailableZoom); // Giới hạn zoom
    setState(() => _currentZoom = zoom);
    _zoomSaveTimer?.cancel();
    _zoomSaveTimer = Timer(const Duration(milliseconds: 300), () {
      _savePreference('pref_zoom_level', targetZoom);
    });
    try {
      await _controller!.setZoomLevel(targetZoom); // Áp dụng zoom
    } catch (e) {
      debugPrint('Set zoom error: $e');
    }
  }

  // ── Chuyển camera (trước/sau) ─────────────────────────────────────────────────────────────
  /// Chuyển giữa camera sau và camera trước
  Future<void> _switchCamera() async {
    if (_isAutoIntervalCapturing) _stopAutoIntervalCapture();
    _pauseAutoCycle();
    if (widget.cameras.length < 2) return; // Cần ít nhất 2 camera
    final nextIndex = _cameraIndex == 0 ? 1 : 0; // Toggle index
    final nextIsFront = nextIndex < widget.cameras.length &&
        widget.cameras[nextIndex].lensDirection == CameraLensDirection.front;
    setState(() {
      _cameraIndex = nextIndex;
      _isInitializing = true;
    });
    unawaited(_savePreference('pref_is_front_camera', nextIsFront));
    await _initCamera(); // Khởi tạo lại camera mới
  }

  // ── Chuyển chế độ HDR ────────────────────────────────────────────────────────
  /// Toggle giữa 3 chế độ: Auto → On → Off → Auto
  void _cycleHdrMode() {
    setState(() {
      switch (_hdrMode) {
        case HdrMode.auto:
          _hdrMode = HdrMode.on; // Chuyển sang HDR bật
          break;
        case HdrMode.on:
          _hdrMode = HdrMode.off; // Chuyển sang HDR tắt
          break;
        case HdrMode.off:
          _hdrMode = HdrMode.auto; // Chuyển sang HDR auto
          break;
      }
      _savePreference('pref_hdr_mode', _hdrMode.index);
    });
  }

  // ── Chuyển chế độ chống rung (OIS / EIS / Super Steady) ─────────────────────────
  /// Toggle giữa 3 chế độ: Off → Standard → Super Steady → Off
  void _cycleStabilizationMode() {
    setState(() {
      switch (_stabilizationMode) {
        case StabilizationMode.off:
          _stabilizationMode = StabilizationMode.standard; // Bật OIS chuẩn
          break;
        case StabilizationMode.standard:
          _stabilizationMode = StabilizationMode.superSteady; // Bật Super Steady
          break;
        case StabilizationMode.superSteady:
          _stabilizationMode = StabilizationMode.off; // Tắt chống rung
          break;
      }
      _savePreference('pref_stabilization_mode', _stabilizationMode.index);
    });
    _applyStabilization(); // Áp dụng chế độ mới
  }

  /// Áp dụng chế độ chống rung lên camera
  Future<void> _applyStabilization() async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    try {
      if (_stabilizationMode != StabilizationMode.off) {
        await _controller!.setFocusMode(FocusMode.auto); // Tự động lấy nét
        await _controller!.setExposureMode(ExposureMode.auto); // Tự động phơi sáng
      }
    } catch (e) {
      debugPrint('Stabilization apply error: $e');
    }
  }

  // ── Chuyển chế độ Flash ─────────────────────────────────────────────────────────────
  /// Toggle flash: chụp ảnh (off → auto → always), video (off → torch)
  void _toggleFlash() {
    if (_mode == CameraMode.photo) {
      // Chế độ chụp ảnh: Tắt → Auto → Luôn bật → Tắt
      final modes = [FlashMode.off, FlashMode.auto, FlashMode.always];
      final next = modes[(modes.indexOf(_flashMode) + 1) % modes.length];
      setState(() => _flashMode = next);
      _savePreference('pref_flash_mode', next.index);
      _controller?.setFlashMode(next);
    } else {
      // Chế độ video: Tắt → Torch (đèn pin) → Tắt
      final next = _flashMode == FlashMode.torch || _flashMode == FlashMode.always
          ? FlashMode.off
          : FlashMode.torch;
      setState(() => _flashMode = next);
      _savePreference('pref_flash_mode', next.index);
      _controller?.setFlashMode(next);
    }
  }

  /// Lấy icon tương ứng với chế độ flash hiện tại
  IconData get _flashIcon {
    switch (_flashMode) {
      case FlashMode.always:
      case FlashMode.torch:
        return Icons.flash_on; // Icon flash bật
      case FlashMode.auto:
        return Icons.flash_auto; // Icon flash auto
      default:
        return Icons.flash_off; // Icon flash tắt
    }
  }

  // ── Helper chuyển đổi thời gian ──────────────────────────────────────────────────────────
  /// Chuyển chuỗi timer thành số giây
  int _photoTimerSeconds(String s) =>
      {'3s': 3, '5s': 5, '10s': 10, '15s': 15}[s] ?? 0;

  /// Chuyển chuỗi thời lượng video thành số giây
  int _videoDurationSeconds(String s) =>
      {'15s': 15, '30s': 30, '1 phút': 60, '3 phút': 180, '5 phút': 300, '10 phút': 600}[s] ?? 0;

  /// Format số giây thành dạng MM:SS
  String _formatDuration(int s) =>
      '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';

  // ── Lấy thư mục lưu file ────────────────────────────────────────────────────────────
  /// Tìm và xác thực thư mục có thể ghi file (ưu tiên SD card nếu được chọn)
  /// Sử dụng biến cache để tránh kiểm tra I/O lặp lại khi chụp burst hoặc auto-interval
  Future<String> _getSaveDir(bool isVideo) async {
    final cached = isVideo ? _cachedVideoSaveDir : _cachedPhotoSaveDir;
    if (cached != null && Directory(cached).existsSync()) {
      return cached;
    }

    const appFolder = 'CameraApp2026'; // Tên thư mục app
    final mediaTypeFolder = isVideo ? 'Movies' : 'Pictures'; // Thư mục theo loại media
    String resolvedPath = '';

    if (Platform.isAndroid) {
      // ── 1. Nếu chọn thẻ SD Card ──
      if (_storageLocation == StorageLocation.sdcard) {
        final sdCandidates = <String>[];

        // Thư mục công khai chuẩn trên SD Card (DCIM / Pictures / Movies / CameraApp2026)
        if (_sdcardRootPath != null) {
          sdCandidates.add(path.join(_sdcardRootPath!, 'DCIM', appFolder));
          sdCandidates.add(path.join(_sdcardRootPath!, mediaTypeFolder, appFolder));
          sdCandidates.add(path.join(_sdcardRootPath!, 'DCIM', 'Camera'));
          sdCandidates.add(path.join(_sdcardRootPath!, appFolder));
          sdCandidates.add(path.join(_sdcardRootPath!, 'Android', 'media', 'com.example.camera_app', appFolder));
          sdCandidates.add(path.join(_sdcardRootPath!, 'Android', 'data', 'com.example.camera_app', 'files', appFolder));
        }

        // Thư mục app-specific trên SD Card (đảm bảo ghi thành công ngay cả khi quyền hạn chế)
        if (_sdcardAppPath != null) {
          sdCandidates.add(path.join(_sdcardAppPath!, appFolder));
          sdCandidates.add(path.join(_sdcardAppPath!, mediaTypeFolder, appFolder));
          sdCandidates.add(_sdcardAppPath!);
        }

        // Test từng đường dẫn xem có thể ghi được không
        for (final candidate in sdCandidates) {
          try {
            final dir = Directory(candidate);
            if (!dir.existsSync()) {
              dir.createSync(recursive: true); // Tạo thư mục nếu chưa có
            }
            // Test ghi file
            final testFile = File(path.join(dir.path, '.test_${DateTime.now().millisecondsSinceEpoch}'));
            testFile.writeAsStringSync('ok');
            if (testFile.existsSync()) {
              testFile.deleteSync(); // Xóa file test
            }
            debugPrint('Valid writable SD card directory: ${dir.path}');
            resolvedPath = dir.path;
            break;
          } catch (e) {
            debugPrint('SD write candidate $candidate rejected: $e');
          }
        }
        if (resolvedPath.isEmpty) {
          debugPrint('SD card write candidates rejected, falling back to phone storage');
        }
      }

      // ── 2. Bộ nhớ trong điện thoại (nếu chưa tìm thấy trên SD) ──
      if (resolvedPath.isEmpty) {
        final phoneCandidates = <String>[
          '/storage/emulated/0/DCIM/$appFolder',
          '/storage/emulated/0/$mediaTypeFolder/$appFolder',
          '/storage/emulated/0/$appFolder',
        ];

        try {
          final ext = await getExternalStorageDirectory();
          if (ext != null) {
            final root = ext.path.split('Android').first;
            phoneCandidates.insert(0, path.join(root, 'DCIM', appFolder));
            phoneCandidates.insert(1, path.join(root, mediaTypeFolder, appFolder));
            phoneCandidates.add(path.join(ext.path, appFolder));
          }
        } catch (_) {}

        // Test từng đường dẫn bộ nhớ trong
        for (final candidate in phoneCandidates) {
          try {
            final dir = Directory(candidate);
            if (!dir.existsSync()) {
              dir.createSync(recursive: true);
            }
            final testFile = File(path.join(dir.path, '.test_${DateTime.now().millisecondsSinceEpoch}'));
            testFile.writeAsStringSync('ok');
            if (testFile.existsSync()) {
              testFile.deleteSync();
            }
            debugPrint('Valid writable phone directory: ${dir.path}');
            resolvedPath = dir.path;
            break;
          } catch (e) {
            debugPrint('Phone write candidate $candidate rejected: $e');
          }
        }
      }
    }

    // ── 3. Fallback: Thư mục Documents của App ──
    if (resolvedPath.isEmpty) {
      final appDocDir = await getApplicationDocumentsDirectory();
      final fallbackDir = Directory(path.join(appDocDir.path, appFolder));
      if (!fallbackDir.existsSync()) {
        fallbackDir.createSync(recursive: true);
      }
      resolvedPath = fallbackDir.path;
    }

    // Lưu vào cache
    if (isVideo) {
      _cachedVideoSaveDir = resolvedPath;
    } else {
      _cachedPhotoSaveDir = resolvedPath;
    }
    return resolvedPath;
  }

  // ── Xử lý chụp ảnh ─────────────────────────────────────────────────────────────
  /// Xử lý khi người dùng nhấn nút chụp: timer, burst, hoặc chụp đơn
  Future<void> _handleCapture() async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    if (_isBursting) return; // Bỏ qua nếu đang chụp liên tiếp
    if (_isAutoIntervalCapturing) {
      _stopAutoIntervalCapture(); // Chạm lần nữa để dừng phiên tự động
      return;
    }
    if (_isPhotoCountingDown) {
      _cancelPhotoCountdown(); // Hủy đếm ngược nếu đang chạy
      return;
    }
    final delay = _photoTimerSeconds(_selectedPhotoTimer); // Lấy thời gian timer
    if (delay == 0) {
      await _runPhotoCapture();
    } else {
      _startPhotoCountdown(delay); // Bắt đầu đếm ngược
    }
  }

  /// Chụp theo kiểu đã chọn: tự động 20s, liên tiếp, hoặc đơn
  Future<void> _runPhotoCapture() async {
    if (_autoIntervalEnabled) {
      await _startAutoIntervalCapture();
    } else if (_burstCount > 0) {
      await _takeBurstPhotos(_burstCount);
    } else {
      await _takePhoto();
    }
  }

  /// Bắt đầu đếm ngược trước khi chụp
  void _startPhotoCountdown(int seconds) {
    setState(() {
      _photoCountdown = seconds;
      _isPhotoCountingDown = true;
    });
    _photoCountdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (_photoCountdown <= 1) {
        t.cancel();
        setState(() { _photoCountdown = 0; _isPhotoCountingDown = false; });
        _runPhotoCapture();
      } else {
        setState(() => _photoCountdown--); // Giảm đếm
      }
    });
  }

  /// Hủy đếm ngược
  void _cancelPhotoCountdown() {
    _photoCountdownTimer?.cancel();
    setState(() { _photoCountdown = 0; _isPhotoCountingDown = false; });
  }

  // ── Xử lý ảnh sau chụp: Filter, HDR, Timestamp & Lật ảnh ─
  /// Áp dụng các hiệu ứng: filter màu, HDR, timestamp watermark, và lật ảnh selfie.
  /// Output được encode sang JPEG (quality 92) thay vì PNG để:
  ///   - Giảm dung lượng file (~10x nhỏ hơn PNG)
  ///   - Hỗ trợ ghi EXIF metadata đầy đủ (EXIF không được hỗ trợ trong PNG)
  Future<void> _processCapturedPhoto(String sourcePath, String destPath) async {
    final applyHdr = _hdrMode == HdrMode.on || _hdrMode == HdrMode.auto; // Có bật HDR không
    final applyTimestamp = _showTimestamp; // Có hiển thị timestamp không
    final applyGpsWatermark = _showGpsWatermark && (_lastGpsPosition != null); // Có hiển thị GPS watermark không
    final filterMatrix = FilterHelper.getMatrix(_selectedFilter); // Matrix filter màu
    final applyFilter = filterMatrix != null; // Có filter nào được chọn không
    final applyAutoEnhance = _autoEnhance && !applyFilter; // Tự động cân bằng màu & ánh sáng đẹp nhất
    // Lật ảnh chụp: NGƯỢC với setting để khử lật tự động của camera hardware
    final applyMirror = _isFrontCamera && !_mirrorFrontCamera;

    // Kiểm tra file nguồn từ camera có hợp lệ trước khi xử lý
    final srcFile = File(sourcePath);
    if (!srcFile.existsSync() || srcFile.lengthSync() == 0) {
      throw Exception('Dữ liệu ảnh từ cảm biến camera bị rỗng (0 byte).');
    }

    // Nếu không có hiệu ứng nào, chỉ copy file (JPEG gốc từ camera giữ nguyên)
    if (!applyHdr && !applyTimestamp && !applyGpsWatermark && !applyFilter && !applyAutoEnhance && !applyMirror) {
      await srcFile.copy(destPath);
      return;
    }

    ui.Image? image;
    ui.Image? outputImage;
    try {
      final bytes = await srcFile.readAsBytes(); // Đọc file ảnh
      if (bytes.isEmpty) {
        throw Exception('File ảnh gốc từ camera bị rỗng.');
      }
      final codec = await ui.instantiateImageCodec(bytes); // Decode ảnh
      final frame = await codec.getNextFrame(); // Lấy frame đầu tiên
      image = frame.image; // Lấy image object

      final recorder = ui.PictureRecorder(); // Recorder để vẽ lại
      final canvas = Canvas(recorder); // Canvas để vẽ

      // Áp dụng lật ngang cho ảnh selfie camera trước
      if (applyMirror) {
        canvas.save();
        canvas.translate(image.width.toDouble(), 0); // Dịch sang phải
        canvas.scale(-1.0, 1.0); // Lật ngang
      }

      // 1. Layer ảnh gốc (với filter màu/beauty nếu được chọn, hoặc Auto Enhance tối ưu màu & ánh sáng)
      final basePaint = Paint();
      if (applyFilter) {
        basePaint.colorFilter = ColorFilter.matrix(filterMatrix); // Áp dụng filter thủ công
      } else if (applyAutoEnhance) {
        basePaint.colorFilter = ColorFilter.matrix(_currentAutoEnhanceMatrix); // Áp dụng Auto Enhance AI
      }
      canvas.drawImage(image, Offset.zero, basePaint); // Vẽ ảnh gốc

      if (applyHdr) {
        // 2. Layer HDR Shadow Recovery (Screen blend + sáng vùng tối)
        final hdrShadowPaint = Paint()
          ..blendMode = BlendMode.screen // Blend mode screen
          ..colorFilter = const ColorFilter.matrix(<double>[
            0.30, 0.0, 0.0, 0.0, 18, // Red channel
            0.0, 0.30, 0.0, 0.0, 18, // Green channel
            0.0, 0.0, 0.30, 0.0, 18, // Blue channel
            0.0, 0.0, 0.0, 1.0, 0,   // Alpha
          ]);
        canvas.drawImage(image, Offset.zero, hdrShadowPaint); // Vẽ layer shadow

        // 3. Layer tăng độ tương phản & độ rực màu (SoftLight blend)
        final hdrVibrancePaint = Paint()
          ..blendMode = BlendMode.softLight // Blend mode soft light
          ..colorFilter = const ColorFilter.matrix(<double>[
            1.10, 0.0, 0.0, 0.0, 0, // Tăng 10% độ rực
            0.0, 1.10, 0.0, 0.0, 0,
            0.0, 0.0, 1.10, 0.0, 0,
            0.0, 0.0, 0.0, 1.0, 0,
          ]);
        canvas.drawImage(image, Offset.zero, hdrVibrancePaint); // Vẽ layer vibrance
      }

      // Khôi phục transform canvas sau khi lật
      if (applyMirror) {
        canvas.restore();
      }

      // 4. Watermarks: Timestamp & GPS Coordinates
      final fontSize = (image.width * 0.026).clamp(24.0, 72.0); // Kích thước font
      final padding = fontSize * 0.8;
      double currentBottomY = image.height - padding;

      // 4a. Timestamp Watermark (Góc dưới cùng bên phải)
      if (applyTimestamp) {
        final now = DateTime.now();
        final dateStr =
            '${now.day.toString().padLeft(2, '0')}/${now.month.toString().padLeft(2, '0')}/${now.year} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

        final textSpan = TextSpan(
          text: dateStr,
          style: TextStyle(
            color: const Color(0xFFFFE000), // Màu vàng hổ phách
            fontSize: fontSize,
            fontWeight: FontWeight.normal,
            fontFamily: 'monospace',
            shadows: const [
              Shadow(color: Colors.black, offset: Offset(2, 2), blurRadius: 4),
              Shadow(color: Colors.black87, offset: Offset(-1, -1), blurRadius: 3),
            ],
          ),
        );

        final textPainter = TextPainter(
          text: textSpan,
          textDirection: TextDirection.ltr,
        );
        textPainter.layout();

        final x = image.width - textPainter.width - padding;
        final y = currentBottomY - textPainter.height;

        // Nền đen bán trong suốt cho timestamp
        final bgRect = RRect.fromRectAndRadius(
          Rect.fromLTWH(
            x - padding * 0.4,
            y - padding * 0.25,
            textPainter.width + padding * 0.8,
            textPainter.height + padding * 0.5,
          ),
          Radius.circular(padding * 0.35),
        );
        canvas.drawRRect(
          bgRect,
          Paint()..color = Colors.black.withAlpha(100),
        );

        textPainter.paint(canvas, Offset(x, y));
        // Đẩy vị trí GPS lên trên timestamp (cách 1 khoảng vừa phải)
        currentBottomY = y - (padding * 0.5);
      }

      // 4b. GPS Watermark (Hiển thị PHÍA TRÊN timestamp, KHÔNG CÓ NỀN)
      if (applyGpsWatermark && _lastGpsPosition != null) {
        final pos = _lastGpsPosition!;
        final latStr = '${pos.latitude.abs().toStringAsFixed(5)}°${pos.latitude >= 0 ? 'N' : 'S'}';
        final lonStr = '${pos.longitude.abs().toStringAsFixed(5)}°${pos.longitude >= 0 ? 'E' : 'W'}';
        final gpsStr = '📍 $latStr, $lonStr';

        final gpsFontSize = fontSize * 0.85; // Cỡ chữ nhỏ gọn hơn chút so với ngày giờ
        final gpsTextSpan = TextSpan(
          text: gpsStr,
          style: TextStyle(
            color: const Color(0xFFFFE000), // Màu vàng đồng bộ
            fontSize: gpsFontSize,
            fontWeight: FontWeight.w600,
            fontFamily: 'monospace',
            shadows: const [
              // Shadow đậm để đọc rõ trên mọi nền mà không cần màu nền ô
              Shadow(color: Colors.black, offset: Offset(2, 2), blurRadius: 4),
              Shadow(color: Colors.black87, offset: Offset(-1, -1), blurRadius: 4),
              Shadow(color: Colors.black, offset: Offset(1, -1), blurRadius: 3),
              Shadow(color: Colors.black, offset: Offset(-1, 1), blurRadius: 3),
            ],
          ),
        );

        final gpsTextPainter = TextPainter(
          text: gpsTextSpan,
          textDirection: TextDirection.ltr,
        );
        gpsTextPainter.layout();

        final gx = image.width - gpsTextPainter.width - padding;
        final gy = currentBottomY - gpsTextPainter.height;

        // Không vẽ bgRect theo yêu cầu, chỉ vẽ text với shadow bảo vệ
        gpsTextPainter.paint(canvas, Offset(gx, gy));
      }

      final picture = recorder.endRecording(); // Kết thúc vẽ
      outputImage = await picture.toImage(image.width, image.height); // Tạo image từ picture

      // ── Encode sang JPEG trong Isolate riêng (compute) ──────────────────────────
      // Chuyển toàn bộ tác vụ tính toán nặng (decode RGBA + encode JPEG) sang
      // Isolate nền để không gây block Main UI thread (ngăn UI đóng băng 1-3s).
      final byteData = await outputImage.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (byteData != null) {
        final rawBytes = byteData.buffer.asUint8List();
        final width = image.width;
        final height = image.height;

        // Chạy encode JPEG trên Background Isolate
        final jpegBytes = await compute(_encodeJpgTask, {
          'bytes': rawBytes,
          'width': width,
          'height': height,
          'quality': 92,
        });

        await File(destPath).writeAsBytes(jpegBytes); // Ghi file JPEG
      } else {
        await File(sourcePath).copy(destPath); // Fallback: copy JPEG gốc
      }
    } catch (e) {
      debugPrint('Photo processing error: $e, fallback to copy');
      await File(sourcePath).copy(destPath); // Fallback khi lỗi
    } finally {
      // Giải phóng bộ nhớ GPU / RAM của các UI image objects
      image?.dispose();
      outputImage?.dispose();
    }
  }

  // ── Isolate Task: Encode ảnh JPEG trên background thread ────────────────────
  static Uint8List _encodeJpgTask(Map<String, dynamic> params) {
    final Uint8List rawBytes = params['bytes'];
    final int width = params['width'];
    final int height = params['height'];
    final int quality = params['quality'];

    final imgImage = img.Image.fromBytes(
      width: width,
      height: height,
      bytes: rawBytes.buffer,
      order: img.ChannelOrder.rgba, // Canvas Flutter dùng RGBA
    );
    return Uint8List.fromList(img.encodeJpg(imgImage, quality: quality));
  }

  // ── Chụp ảnh đơn ──────────────────────────────────────────────────────────────
  /// Chụp một ảnh đơn, áp dụng hiệu ứng và lưu kèm EXIF metadata
  Future<void> _takePhoto() async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    setState(() => _isTakingPhoto = true);
    try {
      await _captureSound.playCaptureSound();
      final xFile = await _controller!.takePicture(); // Chụp ảnh từ camera
      final dir = await _getSaveDir(false); // Lấy thư mục lưu ảnh
      final filePath = path.join(dir, 'IMG_${DateTime.now().millisecondsSinceEpoch}.jpg'); // Tạo tên file

      await _processCapturedPhoto(xFile.path, filePath); // Xử lý ảnh (filter, HDR, timestamp, mirror)

      // Xóa file tạm thời trong cache của camera để ngăn rác bộ nhớ
      try { File(xFile.path).deleteSync(); } catch (_) {}

      // Ghi EXIF metadata trước khi mở PreviewScreen để tránh xung đột đọc/ghi file cùng lúc
      await _writeExifMetadata(filePath);

      // Đồng bộ file vào Album/Gallery hệ thống
      unawaited(_scanMediaFile(filePath));

      final savedFile = File(filePath);
      if (!savedFile.existsSync() || savedFile.lengthSync() == 0) {
        setState(() => _isTakingPhoto = false);
        if (mounted) {
          _showSnackbar(
            '❌ Không thể hiển thị ảnh preview: File ảnh bị rỗng hoặc lỗi phần cứng camera.',
            Colors.red,
          );
        }
        return;
      }

      setState(() { _isTakingPhoto = false; _lastSavedPath = filePath; _lastSavedIsVideo = false; });
      if (mounted) {
        final isActualSd = filePath.contains('/storage/') && !filePath.contains('/storage/emulated/0');
        final locText = isActualSd ? 'thẻ nhớ microSD' : 'bộ nhớ điện thoại';
        final hdrText = _hdrMode != HdrMode.off ? ' (HDR)' : '';
        _showSnackbar('✅ Đã lưu ảnh$hdrText vào $locText', Colors.green);
        _openPreview(filePath, false); // Mở màn hình xem ảnh
      }
    } catch (e) {
      setState(() => _isTakingPhoto = false);
      debugPrint('Take photo error: $e');
      if (mounted) {
        final msg = e is CameraException
            ? '❌ Lỗi phần cứng camera khi chụp ảnh: ${_formatCameraHardwareError(e)}'
            : '❌ Lỗi khi chụp/lưu ảnh: $e';
        _showSnackbar(msg, Colors.red);
      }
    }
  }

  // ── Chụp liên tiếp (Burst mode) ────────────────────────────────────────────────────────────
  /// Chụp nhiều ảnh liên tiếp với khoảng cách 300ms giữa các frame
  Future<void> _takeBurstPhotos(int count, {bool stopWhenAutoCycleDisabled = false}) async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    setState(() {
      _isBursting = true;
      _burstProgress = 0;
      _burstTotal = count;
    });
    final dir = await _getSaveDir(false); // Lấy thư mục lưu
    String? lastPath;
    int saved = 0;
    for (int i = 0; i < count; i++) {
      if (!mounted || _controller == null) break;
      if (stopWhenAutoCycleDisabled && !_autoCycleEnabled) break;
      try {
        setState(() { _isTakingPhoto = true; _burstProgress = i + 1; }); // Cập nhật tiến trình
        await _captureSound.playCaptureSound();
        final xFile = await _controller!.takePicture(); // Chụp frame
        final filePath = path.join(dir, 'BURST_${DateTime.now().millisecondsSinceEpoch}_${i + 1}.jpg'); // Tên file

        await _processCapturedPhoto(xFile.path, filePath); // Xử lý ảnh

        // Xóa file tạm thời của frame chụp
        try { File(xFile.path).deleteSync(); } catch (_) {}

        // Ghi EXIF metadata ngầm (Fire-and-forget): tiết kiệm ~100ms mỗi frame trong burst mode
        unawaited(_writeExifMetadata(filePath));

        // Đồng bộ từng ảnh burst vào Gallery hệ thống
        unawaited(_scanMediaFile(filePath));

        lastPath = filePath;
        saved++;
        setState(() => _isTakingPhoto = false);
        // Khoảng cách giữa các frame (~300ms)
        if (i < count - 1) await Future.delayed(const Duration(milliseconds: 300));
      } catch (e) {
        setState(() => _isTakingPhoto = false);
        debugPrint('Burst frame ${i + 1} error: $e');
      }
    }
    setState(() {
      _isBursting = false;
      _burstProgress = 0;
      _burstTotal = 0;
      if (lastPath != null) {
        _lastSavedPath = lastPath;
        _lastSavedIsVideo = false;
      }
    });
    if (mounted) {
      if (saved > 0) {
        final locText = _storageLocation == StorageLocation.sdcard ? 'thẻ nhớ SD' : 'điện thoại';
        final hdrText = _hdrMode != HdrMode.off ? ' (HDR)' : '';
        _showSnackbar('✅ Đã lưu $saved/$count ảnh$hdrText vào $locText', Colors.green);
      } else {
        _showSnackbar('❌ Không thể lưu ảnh chụp liên tiếp', Colors.red);
      }
    }
  }

  // ── Tự động chụp 20 giây × 15 tấm (5 phút rồi dừng) ─────────────────────
  /// Bấm chụp: chờ 20s chụp tấm 1, rồi cứ 20s một tấm đến đủ 15 tấm (~5 phút).
  Future<void> _startAutoIntervalCapture() async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    if (_isAutoIntervalCapturing) return;
    setState(() {
      _isAutoIntervalCapturing = true;
      _autoIntervalProgress = 0;
    });
    WakelockPlus.enable();
    final sessionStart = DateTime.now();
    final dir = await _getSaveDir(false);
    String? lastPath;
    int saved = 0;

    for (int i = 0; i < _autoIntervalPhotoCount; i++) {
      if (!mounted || !_isAutoIntervalCapturing) break;
      final target = sessionStart.add(Duration(seconds: _autoIntervalSeconds * (i + 1)));
      final wait = target.difference(DateTime.now());
      if (wait > Duration.zero) {
        _autoIntervalWait = Completer<void>();
        _autoIntervalWaitTimer?.cancel();
        _autoIntervalWaitTimer = Timer(wait, () {
          if (_autoIntervalWait != null && !_autoIntervalWait!.isCompleted) {
            _autoIntervalWait!.complete();
          }
        });
        await _autoIntervalWait!.future;
        _autoIntervalWait = null;
      }
      if (!mounted || !_isAutoIntervalCapturing) break;
      if (_controller == null || !_controller!.value.isInitialized) break;

      try {
        setState(() => _isTakingPhoto = true);
        await _captureSound.playCaptureSound();
        final xFile = await _controller!.takePicture();
        final filePath = path.join(
          dir,
          'AUTO_${DateTime.now().millisecondsSinceEpoch}_${i + 1}.jpg',
        );
        await _processCapturedPhoto(xFile.path, filePath);

        // Xóa file tạm thời
        try { File(xFile.path).deleteSync(); } catch (_) {}

        // Ghi EXIF metadata ngầm (Fire-and-forget)
        unawaited(_writeExifMetadata(filePath));

        // Đồng bộ file vào Album/Gallery
        unawaited(_scanMediaFile(filePath));

        lastPath = filePath;
        saved++;
        setState(() {
          _isTakingPhoto = false;
          _autoIntervalProgress = saved;
          _lastSavedPath = filePath;
          _lastSavedIsVideo = false;
        });
      } catch (e) {
        if (mounted) setState(() => _isTakingPhoto = false);
        debugPrint('Auto interval frame ${i + 1} error: $e');
      }
    }




    _autoIntervalWaitTimer?.cancel();
    _autoIntervalWaitTimer = null;
    if (!mounted) return;
    final wasCancelled = !_isAutoIntervalCapturing;
    setState(() {
      _isAutoIntervalCapturing = false;
      _autoIntervalProgress = 0;
      if (lastPath != null) {
        _lastSavedPath = lastPath;
        _lastSavedIsVideo = false;
      }
    });
    WakelockPlus.disable();
    if (!mounted) return;
    if (saved > 0) {
      final locText = _storageLocation == StorageLocation.sdcard ? 'thẻ nhớ SD' : 'điện thoại';
      final hdrText = _hdrMode != HdrMode.off ? ' (HDR)' : '';
      final prefix = wasCancelled ? 'Đã dừng' : 'Hoàn tất';
      _showSnackbar('$prefix: $saved/$_autoIntervalPhotoCount ảnh$hdrText vào $locText', Colors.green);
    } else if (wasCancelled) {
      _showSnackbar('Đã dừng chụp tự động', Colors.orange);
    } else {
      _showSnackbar('❌ Không thể lưu ảnh tự động', Colors.red);
    }
  }

  void _stopAutoIntervalCapture() {
    _autoIntervalWaitTimer?.cancel();
    _autoIntervalWaitTimer = null;
    if (_autoIntervalWait != null && !_autoIntervalWait!.isCompleted) {
      _autoIntervalWait!.complete();
    }
    _autoIntervalWait = null;
    if (!_isAutoIntervalCapturing) return;
    setState(() => _isAutoIntervalCapturing = false);
  }

  // ── Tự động chụp 10 ảnh / quay 2 phút liên hoàn (10s chờ -> thực hiện -> 10s chờ -> lặp lại) ──
  /// Bắt đầu đếm ngược 10 giây trước khi thực hiện chụp 10 ảnh hoặc quay video 2 phút
  void _startAutoCycleCountdown() {
    if (!_autoCycleEnabled || !mounted) return;
    if (_controller == null || !_controller!.value.isInitialized || _isInitializing) return;
    if (_isRecording || _isBursting || _isAutoIntervalCapturing || _isAutoCycleRunning) return;

    _autoCycleTimer?.cancel();
    setState(() {
      _isAutoCycleCountingDown = true;
      _autoCycleCountdown = _autoCycleDelaySeconds;
    });

    _autoCycleTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || !_autoCycleEnabled) {
        timer.cancel();
        if (mounted) {
          setState(() {
            _isAutoCycleCountingDown = false;
            _autoCycleCountdown = 0;
          });
        }
        return;
      }
      if (_autoCycleCountdown > 1) {
        setState(() => _autoCycleCountdown--);
      } else {
        timer.cancel();
        setState(() {
          _isAutoCycleCountingDown = false;
          _autoCycleCountdown = 0;
        });
        _executeAutoCycleAction();
      }
    });
  }

  /// Thực thi hành động theo chế độ hiện tại: chụp 10 ảnh liên tiếp hoặc quay video 2 phút
  Future<void> _executeAutoCycleAction() async {
    if (!_autoCycleEnabled || !mounted) return;
    if (_controller == null || !_controller!.value.isInitialized || _isInitializing) return;

    setState(() => _isAutoCycleRunning = true);

    if (_mode == CameraMode.photo) {
      await _takeBurstPhotos(_autoCyclePhotoCount, stopWhenAutoCycleDisabled: true);
      if (!mounted) return;
      setState(() => _isAutoCycleRunning = false);
      // Nếu chế độ vẫn bật, đếm ngược 10 giây rồi chụp tiếp
      if (_autoCycleEnabled) {
        _startAutoCycleCountdown();
      }
    } else {
      await _startRecording(autoCycleLimitSeconds: _autoCycleVideoSeconds);
    }
  }

  /// Tạm dừng chu kỳ tự động (khi app vào background hoặc chuyển camera/chế độ) nhưng giữ nguyên cài đặt
  void _pauseAutoCycle() {
    _autoCycleTimer?.cancel();
    _autoCycleTimer = null;
    _autoCycleVideoStopTimer?.cancel();
    _autoCycleVideoStopTimer = null;
    if (mounted) {
      setState(() {
        _isAutoCycleCountingDown = false;
        _autoCycleCountdown = 0;
        _isAutoCycleRunning = false;
      });
    }
  }

  /// Dừng và tắt hẳn chế độ tự động chụp / quay liên hoàn
  Future<void> _stopAutoCycle({bool disablePreference = true}) async {
    _autoCycleTimer?.cancel();
    _autoCycleTimer = null;
    _autoCycleVideoStopTimer?.cancel();
    _autoCycleVideoStopTimer = null;
    final wasRecordingCycle = _isRecording && _isAutoCycleRunning;
    if (mounted) {
      setState(() {
        if (disablePreference) _autoCycleEnabled = false;
        _isAutoCycleCountingDown = false;
        _autoCycleCountdown = 0;
        _isAutoCycleRunning = false;
      });
    }
    if (disablePreference) {
      unawaited(_savePreference('pref_auto_cycle_enabled', false));
    }
    if (wasRecordingCycle) {
      await _stopRecording(openPreviewAfter: false);
    }
  }

  // ── Quay video ───────────────────────────────────────────────────────────
  /// Xử lý nút quay video: bắt đầu hoặc dừng
  Future<void> _handleVideoButton() async {
    if (_isRecording) {
      if (_isAutoCycleRunning) {
        await _stopAutoCycle(disablePreference: true);
        if (mounted) {
          _showSnackbar('Đã dừng chế độ tự động quay', Colors.orange);
        }
      } else {
        await _stopRecording();
      }
    } else {
      await _startRecording();
    }
  }

  /// Bắt đầu quay video
  Future<void> _startRecording({int? autoCycleLimitSeconds}) async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    try {
      await _captureSound.playCaptureSound();
      await _controller!.startVideoRecording(); // Bắt đầu ghi
      WakelockPlus.enable(); // Giữ màn hình không tắt
      setState(() { _isRecording = true; _recordingElapsed = 0; });
      _recordingTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        setState(() => _recordingElapsed++); // Đếm thời gian quay
      });
      if (autoCycleLimitSeconds != null) {
        _autoCycleVideoStopTimer?.cancel();
        _autoCycleVideoStopTimer = Timer(Duration(seconds: autoCycleLimitSeconds), () async {
          if (_isRecording) {
            await _stopRecording(openPreviewAfter: false);
            if (!mounted) return;
            setState(() => _isAutoCycleRunning = false);
            // Nếu không dừng hoặc tắt chế độ thì đếm ngược 10 giây rồi quay tiếp
            if (_autoCycleEnabled) {
              _startAutoCycleCountdown();
            }
          }
        });
      } else {
        final limit = _videoDurationSeconds(_selectedVideoDuration);
        if (limit > 0) {
          _autoStopTimer = Timer(Duration(seconds: limit), () {
            if (_isRecording) _stopRecording(); // Tự động dừng sau thời gian limit
          });
        }
      }
    } on CameraException catch (e) {
      debugPrint('Start recording error: $e');
      if (autoCycleLimitSeconds != null && mounted) {
        setState(() => _isAutoCycleRunning = false);
      }
    }
  }

  /// Dừng quay video và lưu file
  Future<void> _stopRecording({bool openPreviewAfter = true}) async {
    if (_controller == null || !_isRecording) return;
    _recordingTimer?.cancel();
    _autoStopTimer?.cancel();
    _autoCycleVideoStopTimer?.cancel();

    // Đánh dấu không đang quay ngay để UI cập nhật và tránh dừng 2 lần
    setState(() { _isRecording = false; _recordingElapsed = 0; });

    XFile? xFile;
    try {
      xFile = await _controller!.stopVideoRecording(); // Dừng ghi
    } catch (e) {
      WakelockPlus.disable();
      debugPrint('stopVideoRecording error: $e');
      if (mounted) _showSnackbar('❌ Lỗi dừng ghi video: $e', Colors.red);
      return;
    }

    WakelockPlus.disable();

    // Hiển thị tiến trình lưu (quan trọng cho file lớn trên SD card)
    if (mounted) {
      _showSnackbar('💾 Đang lưu video, vui lòng chờ...', Colors.blueGrey);
    }

    if (xFile == null) {
      if (mounted) _showSnackbar('❌ Không lấy được dữ liệu video', Colors.red);
      return;
    }

    try {
      final srcPath = xFile.path;
      final srcFile = File(srcPath);

      // Kiểm tra file nguồn tồn tại và có nội dung
      if (!srcFile.existsSync() || srcFile.lengthSync() == 0) {
        throw Exception('File video tạm rỗng hoặc không tồn tại: $srcPath');
      }

      final srcSize = srcFile.lengthSync();
      debugPrint('Video source: $srcPath (${(srcSize / 1024 / 1024).toStringAsFixed(1)} MB)');

      // Xác định thư mục đích
      final dir = await _getSaveDir(true);
      final fileName = 'VID_${DateTime.now().millisecondsSinceEpoch}.mp4';
      final destPath = path.join(dir, fileName);

      // ── Streaming copy: chunk-by-chunk để tránh OOM với file lớn ──
      // Quan trọng cho SD card: File.copy() có thể crash với file > 100MB
      // vì Android giới hạn kích thước copy cross-filesystem.
      await _streamCopyFile(srcPath, destPath);

      // Kiểm tra file đích được ghi đúng (ít nhất 95% kích thước nguồn)
      final destFile = File(destPath);
      final destSize = destFile.existsSync() ? destFile.lengthSync() : 0;
      if (destSize < (srcSize * 0.95).toInt()) {
        throw Exception(
          'File đích không đủ dung lượng: ${(destSize / 1024 / 1024).toStringAsFixed(1)} MB '
          '/ ${(srcSize / 1024 / 1024).toStringAsFixed(1)} MB',
        );
      }

      debugPrint('Video saved: $destPath (${(destSize / 1024 / 1024).toStringAsFixed(1)} MB)');

      // Xóa file tạm nguồn để giải phóng storage camera
      try { srcFile.deleteSync(); } catch (_) {}

      // Đồng bộ video vào Album/Gallery hệ thống
      unawaited(_scanMediaFile(destPath));

      if (mounted) {
        setState(() { _lastSavedPath = destPath; _lastSavedIsVideo = true; });
        final locText = _storageLocation == StorageLocation.sdcard ? 'thẻ nhớ SD' : 'điện thoại';
        _showSnackbar('✅ Đã lưu video vào $locText', Colors.green);
        if (openPreviewAfter) {
          _openPreview(destPath, true); // Mở màn hình xem video
        }
      }
    } catch (e) {
      debugPrint('Save video error: $e');
      if (mounted) {
        // Thử fallback: lưu vào bộ nhớ trong điện thoại
        await _saveVideoFallbackToPhone(xFile.path, e.toString());
      }
    }
  }

  /// Copy file chunk-by-chunk để tránh OOM với file video lớn (hundreds of MB)
  /// và không block main thread
  Future<void> _streamCopyFile(String srcPath, String destPath) async {
    final src = File(srcPath);
    final dest = File(destPath);

    // Đảm bảo thư mục cha tồn tại
    final parent = dest.parent;
    if (!parent.existsSync()) {
      parent.createSync(recursive: true);
    }

    final input = src.openRead();
    final output = dest.openWrite();
    try {
      // pipe() streams chunk-by-chunk và tự động gọi close() khi xong
      // đảm bảo dữ liệu được flush và commit — KHÔNG gọi flush() hoặc close()
      // lại sau pipe() hoặc sẽ throw StateError.
      await input.pipe(output);
    } catch (e) {
      // Xóa file đích partial khi lỗi
      try {
        if (dest.existsSync()) dest.deleteSync();
      } catch (_) {}
      rethrow;
    }
  }

  /// Fallback: nếu lưu SD card thất bại, thử lưu vào bộ nhớ trong điện thoại
  Future<void> _saveVideoFallbackToPhone(String srcPath, String originalError) async {
    debugPrint('Attempting phone storage fallback after: $originalError');
    try {
      final srcFile = File(srcPath);
      if (!srcFile.existsSync()) {
        _showSnackbar('❌ Lỗi lưu video: file tạm không còn tồn tại', Colors.red);
        return;
      }

      // Tạm thời ép buộc lưu vào bộ nhớ trong
      final prevStorage = _storageLocation;
      _storageLocation = StorageLocation.phone;
      final dir = await _getSaveDir(true);
      _storageLocation = prevStorage;

      final fileName = 'VID_RECOVERY_${DateTime.now().millisecondsSinceEpoch}.mp4';
      final destPath = path.join(dir, fileName);

      await _streamCopyFile(srcPath, destPath);
      try { srcFile.deleteSync(); } catch (_) {}

      // Đồng bộ video fallback vào Gallery
      unawaited(_scanMediaFile(destPath));

      if (mounted) {
        setState(() { _lastSavedPath = destPath; _lastSavedIsVideo = true; });
        _showSnackbar(
          '⚠️ SD card lỗi — Đã tự động lưu vào điện thoại thay thế',
          Colors.orange,
        );
        _openPreview(destPath, true);
      }
    } catch (fallbackError) {
      debugPrint('Fallback also failed: $fallbackError');
      if (mounted) {
        _showSnackbar(
          '❌ Không thể lưu video: SD card lỗi & điện thoại cũng thất bại.\n$originalError',
          Colors.red,
        );
      }
    }
  }

  /// Mở màn hình xem ảnh/video
  Future<void> _openPreview(String filePath, bool isVideo) async {
    await Navigator.push(context, MaterialPageRoute(
      builder: (_) => PreviewScreen(filePath: filePath, isVideo: isVideo),
    ));
    if (!mounted) return;
    // Nếu camera bị mất kết nối hoặc lỗi phần cứng khi quay lại từ PreviewScreen, tự động khởi tạo lại
    if (_controller == null || !_controller!.value.isInitialized || _controller!.value.hasError) {
      setState(() => _isInitializing = true);
      await _initCamera();
    }
  }

  /// Hiển thị thông báo SnackBar
  void _showSnackbar(String msg, Color color, {Duration duration = const Duration(seconds: 2)}) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: color,
      duration: duration,
    ));
  }

  // ── Đổi chất lượng camera ─────────────────────────────────────────────────────────────
  Future<void> _changeQuality(ResolutionPreset preset) async {
    if (_isRecording) return; // Không đổi khi đang quay
    setState(() { _resolution = preset; _isInitializing = true; });
    // Lưu cài đặt độ phân giải vào SharedPreferences để giữ nguyên sau khi đóng app
    final resKey = preset == ResolutionPreset.veryHigh ? 'veryHigh' : 'high';
    unawaited(_savePreference('pref_resolution', resKey));
    await _initCamera(); // Khởi tạo lại camera với chất lượng mới
  }

  // ─────────────────────────────────────────────────────────────────────────────
  // BUILD UI
  // ─────────────────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          children: [
            // Preview camera (background layer)
            Positioned.fill(
              child: Column(
                children: [
                  SizedBox(height: 60), // Spacer cho topBar
                  Expanded(child: _buildPreviewArea()),
                  _buildBottomControls(),
                ],
              ),
            ),
            // TopBar (foreground layer - luôn ở trên cùng)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: _buildTopBar(),
            ),
          ],
        ),
      ),
    );
  }

  // ── Thanh điều khiển trên cùng ───────────────────────────────────────────────────────────
  /// Hiển thị: Flash, HDR, Filter, Chống rung, Timer quay, và các nút Grid/Settings
  Widget _buildTopBar() {
    return Container(
      color: Colors.black,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // ── Trái: Flash, HDR, Filter, Chống rung, và Tiêu đề (Có thể scroll) ──
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Nút Flash
                  IconButton(
                    icon: Icon(
                      _flashIcon,
                      color: _flashMode != FlashMode.off ? const Color(0xFFFFD700) : Colors.white,
                    ),
                    onPressed: _toggleFlash,
                    tooltip: _mode == CameraMode.photo ? 'Đèn Flash' : 'Đèn chiếu sáng (Torch)',
                  ),
                  // Nút HDR (chỉ chế độ ảnh)
                  if (_mode == CameraMode.photo) ...[
                    const SizedBox(width: 2),
                    GestureDetector(
                      onTap: _cycleHdrMode,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                        decoration: BoxDecoration(
                          color: _hdrMode != HdrMode.off
                              ? const Color(0xFFFFD700).withAlpha(35)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: _hdrMode != HdrMode.off
                                ? const Color(0xFFFFD700)
                                : Colors.white24,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _hdrMode == HdrMode.on
                                  ? Icons.hdr_on
                                  : _hdrMode == HdrMode.auto
                                      ? Icons.hdr_auto
                                      : Icons.hdr_off,
                              size: 14,
                              color: _hdrMode != HdrMode.off
                                  ? const Color(0xFFFFD700)
                                  : Colors.white70,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              _hdrMode == HdrMode.on
                                  ? 'HDR'
                                  : _hdrMode == HdrMode.auto
                                      ? 'HDR A'
                                      : 'HDR TẮT',
                              style: TextStyle(
                                color: _hdrMode != HdrMode.off
                                    ? const Color(0xFFFFD700)
                                    : Colors.white70,
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 4),
                  // Nút bật/tắt thanh chọn Filter & Làm đẹp
                  GestureDetector(
                    onTap: () => setState(() => _showFilterBar = !_showFilterBar),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                      decoration: BoxDecoration(
                        color: _selectedFilter != CameraFilter.none || _showFilterBar
                            ? const Color(0xFFFFD700).withAlpha(35)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: _selectedFilter != CameraFilter.none || _showFilterBar
                              ? const Color(0xFFFFD700)
                              : Colors.white24,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.auto_awesome,
                            size: 14,
                            color: _selectedFilter != CameraFilter.none || _showFilterBar
                                ? const Color(0xFFFFD700)
                                : Colors.white70,
                          ),
                          if (_selectedFilter != CameraFilter.none) ...[
                            const SizedBox(width: 3),
                            Text(
                              FilterHelper.getLabel(_selectedFilter),
                              style: const TextStyle(
                                color: Color(0xFFFFD700),
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  // Nút chuyển nhanh Chống Rung OIS / Super Steady
                  GestureDetector(
                    onTap: _cycleStabilizationMode,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                      decoration: BoxDecoration(
                        color: _stabilizationMode != StabilizationMode.off
                            ? const Color(0xFFFFD700).withAlpha(35)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: _stabilizationMode != StabilizationMode.off
                              ? const Color(0xFFFFD700)
                              : Colors.white24,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _stabilizationMode == StabilizationMode.superSteady
                                ? Icons.motion_photos_auto
                                : _stabilizationMode == StabilizationMode.standard
                                    ? Icons.motion_photos_on
                                    : Icons.motion_photos_off,
                            size: 14,
                            color: _stabilizationMode != StabilizationMode.off
                                ? const Color(0xFFFFD700)
                                : Colors.white70,
                          ),
                          const SizedBox(width: 3),
                          Text(
                            _stabilizationMode == StabilizationMode.superSteady
                                ? 'STEADY'
                                : _stabilizationMode == StabilizationMode.standard
                                    ? 'OIS'
                                    : 'OIS TẮT',
                            style: TextStyle(
                              color: _stabilizationMode != StabilizationMode.off
                                  ? const Color(0xFFFFD700)
                                  : Colors.white70,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  // Timer quay hoặc Tiêu đề chế độ
                  if (_isRecording)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.red.withAlpha(40),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.red.withAlpha(120)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.fiber_manual_record, color: Colors.red, size: 14),
                          const SizedBox(width: 6),
                          Text(
                            _formatDuration(_recordingElapsed),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                              fontFamily: 'monospace',
                            ),
                          ),
                          if (_selectedVideoDuration != 'Tắt')
                            Text(
                              ' / $_selectedVideoDuration',
                              style: const TextStyle(color: Colors.white70, fontSize: 12),
                            ),
                        ],
                      ),
                    )
                  else
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Text(
                        _mode == CameraMode.photo ? 'CHỤP ẢNH' : 'QUAY VIDEO',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 1.0,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),

          const SizedBox(width: 6),

          // ── Phải: Nút Lưới & Cài đặt (LUÔN HIỂN THỊ, KHÔNG BỊ ẨN) ──
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Nút Toggle Lưới 9 ô
              Tooltip(
                message: _showGrid ? 'Tắt lưới 9 ô' : 'Bật lưới 9 ô',
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: () => setState(() => _showGrid = !_showGrid),
                    borderRadius: BorderRadius.circular(20),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: _showGrid
                            ? const Color(0xFFFFD700).withAlpha(45)
                            : Colors.white.withAlpha(25),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: _showGrid ? const Color(0xFFFFD700) : Colors.white38,
                          width: 1.2,
                        ),
                        boxShadow: _showGrid
                            ? [
                                BoxShadow(
                                  color: const Color(0xFFFFD700).withAlpha(90),
                                  blurRadius: 6,
                                  spreadRadius: 1,
                                )
                              ]
                            : null,
                      ),
                      child: Icon(
                        _showGrid ? Icons.grid_on : Icons.grid_off,
                        color: _showGrid ? const Color(0xFFFFD700) : Colors.white,
                        size: 20,
                      ),
                    ),
                  ),
                ),
              ),

              const SizedBox(width: 8),

              // Nút Cài đặt Camera
              Tooltip(
                message: 'Cài đặt camera',
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: () => setState(() => _showSettings = !_showSettings),
                    borderRadius: BorderRadius.circular(20),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: _showSettings
                            ? const Color(0xFFFFD700).withAlpha(45)
                            : Colors.white.withAlpha(25),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: _showSettings ? const Color(0xFFFFD700) : Colors.white38,
                          width: 1.2,
                        ),
                        boxShadow: _showSettings
                            ?  [
                                BoxShadow(
                                  color: const Color(0xFFFFD700).withAlpha(90),
                                  blurRadius: 6,
                                  spreadRadius: 1,
                                )
                              ]
                            : null,
                      ),
                      child: Icon(
                        Icons.tune,
                        color: _showSettings ? const Color(0xFFFFD700) : Colors.white,
                        size: 20,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ── Preview camera (đúng tỷ lệ, pinch-zoom, chống rung & filter real-time) ──
  /// Xây dựng widget preview camera với các hiệu ứng: chống rung, filter, lật ảnh, và gesture zoom
  Widget _buildCameraPreview() {
    final previewSize = _controller!.value.previewSize;
    if (previewSize == null) {
      return CameraPreview(_controller!);
    }

    final double sensorW = previewSize.height; // Chiều rộng landscape → trục chiều cao portrait
    final double sensorH = previewSize.width;  // Chiều cao landscape → trục chiều rộng portrait

    // Thử thay thế OverflowBox bằng cách đơn giản hơn để tránh tràn lên topBar
    Widget preview = SizedBox(
      width: double.infinity,
      height: double.infinity,
      child: FittedBox(
        fit: BoxFit.cover, // Chứa trong khung để không tràn lên topBar
        child: SizedBox(
          width: sensorW,
          height: sensorH,
          child: CameraPreview(_controller!),
        ),
      ),
    );

    // Áp dụng buffer scale để giảm rung khi Super Steady bật
    if (_stabilizationMode == StabilizationMode.superSteady) {
      preview = Transform.scale(
        scale: 1.04, // Scale nhẹ để có room cho crop
        child: preview,
      );
    }

    // Áp dụng filter màu/beauty real-time 60 FPS GPU (hoặc Auto Enhance AI cân bằng màu & ánh sáng)
    final matrix = FilterHelper.getMatrix(_selectedFilter);
    if (matrix != null) {
      preview = ColorFiltered(
        colorFilter: ColorFilter.matrix(matrix),
        child: preview,
      );
    } else if (_autoEnhance) {
      preview = ColorFiltered(
        colorFilter: ColorFilter.matrix(_currentAutoEnhanceMatrix),
        child: preview,
      );
    }

    // Preview camera trước: LUÔN không lật (giống camera sau)
    // Không phụ thuộc setting lật ảnh
    // (Đã xóa logic lật preview)

    // Gesture Tap to Focus & Pinch to Zoom
    return LayoutBuilder(
      builder: (context, constraints) {
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (details) => _onTapToFocus(details, constraints),
          onScaleStart: (details) {
            _baseScale = _currentZoom; // Lưu scale cơ bản khi bắt đầu pinch
          },
          onScaleUpdate: (details) {
            final newZoom = (_baseScale * details.scale).clamp(_minAvailableZoom, _maxAvailableZoom);
            _setZoom(newZoom); // Cập nhật zoom
          },
          child: preview,
        );
      },
    );
  }

  // ── Khu vực preview ──────────────────────────────────────────────────────────────
  /// Xây dựng khu vực preview với các overlay: lưới, flash, countdown, badges, settings, focus ring
  Widget _buildPreviewArea() {
    if (_isInitializing) {
      return const Center(child: CircularProgressIndicator(color: Color(0xFFFFD700)));
    }
    if (_cameraError != null ||
        _controller == null ||
        !_controller!.value.isInitialized ||
        _controller!.value.hasError) {
      final reason = _cameraError ??
          _controller?.value.errorDescription ??
          'Không thể kết nối phần cứng camera hoặc chưa được cấp quyền truy cập.';
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.videocam_off_outlined, color: Colors.redAccent, size: 52),
              const SizedBox(height: 12),
              const Text(
                'Không thể hiển thị ảnh preview từ camera',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                reason,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, fontSize: 13),
              ),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: () {
                  setState(() {
                    _isInitializing = true;
                    _cameraError = null;
                  });
                  _initCamera();
                },
                icon: const Icon(Icons.refresh),
                label: const Text('Thử khởi động lại camera'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFFFD700),
                  foregroundColor: Colors.black,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Stack(
      clipBehavior: Clip.none, // Không clip để tránh cắt các overlay
      children: [
        // ── Preview camera: lấp đầy màn hình, giữ tỷ lệ sensor (không méo) ──
        Positioned.fill(
          child: _buildCameraPreview(),
        ),

      // Focus Ring Animation (Vòng tròn lấy nét và đo sáng màu vàng)
      if (_focusPointScreen != null)
        Positioned(
          left: _focusPointScreen!.dx - 35,
          top: _focusPointScreen!.dy - 35,
          child: IgnorePointer(
            child: AnimatedBuilder(
              animation: _focusAnimController,
              builder: (context, child) {
                return Opacity(
                  opacity: _focusOpacityAnim.value,
                  child: Transform.scale(
                    scale: _focusScaleAnim.value,
                    child: Container(
                      width: 70,
                      height: 70,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: const Color(0xFFFFD700),
                          width: 1.8,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(0xFFFFD700).withAlpha(100),
                            blurRadius: 8,
                            spreadRadius: 1,
                          ),
                        ],
                      ),
                      child: Center(
                        child: Container(
                          width: 6,
                          height: 6,
                          decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            color: Color(0xFFFFD700),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),

      // Lưới 9 ô (rule of thirds)
      if (_showGrid) _buildGridOverlay(),

      // Flash nháy khi chụp
      if (_isTakingPhoto)
        Positioned.fill(child: Container(color: Colors.white.withAlpha(200))),

      // Overlay đếm ngược
      if (_isPhotoCountingDown)
        Positioned.fill(
          child: Container(
            color: Colors.black.withAlpha(140),
            child: Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text('$_photoCountdown',
                    style: const TextStyle(
                      color: Colors.white, fontSize: 100,
                      fontWeight: FontWeight.bold,
                      shadows: [Shadow(color: Colors.black, blurRadius: 16)],
                    )),
                const SizedBox(height: 12),
                const Text('Chạm để huỷ',
                    style: TextStyle(color: Colors.white70, fontSize: 16)),
              ]),
            ),
          ),
        ),

      // Overlay tiến trình chụp liên tiếp
      if (_isBursting)
        Positioned(
          bottom: 16, left: 0, right: 0,
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.black.withAlpha(200),
                borderRadius: BorderRadius.circular(30),
                border: Border.all(color: const Color(0xFFFFD700), width: 1),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.burst_mode, color: Color(0xFFFFD700), size: 20),
                const SizedBox(width: 8),
                Text(
                  '$_burstProgress / $_burstTotal tấm',
                  style: const TextStyle(
                    color: Colors.white, fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ]),
            ),
          ),
        ),

      // Overlay trạng thái tự động chụp 10 ảnh / quay 2 phút liên hoàn
      if (_autoCycleEnabled && (_isAutoCycleCountingDown || _isAutoCycleRunning))
        Positioned(
          top: 12,
          left: 12,
          right: 12,
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.black.withAlpha(205),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: _isAutoCycleRunning ? Colors.redAccent : const Color(0xFFFFD700),
                  width: 1.2,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _isAutoCycleCountingDown
                        ? Icons.hourglass_bottom
                        : (_mode == CameraMode.photo ? Icons.burst_mode : Icons.videocam),
                    color: _isAutoCycleRunning ? Colors.redAccent : const Color(0xFFFFD700),
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      _isAutoCycleCountingDown
                          ? (_mode == CameraMode.photo
                              ? 'Tự động chụp 10 tấm sau ${_autoCycleCountdown}s'
                              : 'Tự động quay 2 phút sau ${_autoCycleCountdown}s')
                          : (_mode == CameraMode.photo
                              ? 'Tự động chụp: $_burstProgress / $_autoCyclePhotoCount tấm'
                              : 'Tự động quay: ${_formatDuration(_recordingElapsed)} / 02:00'),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 10),
                  GestureDetector(
                    onTap: () => _stopAutoCycle(disablePreference: true),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.red.withAlpha(220),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Text(
                        'Tắt',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),

      if (_isAutoIntervalCapturing)
        Positioned(
          bottom: 16, left: 0, right: 0,
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.black.withAlpha(200),
                borderRadius: BorderRadius.circular(30),
                border: Border.all(color: const Color(0xFFFFD700), width: 1),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.timer, color: Color(0xFFFFD700), size: 20),
                    const SizedBox(width: 8),
                    Text(
                      'Tự động 20s  $_autoIntervalProgress / $_autoIntervalPhotoCount',
                      style: const TextStyle(
                        color: Colors.white, fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ]),
                  const SizedBox(height: 4),
                  const Text(
                    'Chạm nút chụp để dừng',
                    style: TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
        ),

      // Badge burst (góc trái trên) khi burst mode bật nhưng không đang chụp
      if (_burstCount > 0 && !_isBursting && !_isAutoIntervalCapturing)
        Positioned(
          top: 10, left: 10,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: const Color(0xFFFFD700),
              borderRadius: BorderRadius.circular(12),
              boxShadow: const [
                BoxShadow(color: Colors.black45, blurRadius: 4, offset: Offset(0, 2)),
              ],
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.burst_mode, size: 13, color: Colors.black87),
              const SizedBox(width: 4),
              Text(
                '$_burstCount tấm',
                style: const TextStyle(
                  color: Colors.black87, fontSize: 11,
                  fontWeight: FontWeight.bold),
              ),
            ]),
          ),
        ),

      if (_autoIntervalEnabled && !_isAutoIntervalCapturing)
        Positioned(
          top: 10, left: 10,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: const Color(0xFFFFD700),
              borderRadius: BorderRadius.circular(12),
              boxShadow: const [
                BoxShadow(color: Colors.black45, blurRadius: 4, offset: Offset(0, 2)),
              ],
            ),
            child: const Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.timer, size: 13, color: Colors.black87),
              SizedBox(width: 4),
              Text(
                'Tự động 20s · 15 tấm',
                style: TextStyle(
                    color: Colors.black87, fontSize: 11,
                    fontWeight: FontWeight.bold),
              ),
            ]),
          ),
        ),

      // Badges: Chống rung + Filter + Chất lượng + HDR (góc phải trên)
      Positioned(
        top: 10, right: 10,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Badge chống rung
            if (_stabilizationMode != StabilizationMode.off) ...[
              Container(
                margin: const EdgeInsets.only(right: 6),
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFD700),
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: const [
                    BoxShadow(color: Colors.black38, blurRadius: 4, offset: Offset(0, 1)),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _stabilizationMode == StabilizationMode.superSteady
                          ? Icons.motion_photos_auto
                          : Icons.motion_photos_on,
                      size: 11,
                      color: Colors.black,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      _stabilizationMode == StabilizationMode.superSteady ? 'STEADY' : 'OIS',
                      style: const TextStyle(
                        color: Colors.black, fontSize: 10, fontWeight: FontWeight.w800),
                    ),
                  ],
                ),
              ),
            ],
            // Badge filter
            if (_selectedFilter != CameraFilter.none) ...[
              Container(
                margin: const EdgeInsets.only(right: 6),
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFD700),
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: const [
                    BoxShadow(color: Colors.black38, blurRadius: 4, offset: Offset(0, 1)),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.auto_awesome, size: 11, color: Colors.black),
                    const SizedBox(width: 3),
                    Text(
                      FilterHelper.getLabel(_selectedFilter),
                      style: const TextStyle(
                        color: Colors.black, fontSize: 10, fontWeight: FontWeight.w800),
                    ),
                  ],
                ),
              ),
            ],
            // Badge Auto Enhance AI (khi không có filter thủ công nào đang bật)
            if (_autoEnhance && _selectedFilter == CameraFilter.none) ...[
              Container(
                margin: const EdgeInsets.only(right: 6),
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.deepPurple.withAlpha(200),
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: const [
                    BoxShadow(color: Colors.black38, blurRadius: 4, offset: Offset(0, 1)),
                  ],
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.auto_fix_high, size: 11, color: Colors.white),
                    SizedBox(width: 3),
                    Text(
                      'AI ✨',
                      style: TextStyle(
                        color: Colors.white, fontSize: 10, fontWeight: FontWeight.w800),
                    ),
                  ],
                ),
              ),
            ],
            // Badge HDR (chỉ chế độ ảnh)
            if (_mode == CameraMode.photo && _hdrMode != HdrMode.off) ...[
              Container(
                margin: const EdgeInsets.only(right: 6),
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFD700).withAlpha(220),
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: const [
                    BoxShadow(color: Colors.black38, blurRadius: 4, offset: Offset(0, 1)),
                  ],
                ),
                child: Text(
                  _hdrMode == HdrMode.on ? 'HDR' : 'HDR AUTO',
                  style: const TextStyle(
                    color: Colors.black, fontSize: 10, fontWeight: FontWeight.w800),
                ),
              ),
            ],
            // Badge chất lượng
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.black.withAlpha(160),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFFFD700).withAlpha(120), width: 0.8),
              ),
              child: Text(
                _resolution == ResolutionPreset.veryHigh ? 'Full HD' : 'HD',
                style: const TextStyle(
                  color: Color(0xFFFFD700), fontSize: 11, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      ),

      // ── Thanh chọn Filter nhanh (trên thanh điều khiển dưới) ──
      if (_showFilterBar)
        Positioned(
          bottom: 12,
          left: 12,
          right: 12,
          child: FilterCarouselBar(
            selected: _selectedFilter,
            onSelected: (filter) {
              setState(() => _selectedFilter = filter);
            },
          ),
        ),

      // Panel cài đặt
      if (_showSettings) _buildSettingsPanel(),
    ]);
  }

  // ── Panel cài đặt ────────────────────────────────────────────────────────────
  /// Hiển thị panel cài đặt ở dưới cùng với các tùy chọn: chống rung, filter, lưới, lật ảnh, chất lượng, HDR, timer, burst, timestamp, storage
  Widget _buildSettingsPanel() {
    return Positioned(
      bottom: 0, left: 0, right: 0,
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.65, // Tối đa 65% chiều cao màn hình
        ),
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
        decoration: BoxDecoration(
          color: const Color(0xFF18181A),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border.all(color: const Color(0xFF38383A), width: 1),
          boxShadow: const [
            BoxShadow(
              color: Colors.black87,
              blurRadius: 20,
              spreadRadius: 5,
              offset: Offset(0, -4),
            ),
          ],
        ),
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Header với tiêu đề và nút đóng
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.tune, color: Color(0xFFFFD700), size: 18),
                      SizedBox(width: 8),
                      Text(
                        'CÀI ĐẶT CAMERA',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.8,
                        ),
                      ),
                    ],
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white70, size: 20),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    onPressed: () => setState(() => _showSettings = false),
                    tooltip: 'Đóng cài đặt',
                  ),
                ],
              ),
              const Divider(color: Color(0xFF333336), height: 22, thickness: 1),

              // Chống rung OIS / EIS / Super Steady
              StabilizationSelector(
                selected: _stabilizationMode,
                onChanged: (mode) {
                  setState(() => _stabilizationMode = mode);
                  _savePreference('pref_stabilization_mode', mode.index);
                  _applyStabilization();
                },
              ),
              const SizedBox(height: 18),

              // Bộ lọc màu & Làm đẹp
              FilterSettingsSelector(
                selected: _selectedFilter,
                onChanged: (filter) {
                  setState(() => _selectedFilter = filter);
                  _savePreference('pref_selected_filter', filter.index);
                },
              ),
              const SizedBox(height: 18),

              // Lưới 9 ô (Rule of thirds)
              _buildGridSettingsSelector(),
              const SizedBox(height: 18),

              // Lật ảnh (Mirror / Selfie Flip) — hiển thị cho cả 2 camera,
              // mặc định BẬT khi camera trước đang hoạt động
              _buildMirrorSettingsSelector(),
              const SizedBox(height: 18),

              CaptureSoundSelector(
                selected: _captureSound.source,
                customFileName: _captureSound.customFileName,
                onChanged: (v) async {
                  await _captureSound.setSource(v);
                  if (v == CaptureSoundSource.customFile &&
                      (_captureSound.customPath == null ||
                          _captureSound.customPath!.isEmpty)) {
                    await _captureSound.pickCustomSound();
                  }
                  if (mounted) setState(() {});
                },
                onPickFile: () async {
                  final ok = await _captureSound.pickCustomSound();
                  if (mounted) {
                    setState(() {});
                    if (ok) {
                      _showSnackbar('Đã chọn ${_captureSound.customFileName}', Colors.green);
                    }
                  }
                },
                onPreview: () => _captureSound.preview(),
              ),
              const SizedBox(height: 18),

              // Chất lượng
              QualitySelector(selected: _resolution, onChanged: _changeQuality),
              const SizedBox(height: 18),
              // Các tùy chọn theo chế độ
              if (_mode == CameraMode.photo) ...[
                // HDR (chỉ ảnh)
                HdrSelector(
                  selected: _hdrMode,
                  onChanged: (v) {
                    setState(() => _hdrMode = v);
                    _savePreference('pref_hdr_mode', v.index);
                  },
                ),
                const SizedBox(height: 18),
                // Timer chụp ảnh
                TimerSelector(
                  label: 'HẸN GIỜ CHỤP ẢNH',
                  icon: Icons.timer_outlined,
                  options: _photoTimerOptions,
                  selected: _selectedPhotoTimer,
                  onChanged: (v) {
                    setState(() => _selectedPhotoTimer = v);
                    _savePreference('pref_photo_timer', v);
                  },
                ),
                const SizedBox(height: 18),
                // Chụp liên tiếp
                _buildBurstSelector(),
                const SizedBox(height: 18),
                _buildAutoIntervalSelector(),
                const SizedBox(height: 18),
                // Timestamp
                TimestampSelector(
                  enabled: _showTimestamp,
                  onChanged: (v) {
                    setState(() => _showTimestamp = v);
                    _savePreference('pref_show_timestamp', v);
                  },
                ),
                const SizedBox(height: 18),
                // GPS Watermark (Vị trí GPS trên ảnh)
                GpsWatermarkSelector(
                  enabled: _showGpsWatermark,
                  onChanged: (v) {
                    setState(() => _showGpsWatermark = v);
                    _savePreference('pref_show_gps_watermark', v);
                  },
                ),
                const SizedBox(height: 18),
                // Tự động cân bằng màu sắc & ánh sáng (Auto Enhance AI)
                AutoEnhanceSelector(
                  enabled: _autoEnhance,
                  onChanged: (v) {
                    setState(() => _autoEnhance = v);
                    _savePreference('pref_auto_enhance', v);
                  },
                ),
              ] else ...[
                // Timer quay video
                TimerSelector(
                  label: 'THỜI LƯỢNG QUAY TỰ ĐỘNG',
                  icon: Icons.videocam_outlined,
                  options: _videoDurationOptions,
                  selected: _selectedVideoDuration,
                  onChanged: (v) {
                    if (!_isRecording) {
                      setState(() => _selectedVideoDuration = v);
                      _savePreference('pref_video_duration', v);
                    }
                  },
                ),
              ],
              const SizedBox(height: 18),
              // Vị trí lưu (SD card / điện thoại)
              StorageSelector(
                selected: _storageLocation,
                sdcardAvailable: _sdcardAvailable,
                onChanged: (loc) => setState(() {
                  _storageLocation = loc;
                  _clearSaveDirCache();
                  _savePreference('pref_storage_location', loc.index);
                }),
              ),
              const SizedBox(height: 18),
              // Nút gạt chế độ tự động chụp 10 tấm / quay video 2 phút liên hoàn
              _buildAutoCycleSettingsToggle(),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  // ── Thanh điều khiển dưới cùng ────────────────────────────────────────────────────────────
  /// Hiển thị: Zoom selector, Chế độ (ảnh/video), Thumbnail, Nút chụp/quay, Nút chuyển camera
  Widget _buildBottomControls() {
    return Container(
      color: Colors.black,
      padding: const EdgeInsets.only(top: 8, bottom: 26),
      child: Column(children: [
        // ── Zoom Selector (0.5x, 1x, 2x, 4x, 10x - Mặc định 1x) ──
        ZoomSelector(
          currentZoom: _currentZoom,
          minZoom: _minAvailableZoom,
          maxZoom: _maxAvailableZoom,
          onZoomChanged: _setZoom,
        ),
        const SizedBox(height: 10),
        // Chế độ ảnh/video (ẩn khi đang quay)
        if (!_isRecording) _buildModeSelector(),
        const SizedBox(height: 18),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            // Thumbnail ảnh/video gần nhất
            GestureDetector(
              onTap: _lastSavedPath != null
                  ? () => _openPreview(_lastSavedPath!, _lastSavedIsVideo)
                  : null,
              child: Container(
                width: 54, height: 54,
                decoration: BoxDecoration(
                  color: Colors.white.withAlpha(25),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.white24),
                ),
                child: _lastSavedPath != null && !_lastSavedIsVideo
                    ? ClipRRect(
                        borderRadius: BorderRadius.circular(9),
                        child: Image.file(
                          File(_lastSavedPath!),
                          fit: BoxFit.cover,
                          cacheWidth: 108,
                          cacheHeight: 108,
                        ),
                      )
                    : const Icon(Icons.photo_library_outlined, color: Colors.white38, size: 28),
              ),
            ),

            // Nút chụp / quay
            _buildShutterButton(),

            // Nút chuyển camera (trước/sau)
            GestureDetector(
              onTap: _isRecording ? null : _switchCamera,
              child: Container(
                width: 54, height: 54,
                decoration: BoxDecoration(
                  color: Colors.white.withAlpha(25),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white24),
                ),
                child: Icon(
                  Icons.flip_camera_android,
                  color: _isRecording ? Colors.white24 : Colors.white,
                  size: 26,
                ),
              ),
            ),
          ],
        ),
      ]),
    );
  }

  /// Nút gạt bật/tắt chế độ tự động chụp 10 ảnh / quay video 2 phút liên hoàn trong Cài đặt
  Widget _buildAutoCycleSettingsToggle() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: _autoCycleEnabled
            ? const Color(0xFFFFD700).withAlpha(26)
            : const Color(0xFF232327),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: _autoCycleEnabled ? const Color(0xFFFFD700) : const Color(0xFF38383E),
          width: 1,
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.autorenew,
            size: 20,
            color: _autoCycleEnabled ? const Color(0xFFFFD700) : Colors.white70,
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'TỰ ĐỘNG CHỤP / QUAY LIÊN HOÀN',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.5,
                  ),
                ),
                SizedBox(height: 3),
                Text(
                  'Đếm ngược 10s → Chụp 10 tấm (hoặc quay 2 phút) → Đếm ngược 10s → Lặp lại.',
                  style: TextStyle(color: Colors.white54, fontSize: 11),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Switch(
            value: _autoCycleEnabled,
            activeColor: const Color(0xFFFFD700),
            onChanged: (enabled) {
              if (enabled) {
                setState(() => _autoCycleEnabled = true);
                _savePreference('pref_auto_cycle_enabled', true);
                _startAutoCycleCountdown();
              } else {
                _stopAutoCycle(disablePreference: true);
              }
            },
          ),
        ],
      ),
    );
  }

  /// Selector chế độ ảnh/video
  Widget _buildModeSelector() {
    return Row(mainAxisAlignment: MainAxisAlignment.center, children: [
      _ModeButton(
        label: '📷  ẢNH',
        isSelected: _mode == CameraMode.photo,
        onTap: () {
          if (_isRecording || _mode == CameraMode.photo) return;
          _pauseAutoCycle();
          setState(() { _mode = CameraMode.photo; _showSettings = false; });
          _savePreference('pref_camera_mode', CameraMode.photo.index);
          if (_autoCycleEnabled) _startAutoCycleCountdown();
        },
      ),
      const SizedBox(width: 8),
      _ModeButton(
        label: '🎬  VIDEO',
        isSelected: _mode == CameraMode.video,
        onTap: () {
          if (_isRecording || _mode == CameraMode.video) return;
          if (_isAutoIntervalCapturing) _stopAutoIntervalCapture();
          _pauseAutoCycle();
          setState(() { _mode = CameraMode.video; _showSettings = false; });
          _savePreference('pref_camera_mode', CameraMode.video.index);
          if (_autoCycleEnabled) _startAutoCycleCountdown();
        },
      ),
    ]);
  }

  // ── Selector chụp liên tiếp (inline widget) ────────────────────────────────────────────────
  /// Chọn số tấm chụp liên tiếp: Tắt, 3, 5, 7, 9, 15 tấm
  Widget _buildBurstSelector() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Row(
          children: [
            Icon(Icons.burst_mode, size: 16, color: Color(0xFFFFD700)),
            SizedBox(width: 6),
            Text(
              'CHỤP LIÊN TIẾP',
              style: TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.5,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          child: Row(
            children: _burstOptions.map((count) {
              final isSelected = _burstCount == count;
              final label = count == 0 ? 'Tắt' : '$count tấm';
              return Padding(
                padding: const EdgeInsets.only(right: 8),
                child: GestureDetector(
                  onTap: () => setState(() {
                    _burstCount = count;
                    if (count > 0) {
                      _autoIntervalEnabled = false;
                      _savePreference('pref_auto_interval', false);
                    }
                    _savePreference('pref_burst_count', count);
                  }),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: isSelected ? const Color(0xFFFFD700) : const Color(0xFF2C2C2E),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: isSelected ? const Color(0xFFFFD700) : const Color(0xFF48484A),
                        width: 1.2,
                      ),
                      boxShadow: isSelected
                          ? [
                              BoxShadow(
                                color: const Color(0xFFFFD700).withAlpha(80),
                                blurRadius: 8,
                                offset: const Offset(0, 2),
                              ),
                            ]
                          : null,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (count > 0) ...[
                          Icon(
                            Icons.burst_mode,
                            size: 14,
                            color: isSelected ? Colors.black87 : Colors.white70,
                          ),
                          const SizedBox(width: 4),
                        ],
                        Text(
                          label,
                          style: TextStyle(
                            color: isSelected ? Colors.black : Colors.white,
                            fontSize: 13,
                            fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
      ],
    );
  }

  /// Kiểu chụp tự động: cứ 20 giây một tấm, 15 tấm trong 5 phút rồi dừng hẳn
  Widget _buildAutoIntervalSelector() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Row(
          children: [
            Icon(Icons.timer, size: 16, color: Color(0xFFFFD700)),
            SizedBox(width: 6),
            Text(
              'TỰ ĐỘNG CHỤP (20 GIÂY)',
              style: TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.5,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        const Text(
          'Cứ khoảng 20 giây chụp một tấm, liên tiếp 5 phút (15 ảnh) rồi dừng hẳn.',
          style: TextStyle(color: Colors.white38, fontSize: 11),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            _GridOption(
              icon: Icons.timer_off_outlined,
              label: 'Tắt',
              isSelected: !_autoIntervalEnabled,
              onTap: () {
                if (_isAutoIntervalCapturing) _stopAutoIntervalCapture();
                setState(() {
                  _autoIntervalEnabled = false;
                  _savePreference('pref_auto_interval', false);
                });
              },
            ),
            const SizedBox(width: 10),
            _GridOption(
              icon: Icons.timer,
              label: '20s · 15 tấm / 5 phút',
              isSelected: _autoIntervalEnabled,
              onTap: () => setState(() {
                _autoIntervalEnabled = true;
                _burstCount = 0;
                _savePreference('pref_auto_interval', true);
                _savePreference('pref_burst_count', 0);
              }),
            ),
          ],
        ),
      ],
    );
  }

  /// Nút chụp/quay chính
  Widget _buildShutterButton() {
    if (_mode == CameraMode.photo) {
      // Nút chụp ảnh
      return GestureDetector(
        onTap: _handleCapture,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          width: 80, height: 80,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: _isPhotoCountingDown
                ? Colors.orange
                : _isAutoIntervalCapturing
                    ? Colors.orange
                    : Colors.white,
            border: Border.all(color: const Color(0xFFFFD700), width: 3),
          ),
          child: Center(
            child: _isPhotoCountingDown
                ? Text('$_photoCountdown',
                    style: const TextStyle(
                      color: Colors.white, fontSize: 30, fontWeight: FontWeight.bold))
                : _isAutoIntervalCapturing
                    ? const Icon(Icons.stop, color: Colors.black87, size: 36)
                    : _isBursting
                    ? const Icon(Icons.burst_mode, color: Color(0xFFFFD700), size: 32)
                    : _autoIntervalEnabled
                        ? const Icon(Icons.timer, color: Colors.black87, size: 32)
                    : _burstCount > 0
                        ? const Icon(Icons.burst_mode, color: Colors.black87, size: 32)
                        : const Icon(Icons.camera_alt, color: Colors.black87, size: 36),
          ),
        ),
      );
    } else {
      // Nút quay video
      return GestureDetector(
        onTap: _handleVideoButton,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          width: 80, height: 80,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: _isRecording ? Colors.red : Colors.white,
            border: Border.all(
              color: _isRecording ? Colors.red.shade300 : const Color(0xFFFFD700),
              width: 3,
            ),
          ),
          child: Center(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 200),
              child: _isRecording
                  ? const Icon(Icons.stop, key: ValueKey('stop'), color: Colors.white, size: 38)
                  : const Icon(Icons.videocam, key: ValueKey('rec'), color: Colors.black87, size: 36),
            ),
          ),
        ),
      );
    }
  }

  // ── Overlay lưới 9 ô ────────────────────────────────────────────────────────────
  /// Lưới 3×3 rule-of-thirds với điểm giao highlight
  Widget _buildGridOverlay() {
    return Positioned.fill(
      child: IgnorePointer(
        child: CustomPaint(
          painter: _GridPainter(),
        ),
      ),
    );
  }

  // ── Selector lưới trong cài đặt ──────────────────────────────────────────────────
  /// Chọn bật/tắt lưới 9 ô
  Widget _buildGridSettingsSelector() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Row(
          children: [
            Icon(Icons.grid_on, size: 16, color: Color(0xFFFFD700)),
            SizedBox(width: 6),
            Text(
              'LƯỚI 9 Ô (RULE OF THIRDS)',
              style: TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.5,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            _GridOption(
              icon: Icons.grid_on,
              label: 'Hiện lưới 9 ô',
              isSelected: _showGrid,
              onTap: () => setState(() {
                _showGrid = true;
                _savePreference('pref_show_grid', true);
              }),
            ),
            const SizedBox(width: 10),
            _GridOption(
              icon: Icons.grid_off,
              label: 'Tắt lưới',
              isSelected: !_showGrid,
              onTap: () => setState(() {
                _showGrid = false;
                _savePreference('pref_show_grid', false);
              }),
            ),
          ],
        ),
      ],
    );
  }

  // ── Selector lật ảnh selfie trong cài đặt ────────────────────────────────────
  /// Chọn bật/tắt lật ảnh cho camera trước
  Widget _buildMirrorSettingsSelector() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.flip, size: 16, color: Color(0xFFFFD700)),
            const SizedBox(width: 6),
            const Text(
              'LẬT ẢNH SELFIE (MIRROR)',
              style: TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.5,
              ),
            ),
            const SizedBox(width: 8),
            // Badge "Camera trước" khi đang dùng camera trước
            if (_isFrontCamera)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFD700).withAlpha(40),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFFFFD700), width: 0.8),
                ),
                child: const Text(
                  'Camera trước',
                  style: TextStyle(
                    color: Color(0xFFFFD700),
                    fontSize: 9,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          _isFrontCamera
              ? 'Lật gương ảnh selfie. Mặc định BẬT khi dùng camera trước.'
              : 'Chỉ áp dụng khi chuyển sang camera trước.',
          style: const TextStyle(color: Colors.white38, fontSize: 11),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            _GridOption(
              icon: Icons.flip,
              label: 'Bật lật ảnh',
              isSelected: _mirrorFrontCamera,
              onTap: () => setState(() {
                _mirrorFrontCamera = true;
                _savePreference('pref_mirror_front_camera', true);
              }),
            ),
            const SizedBox(width: 10),
            _GridOption(
              icon: Icons.flip_outlined,
              label: 'Tắt lật ảnh',
              isSelected: !_mirrorFrontCamera,
              onTap: () => setState(() {
                _mirrorFrontCamera = false;
                _savePreference('pref_mirror_front_camera', false);
              }),
            ),
          ],
        ),
      ],
    );
  }
}

// ── Painter vẽ lưới 9 ô ────────────────────────────────────────────────────────────────
/// CustomPainter để vẽ lưới 3×3 rule-of-thirds với 4 điểm giao highlight vàng
class _GridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final linePaint = Paint()
      ..color = Colors.white.withAlpha(70) // Màu trắng trong suốt
      ..strokeWidth = 0.8
      ..style = PaintingStyle.stroke;

    final dotPaint = Paint()
      ..color = const Color(0xFFFFD700).withAlpha(180) // Màu vàng trong suốt
      ..style = PaintingStyle.fill;

    final w = size.width;
    final h = size.height;

    // Vẽ 2 đường dọc tại 1/3 và 2/3
    for (int i = 1; i <= 2; i++) {
      final x = w * i / 3;
      canvas.drawLine(Offset(x, 0), Offset(x, h), linePaint);
    }

    // Vẽ 2 đường ngang tại 1/3 và 2/3
    for (int i = 1; i <= 2; i++) {
      final y = h * i / 3;
      canvas.drawLine(Offset(0, y), Offset(w, y), linePaint);
    }

    // Vẽ 4 điểm giao (power points) màu vàng
    for (int col = 1; col <= 2; col++) {
      for (int row = 1; row <= 2; row++) {
        canvas.drawCircle(
          Offset(w * col / 3, h * row / 3),
          3.5, // Bán kính điểm
          dotPaint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_GridPainter oldDelegate) => false; // Không cần repaint lại
}

// ── Nút chọn chế độ (Ảnh/Video) ────────────────────────────────────────────────────────────────
/// Widget nút để chọn giữa chế độ chụp ảnh và quay video
class _ModeButton extends StatelessWidget {
  final String label; // Nhãn nút
  final bool isSelected; // Có được chọn không
  final VoidCallback onTap; // Callback khi click

  const _ModeButton({required this.label, required this.isSelected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 10),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFFFFD700) : Colors.white.withAlpha(25), // Vàng khi chọn
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: isSelected ? const Color(0xFFFFD700) : Colors.white24),
        ),
        child: Text(label,
          style: TextStyle(
            color: isSelected ? Colors.black : Colors.white70,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            fontSize: 14,
          ),
        ),
      ),
    );
  }
}

// ── Nút option trong cài đặt ─────────────────────────────────────────────────────────
/// Widget nút option cho các tùy chọn trong cài đặt (lưới, lật ảnh, v.v.)
class _GridOption extends StatelessWidget {
  final IconData icon; // Icon nút
  final String label; // Nhãn nút
  final bool isSelected; // Có được chọn không
  final VoidCallback onTap; // Callback khi click

  const _GridOption({
    required this.icon,
    required this.label,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFFFFD700) : const Color(0xFF2C2C2E), // Vàng khi chọn
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: isSelected ? const Color(0xFFFFD700) : const Color(0xFF48484A),
            width: 1.2,
          ),
          boxShadow: isSelected
              ? [
                  BoxShadow(
                    color: const Color(0xFFFFD700).withAlpha(80),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 16,
              color: isSelected ? Colors.black87 : Colors.white70,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: isSelected ? Colors.black87 : Colors.white,
                fontSize: 13,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

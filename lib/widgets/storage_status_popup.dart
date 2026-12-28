import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';

enum StoragePopupLevel { ok, warning, fallback }

/// Hiển thị popup bo góc hiện đại với hiệu ứng spring scale + blur
/// thông báo kết quả quét dung lượng bộ nhớ trong và thẻ SD/MicroSD khi mở app.
Future<void> showStorageStatusPopup({
  required BuildContext context,
  required StoragePopupLevel level,
  required String title,
  required String message,
  required int? internalAvailableBytes,
  required int? internalTotalBytes,
  required int? sdAvailableBytes,
  required int? sdTotalBytes,
  required bool usingSdCard,
  Duration? autoDismissDuration,
}) async {
  bool dismissed = false;
  Timer? autoCloseTimer;

  if (autoDismissDuration != null) {
    autoCloseTimer = Timer(autoDismissDuration, () {
      if (!dismissed && context.mounted) {
        dismissed = true;
        Navigator.of(context, rootNavigator: true).maybePop();
      }
    });
  }

  try {
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Đóng thông báo bộ nhớ',
      barrierColor: Colors.black.withAlpha(110),
      transitionDuration: const Duration(milliseconds: 340),
      pageBuilder: (dialogContext, animation, secondaryAnimation) {
        return _StorageStatusPopupCard(
          level: level,
          title: title,
          message: message,
          internalAvailableBytes: internalAvailableBytes,
          internalTotalBytes: internalTotalBytes,
          sdAvailableBytes: sdAvailableBytes,
          sdTotalBytes: sdTotalBytes,
          usingSdCard: usingSdCard,
          onClose: () {
            if (!dismissed) {
              dismissed = true;
              Navigator.of(dialogContext).pop();
            }
          },
        );
      },
      transitionBuilder: (context, animation, secondaryAnimation, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutBack,
          reverseCurve: Curves.easeInCubic,
        );
        return FadeTransition(
          opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.86, end: 1.0).animate(curved),
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.06),
                end: Offset.zero,
              ).animate(curved),
              child: child,
            ),
          ),
        );
      },
    );
  } finally {
    dismissed = true;
    autoCloseTimer?.cancel();
  }
}

class _StorageStatusPopupCard extends StatelessWidget {
  final StoragePopupLevel level;
  final String title;
  final String message;
  final int? internalAvailableBytes;
  final int? internalTotalBytes;
  final int? sdAvailableBytes;
  final int? sdTotalBytes;
  final bool usingSdCard;
  final VoidCallback onClose;

  const _StorageStatusPopupCard({
    required this.level,
    required this.title,
    required this.message,
    required this.internalAvailableBytes,
    required this.internalTotalBytes,
    required this.sdAvailableBytes,
    required this.sdTotalBytes,
    required this.usingSdCard,
    required this.onClose,
  });

  Color get _accentColor {
    switch (level) {
      case StoragePopupLevel.ok:
        return const Color(0xFF34D399); // Emerald hiện đại
      case StoragePopupLevel.warning:
        return const Color(0xFFFF7043); // Deep orange cảnh báo
      case StoragePopupLevel.fallback:
        return const Color(0xFFFFB300); // Amber lưu ý
    }
  }

  IconData get _statusIcon {
    switch (level) {
      case StoragePopupLevel.ok:
        return Icons.verified_rounded;
      case StoragePopupLevel.warning:
        return Icons.warning_amber_rounded;
      case StoragePopupLevel.fallback:
        return Icons.sd_card_alert_rounded;
    }
  }

  String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final accent = _accentColor;
    final hasSd = sdAvailableBytes != null && sdTotalBytes != null && sdTotalBytes! > 0;

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Material(
          color: Colors.transparent,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(26),
            child: BackdropFilter(
              filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
              child: Container(
                constraints: const BoxConstraints(maxWidth: 380),
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      const Color(0xFF1F2128).withAlpha(235),
                      const Color(0xFF14151A).withAlpha(242),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(26),
                  border: Border.all(
                    color: accent.withAlpha(115),
                    width: 1.2,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: accent.withAlpha(45),
                      blurRadius: 28,
                      spreadRadius: 1,
                    ),
                    const BoxShadow(
                      color: Colors.black54,
                      blurRadius: 24,
                      offset: Offset(0, 12),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Header với icon phát sáng & tiêu đề
                    Row(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: accent.withAlpha(36),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: accent.withAlpha(90), width: 1),
                          ),
                          child: Icon(_statusIcon, color: accent, size: 24),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                title,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.2,
                                ),
                              ),
                              const SizedBox(height: 2),
                              const Text(
                                'Kiểm tra lưu trữ khi khởi động',
                                style: TextStyle(
                                  color: Colors.white54,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          onPressed: onClose,
                          icon: const Icon(Icons.close_rounded, color: Colors.white54, size: 20),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                          tooltip: 'Đóng',
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    // Thông điệp tổng quan
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: accent.withAlpha(22),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Text(
                        message,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          height: 1.35,
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),

                    // Thẻ dung lượng Bộ nhớ trong
                    if (internalAvailableBytes != null &&
                        internalTotalBytes != null &&
                        internalTotalBytes! > 0)
                      _buildStorageTile(
                        icon: Icons.phone_android_rounded,
                        label: 'Bộ nhớ điện thoại',
                        availableBytes: internalAvailableBytes!,
                        totalBytes: internalTotalBytes!,
                        isActive: !usingSdCard,
                        accent: accent,
                      ),

                    // Thẻ dung lượng Thẻ nhớ SD / MicroSD (nếu có)
                    if (hasSd) ...[
                      const SizedBox(height: 10),
                      _buildStorageTile(
                        icon: Icons.sd_card_rounded,
                        label: 'Thẻ nhớ SD / MicroSD',
                        availableBytes: sdAvailableBytes!,
                        totalBytes: sdTotalBytes!,
                        isActive: usingSdCard,
                        accent: accent,
                      ),
                    ],

                    const SizedBox(height: 16),

                    // Nút đóng bo tròn hiện đại
                    SizedBox(
                      height: 42,
                      child: ElevatedButton(
                        onPressed: onClose,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: accent,
                          foregroundColor: Colors.black,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: Text(
                          level == StoragePopupLevel.ok ? 'Bắt đầu chụp' : 'Đã hiểu',
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStorageTile({
    required IconData icon,
    required String label,
    required int availableBytes,
    required int totalBytes,
    required bool isActive,
    required Color accent,
  }) {
    final usedRatio = ((totalBytes - availableBytes) / totalBytes).clamp(0.0, 1.0);
    final isLow = availableBytes < 500 * 1024 * 1024;
    final barColor = isLow ? const Color(0xFFFF7043) : const Color(0xFF34D399);

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withAlpha(12),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isActive ? accent.withAlpha(100) : Colors.white.withAlpha(18),
          width: 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: isActive ? accent : Colors.white70),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (isActive)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: accent.withAlpha(35),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    'Đang dùng',
                    style: TextStyle(
                      color: accent,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(begin: 0.0, end: usedRatio),
              duration: const Duration(milliseconds: 650),
              curve: Curves.easeOutCubic,
              builder: (context, value, _) {
                return LinearProgressIndicator(
                  value: value,
                  minHeight: 7,
                  backgroundColor: Colors.white.withAlpha(22),
                  valueColor: AlwaysStoppedAnimation<Color>(barColor),
                );
              },
            ),
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Còn trống: ${_formatBytes(availableBytes)}',
                style: TextStyle(
                  color: isLow ? const Color(0xFFFF8A65) : Colors.white70,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                'Tổng: ${_formatBytes(totalBytes)}',
                style: const TextStyle(
                  color: Colors.white54,
                  fontSize: 11.5,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

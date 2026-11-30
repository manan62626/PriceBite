import 'package:flutter/material.dart';
import '../services/app_update_service.dart';

/// Interactive dialog for checking updates, viewing release notes,
/// downloading with live progress, and launching the Android installer.
class AppUpdateDialog extends StatefulWidget {
  final UpdateCheckResult initialCheck;

  const AppUpdateDialog({
    super.key,
    required this.initialCheck,
  });

  static Future<void> showForUpdate(
    BuildContext context,
    UpdateCheckResult check,
  ) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AppUpdateDialog(initialCheck: check),
    );
  }

  /// Runs a full interactive check + dialog flow when the user taps "Check for Updates".
  static Future<void> checkManually(BuildContext context) async {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
        content: Row(
          children: [
            CircularProgressIndicator(color: Color(0xFF0D8F4F)),
            SizedBox(width: 16),
            Expanded(child: Text('Checking for updates...')),
          ],
        ),
      ),
    );

    final res = await AppUpdateService.checkForUpdate();
    if (!context.mounted) return;
    Navigator.of(context, rootNavigator: true).pop();

    await showForUpdate(context, res);
  }

  @override
  State<AppUpdateDialog> createState() => _AppUpdateDialogState();
}

class _AppUpdateDialogState extends State<AppUpdateDialog> {
  late final UpdateCheckResult _check;
  bool _isDownloading = false;
  bool _cancelled = false;
  int _receivedBytes = 0;
  int _totalBytes = 0;
  String? _downloadedApkPath;
  bool _permissionNeeded = false;
  String? _errorMsg;

  @override
  void initState() {
    super.initState();
    _check = widget.initialCheck;
  }

  Future<void> _startDownloadAndInstall() async {
    final release = _check.latestRelease;
    if (release == null) return;

    setState(() {
      _isDownloading = true;
      _cancelled = false;
      _receivedBytes = 0;
      _totalBytes = release.apkSizeBytes;
      _errorMsg = null;
      _permissionNeeded = false;
    });

    try {
      final path = await AppUpdateService.downloadApk(
        release,
        isCancelled: () => _cancelled,
        onProgress: (rec, tot) {
          if (!mounted) return;
          setState(() {
            _receivedBytes = rec;
            if (tot > 0) _totalBytes = tot;
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _isDownloading = false;
        _downloadedApkPath = path;
      });
      await _triggerInstall(path);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isDownloading = false;
        if (!_cancelled) {
          _errorMsg = e.toString().replaceFirst('Exception: ', '').replaceFirst('Bad state: ', '');
        }
      });
    }
  }

  Future<void> _triggerInstall(String path) async {
    final targetVer = _check.latestRelease?.versionName ?? '';
    if (targetVer.isNotEmpty) {
      await AppUpdateService.markPendingUpdateInstall(targetVer);
    }
    final status = await AppUpdateService.installDownloadedApk(path);
    if (!mounted) return;

    if (status == ApkInstallStatus.permissionRequired) {
      setState(() => _permissionNeeded = true);
    } else if (status == ApkInstallStatus.started) {
      setState(() => _permissionNeeded = false);
      Navigator.pop(context);
    } else {
      setState(() => _errorMsg = 'Could not launch Android installer automatically.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final release = _check.latestRelease;
    final progress = (_totalBytes > 0 && _receivedBytes > 0)
        ? (_receivedBytes / _totalBytes).clamp(0.0, 1.0)
        : null;
    final recMb = (_receivedBytes / (1024 * 1024)).toStringAsFixed(1);
    final totMb = _totalBytes > 0 ? (_totalBytes / (1024 * 1024)).toStringAsFixed(1) : '';

    if (!_check.hasUpdate || release == null) {
      final hasErr = _check.error != null && _check.error!.isNotEmpty;
      return AlertDialog(
        title: Row(
          children: [
            Icon(
              hasErr ? Icons.info_outline : Icons.check_circle_rounded,
              color: hasErr ? Colors.orange : const Color(0xFF0D8F4F),
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(hasErr ? 'Update Check' : "You're Up to Date")),
          ],
        ),
        content: Text(
          hasErr
              ? _check.error!
              : 'PriceBite v${_check.installedVersion.versionName} (Build ${_check.installedVersion.normalizedBuildCode}) is the latest version.',
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('OK'),
          ),
        ],
      );
    }

    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.system_update_rounded, color: Color(0xFF0D8F4F)),
          const SizedBox(width: 8),
          Expanded(
            child: Text('Update Ready: v${release.versionName}'),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Current: v${_check.installedVersion.versionName}  →  New: v${release.versionName}'
              '${release.formattedSizeMb.isNotEmpty ? ' (${release.formattedSizeMb})' : ''}',
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
            ),
            if (release.releaseNotes.isNotEmpty) ...[
              const SizedBox(height: 10),
              const Text('What’s New:', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
              const SizedBox(height: 4),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.grey.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  release.releaseNotes,
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ],
            if (_isDownloading) ...[
              const SizedBox(height: 16),
              LinearProgressIndicator(value: progress, color: const Color(0xFF0D8F4F)),
              const SizedBox(height: 8),
              Text(
                totMb.isNotEmpty
                    ? 'Downloading update: $recMb MB / $totMb MB (${((progress ?? 0) * 100).round()}%)'
                    : 'Downloading update: $recMb MB...',
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
              ),
            ],
            if (_permissionNeeded) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.orange.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.orange.withValues(alpha: 0.4)),
                ),
                child: const Text(
                  'Allow "Install unknown apps" for PriceBite in the Android settings screen that opened, then return here and tap "Install APK".',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            ],
            if (_errorMsg != null) ...[
              const SizedBox(height: 12),
              Text(_errorMsg!, style: const TextStyle(color: Colors.redAccent, fontSize: 12)),
            ],
          ],
        ),
      ),
      actions: [
        if (_isDownloading)
          TextButton(
            onPressed: () => setState(() => _cancelled = true),
            child: const Text('Cancel'),
          )
        else ...[
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
          if (_downloadedApkPath != null)
            FilledButton.icon(
              onPressed: () => _triggerInstall(_downloadedApkPath!),
              icon: const Icon(Icons.install_mobile_rounded, size: 16),
              label: const Text('Install APK'),
            )
          else
            FilledButton.icon(
              onPressed: _startDownloadAndInstall,
              icon: const Icon(Icons.download_rounded, size: 16),
              label: const Text('Update'),
            ),
        ],
      ],
    );
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:archive/archive_io.dart';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;
import 'package:video_player/video_player.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

// =====================================================================
// PALET TEMA BARU: BIRU - HITAM - PERAK - PUTIH LEMBUT
// =====================================================================
class AppColors {
  static const Color bg = Color(0xFF0A0E14); // Hitam kebiruan lembut
  static const Color surface = Color(0xFF121822); // Kartu utama
  static const Color surfaceElevated = Color(0xFF182230); // Kartu aktif / dialog
  static const Color surfaceDark = Color(0xFF0E141D); // Bar / player controls
  static const Color border = Color(0xFF223044); // Garis tipis
  static const Color accent = Color(0xFF4A89DC); // Biru lembut utama
  static const Color accentSoft = Color(0xFF6AA6F8); // Biru terang lembut
  static const Color accentDeep = Color(0xFF1E3A5F); // Biru gelap untuk badge/chip
  static const Color highlightBg = Color(0xFF3B74C4); // Shadow highlight aktif
  static const Color silver = Color(0xFFC8D2DF); // Perak lembut
  static const Color textPrimary = Color(0xFFF2F6FA); // Putih lembut
  static const Color textSecondary = Color(0xFF9FB0C4); // Abu perak
  static const Color textMuted = Color(0xFF6B7C93); // Abu redup
  static const Color danger = Color(0xFFE06C75); // Merah lembut
}

final FlutterLocalNotificationsPlugin localNotifications =
    FlutterLocalNotificationsPlugin();

Future<void> initLocalNotifications() async {
  const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
  const initSettings = InitializationSettings(android: androidInit);
  await localNotifications.initialize(initSettings);

  final androidPlugin =
      localNotifications.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
  if (androidPlugin != null) {
    await androidPlugin.requestNotificationsPermission();
    const doneChannel = AndroidNotificationChannel(
      'jp_vt_done_channel',
      'Status Terjemahan Selesai',
      description:
          'Notifikasi penting dengan suara saat proses terjemahan selesai atau terhenti.',
      importance: Importance.high,
      playSound: true,
    );
    await androidPlugin.createNotificationChannel(doneChannel);
  }
}

Future<void> showCompletionNotification({
  required String title,
  required String body,
}) async {
  const androidDetails = AndroidNotificationDetails(
    'jp_vt_done_channel',
    'Status Terjemahan Selesai',
    channelDescription:
        'Notifikasi penting dengan suara saat proses terjemahan selesai atau terhenti.',
    importance: Importance.high,
    priority: Priority.high,
    playSound: true,
    enableVibration: true,
    icon: '@mipmap/ic_launcher',
  );
  const details = NotificationDetails(android: androidDetails);
  await localNotifications.show(
    999,
    title,
    body,
    details,
  );
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  sherpa_onnx.initBindings();
  FlutterForegroundTask.initCommunicationPort();
  await initLocalNotifications();
  runApp(const JpVideoTranslatorApp());
}

@pragma('vm:entry-point')
void startBgCallback() {
  FlutterForegroundTask.setTaskHandler(_KeepAliveTaskHandler());
}

class _KeepAliveTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp) async {}
}

class JpVideoTranslatorApp extends StatelessWidget {
  const JpVideoTranslatorApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'JP Video Translator by putra',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        colorScheme: ColorScheme.fromSeed(
          seedColor: AppColors.accent,
          brightness: Brightness.dark,
        ).copyWith(
          primary: AppColors.accent,
          secondary: AppColors.silver,
          surface: AppColors.surface,
        ),
        scaffoldBackgroundColor: AppColors.bg,
        cardColor: AppColors.surface,
        appBarTheme: const AppBarTheme(
          backgroundColor: AppColors.surface,
          foregroundColor: AppColors.textPrimary,
          elevation: 0,
        ),
        dialogBackgroundColor: AppColors.surfaceElevated,
        dividerColor: AppColors.border,
      ),
      home: const HomeShellPage(),
    );
  }
}

class ProjectFolder {
  final String id;
  final String name;
  final int createdAt;

  ProjectFolder({
    required this.id,
    required this.name,
    required this.createdAt,
  });

  factory ProjectFolder.fromJson(Map<String, dynamic> json) => ProjectFolder(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        createdAt: (json['createdAt'] ?? 0) as int,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'createdAt': createdAt,
      };

  ProjectFolder copyWith({String? name}) => ProjectFolder(
        id: id,
        name: name ?? this.name,
        createdAt: createdAt,
      );
}

class TranslatedVideoRecord {
  final String videoPath;
  final String videoName;
  final String cacheFileName;
  final String? folderId;
  final String sourceLang; // 'ja' atau 'en'
  final int segmentCount;
  final int completedChunks;
  final double durationSec;
  final bool isComplete;
  final bool hasOfflineAlignment;
  final int updatedAt;
  final String fileFingerprint; // Ukuran + penanda awal/akhir untuk relocate

  TranslatedVideoRecord({
    required this.videoPath,
    required this.videoName,
    required this.cacheFileName,
    this.folderId,
    this.sourceLang = 'ja',
    required this.segmentCount,
    this.completedChunks = 0,
    required this.durationSec,
    required this.isComplete,
    required this.hasOfflineAlignment,
    required this.updatedAt,
    this.fileFingerprint = '',
  });

  factory TranslatedVideoRecord.fromJson(Map<String, dynamic> json) =>
      TranslatedVideoRecord(
        videoPath: (json['videoPath'] ?? '').toString(),
        videoName: (json['videoName'] ?? '').toString(),
        cacheFileName: (json['cacheFileName'] ?? '').toString(),
        folderId: json['folderId']?.toString(),
        sourceLang: (json['sourceLang'] ?? 'ja').toString(),
        segmentCount: (json['segmentCount'] ?? 0) as int,
        completedChunks: (json['completedChunks'] ?? 0) as int,
        durationSec: ((json['durationSec'] ?? 0) as num).toDouble(),
        isComplete: (json['isComplete'] ?? false) as bool,
        hasOfflineAlignment: (json['hasOfflineAlignment'] ?? false) as bool,
        updatedAt: (json['updatedAt'] ?? 0) as int,
        fileFingerprint: (json['fileFingerprint'] ?? '').toString(),
      );

  Map<String, dynamic> toJson() => {
        'videoPath': videoPath,
        'videoName': videoName,
        'cacheFileName': cacheFileName,
        'folderId': folderId,
        'sourceLang': sourceLang,
        'segmentCount': segmentCount,
        'completedChunks': completedChunks,
        'durationSec': durationSec,
        'isComplete': isComplete,
        'hasOfflineAlignment': hasOfflineAlignment,
        'updatedAt': updatedAt,
        'fileFingerprint': fileFingerprint,
      };

  TranslatedVideoRecord copyWith({
    String? videoPath,
    String? videoName,
    String? folderId,
    bool clearFolder = false,
    String? fileFingerprint,
    int? updatedAt,
  }) {
    return TranslatedVideoRecord(
      videoPath: videoPath ?? this.videoPath,
      videoName: videoName ?? this.videoName,
      cacheFileName: cacheFileName,
      folderId: clearFolder ? null : (folderId ?? this.folderId),
      sourceLang: sourceLang,
      segmentCount: segmentCount,
      completedChunks: completedChunks,
      durationSec: durationSec,
      isComplete: isComplete,
      hasOfflineAlignment: hasOfflineAlignment,
      updatedAt: updatedAt ?? this.updatedAt,
      fileFingerprint: fileFingerprint ?? this.fileFingerprint,
    );
  }
}

class KotobaItem {
  final String surface;
  final String reading;
  final String romaji;
  final String meaning;
  final String detail;
  double start;
  double end;
  bool hasPauseAfter;

  KotobaItem({
    required this.surface,
    required this.reading,
    required this.romaji,
    required this.meaning,
    this.detail = '',
    this.start = 0.0,
    this.end = 0.0,
    this.hasPauseAfter = false,
  });

  factory KotobaItem.fromJson(Map<String, dynamic> json) {
    return KotobaItem(
      surface: (json['surface'] ?? '').toString(),
      reading: (json['reading'] ?? '').toString(),
      romaji: (json['romaji'] ?? '').toString(),
      meaning: (json['meaning'] ?? '').toString(),
      detail: (json['detail'] ?? '').toString(),
      start: ((json['start'] ?? 0) as num).toDouble(),
      end: ((json['end'] ?? 0) as num).toDouble(),
      hasPauseAfter: (json['hasPauseAfter'] ?? false) as bool,
    );
  }

  Map<String, dynamic> toJson() => {
        'surface': surface,
        'reading': reading,
        'romaji': romaji,
        'meaning': meaning,
        'detail': detail,
        'start': start,
        'end': end,
        'hasPauseAfter': hasPauseAfter,
      };
}

class SubtitleSegment {
  final double start;
  final double end;
  final String japanese;
  final String reading;
  final String romaji;
  final String translation;
  final List<KotobaItem> kotoba;

  SubtitleSegment({
    required this.start,
    required this.end,
    required this.japanese,
    required this.reading,
    required this.romaji,
    required this.translation,
    required this.kotoba,
  });

  SubtitleSegment copyWith({
    double? start,
    double? end,
    String? japanese,
    String? reading,
    String? romaji,
    String? translation,
    List<KotobaItem>? kotoba,
  }) {
    return SubtitleSegment(
      start: start ?? this.start,
      end: end ?? this.end,
      japanese: japanese ?? this.japanese,
      reading: reading ?? this.reading,
      romaji: romaji ?? this.romaji,
      translation: translation ?? this.translation,
      kotoba: kotoba ?? this.kotoba,
    );
  }

  factory SubtitleSegment.fromJson(Map<String, dynamic> json, double offset) {
    final rawKotoba = json['kotoba'];
    final List<KotobaItem> items = [];
    if (rawKotoba is List) {
      for (final k in rawKotoba) {
        if (k is Map<String, dynamic>) {
          final item = KotobaItem.fromJson(k);
          final surf = item.surface.trim().toLowerCase();
          final mean = item.meaning.trim().toLowerCase();
          if (surf.isEmpty || surf == 'spasi' || mean == 'spasi') continue;
          items.add(item);
        }
      }
    }

    final double segStart = ((json['start'] ?? 0) as num).toDouble() + offset;
    final double segEnd = ((json['end'] ?? 0) as num).toDouble() + offset;

    final seg = SubtitleSegment(
      start: segStart,
      end: segEnd,
      japanese: (json['japanese'] ?? '').toString(),
      reading: (json['reading'] ?? '').toString(),
      romaji: (json['romaji'] ?? '').toString(),
      translation: (json['translation'] ?? '').toString(),
      kotoba: items,
    );

    final bool hasKotobaTime =
        seg.kotoba.isNotEmpty && seg.kotoba.any((k) => k.end > k.start);
    if (!hasKotobaTime && seg.kotoba.isNotEmpty) {
      assignLinearKotobaTiming(seg);
    }

    return seg;
  }

  static void assignLinearKotobaTiming(SubtitleSegment seg) {
    final totalDur = (seg.end - seg.start).clamp(0.1, 60.0).toDouble();
    int totalWeight = 0;
    for (final k in seg.kotoba) {
      final w = k.reading.isNotEmpty ? k.reading.length : k.surface.length;
      totalWeight += w > 0 ? w : 1;
    }
    double cursor = seg.start;
    for (int i = 0; i < seg.kotoba.length; i++) {
      final k = seg.kotoba[i];
      final w = (k.reading.isNotEmpty ? k.reading.length : k.surface.length);
      final weight = w > 0 ? w : 1;
      final dur = totalDur * (weight / totalWeight);
      k.start = cursor;
      k.end = (i == seg.kotoba.length - 1) ? seg.end : (cursor + dur);
      k.hasPauseAfter = false;
      cursor = k.end;
    }
  }

  Map<String, dynamic> toJson() => {
        'start': start,
        'end': end,
        'japanese': japanese,
        'reading': reading,
        'romaji': romaji,
        'translation': translation,
        'kotoba': kotoba.map((e) => e.toJson()).toList(),
      };
}

Future<String> computeFileFingerprint(File file) async {
  try {
    final len = await file.length();
    final raf = await file.open();
    try {
      final headLen = math.min(64, len);
      final head = await raf.read(headLen);
      List<int> tail = [];
      if (len > 128) {
        await raf.setPosition(len - 64);
        tail = await raf.read(64);
      }
      int h = 0x811c9dc5;
      for (final b in head) {
        h ^= b;
        h = (h * 0x01000193) & 0x7fffffff;
      }
      for (final b in tail) {
        h ^= b;
        h = (h * 0x01000193) & 0x7fffffff;
      }
      return '${len}_${h.toRadixString(16)}';
    } finally {
      await raf.close();
    }
  } catch (_) {
    return '';
  }
}

String normalizeTextForCompare(String s) {
  return s
      .toLowerCase()
      .replaceAll(RegExp(r'[\s、。！？・「」『』（）\(\)\[\]\.,!\?…―〜～]+'), '');
}

String fmtDuration(double seconds) {
  final total = seconds.round().clamp(0, 999999);
  final m = total ~/ 60;
  final s = total % 60;
  return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
}

String fmtDateShort(int millis) {
  if (millis <= 0) return '-';
  final dt = DateTime.fromMillisecondsSinceEpoch(millis);
  final y = dt.year.toString();
  final mo = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  final h = dt.hour.toString().padLeft(2, '0');
  final mi = dt.minute.toString().padLeft(2, '0');
  return '$y/$mo/$d $h:$mi';
}

// =====================================================================
// HALAMAN UTAMA (BERANDA + FOLDER PROJEK)
// =====================================================================
class HomeShellPage extends StatefulWidget {
  const HomeShellPage({super.key});

  @override
  State<HomeShellPage> createState() => _HomeShellPageState();
}

class _HomeShellPageState extends State<HomeShellPage> {
  static const String _whisperArchiveUrl =
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-whisper-tiny.tar.bz2';
  static const String _whisperFolderName = 'sherpa-onnx-whisper-tiny';

  int _tabIndex = 0; // 0 = Beranda, 1 = Folder Projek
  List<ProjectFolder> _folders = [];
  List<TranslatedVideoRecord> _library = [];
  Map<String, bool> _fileExistsCache = {};
  String? _selectedFolderId;

  final Set<String> _selectedPaths = {};
  bool get _isSelecting => _selectedPaths.isNotEmpty;

  List<String> _apiKeys = [];
  bool _modelReady = false;
  bool _isDownloadingModel = false;
  double _modelDownloadProgress = 0.0;
  String _modelStatusText = 'Belum diunduh';

  @override
  void initState() {
    super.initState();
    _initForegroundTask();
    _loadAllData();
  }

  void _initForegroundTask() {
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'jp_vt_bg_channel',
        channelName: 'Proses Terjemahan Video',
        channelDescription:
            'Menjaga proses terjemahan video tetap berjalan di latar belakang.',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        autoRunOnBoot: false,
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
  }

  Future<void> _loadAllData() async {
    await _loadLibraryAndFolders();
    await _loadApiKeys();
    await _checkOfflineModel();
  }

  Future<void> _loadLibraryAndFolders() async {
    final prefs = await SharedPreferences.getInstance();
    final rawFolders = prefs.getString('jp_vt_folders') ?? '[]';
    final rawLibrary = prefs.getString('jp_vt_library') ?? '[]';
    try {
      final fList = (jsonDecode(rawFolders) as List<dynamic>)
          .map((e) => ProjectFolder.fromJson(e as Map<String, dynamic>))
          .toList();
      final lList = (jsonDecode(rawLibrary) as List<dynamic>)
          .map((e) => TranslatedVideoRecord.fromJson(e as Map<String, dynamic>))
          .toList();
      lList.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      final Map<String, bool> existsMap = {};
      for (final rec in lList) {
        try {
          existsMap[rec.videoPath] = await File(rec.videoPath).exists();
        } catch (_) {
          existsMap[rec.videoPath] = false;
        }
      }
      if (!mounted) return;
      setState(() {
        _folders = fList;
        _library = lList;
        _fileExistsCache = existsMap;
      });
    } catch (_) {}
  }

  Future<void> _saveFolders() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'jp_vt_folders',
      jsonEncode(_folders.map((e) => e.toJson()).toList()),
    );
  }

  Future<void> _saveLibrary() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'jp_vt_library',
      jsonEncode(_library.map((e) => e.toJson()).toList()),
    );
  }

  Future<void> _loadApiKeys() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('gemini_api_keys') ?? '';
    if (!mounted) return;
    setState(() {
      _apiKeys = raw
          .split('\n')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
    });
  }

  Future<void> _saveApiKeys(String raw) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('gemini_api_keys', raw);
    await _loadApiKeys();
  }

  Future<Directory> _getModelDir() async {
    final doc = await getApplicationDocumentsDirectory();
    return Directory('${doc.path}/$_whisperFolderName');
  }

  Future<void> _checkOfflineModel() async {
    final dir = await _getModelDir();
    final encoder = File('${dir.path}/tiny-encoder.int8.onnx');
    final decoder = File('${dir.path}/tiny-decoder.int8.onnx');
    final tokens = File('${dir.path}/tiny-tokens.txt');
    final exists =
        await encoder.exists() && await decoder.exists() && await tokens.exists();
    if (!mounted) return;
    setState(() {
      _modelReady = exists;
      _modelStatusText =
          exists ? 'Siap (Offline Whisper Tiny aktif)' : 'Belum diunduh';
    });
  }

  Future<void> _downloadOfflineModel() async {
    if (_isDownloadingModel) return;
    setState(() {
      _isDownloadingModel = true;
      _modelDownloadProgress = 0.0;
      _modelStatusText = 'Menghubungkan ke server GitHub...';
    });

    final doc = await getApplicationDocumentsDirectory();
    final archivePath = '${doc.path}/whisper_tiny.tar.bz2';
    final archiveFile = File(archivePath);
    const int maxAttempts = 3;
    Object? lastError;

    try {
      bool downloaded = false;
      for (int attempt = 1; attempt <= maxAttempts; attempt++) {
        http.Client? client;
        IOSink? sink;
        try {
          if (await archiveFile.exists()) {
            await archiveFile.delete();
          }
          if (mounted) {
            setState(() {
              _modelDownloadProgress = 0.0;
              _modelStatusText = attempt == 1
                  ? 'Menghubungkan ke server GitHub...'
                  : 'Mencoba ulang ($attempt/$maxAttempts)...';
            });
          }

          client = http.Client();
          final req = http.Request('GET', Uri.parse(_whisperArchiveUrl));
          final res =
              await client.send(req).timeout(const Duration(seconds: 30));

          if (res.statusCode != 200) {
            throw Exception('HTTP ${res.statusCode} dari server GitHub');
          }

          final totalBytes = res.contentLength ?? 0;
          int received = 0;
          sink = archiveFile.openWrite();

          await for (final chunk
              in res.stream.timeout(const Duration(seconds: 30))) {
            sink.add(chunk);
            received += chunk.length;
            if (totalBytes > 0 && mounted) {
              setState(() {
                _modelDownloadProgress = received / totalBytes;
                final mb = (received / (1024 * 1024)).toStringAsFixed(1);
                final totalMb = (totalBytes / (1024 * 1024)).toStringAsFixed(1);
                _modelStatusText = 'Mengunduh $mb / $totalMb MB...';
              });
            }
          }

          await sink.flush();
          await sink.close();
          sink = null;
          client.close();
          client = null;
          downloaded = true;
          break;
        } catch (e) {
          lastError = e;
          await sink?.close();
          client?.close();
          if (attempt < maxAttempts) {
            if (mounted) {
              setState(() {
                _modelStatusText =
                    'Koneksi lambat/terputus. Mengulang dlm 3 detik...';
              });
            }
            await Future.delayed(const Duration(seconds: 3));
          }
        }
      }

      if (!downloaded) {
        throw Exception(
          'Gagal setelah $maxAttempts percobaan ($lastError). Coba ganti jaringan/Wi-Fi atau ulangi nanti.',
        );
      }

      if (mounted) {
        setState(() {
          _modelStatusText = 'Mengekstrak file model (tunggu sebentar)...';
        });
      }

      final bytes = await archiveFile.readAsBytes();
      final tarBytes = BZip2Decoder().decodeBytes(bytes);
      final archive = TarDecoder().decodeBytes(tarBytes);

      for (final file in archive) {
        final outPath = '${doc.path}/${file.name}';
        if (file.isFile) {
          final outFile = File(outPath);
          await outFile.parent.create(recursive: true);
          await outFile.writeAsBytes(file.content as List<int>);
        } else {
          await Directory(outPath).create(recursive: true);
        }
      }

      if (await archiveFile.exists()) await archiveFile.delete();
      await _checkOfflineModel();
      _showSnack('Model offline Whisper Tiny berhasil dipasang!');
    } catch (e) {
      if (await archiveFile.exists()) {
        await archiveFile.delete();
      }
      if (mounted) {
        setState(() {
          _modelStatusText = 'Gagal mengunduh: $e';
        });
      }
      _showSnack('Download model gagal: $e');
    } finally {
      if (mounted) {
        setState(() {
          _isDownloadingModel = false;
        });
      }
    }
  }

  String _folderNameById(String? id) {
    if (id == null) return 'Tanpa Folder';
    final match = _folders.where((f) => f.id == id);
    return match.isEmpty ? 'Tanpa Folder' : match.first.name;
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: AppColors.surfaceElevated,
        content: Text(msg, style: const TextStyle(color: AppColors.textPrimary)),
      ),
    );
  }

  Future<void> _openNewVideoProject() async {
    final result = await FilePicker.platform.pickFiles(type: FileType.video);
    if (result == null || result.files.single.path == null) return;
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerPage(
          initialVideoFile: File(result.files.single.path!),
          initialVideoName: result.files.single.name,
          initialFolderId: _tabIndex == 1 ? _selectedFolderId : null,
          initialSourceLang: 'ja',
        ),
      ),
    );
    await _loadAllData();
  }

  Future<void> _relocateVideoForRecord(TranslatedVideoRecord rec) async {
    final result = await FilePicker.platform.pickFiles(type: FileType.video);
    if (result == null || result.files.single.path == null) return;

    final newFile = File(result.files.single.path!);
    final newName = result.files.single.name;
    final newFp = await computeFileFingerprint(newFile);

    final bool fpMismatch = rec.fileFingerprint.isNotEmpty &&
        newFp.isNotEmpty &&
        rec.fileFingerprint != newFp;

    if (fpMismatch && mounted) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Ukuran / File Berbeda'),
          content: const Text(
            'Sidik jari file yang dipilih berbeda dari video sebelumnya. Tetap hubungkan dengan cache terjemahan ini?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Batal'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.accent,
                foregroundColor: AppColors.textPrimary,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Tetap Hubungkan'),
            ),
          ],
        ),
      );
      if (proceed != true) return;
    }

    final idx = _library.indexWhere((r) => r.cacheFileName == rec.cacheFileName);
    if (idx >= 0) {
      _library[idx] = _library[idx].copyWith(
        videoPath: newFile.path,
        videoName: newName,
        fileFingerprint: newFp,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      await _saveLibrary();
      if (mounted) setState(() {});
      _showSnack('Video berhasil dihubungkan ulang ke cache terjemahan.');
      await _openExistingRecord(_library[idx]);
    }
  }

  Future<void> _openExistingRecord(TranslatedVideoRecord rec) async {
    final file = File(rec.videoPath);
    if (!await file.exists()) {
      if (!mounted) return;
      final wantRelocate = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('File Video Tidak Ditemukan'),
          content: Text(
            'Riwayat dan cache terjemahan "${rec.videoName}" masih tersimpan aman, tetapi file video aslinya sudah dipindah, diganti nama, atau izinnya berubah.\n\nIngin hubungkan ulang file video .mp4 sekarang?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Nanti'),
            ),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.accent,
                foregroundColor: AppColors.textPrimary,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.link, size: 18),
              label: const Text('Hubungkan Ulang'),
            ),
          ],
        ),
      );
      if (wantRelocate == true) {
        await _relocateVideoForRecord(rec);
      }
      return;
    }
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerPage(
          initialVideoFile: file,
          initialVideoName: rec.videoName,
          initialFolderId: rec.folderId,
          initialSourceLang: rec.sourceLang,
          explicitCacheFileName: rec.cacheFileName,
        ),
      ),
    );
    await _loadAllData();
  }

  void _toggleSelect(String videoPath) {
    setState(() {
      if (_selectedPaths.contains(videoPath)) {
        _selectedPaths.remove(videoPath);
      } else {
        _selectedPaths.add(videoPath);
      }
    });
  }

  void _clearSelection() {
    setState(() => _selectedPaths.clear());
  }

  Future<void> _movePathsToFolder(Set<String> paths) async {
    await showDialog(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('Pindahkan ${paths.length} video ke...'),
        children: [
          SimpleDialogOption(
            onPressed: () async {
              _library = _library
                  .map((r) => paths.contains(r.videoPath)
                      ? r.copyWith(clearFolder: true)
                      : r)
                  .toList();
              await _saveLibrary();
              if (mounted) setState(() => _selectedPaths.clear());
              if (ctx.mounted) Navigator.pop(ctx);
              _showSnack('Dipindahkan ke Tanpa Folder.');
            },
            child: const Row(
              children: [
                Icon(Icons.folder_off_outlined, size: 18, color: AppColors.silver),
                SizedBox(width: 8),
                Text('Tanpa Folder'),
              ],
            ),
          ),
          ..._folders.map(
            (f) => SimpleDialogOption(
              onPressed: () async {
                _library = _library
                    .map((r) => paths.contains(r.videoPath)
                        ? r.copyWith(folderId: f.id)
                        : r)
                    .toList();
                await _saveLibrary();
                if (mounted) setState(() => _selectedPaths.clear());
                if (ctx.mounted) Navigator.pop(ctx);
                _showSnack('Dipindahkan ke "${f.name}".');
              },
              child: Row(
                children: [
                  const Icon(Icons.folder, color: AppColors.accentSoft, size: 18),
                  const SizedBox(width: 8),
                  Text(f.name),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDeleteVideos(Set<String> paths) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hapus Riwayat & Cache?'),
        content: Text(
          'Hapus ${paths.length} video dari riwayat beserta file cache terjemahan JSON-nya?\n\nFile video asli (.mp4) di penyimpanan HP kamu TIDAK akan ikut terhapus.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.danger,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    final doc = await getApplicationDocumentsDirectory();
    for (final rec in _library.where((r) => paths.contains(r.videoPath))) {
      final f = File('${doc.path}/${rec.cacheFileName}');
      if (await f.exists()) {
        await f.delete();
      }
    }
    _library.removeWhere((r) => paths.contains(r.videoPath));
    await _saveLibrary();
    if (mounted) setState(() => _selectedPaths.clear());
    _showSnack('${paths.length} video dihapus dari riwayat.');
  }

  Future<void> _showCreateFolderDialog() async {
    final ctrl = TextEditingController();
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Folder Projek Baru'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            border: OutlineInputBorder(),
            hintText: 'Contoh: benkyo / English Video',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.accent,
              foregroundColor: AppColors.textPrimary,
            ),
            onPressed: () async {
              final name = ctrl.text.trim();
              if (name.isEmpty) return;
              _folders.add(ProjectFolder(
                id: DateTime.now().microsecondsSinceEpoch.toString(),
                name: name,
                createdAt: DateTime.now().millisecondsSinceEpoch,
              ));
              await _saveFolders();
              if (mounted) setState(() {});
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Buat'),
          ),
        ],
      ),
    );
  }

  Future<void> _showRenameFolderDialog(ProjectFolder folder) async {
    final ctrl = TextEditingController(text: folder.name);
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Ganti Nama Folder'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.accent,
              foregroundColor: AppColors.textPrimary,
            ),
            onPressed: () async {
              final newName = ctrl.text.trim();
              if (newName.isEmpty) return;
              final idx = _folders.indexWhere((f) => f.id == folder.id);
              if (idx >= 0) {
                _folders[idx] = _folders[idx].copyWith(name: newName);
                await _saveFolders();
                if (mounted) setState(() {});
              }
              if (ctx.mounted) Navigator.pop(ctx);
              _showSnack('Nama folder diubah ke "$newName".');
            },
            child: const Text('Simpan'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDeleteFolder(ProjectFolder folder) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Hapus folder "${folder.name}"?'),
        content: const Text(
          'Video yang ada di dalam folder ini TIDAK akan ikut terhapus, hanya dipindahkan ke status "Tanpa Folder".',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.danger,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    _library = _library
        .map((v) => v.folderId == folder.id ? v.copyWith(clearFolder: true) : v)
        .toList();
    _folders.removeWhere((f) => f.id == folder.id);
    if (_selectedFolderId == folder.id) {
      _selectedFolderId = null;
    }
    await _saveFolders();
    await _saveLibrary();
    if (mounted) setState(() {});
    _showSnack('Folder "${folder.name}" dihapus.');
  }

  void _openSettingsDialog() {
    final controller = TextEditingController(text: _apiKeys.join('\n'));
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Pengaturan'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'API Key Gemini (aistudio.google.com)',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Jika punya lebih dari 1 key, pisahkan dengan Enter untuk rotasi otomatis.',
                  style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: controller,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    hintText: 'AIzaSy...',
                  ),
                ),
                const Divider(height: 24, color: AppColors.border),
                const Text(
                  'Model Offline Alignment (Sherpa-ONNX)',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
                const SizedBox(height: 4),
                Text(
                  _modelStatusText,
                  style: TextStyle(
                    fontSize: 12,
                    color: _modelReady
                        ? AppColors.accentSoft
                        : AppColors.textSecondary,
                  ),
                ),
                if (_isDownloadingModel) ...[
                  const SizedBox(height: 8),
                  LinearProgressIndicator(
                    value: _modelDownloadProgress > 0
                        ? _modelDownloadProgress
                        : null,
                    color: AppColors.accentSoft,
                    backgroundColor: AppColors.border,
                  ),
                ],
                const SizedBox(height: 8),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.accentDeep,
                    foregroundColor: AppColors.textPrimary,
                  ),
                  onPressed: _isDownloadingModel
                      ? null
                      : () async {
                          Navigator.pop(ctx);
                          await _downloadOfflineModel();
                        },
                  icon: Icon(_modelReady ? Icons.check_circle : Icons.download),
                  label: Text(
                    _modelReady
                        ? 'Unduh Ulang Model'
                        : 'Download Model (~75 MB)',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Batal'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.accent,
                foregroundColor: AppColors.textPrimary,
              ),
              onPressed: () async {
                await _saveApiKeys(controller.text);
                if (ctx.mounted) Navigator.pop(ctx);
                _showSnack('API Key disimpan (${_apiKeys.length} key aktif).');
              },
              child: const Text('Simpan'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildVideoCard(TranslatedVideoRecord rec) {
    final isSelected = _selectedPaths.contains(rec.videoPath);
    final langBadge = rec.sourceLang == 'en' ? 'EN→ID' : 'JP→ID';
    final bool fileExists = _fileExistsCache[rec.videoPath] ?? true;
    return Card(
      color: isSelected ? AppColors.surfaceElevated : AppColors.surface,
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: isSelected ? AppColors.accentSoft : AppColors.border,
          width: isSelected ? 1.5 : 1.0,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () {
          if (_isSelecting) {
            _toggleSelect(rec.videoPath);
          } else {
            _openExistingRecord(rec);
          }
        },
        onLongPress: () => _toggleSelect(rec.videoPath),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Container(
                width: 58,
                height: 58,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: fileExists
                        ? const [Color(0xFF1A2A40), Color(0xFF23426B)]
                        : const [Color(0xFF2A1D22), Color(0xFF3A242B)],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(29),
                  border: Border.all(
                    color: fileExists
                        ? AppColors.accent.withOpacity(0.45)
                        : AppColors.danger.withOpacity(0.5),
                  ),
                ),
                child: Center(
                  child: _isSelecting
                      ? Icon(
                          isSelected
                              ? Icons.check_circle
                              : Icons.radio_button_unchecked,
                          color: isSelected
                              ? AppColors.accentSoft
                              : AppColors.silver,
                          size: 26,
                        )
                      : Icon(
                          !fileExists
                              ? Icons.link_off
                              : (rec.isComplete
                                  ? Icons.play_arrow_rounded
                                  : Icons.timelapse),
                          color: !fileExists
                              ? AppColors.danger
                              : AppColors.textPrimary,
                          size: 30,
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          fmtDateShort(rec.updatedAt),
                          style: const TextStyle(
                            fontSize: 11,
                            color: AppColors.textMuted,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: rec.sourceLang == 'en'
                                ? const Color(0xFF1B2E3B)
                                : AppColors.accentDeep,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            langBadge,
                            style: TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.bold,
                              color: rec.sourceLang == 'en'
                                  ? const Color(0xFF7FD1E8)
                                  : AppColors.accentSoft,
                            ),
                          ),
                        ),
                        if (!fileExists) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 5, vertical: 1.5),
                            decoration: BoxDecoration(
                              color: AppColors.danger.withOpacity(0.2),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: const Text(
                              'Hilang',
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.bold,
                                color: AppColors.danger,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      rec.videoName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${rec.segmentCount} kalimat • ${fmtDuration(rec.durationSec)} • ${_folderNameById(rec.folderId)}${rec.isComplete ? "" : " • Belum selesai"}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: rec.isComplete
                            ? AppColors.textSecondary
                            : AppColors.accentSoft,
                      ),
                    ),
                  ],
                ),
              ),
              if (!_isSelecting)
                PopupMenuButton<String>(
                  icon: const Icon(Icons.more_vert, color: AppColors.silver),
                  onSelected: (val) async {
                    if (val == 'relocate') {
                      await _relocateVideoForRecord(rec);
                    } else if (val == 'move') {
                      await _movePathsToFolder({rec.videoPath});
                    } else if (val == 'delete') {
                      await _confirmDeleteVideos({rec.videoPath});
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: 'relocate',
                      child: Row(
                        children: [
                          Icon(Icons.link, size: 18, color: AppColors.accentSoft),
                          SizedBox(width: 8),
                          Text('Hubungkan Ulang Video'),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: 'move',
                      child: Row(
                        children: [
                          Icon(Icons.drive_file_move_outlined, size: 18),
                          SizedBox(width: 8),
                          Text('Pindah ke Folder'),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: 'delete',
                      child: Row(
                        children: [
                          Icon(Icons.delete_outline,
                              size: 18, color: AppColors.danger),
                          SizedBox(width: 8),
                          Text(
                            'Hapus',
                            style: TextStyle(color: AppColors.danger),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBerandaTab() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 80),
      children: [
        Container(
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF1A355B), Color(0xFF2B5288)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: AppColors.accentSoft.withOpacity(0.35),
              width: 1.1,
            ),
            boxShadow: [
              BoxShadow(
                color: AppColors.accent.withOpacity(0.18),
                blurRadius: 14,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(18),
              onTap: _openNewVideoProject,
              child: const Padding(
                padding: EdgeInsets.symmetric(vertical: 24, horizontal: 16),
                child: Column(
                  children: [
                    Icon(
                      Icons.add_circle_outline_rounded,
                      color: AppColors.textPrimary,
                      size: 38,
                    ),
                    SizedBox(height: 8),
                    Text(
                      'Terjemahkan Video Baru',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    SizedBox(height: 3),
                    Text(
                      'Pilih video Jepang atau Inggris dari galeri HP',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.silver,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 18),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            children: [
              Icon(
                _modelReady ? Icons.verified : Icons.cloud_off,
                color: _modelReady
                    ? AppColors.accentSoft
                    : AppColors.textMuted,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _modelReady
                      ? 'Alignment: Offline (Whisper Tiny + RMS Gate siap)'
                      : (_isDownloadingModel
                          ? _modelStatusText
                          : 'Alignment: Linear (model offline belum diunduh)'),
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (!_modelReady && !_isDownloadingModel)
                TextButton(
                  onPressed: _downloadOfflineModel,
                  child: const Text(
                    'Unduh',
                    style: TextStyle(color: AppColors.accentSoft),
                  ),
                ),
            ],
          ),
        ),
        if (_isDownloadingModel) ...[
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: _modelDownloadProgress > 0 ? _modelDownloadProgress : null,
            color: AppColors.accentSoft,
            backgroundColor: AppColors.border,
          ),
        ],
        const SizedBox(height: 20),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'Proyek Terbaru',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: AppColors.textPrimary,
              ),
            ),
            Text(
              '${_library.length} video',
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (_library.isEmpty)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 20),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.border),
            ),
            child: const Column(
              children: [
                Icon(Icons.video_library_outlined,
                    size: 40, color: AppColors.textMuted),
                SizedBox(height: 10),
                Text(
                  'Belum ada riwayat proyek video.\nKetuk "Terjemahkan Video Baru" untuk memulai.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          )
        else
          ..._library.map(_buildVideoCard),
      ],
    );
  }

  Widget _buildFolderProjekTab() {
    if (_selectedFolderId != null) {
      final filtered =
          _library.where((r) => r.folderId == _selectedFolderId).toList();
      final fName = _folderNameById(_selectedFolderId);
      return Column(
        children: [
          Container(
            color: AppColors.surface,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.arrow_back, color: AppColors.silver),
                  onPressed: () {
                    setState(() {
                      _selectedFolderId = null;
                      _selectedPaths.clear();
                    });
                  },
                ),
                const Icon(Icons.folder, color: AppColors.accentSoft, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    fName,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
                Text(
                  '${filtered.length} video',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(width: 10),
              ],
            ),
          ),
          Expanded(
            child: filtered.isEmpty
                ? const Center(
                    child: Text(
                      'Belum ada video di dalam folder ini.\nTekan & tahan video di Beranda untuk memindahkannya ke sini.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: AppColors.textMuted, fontSize: 13),
                    ),
                  )
                : ListView(
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 80),
                    children: filtered.map(_buildVideoCard).toList(),
                  ),
          ),
        ],
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 80),
      children: [
        SizedBox(
          width: double.infinity,
          child: ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.accent,
              foregroundColor: AppColors.textPrimary,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            icon: const Icon(Icons.create_new_folder),
            label: const Text(
              'Buat Folder Projek Baru',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            onPressed: _showCreateFolderDialog,
          ),
        ),
        const SizedBox(height: 16),
        if (_folders.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 40),
            child: Center(
              child: Text(
                'Belum ada folder projek.',
                style: TextStyle(color: AppColors.textMuted),
              ),
            ),
          )
        else
          ..._folders.map((folder) {
            final count =
                _library.where((v) => v.folderId == folder.id).length;
            return Card(
              color: AppColors.surface,
              margin: const EdgeInsets.only(bottom: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: const BorderSide(color: AppColors.border),
              ),
              child: ListTile(
                leading: const Icon(
                  Icons.folder,
                  color: AppColors.accentSoft,
                  size: 32,
                ),
                title: Text(
                  folder.name,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    color: AppColors.textPrimary,
                  ),
                ),
                subtitle: Text(
                  '$count video',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                ),
                onTap: () {
                  setState(() {
                    _selectedFolderId = folder.id;
                  });
                },
                trailing: PopupMenuButton<String>(
                  icon: const Icon(Icons.more_vert, color: AppColors.silver),
                  onSelected: (val) async {
                    if (val == 'rename') {
                      await _showRenameFolderDialog(folder);
                    } else if (val == 'delete') {
                      await _confirmDeleteFolder(folder);
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: 'rename',
                      child: Row(
                        children: [
                          Icon(Icons.edit_outlined, size: 18),
                          SizedBox(width: 8),
                          Text('Ganti nama folder'),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: 'delete',
                      child: Row(
                        children: [
                          Icon(Icons.delete_outline,
                              size: 18, color: AppColors.danger),
                          SizedBox(width: 8),
                          Text(
                            'Hapus folder',
                            style: TextStyle(color: AppColors.danger),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          }),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final visibleListForSelectAll = (_tabIndex == 1 && _selectedFolderId != null)
        ? _library.where((r) => r.folderId == _selectedFolderId).toList()
        : _library;

    return Scaffold(
      appBar: _isSelecting
          ? AppBar(
              backgroundColor: AppColors.surfaceElevated,
              leading: IconButton(
                icon: const Icon(Icons.close),
                onPressed: _clearSelection,
              ),
              title: Text(
                '${_selectedPaths.length} dipilih',
                style: const TextStyle(fontSize: 16),
              ),
              actions: [
                IconButton(
                  icon: const Icon(Icons.select_all),
                  tooltip: 'Pilih Semua',
                  onPressed: () {
                    setState(() {
                      if (_selectedPaths.length ==
                          visibleListForSelectAll.length) {
                        _selectedPaths.clear();
                      } else {
                        _selectedPaths.addAll(
                          visibleListForSelectAll.map((e) => e.videoPath),
                        );
                      }
                    });
                  },
                ),
                IconButton(
                  icon: const Icon(Icons.drive_file_move_outlined),
                  tooltip: 'Pindah ke Folder',
                  onPressed: () =>
                      _movePathsToFolder(Set.from(_selectedPaths)),
                ),
                IconButton(
                  icon: const Icon(Icons.delete_outline,
                      color: AppColors.danger),
                  tooltip: 'Hapus',
                  onPressed: () =>
                      _confirmDeleteVideos(Set.from(_selectedPaths)),
                ),
              ],
            )
          : AppBar(
              backgroundColor: AppColors.surface,
              title: const Text(
                'JP Video Translator by putra',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                  color: AppColors.textPrimary,
                ),
                overflow: TextOverflow.ellipsis,
              ),
              actions: [
                IconButton(
                  icon: const Icon(Icons.settings, color: AppColors.silver),
                  tooltip: 'Pengaturan',
                  onPressed: _openSettingsDialog,
                ),
              ],
            ),
      body: _tabIndex == 0 ? _buildBerandaTab() : _buildFolderProjekTab(),
      bottomNavigationBar: NavigationBar(
        backgroundColor: AppColors.surfaceDark,
        indicatorColor: AppColors.accentDeep,
        selectedIndex: _tabIndex,
        onDestinationSelected: (idx) {
          setState(() {
            _tabIndex = idx;
            _selectedPaths.clear();
            if (idx == 0) _selectedFolderId = null;
          });
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.home_outlined, color: AppColors.textSecondary),
            selectedIcon: Icon(Icons.home, color: AppColors.accentSoft),
            label: 'Beranda',
          ),
          NavigationDestination(
            icon: Icon(Icons.folder_outlined, color: AppColors.textSecondary),
            selectedIcon: Icon(Icons.folder, color: AppColors.accentSoft),
            label: 'Folder Projek',
          ),
        ],
      ),
    );
  }
}

// =====================================================================
// KOMPONEN KARTU SUBTITLE TERISOLASI (DENGAN FADE SHADOW HALUS)
// =====================================================================
class _SubtitleCard extends StatelessWidget {
  final int index;
  final SubtitleSegment seg;
  final String sourceLang; // 'ja' atau 'en'
  final ValueNotifier<int> activeSegNotifier;
  final ValueNotifier<int> activeKotobaNotifier;
  final bool showReading;
  final bool showRomaji;
  final bool showKotobaMeaning;
  final VoidCallback onTapCard;
  final ValueChanged<KotobaItem> onTapKotoba;

  const _SubtitleCard({
    super.key,
    required this.index,
    required this.seg,
    required this.sourceLang,
    required this.activeSegNotifier,
    required this.activeKotobaNotifier,
    required this.showReading,
    required this.showRomaji,
    required this.showKotobaMeaning,
    required this.onTapCard,
    required this.onTapKotoba,
  });

  bool _isPunctuationOrParticle(KotobaItem k) {
    final s = k.surface.trim();
    final m = k.meaning.trim().toLowerCase();

    final isPunct = RegExp(
      r'^[、。！？・「」『』（）\(\)\[\]\.,!\?…―〜～\s]+$',
    ).hasMatch(s);
    if (isPunct ||
        m == 'koma' ||
        m == 'titik' ||
        m == 'tanda tanya' ||
        m == 'tanda seru') {
      return true;
    }

    if (sourceLang == 'ja' && m.startsWith('partikel')) {
      return true;
    }

    return false;
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: activeSegNotifier,
      builder: (context, activeSegIdx, _) {
        final isActive = index == activeSegIdx;
        return RepaintBoundary(
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 7),
            padding: const EdgeInsets.symmetric(
              horizontal: 9,
              vertical: 7,
            ),
            decoration: BoxDecoration(
              color: isActive ? AppColors.surfaceElevated : AppColors.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: isActive ? AppColors.accent : AppColors.border,
                width: isActive ? 1.3 : 1.0,
              ),
            ),
            child: InkWell(
              onTap: onTapCard,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${fmtDuration(seg.start)} - ${fmtDuration(seg.end)}',
                    style: TextStyle(
                      fontSize: 9.5,
                      color: isActive
                          ? AppColors.accentSoft
                          : AppColors.textMuted,
                    ),
                  ),
                  const SizedBox(height: 3),
                  seg.kotoba.isNotEmpty
                      ? (isActive
                          ? ValueListenableBuilder<int>(
                              valueListenable: activeKotobaNotifier,
                              builder: (context, activeKotobaIdx, _) =>
                                  _buildKotobaWrap(activeKotobaIdx, true),
                            )
                          : _buildKotobaWrap(-1, false))
                      : Text(
                          seg.japanese,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                            color: AppColors.textPrimary,
                          ),
                        ),
                  const SizedBox(height: 5),
                  Text(
                    seg.translation,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppColors.silver,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildKotobaWrap(int activeKotobaIdx, bool isSegActive) {
    final bool isEn = sourceLang == 'en';
    const int maxTokensBeforeCollapse = 90;
    const int visibleWhenCollapsed = 80;
    final bool isCollapsed = seg.kotoba.length > maxTokensBeforeCollapse;
    final int renderCount =
        isCollapsed ? visibleWhenCollapsed : seg.kotoba.length;

    return Wrap(
      spacing: isEn ? 5 : 3.5,
      runSpacing: isEn ? 4.5 : 4.5,
      children: [
        ...List.generate(renderCount, (kIdx) {
          final k = seg.kotoba[kIdx];
          final surfTrim = k.surface.trim();
          final meanLower = k.meaning.trim().toLowerCase();
          if (surfTrim.isEmpty ||
              surfTrim.toLowerCase() == 'spasi' ||
              meanLower == 'spasi') {
            return const SizedBox.shrink();
          }

          final isWordActive = isSegActive && kIdx == activeKotobaIdx;
          final hideInlineMeaning = _isPunctuationOrParticle(k);
          final isPurePunct = RegExp(
            r'^[、。！？・「」『』（）\(\)\[\]\.,!\?…―〜～\s]+$',
          ).hasMatch(surfTrim);

          return GestureDetector(
            onTap: () => onTapKotoba(k),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 80),
              curve: Curves.easeOut,
              padding: const EdgeInsets.only(
                left: 2,
                right: 2,
                top: 1,
                bottom: 2,
              ),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: isWordActive
                        ? AppColors.accentSoft
                        : Colors.transparent,
                    width: isWordActive ? 2.2 : 0.0,
                  ),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!isEn && showReading && !isPurePunct && k.reading.isNotEmpty)
                    Text(
                      k.reading,
                      style: TextStyle(
                        fontSize: 8.2,
                        height: 1.05,
                        color: isWordActive
                            ? AppColors.accentSoft
                            : AppColors.accentSoft.withOpacity(0.85),
                      ),
                    ),
                  Text(
                    k.surface,
                    style: TextStyle(
                      fontSize: isEn ? 13.5 : 13,
                      height: 1.05,
                      fontWeight:
                          isWordActive ? FontWeight.w800 : FontWeight.bold,
                      color: isWordActive
                          ? Colors.white
                          : AppColors.textPrimary,
                    ),
                  ),
                  if (!isEn && showRomaji && !isPurePunct && k.romaji.isNotEmpty)
                    Text(
                      k.romaji,
                      style: TextStyle(
                        fontSize: 8.2,
                        height: 1.05,
                        fontStyle: FontStyle.italic,
                        color: isWordActive
                            ? AppColors.textPrimary
                            : AppColors.silver,
                      ),
                    ),
                  if (showKotobaMeaning &&
                      !hideInlineMeaning &&
                      k.meaning.isNotEmpty) ...[
                    const SizedBox(height: 1.0),
                    Text(
                      k.meaning,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 8.5,
                        height: 1.05,
                        color: isWordActive
                            ? AppColors.accentSoft
                            : AppColors.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        }),
        if (isCollapsed)
          Container(
            margin: const EdgeInsets.only(left: 4, top: 4),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: AppColors.accentDeep,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: AppColors.accent.withOpacity(0.45)),
            ),
            child: Text(
              '... (+${seg.kotoba.length - visibleWhenCollapsed} token / SFX)',
              style: const TextStyle(
                fontSize: 9.5,
                fontWeight: FontWeight.bold,
                color: AppColors.accentSoft,
              ),
            ),
          ),
      ],
    );
  }
}

// =====================================================================
// HALAMAN PEMUTAR & PENERJEMAH VIDEO (RMS GATE + OFFSET + CACHE V6)
// =====================================================================
class PlayerPage extends StatefulWidget {
  final File initialVideoFile;
  final String initialVideoName;
  final String? initialFolderId;
  final String initialSourceLang;
  final String? explicitCacheFileName;

  const PlayerPage({
    super.key,
    required this.initialVideoFile,
    required this.initialVideoName,
    this.initialFolderId,
    this.initialSourceLang = 'ja',
    this.explicitCacheFileName,
  });

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  static const int _chunkSeconds = 60;
  static const int _overlapSeconds = 6;
  static const List<String> _fallbackModels = [
    'gemini-3.5-flash-lite',
    'gemini-2.5-flash',
    'gemini-2.0-flash',
  ];
  static const String _whisperFolderName = 'sherpa-onnx-whisper-tiny';
  static const List<double> _speedOptions = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];
  static const int _maxTrackedItemKeys = 8;

  VideoPlayerController? _videoController;
  late File _selectedVideo;
  late String _videoName;
  late String _sourceLang; // 'ja' atau 'en'
  String? _activeCacheFileName;

  final ValueNotifier<double> _positionNotifier = ValueNotifier<double>(0.0);
  final ValueNotifier<int> _activeSegNotifier = ValueNotifier<int>(-1);
  final ValueNotifier<int> _activeKotobaNotifier = ValueNotifier<int>(-1);

  double _currentPosition = 0.0;
  double _lastRawPos = 0.0;
  double _videoDuration = 0.0;
  bool _isDraggingSlider = false;
  double _sliderValue = 0.0;
  double _playbackSpeed = 1.0;

  // Kalibrasi offset manual (-300ms s/d +300ms) untuk latency decoder / TWS
  double _syncOffsetMs = 0.0;

  List<SubtitleSegment> _segments = [];
  bool _isComplete = false;
  int _completedChunks = 0;

  List<String> _apiKeys = [];
  int _currentKeyIndex = 0;

  bool _isProcessing = false;
  bool _cancelRequested = false;
  bool _modelReady = false;
  bool _showRomaji = true;
  bool _showReading = true;
  bool _showKotobaMeaning = true;
  bool _autoScroll = true;
  String _statusText = 'Memuat video...';
  double _progress = 0.0;

  final ScrollController _scrollController = ScrollController();
  final Map<int, GlobalKey> _itemKeys = {};

  @override
  void initState() {
    super.initState();
    _selectedVideo = widget.initialVideoFile;
    _videoName = widget.initialVideoName;
    _sourceLang = widget.initialSourceLang;
    _activeCacheFileName = widget.explicitCacheFileName;
    _loadApiKeys();
    _loadSyncOffset();
    _checkOfflineModel();
    _initVideo(_selectedVideo, _videoName);
  }

  @override
  void dispose() {
    _cancelRequested = true;
    WakelockPlus.disable();
    _videoController?.removeListener(_onVideoTick);
    _videoController?.dispose();
    _positionNotifier.dispose();
    _activeSegNotifier.dispose();
    _activeKotobaNotifier.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  GlobalKey _keyForSegment(int index, {int? focusIndex}) {
    final existing = _itemKeys[index];
    if (existing != null) return existing;
    final key = GlobalKey();
    _itemKeys[index] = key;
    if (_itemKeys.length > _maxTrackedItemKeys) {
      final center = focusIndex ?? _activeSegNotifier.value;
      final keysByDistance = _itemKeys.keys.toList()
        ..sort((a, b) => (a - center).abs().compareTo((b - center).abs()));
      for (final k in keysByDistance.skip(_maxTrackedItemKeys)) {
        _itemKeys.remove(k);
      }
    }
    return key;
  }

  Future<void> _loadSyncOffset() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getDouble('jp_vt_sync_offset_ms') ?? 0.0;
    if (!mounted) return;
    setState(() {
      _syncOffsetMs = saved.clamp(-300.0, 300.0).toDouble();
    });
  }

  Future<void> _saveSyncOffset(double ms) async {
    final clamped = ms.clamp(-300.0, 300.0).toDouble();
    setState(() => _syncOffsetMs = clamped);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('jp_vt_sync_offset_ms', clamped);
  }

  void _syncWakelock() {
    final isPlaying = _videoController?.value.isPlaying ?? false;
    if (isPlaying || _isProcessing) {
      WakelockPlus.enable();
    } else {
      WakelockPlus.disable();
    }
  }

  Future<void> _startBackgroundService(String initialText) async {
    try {
      final perm = await FlutterForegroundTask.checkNotificationPermission();
      if (perm != NotificationPermission.granted) {
        await FlutterForegroundTask.requestNotificationPermission();
      }
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.updateService(
          notificationTitle: 'JP Video Translator by putra',
          notificationText: initialText,
        );
      } else {
        await FlutterForegroundTask.startService(
          serviceId: 256,
          notificationTitle: 'JP Video Translator by putra',
          notificationText: initialText,
          callback: startBgCallback,
        );
      }
    } catch (_) {}
  }

  Future<void> _updateBackgroundService(String text) async {
    try {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.updateService(
          notificationTitle: 'Memproses: $_videoName',
          notificationText: text,
        );
      }
    } catch (_) {}
  }

  Future<void> _stopBackgroundService() async {
    try {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
    } catch (_) {}
  }

  Future<void> _loadApiKeys() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('gemini_api_keys') ?? '';
    if (!mounted) return;
    setState(() {
      _apiKeys = raw
          .split('\n')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
    });
  }

  Future<Directory> _getModelDir() async {
    final doc = await getApplicationDocumentsDirectory();
    return Directory('${doc.path}/$_whisperFolderName');
  }

  Future<void> _checkOfflineModel() async {
    final dir = await _getModelDir();
    final encoder = File('${dir.path}/tiny-encoder.int8.onnx');
    final decoder = File('${dir.path}/tiny-decoder.int8.onnx');
    final tokens = File('${dir.path}/tiny-tokens.txt');
    final exists =
        await encoder.exists() && await decoder.exists() && await tokens.exists();
    if (!mounted) return;
    setState(() {
      _modelReady = exists;
    });
  }

  String _cacheFileNameFor(String videoPath) {
    if (_activeCacheFileName != null && _activeCacheFileName!.isNotEmpty) {
      return _activeCacheFileName!;
    }
    int hash = 0x811c9dc5;
    for (int i = 0; i < videoPath.length; i++) {
      hash ^= videoPath.codeUnitAt(i);
      hash = (hash * 0x01000193) & 0x7fffffff;
    }
    final name = 'sub_v6_${hash.toRadixString(16)}.json';
    _activeCacheFileName = name;
    return name;
  }

  Future<File> _getCacheFile(String videoPath) async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/${_cacheFileNameFor(videoPath)}');
  }

  Future<void> _upsertVideoRecord({
    required String videoPath,
    required String videoName,
    required int segmentCount,
    required int completedChunks,
    required double durationSec,
    required bool isComplete,
    required bool hasOfflineAlignment,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final rawLibrary = prefs.getString('jp_vt_library') ?? '[]';
    List<TranslatedVideoRecord> lib = [];
    try {
      lib = (jsonDecode(rawLibrary) as List<dynamic>)
          .map((e) => TranslatedVideoRecord.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {}

    final cacheName = _cacheFileNameFor(videoPath);
    final existingIdx = lib.indexWhere(
      (r) => r.cacheFileName == cacheName || r.videoPath == videoPath,
    );
    final String? keptFolderId = existingIdx >= 0
        ? lib[existingIdx].folderId
        : widget.initialFolderId;
    final fp = await computeFileFingerprint(File(videoPath));

    final record = TranslatedVideoRecord(
      videoPath: videoPath,
      videoName: videoName,
      cacheFileName: cacheName,
      folderId: keptFolderId,
      sourceLang: _sourceLang,
      segmentCount: segmentCount,
      completedChunks: completedChunks,
      durationSec: durationSec,
      isComplete: isComplete,
      hasOfflineAlignment: hasOfflineAlignment,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      fileFingerprint: fp,
    );

    if (existingIdx >= 0) {
      lib[existingIdx] = record;
    } else {
      lib.insert(0, record);
    }
    lib.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    await prefs.setString(
      'jp_vt_library',
      jsonEncode(lib.map((e) => e.toJson()).toList()),
    );
  }

  Future<void> _saveCache(
    String videoPath,
    String videoName,
    List<SubtitleSegment> segments, {
    required int completedChunks,
    required bool isComplete,
    required bool hasOfflineAlignment,
  }) async {
    try {
      final cacheFile = await _getCacheFile(videoPath);
      await cacheFile.writeAsString(
        jsonEncode(segments.map((e) => e.toJson()).toList()),
      );
      await _upsertVideoRecord(
        videoPath: videoPath,
        videoName: videoName,
        segmentCount: segments.length,
        completedChunks: completedChunks,
        durationSec: _videoDuration,
        isComplete: isComplete,
        hasOfflineAlignment: hasOfflineAlignment,
      );
    } catch (_) {}
  }

  Future<void> _initVideo(File file, String displayName) async {
    final controller = VideoPlayerController.file(file);
    await controller.initialize();
    await controller.setPlaybackSpeed(_playbackSpeed);
    controller.addListener(_onVideoTick);

    if (!mounted) return;
    setState(() {
      _videoController = controller;
      _videoDuration = controller.value.duration.inMilliseconds / 1000.0;
      _currentPosition = 0.0;
      _lastRawPos = 0.0;
      _sliderValue = 0.0;
      _positionNotifier.value = 0.0;
      _statusText = 'Video dimuat: $displayName';
    });

    final prefs = await SharedPreferences.getInstance();
    final rawLibrary = prefs.getString('jp_vt_library') ?? '[]';
    bool recComplete = false;
    int recChunks = 0;
    String recLang = _sourceLang;
    try {
      final lib = (jsonDecode(rawLibrary) as List<dynamic>)
          .map((e) => TranslatedVideoRecord.fromJson(e as Map<String, dynamic>))
          .toList();
      final cacheName = _cacheFileNameFor(file.path);
      final match = lib.where(
        (r) => r.cacheFileName == cacheName || r.videoPath == file.path,
      );
      if (match.isNotEmpty) {
        recComplete = match.first.isComplete;
        recChunks = match.first.completedChunks;
        recLang = match.first.sourceLang;
        _activeCacheFileName = match.first.cacheFileName;
      }
    } catch (_) {}

    final cacheFile = await _getCacheFile(file.path);
    if (await cacheFile.exists()) {
      try {
        final raw = await cacheFile.readAsString();
        final decoded = jsonDecode(raw) as List<dynamic>;
        final loaded = decoded
            .map((e) => SubtitleSegment.fromJson(e as Map<String, dynamic>, 0))
            .toList();
        _itemKeys.clear();
        if (!mounted) return;
        setState(() {
          _segments = loaded;
          _isComplete = recComplete;
          _completedChunks = recChunks;
          _sourceLang = recLang;
          _statusText = recComplete
              ? 'Dimuat dari cache lokal (${loaded.length} kalimat).'
              : 'Belum selesai (${loaded.length} kalimat tersimpan). Tekan "Lanjutkan".';
        });
      } catch (_) {}
    }
  }

  void _onVideoTick() {
    final controller = _videoController;
    if (controller == null || !controller.value.isInitialized) return;
    _syncWakelock();

    final rawPos = controller.value.position.inMilliseconds / 1000.0;
    final dur = controller.value.duration.inMilliseconds / 1000.0;
    final bool isSeekingBackward = rawPos < _lastRawPos - 0.35;
    _lastRawPos = rawPos;

    if (!_isDraggingSlider) {
      final clamped = dur > 0 ? rawPos.clamp(0.0, dur).toDouble() : 0.0;
      if ((clamped - _positionNotifier.value).abs() >= 0.05) {
        _positionNotifier.value = clamped;
        _sliderValue = clamped;
      }
    }

    _currentPosition = rawPos;
    if (dur != _videoDuration && dur > 0 && mounted) {
      setState(() => _videoDuration = dur);
    }

    // Terapkan kompensasi offset manual (latency decoder / earbuds Bluetooth)
    final double pos = rawPos + (_syncOffsetMs / 1000.0);

    int foundSeg = -1;
    int foundKotoba = -1;
    double bestDur = double.infinity;

    for (int i = 0; i < _segments.length; i++) {
      final seg = _segments[i];
      if (pos >= seg.start && pos <= seg.end) {
        final dur = seg.end - seg.start;
        if (dur < bestDur) {
          bestDur = dur;
          foundSeg = i;
        }
      }
    }

    if (!isSeekingBackward &&
        foundSeg >= 0 &&
        _activeSegNotifier.value >= 0 &&
        foundSeg < _activeSegNotifier.value) {
      foundSeg = _activeSegNotifier.value;
    }

    if (foundSeg >= 0) {
      final seg = _segments[foundSeg];
      for (int j = 0; j < seg.kotoba.length; j++) {
        final k = seg.kotoba[j];
        // Breath gate: jika pos berada di celah hening antar kata (>250ms),
        // foundKotoba tetap -1 agar garis bawah highlight mati selama napas/jeda.
        if (pos >= k.start && pos <= k.end) {
          foundKotoba = j;
          break;
        }
      }
    }

    final segChanged = foundSeg != _activeSegNotifier.value;
    if (foundKotoba != _activeKotobaNotifier.value) {
      _activeKotobaNotifier.value = foundKotoba;
    }
    if (segChanged) {
      _activeSegNotifier.value = foundSeg;
      if (_autoScroll && foundSeg >= 0) {
        _scrollToSegment(foundSeg);
      }
    }
  }

  void _cycleSpeed() {
    final controller = _videoController;
    if (controller == null || !controller.value.isInitialized) return;
    final nextIdx =
        (_speedOptions.indexOf(_playbackSpeed) + 1) % _speedOptions.length;
    final nextSpeed = _speedOptions[nextIdx];
    controller.setPlaybackSpeed(nextSpeed);
    setState(() => _playbackSpeed = nextSpeed);
  }

  void _seekRelative(double seconds) {
    final controller = _videoController;
    if (controller == null || !controller.value.isInitialized) return;
    final target =
        (_currentPosition + seconds).clamp(0.0, _videoDuration).toDouble();
    controller.seekTo(Duration(milliseconds: (target * 1000).round()));
    _positionNotifier.value = target;
  }

  void _scrollToSegment(int index) {
    if (!_scrollController.hasClients || _segments.isEmpty) return;
    final double maxScroll = _scrollController.position.maxScrollExtent;
    final double estOffset =
        ((index / _segments.length) * maxScroll).clamp(0.0, maxScroll).toDouble();

    _scrollController
        .animateTo(
      estOffset,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    )
        .then((_) {
      final ctx = _itemKeys[index]?.currentContext;
      if (ctx != null && ctx.mounted) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOutCubic,
          alignment: 0.11,
        );
      }
    });
  }

  void _showOffsetDialog() {
    double tempOffset = _syncOffsetMs;
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Kalibrasi Offset Shadow'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Geser jika highlight terasa terlalu cepat atau terlambat (misalnya saat pakai earbuds Bluetooth).',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
              const SizedBox(height: 16),
              Text(
                '${tempOffset >= 0 ? "+" : ""}${tempOffset.round()} ms',
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                  color: AppColors.accentSoft,
                ),
              ),
              Slider(
                min: -300,
                max: 300,
                divisions: 24,
                activeColor: AppColors.accentSoft,
                inactiveColor: AppColors.border,
                value: tempOffset,
                onChanged: (v) => setDialogState(() => tempOffset = v),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: const [
                  Text('-300 ms', style: TextStyle(fontSize: 10, color: AppColors.textMuted)),
                  Text('0 ms', style: TextStyle(fontSize: 10, color: AppColors.textMuted)),
                  Text('+300 ms', style: TextStyle(fontSize: 10, color: AppColors.textMuted)),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => setDialogState(() => tempOffset = 0.0),
              child: const Text('Reset'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.accent,
                foregroundColor: AppColors.textPrimary,
              ),
              onPressed: () async {
                await _saveSyncOffset(tempOffset);
                if (ctx.mounted) Navigator.pop(ctx);
                _showSnack('Offset sinkronisasi: ${tempOffset.round()} ms');
              },
              child: const Text('Simpan'),
            ),
          ],
        ),
      ),
    );
  }

  Future<double> _getMediaDurationSeconds(String path) async {
    final session = await FFprobeKit.getMediaInformation(path);
    final info = session.getMediaInformation();
    final durationStr = info?.getDuration();
    if (durationStr != null) {
      return double.tryParse(durationStr) ?? 0.0;
    }
    return 0.0;
  }

  Future<void> _delayWithCancel(int seconds) async {
    for (int s = 0; s < seconds * 5; s++) {
      if (_cancelRequested) return;
      await Future.delayed(const Duration(milliseconds: 200));
    }
  }

  void _stopProcessing() {
    if (!_isProcessing) return;
    setState(() {
      _cancelRequested = true;
      _statusText = 'Menghentikan proses...';
    });
  }

  // Deteksi segmen suara aktif menggunakan RMS energy + histeresis anti-kedip
  List> _detectSpeechRanges(
    List<double> samples,
    int sampleRate,
  ) {
    if (samples.isEmpty || sampleRate <= 0) return [];
    final int winSize = (sampleRate * 0.025).round(); // 25ms per window
    if (winSize <= 0) return [];

    final List<double> rmsList = [];
    double maxRms = 0.0;
    for (int i = 0; i < samples.length; i += winSize) {
      final int end = math.min(i + winSize, samples.length);
      double sumSq = 0.0;
      for (int j = i; j < end; j++) {
        sumSq += samples[j] * samples[j];
      }
      final double rms = math.sqrt(sumSq / math.max(1, end - i));
      rmsList.add(rms);
      if (rms > maxRms) maxRms = rms;
    }

    if (maxRms <= 0.002) return [];
    final double threshold = math.max(0.012, maxRms * 0.14);

    final List> ranges = [];
    bool inSpeech = false;
    int speechStartIdx = 0;
    int silenceCount = 0;
    const int minSpeechWindows = 3; // >= 75ms
    const int minSilenceWindows = 10; // >= 250ms jeda napas

    for (int i = 0; i < rmsList.length; i++) {
      final bool loud = rmsList[i] >= threshold;
      if (loud) {
        if (!inSpeech) {
          inSpeech = true;
          speechStartIdx = i;
        }
        silenceCount = 0;
      } else if (inSpeech) {
        silenceCount++;
        if (silenceCount >= minSilenceWindows) {
          final int speechEndIdx = i - silenceCount;
          if (speechEndIdx - speechStartIdx >= minSpeechWindows) {
            ranges.add({
              'start': speechStartIdx * 0.025,
              'end': (speechEndIdx + 1) * 0.025,
            });
          }
          inSpeech = false;
          silenceCount = 0;
        }
      }
    }

    if (inSpeech && rmsList.length - speechStartIdx >= minSpeechWindows) {
      ranges.add({
        'start': speechStartIdx * 0.025,
        'end': rmsList.length * 0.025,
      });
    }
    return ranges;
  }

  Future<void> _runOfflineAlignmentIfReady(
    List<SubtitleSegment> segments,
    String fullAudioPath,
    Directory tempDir,
  ) async {
    if (!_modelReady || segments.isEmpty || _cancelRequested) return;
    const msg = 'Menjalankan Offline Alignment + RMS Breath Gate...';
    if (mounted) {
      setState(() => _statusText = msg);
    }
    await _updateBackgroundService(msg);

    final dir = await _getModelDir();
    final config = sherpa_onnx.OfflineRecognizerConfig(
      model: sherpa_onnx.OfflineModelConfig(
        whisper: sherpa_onnx.OfflineWhisperModelConfig(
          encoder: '${dir.path}/tiny-encoder.int8.onnx',
          decoder: '${dir.path}/tiny-decoder.int8.onnx',
          language: _sourceLang == 'en' ? 'en' : 'ja',
          task: 'transcribe',
        ),
        tokens: '${dir.path}/tiny-tokens.txt',
        numThreads: 2,
        provider: 'cpu',
      ),
    );

    final recognizer = sherpa_onnx.OfflineRecognizer(config);
    int skippedCount = 0;

    try {
      for (int i = 0; i < segments.length; i++) {
        if (_cancelRequested) break;
        final seg = segments[i];
        if (seg.kotoba.isEmpty) continue;

        final double maxDur = _videoDuration > 0 ? _videoDuration : seg.end;
        final double safeStart = seg.start.isFinite
            ? seg.start.clamp(0.0, math.max(0.0, maxDur)).toDouble()
            : 0.0;
        final double safeEnd = seg.end.isFinite
            ? seg.end.clamp(safeStart, math.max(safeStart, maxDur)).toDouble()
            : safeStart;
        final dur = (safeEnd - safeStart).clamp(0.3, 30.0).toDouble();

        final wavPath = '${tempDir.path}/align_$i.wav';
        final wavFile = File(wavPath);

        try {
          if (await wavFile.exists()) await wavFile.delete();

          final cmd =
              '-y -ss ${safeStart.toStringAsFixed(3)} -t ${dur.toStringAsFixed(3)} -i "$fullAudioPath" -ar 16000 -ac 1 -c:a pcm_s16le "$wavPath"';
          final session = await FFmpegKit.execute(cmd);
          final rc = await session.getReturnCode();
          if (!ReturnCode.isSuccess(rc) || !await wavFile.exists()) {
            skippedCount++;
            continue;
          }

          final waveData = sherpa_onnx.readWave(wavPath);
          if (waveData.samples.isEmpty || waveData.sampleRate <= 0) {
            skippedCount++;
            continue;
          }

          final speechRanges = _detectSpeechRanges(
            waveData.samples,
            waveData.sampleRate,
          );

          final stream = recognizer.createStream();
          try {
            stream.acceptWaveform(
              samples: waveData.samples,
              sampleRate: waveData.sampleRate,
            );
            recognizer.decode(stream);
            final result = recognizer.getResult(stream);

            final ts = result.timestamps;
            final int nKotoba = seg.kotoba.length;

            // Jangan paksa timpa buta bila jumlah timestamp terlalu jauh dari jumlah kotoba
            final bool tsReliable =
                ts.isNotEmpty && ts.length >= (nKotoba * 0.6).ceil();

            if (tsReliable) {
              for (int k = 0; k < nKotoba; k++) {
                final startIdx = (k * ts.length / nKotoba)
                    .floor()
                    .clamp(0, ts.length - 1);
                double wStart = safeStart + ts[startIdx];
                double wEnd = (k + 1 < nKotoba)
                    ? safeStart +
                        ts[(((k + 1) * ts.length / nKotoba).floor())
                            .clamp(0, ts.length - 1)]
                    : safeEnd;
                if (!wStart.isFinite) wStart = safeStart;
                if (!wEnd.isFinite || wEnd <= wStart + 0.04) {
                  wEnd = wStart + 0.08;
                }
                seg.kotoba[k].start = wStart.clamp(safeStart, safeEnd).toDouble();
                seg.kotoba[k].end = wEnd
                    .clamp(seg.kotoba[k].start + 0.04, safeEnd)
                    .toDouble();
              }
            } else if (speechRanges.isNotEmpty) {
              // Distribusikan bobot kata hanya di atas rentang suara aktif (melewati jeda napas)
              double totalActiveDur = 0.0;
              for (final r in speechRanges) {
                totalActiveDur += (r['end']! - r['start']!);
              }
              if (totalActiveDur > 0.1) {
                int totalWeight = 0;
                for (final k in seg.kotoba) {
                  final w =
                      k.reading.isNotEmpty ? k.reading.length : k.surface.length;
                  totalWeight += w > 0 ? w : 1;
                }
                int rangeIdx = 0;
                double rangeCursor = speechRanges[0]['start']!;
                for (int k = 0; k < nKotoba; k++) {
                  final item = seg.kotoba[k];
                  final w = item.reading.isNotEmpty
                      ? item.reading.length
                      : item.surface.length;
                  double need =
                      totalActiveDur * ((w > 0 ? w : 1) / totalWeight);

                  while (rangeIdx < speechRanges.length - 1 &&
                      rangeCursor >= speechRanges[rangeIdx]['end']!) {
                    rangeIdx++;
                    rangeCursor = speechRanges[rangeIdx]['start']!;
                  }
                  item.start = safeStart + rangeCursor;
                  double endCursor = rangeCursor + need;
                  while (rangeIdx < speechRanges.length - 1 &&
                      endCursor > speechRanges[rangeIdx]['end']!) {
                    final used = speechRanges[rangeIdx]['end']! - rangeCursor;
                    need -= used;
                    rangeIdx++;
                    rangeCursor = speechRanges[rangeIdx]['start']!;
                    endCursor = rangeCursor + need;
                  }
                  final double clampedEnd =
                      math.min(endCursor, speechRanges[rangeIdx]['end']!);
                  item.end = (safeStart + clampedEnd)
                      .clamp(item.start + 0.04, safeEnd)
                      .toDouble();
                  rangeCursor = clampedEnd;
                }
              }
            }

            // Tandai celah hening antar kata (>250ms) untuk breath gate UI
            for (int k = 0; k < nKotoba - 1; k++) {
              final gap = seg.kotoba[k + 1].start - seg.kotoba[k].end;
              seg.kotoba[k].hasPauseAfter = gap >= 0.25;
            }
            if (nKotoba > 0) {
              seg.kotoba.last.hasPauseAfter = false;
            }
          } finally {
            stream.free();
          }
        } catch (e) {
          skippedCount++;
          debugPrint(
            'RMS skip seg#$i (${safeStart.toStringAsFixed(2)}s): $e',
          );
        } finally {
          try {
            if (await wavFile.exists()) await wavFile.delete();
          } catch (_) {}
        }

        if (i % 10 == 0) {
          final progressMsg =
              'RMS Alignment ${i + 1}/${segments.length} (skip: $skippedCount)...';
          if (mounted) {
            setState(() => _statusText = progressMsg);
          }
          await _updateBackgroundService(progressMsg);
          await _saveCache(
            _selectedVideo.path,
            _videoName,
            segments,
            completedChunks: _completedChunks,
            isComplete: false,
            hasOfflineAlignment: false,
          );
        }
      }
    } finally {
      recognizer.free();
    }
  }

  Future<void> _processVideo({bool resume = false}) async {
    if (_apiKeys.isEmpty) {
      _showSnack('Masukkan minimal 1 API Key Gemini di menu Pengaturan Beranda.');
      return;
    }

    final List<SubtitleSegment> allSegments =
        resume ? List<SubtitleSegment>.from(_segments) : [];
    final int startChunkIndex = resume ? _completedChunks : 0;

    setState(() {
      _isProcessing = true;
      _cancelRequested = false;
      _isComplete = false;
      _progress = 0.0;
      if (!resume) {
        _segments = [];
        _completedChunks = 0;
        _itemKeys.clear();
      }
      _statusText = resume
          ? 'Melanjutkan dari bagian ${startChunkIndex + 1}...'
          : 'Membaca durasi video...';
    });
    _syncWakelock();
    await _startBackgroundService(
      resume
          ? 'Melanjutkan proses terjemahan video...'
          : 'Memulai proses terjemahan video...',
    );

    final tempDir = await getTemporaryDirectory();
    final fullAudioPath = '${tempDir.path}/extracted_audio.mp3';

    try {
      final duration = await _getMediaDurationSeconds(_selectedVideo.path);
      if (duration <= 0) throw Exception('Gagal membaca durasi video.');
      _videoDuration = duration;

      if (_cancelRequested) throw Exception('Dibatalkan pengguna');

      if (mounted) {
        setState(() => _statusText = 'Mengekstrak audio ringan dari video...');
      }
      await _updateBackgroundService('Mengekstrak audio dari video...');

      final extractFile = File(fullAudioPath);
      if (await extractFile.exists()) await extractFile.delete();

      final extractCmd =
          '-y -i "${_selectedVideo.path}" -vn -ac 1 -ar 16000 -b:a 48k "$fullAudioPath"';
      final extractSession = await FFmpegKit.execute(extractCmd);
      final extractRc = await extractSession.getReturnCode();
      if (!ReturnCode.isSuccess(extractRc)) {
        throw Exception('Gagal mengekstrak audio dari video.');
      }

      final int totalChunks = (duration / _chunkSeconds).ceil();
      final bool onlyNeedsAlignment =
          resume && _completedChunks >= totalChunks && allSegments.isNotEmpty;

      if (!onlyNeedsAlignment) {
        String carryOverContext = '';
        if (allSegments.isNotEmpty) {
          final lastThree = allSegments.length >= 3
              ? allSegments.sublist(allSegments.length - 3)
              : allSegments;
          carryOverContext = lastThree
              .map((s) => '${s.japanese} => ${s.translation}')
              .join('\n');
        }

        for (int i = startChunkIndex; i < totalChunks; i++) {
          if (_cancelRequested) break;

          final double startSec = (i * _chunkSeconds).toDouble();
          final double chunkLen =
              (startSec + _chunkSeconds + _overlapSeconds > duration)
                  ? (duration - startSec)
                  : (_chunkSeconds + _overlapSeconds).toDouble();

          final statusMsg =
              'Memproses bagian ${i + 1} / $totalChunks (${fmtDuration(startSec)} - ${fmtDuration(startSec + chunkLen)})...';
          if (mounted) {
            setState(() {
              _statusText = statusMsg;
              _progress = i / totalChunks;
            });
          }
          await _updateBackgroundService(statusMsg);

          final chunkPath = '${tempDir.path}/chunk_$i.mp3';
          final chunkFile = File(chunkPath);
          if (await chunkFile.exists()) await chunkFile.delete();

          final cutCmd =
              '-y -ss $startSec -t $chunkLen -i "$fullAudioPath" -c copy "$chunkPath"';
          final cutSession = await FFmpegKit.execute(cutCmd);
          final cutRc = await cutSession.getReturnCode();
          if (!ReturnCode.isSuccess(cutRc)) {
            throw Exception('Gagal memotong audio bagian ${i + 1}.');
          }

          final audioBytes = await chunkFile.readAsBytes();
          final base64Audio = base64Encode(audioBytes);

          final chunkSegments = await _sendToGeminiEndlessRetry(
            base64Audio: base64Audio,
            offsetSec: startSec,
            chunkLen: chunkLen,
            carryOverContext: carryOverContext,
            chunkIndex: i + 1,
            totalChunks: totalChunks,
          );

          if (_cancelRequested) {
            if (await chunkFile.exists()) await chunkFile.delete();
            break;
          }

          final double chunkCoreEnd = startSec + _chunkSeconds;
          for (final seg in chunkSegments) {
            if (seg.japanese.trim().isEmpty) continue;
            // Pangkas overlap di chunkCoreEnd + 0.5 agar tidak bertabrakan dengan chunk berikutnya
            if (i < totalChunks - 1 && seg.start >= chunkCoreEnd + 0.5) continue;

            final normSeg = normalizeTextForCompare(seg.japanese);
            final bool isDuplicate = allSegments.any((existing) {
              final normEx = normalizeTextForCompare(existing.japanese);
              final bool timeOverlap = (existing.start - seg.start).abs() < 2.8 ||
                  (seg.start >= existing.start && seg.start < existing.end - 0.3);
              return timeOverlap &&
                  (normEx == normSeg ||
                      (normEx.length > 4 && normSeg.contains(normEx)) ||
                      (normSeg.length > 4 && normEx.contains(normSeg)));
            });
            if (!isDuplicate) {
              allSegments.add(seg);
            }
          }
          allSegments.sort((a, b) => a.start.compareTo(b.start));

          // Pastikan timeline monoton naik tanpa tumpang tindih (via copyWith)
          for (int k = 0; k < allSegments.length - 1; k++) {
            final cur = allSegments[k];
            final nxt = allSegments[k + 1];
            if (cur.end > nxt.start - 0.05) {
              final trimmedEnd =
                  math.max(cur.start + 0.1, nxt.start - 0.05).toDouble();
              allSegments[k] = cur.copyWith(end: trimmedEnd);
            }
          }

          if (allSegments.isNotEmpty) {
            final lastThree = allSegments.length >= 3
                ? allSegments.sublist(allSegments.length - 3)
                : allSegments;
            carryOverContext = lastThree
                .map((s) => '${s.japanese} => ${s.translation}')
                .join('\n');
          }

          if (await chunkFile.exists()) await chunkFile.delete();

          _completedChunks = i + 1;
          await _saveCache(
            _selectedVideo.path,
            _videoName,
            allSegments,
            completedChunks: _completedChunks,
            isComplete: false,
            hasOfflineAlignment: false,
          );

          _itemKeys.clear();

          if (mounted) {
            setState(() {
              _segments = List.from(allSegments);
              _progress = (i + 1) / totalChunks;
            });
          }

          if (i < totalChunks - 1 && !_cancelRequested) {
            await _delayWithCancel(2);
          }
        }
      }

      if (_cancelRequested) {
        if (mounted) {
          setState(() {
            _statusText =
                'Dihentikan pengguna (${allSegments.length} kalimat tersimpan). Tekan "Lanjutkan" kapan saja.';
          });
          _showSnack('Proses dihentikan. Progress tersimpan.');
        }
        return;
      }

      await _runOfflineAlignmentIfReady(allSegments, fullAudioPath, tempDir);
      await _saveCache(
        _selectedVideo.path,
        _videoName,
        allSegments,
        completedChunks: totalChunks,
        isComplete: true,
        hasOfflineAlignment: _modelReady,
      );

      final doneMsg = _modelReady
          ? 'Selesai! ${allSegments.length} kalimat + RMS Breath Alignment tersimpan.'
          : 'Selesai! ${allSegments.length} kalimat tersimpan di riwayat.';
      if (mounted) {
        setState(() {
          _segments = List.from(allSegments);
          _isComplete = true;
          _completedChunks = totalChunks;
          _statusText = doneMsg;
          _progress = 1.0;
        });
      }

      await showCompletionNotification(
        title: 'Terjemahan Selesai 100%!',
        body: '$_videoName (${allSegments.length} kalimat siap ditonton).',
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusText = _cancelRequested
              ? 'Dihentikan pengguna (${_segments.length} kalimat tersimpan).'
              : 'Terhenti (${_segments.length} kalimat tersimpan): $e';
        });
        if (!_cancelRequested) {
          _showSnack('Terhenti: $e');
        }
      }
      if (!_cancelRequested) {
        await showCompletionNotification(
          title: 'Terjemahan Terhenti',
          body:
              '$_videoName berhenti (${_segments.length} kalimat sudah tersimpan).',
        );
      }
    } finally {
      try {
        final extractFile = File(fullAudioPath);
        if (await extractFile.exists()) {
          await extractFile.delete();
        }
      } catch (_) {}
      await _stopBackgroundService();
      if (mounted) {
        setState(() {
          _isProcessing = false;
          _cancelRequested = false;
        });
      }
      _syncWakelock();
    }
  }

  Future<List<SubtitleSegment>> _sendToGeminiEndlessRetry({
    required String base64Audio,
    required double offsetSec,
    required double chunkLen,
    required String carryOverContext,
    required int chunkIndex,
    required int totalChunks,
  }) async {
    int round = 0;
    while (!_cancelRequested) {
      round++;
      try {
        return await _sendToGeminiWithFallback(
          base64Audio: base64Audio,
          offsetSec: offsetSec,
          chunkLen: chunkLen,
          carryOverContext: carryOverContext,
          chunkIndex: chunkIndex,
          totalChunks: totalChunks,
        );
      } catch (e) {
        if (_cancelRequested) return [];
        final waitMsg =
            'Server sibuk / limit (percobaan ke-$round) di bag. $chunkIndex/$totalChunks. Mencoba ulang otomatis dlm 8d...';
        if (mounted) {
          setState(() => _statusText = waitMsg);
        }
        await _updateBackgroundService(waitMsg);
        await _delayWithCancel(8);
      }
    }
    return [];
  }

  Future<List<SubtitleSegment>> _sendToGeminiWithFallback({
    required String base64Audio,
    required double offsetSec,
    required double chunkLen,
    required String carryOverContext,
    required int chunkIndex,
    required int totalChunks,
  }) async {
    Object? lastErr;
    for (int mIdx = 0; mIdx < _fallbackModels.length; mIdx++) {
      if (_cancelRequested) return [];
      final modelName = _fallbackModels[mIdx];
      try {
        if (mIdx > 0) {
          final switchMsg =
              'Model sibuk, beralih ke $modelName (bag. $chunkIndex/$totalChunks)...';
          if (mounted) {
            setState(() => _statusText = switchMsg);
          }
          await _updateBackgroundService(switchMsg);
        }
        return await _sendToGeminiWithRotation(
          modelName: modelName,
          base64Audio: base64Audio,
          offsetSec: offsetSec,
          chunkLen: chunkLen,
          carryOverContext: carryOverContext,
          chunkIndex: chunkIndex,
          totalChunks: totalChunks,
        );
      } catch (e) {
        lastErr = e;
        if (_cancelRequested) return [];
        final errStr = e.toString();
        final isRetryableModelErr = errStr.contains('(503)') ||
            errStr.contains('(500)') ||
            errStr.contains('(502)') ||
            errStr.contains('(504)') ||
            errStr.contains('(404)') ||
            errStr.contains('(429)');
        if (!isRetryableModelErr || mIdx == _fallbackModels.length - 1) {
          rethrow;
        }
      }
    }
    throw Exception('Semua model Gemini gagal: $lastErr');
  }

  String _buildPrompt(double chunkLen, String carryOverContext) {
    final contextNote = carryOverContext.isEmpty
        ? ''
        : '\nKonteks 3 kalimat terakhir dari bagian sebelumnya (jangan diulang, gunakan hanya agar subjek dan arti tetap konsisten):\n$carryOverContext\n';

    if (_sourceLang == 'en') {
      return '''
Transkrip SEMUA suara ucapan bahasa Inggris di dalam audio ini secara lengkap dan berurutan, lalu terjemahkan ke bahasa Indonesia yang natural:
- WAJIB masukkan semua dialog, monolog, suara latar belakang, DAN suara narator/voice-over.
- JANGAN lewatkan suara narator meskipun sedang ada musik latar (BGM) atau efek suara.
- Hanya abaikan bagian yang benar-benar musik murni tanpa suara orang berbicara.
$contextNote
Kembalikan HANYA JSON array valid tanpa markdown/penjelasan tambahan dengan format persis:
[
  {
    "start": 0.0,
    "end": 3.5,
    "japanese": "All right.",
    "reading": "",
    "romaji": "",
    "translation": "Baiklah.",
    "kotoba": [
      {
        "surface": "All",
        "reading": "",
        "romaji": "",
        "meaning": "semua",
        "detail": "• semua / seluruh (all people)\n• sangat / sepenuhnya (all alone)"
      },
      {
        "surface": "right",
        "reading": "",
        "romaji": "",
        "meaning": "baik",
        "detail": "• kanan (arah: turn right)\n• benar / tepat (that's right)\n• hak (human rights)\n• baik / oke (dalam frasa 'all right')"
      }
    ]
  }
]
Aturan ketat:
- "start" dan "end" WAJIB angka detik relatif mulai dari 0.0 sampai maksimal ${chunkLen.toStringAsFixed(1)}.
- DILARANG menghasilkan timestamp yang melebihi ${chunkLen.toStringAsFixed(1)} detik.
- WAJIB PECAH MENJADI KALIMAT PENDEK: setiap 1 kalimat atau jeda napas menjadi 1 item JSON terpisah (durasi ideal 2-7 detik, maksimal 8 detik per item).
- Untuk audio 60 detik, rata-rata WAJIB menghasilkan 10-25 objek segmen. DILARANG menggabungkan beberapa kalimat berbeda ke dalam 1 objek JSON.
- "japanese" diisi teks asli kalimat bahasa Inggris lengkap.
- "reading" dan "romaji" dikosongkan ("").
- "kotoba" berisi SEMUA kata bahasa Inggris dalam kalimat secara berurutan dari awal sampai akhir.
- "meaning" WAJIB sangat singkat (1-2 kata) dan HANYA arti yang paling sesuai dengan konteks kalimat tersebut.
- "detail" WAJIB menjelaskan rincian kata tersebut secara lengkap dalam bahasa Indonesia.
''';
    }

    return '''
Transkrip SEMUA suara ucapan bahasa Jepang di dalam audio ini secara lengkap dan berurutan:
- WAJIB masukkan semua dialog karakter, monolog batin, suara latar belakang, DAN suara narator/voice-over.
- JANGAN lewatkan suara narator meskipun sedang ada musik latar (BGM) atau efek suara.
- Hanya abaikan bagian yang benar-benar musik murni tanpa suara orang berbicara.
$contextNote
Kembalikan HANYA JSON array valid tanpa markdown/penjelasan tambahan dengan format persis:
[
  {
    "start": 0.0,
    "end": 3.5,
    "japanese": "何をしてるの？",
    "reading": "なにをしてるの？",
    "romaji": "nani o shiteru no?",
    "translation": "Sedang melakukan apa?",
    "kotoba": [
      {
        "surface": "して",
        "reading": "して",
        "romaji": "shite",
        "meaning": "melakukan",
        "detail": "Bentuk -te dari する (suru).\n• melakukan / berbuat\n• membuat / menjadikan\n• memakai / mengenakan (aksesoris)"
      }
    ]
  }
]
Aturan ketat:
- "start" dan "end" WAJIB angka detik relatif mulai dari 0.0 sampai maksimal ${chunkLen.toStringAsFixed(1)}.
- DILARANG menghasilkan timestamp yang melebihi ${chunkLen.toStringAsFixed(1)} detik.
- WAJIB PECAH MENJADI KALIMAT PENDEK: setiap 1 kalimat atau jeda napas menjadi 1 item JSON terpisah (durasi ideal 2-7 detik, maksimal 8 detik per item).
- Untuk audio 60 detik, rata-rata WAJIB menghasilkan 10-25 objek segmen. DILARANG menggabungkan beberapa kalimat berbeda ke dalam 1 objek JSON.
- "japanese" harus berupa kalimat lengkap PERSIS sesuai ucapan asli di audio (termasuk slang/kontraksi bila diucapkan).
- "kotoba" WAJIB berisi 100% semua kata dan partikel dari "japanese" secara berurutan dari awal sampai akhir kalimat. JANGAN PERNAH membuat token spasi kosong atau menulis kata/arti "spasi".
- "reading" harus berupa Hiragana atau Katakana sesuai bacaan aslinya.
- KONSISTENSI NAMA & ISTILAH: Jika ada nama karakter, tempat, atau istilah katakana yang sudah muncul di konteks sebelumnya, WAJIB gunakan ejaan kanji/katakana dan bacaan furigana yang sama. Jangan mengarang bacaan alternatif untuk nama diri.
- "meaning" WAJIB sangat singkat (1-3 kata) dan HANYA arti yang paling sesuai dengan konteks kalimat tersebut.
- "detail" WAJIB menjelaskan rincian kotoba secara lengkap dalam bahasa Indonesia.
''';
  }

  Future<List<SubtitleSegment>> _sendToGeminiWithRotation({
    required String modelName,
    required String base64Audio,
    required double offsetSec,
    required double chunkLen,
    required String carryOverContext,
    required int chunkIndex,
    required int totalChunks,
  }) async {
    int keyAttempts = 0;
    while (keyAttempts < _apiKeys.length && !_cancelRequested) {
      final apiKey = _apiKeys[_currentKeyIndex % _apiKeys.length];
      final uri = Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models/$modelName:generateContent?key=$apiKey',
      );

      final prompt = _buildPrompt(chunkLen, carryOverContext);

      final body = jsonEncode({
        'contents': [
          {
            'parts': [
              {'text': prompt},
              {
                'inline_data': {
                  'mime_type': 'audio/mp3',
                  'data': base64Audio,
                }
              }
            ]
          }
        ],
        'generationConfig': {
          'temperature': 0.15,
          'response_mime_type': 'application/json',
        }
      });

      final response = await http
          .post(
            uri,
            headers: {'Content-Type': 'application/json'},
            body: body,
          )
          .timeout(const Duration(seconds: 90));

      if (_cancelRequested) return [];

      if (response.statusCode == 429) {
        _currentKeyIndex = (_currentKeyIndex + 1) % _apiKeys.length;
        keyAttempts++;
        continue;
      }

      if (response.statusCode != 200) {
        throw Exception(
            'Gemini API ($modelName) (${response.statusCode}): ${response.body}');
      }

      final jsonResp = jsonDecode(response.body) as Map<String, dynamic>;
      final candidates = jsonResp['candidates'] as List<dynamic>?;
      if (candidates == null || candidates.isEmpty) return [];

      final parts = candidates[0]['content']?['parts'] as List<dynamic>?;
      if (parts == null || parts.isEmpty) return [];
      final rawText = parts
          .whereType>()
          .map((p) => p['text']?.toString() ?? '')
          .join('\n')
          .trim();
      if (rawText.isEmpty) return [];

      final cleaned = rawText
          .replaceAll(RegExp(r'^```json\s*'), '')
          .replaceAll(RegExp(r'\s*```$'), '')
          .trim();

      final decoded = jsonDecode(cleaned);
      if (decoded is! List) return [];
      final list = decoded;

      final results = <SubtitleSegment>[];
      const double maxSegDur = 12.0;
      double lastEnd = 0.0;

      for (final e in list) {
        if (e is! Map<String, dynamic>) continue;
        double rawStart = ((e['start'] ?? 0) as num).toDouble();
        double rawEnd = ((e['end'] ?? 0) as num).toDouble();

        if (rawStart < 0 || rawStart > chunkLen) rawStart = lastEnd;
        if (rawStart < lastEnd - 0.15) rawStart = lastEnd;
        if (rawEnd <= rawStart) {
          rawEnd = (rawStart + 3.0).clamp(0.0, chunkLen).toDouble();
        }
        final double clampedStart = rawStart.clamp(0.0, chunkLen).toDouble();
        final double clampedEnd =
            rawEnd.clamp(clampedStart + 0.3, chunkLen).toDouble();

        final fixedMap = Map<String, dynamic>.from(e);
        fixedMap['start'] = clampedStart;
        fixedMap['end'] = clampedEnd;
        final seg = SubtitleSegment.fromJson(fixedMap, offsetSec);
        if (seg.japanese.trim().isEmpty) continue;

        final double segDur = seg.end - seg.start;
        if (segDur > maxSegDur && seg.kotoba.length >= 4) {
          // Pecah paksa segmen raksasa menjadi potongan <= 12 detik berdasarkan rasio kotoba
          final int partsCount = (segDur / 8.0).ceil().clamp(2, 12);
          final int perPart = (seg.kotoba.length / partsCount).ceil();
          for (int p = 0; p < seg.kotoba.length; p += perPart) {
            final int endIdx = math.min(p + perPart, seg.kotoba.length);
            final subKotoba = seg.kotoba.sublist(p, endIdx);
            final double pStart = seg.start + (p / seg.kotoba.length) * segDur;
            final double pEnd =
                seg.start + (endIdx / seg.kotoba.length) * segDur;
            final subText = subKotoba.map((k) => k.surface).join('');
            final subSeg = SubtitleSegment(
              start: pStart,
              end: pEnd,
              japanese: subText,
              reading: subKotoba.map((k) => k.reading).join(''),
              romaji: subKotoba.map((k) => k.romaji).join(' '),
              translation: p == 0 ? seg.translation : '...',
              kotoba: subKotoba,
            );
            SubtitleSegment.assignLinearKotobaTiming(subSeg);
            results.add(subSeg);
            lastEnd = pEnd - offsetSec;
          }
        } else {
          lastEnd = clampedEnd;
          results.add(seg);
        }
      }
      return results;
    }

    throw Exception('Semua API Key Gemini sedang terkena limit (429).');
  }

  void _showKotobaDetail(KotobaItem k) {
    final bool isEn = _sourceLang == 'en';
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surfaceElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.65,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!isEn && k.reading.isNotEmpty) ...[
                  Text(
                    k.reading,
                    style: const TextStyle(
                      fontSize: 15,
                      color: AppColors.accentSoft,
                    ),
                  ),
                  const SizedBox(height: 2),
                ],
                Text(
                  k.surface,
                  style: const TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.bold,
                    color: AppColors.textPrimary,
                  ),
                ),
                if (!isEn && k.romaji.isNotEmpty)
                  Text(
                    k.romaji,
                    style: const TextStyle(
                      fontSize: 15,
                      fontStyle: FontStyle.italic,
                      color: AppColors.silver,
                    ),
                  ),
                const Divider(height: 20, color: AppColors.border),
                const Text(
                  'Arti di kalimat ini:',
                  style: TextStyle(fontSize: 12, color: AppColors.textMuted),
                ),
                const SizedBox(height: 4),
                Text(
                  k.meaning,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: AppColors.accentSoft,
                  ),
                ),
                if (k.detail.trim().isNotEmpty) ...[
                  const SizedBox(height: 16),
                  const Text(
                    'Detail & Arti Lainnya:',
                    style: TextStyle(fontSize: 12, color: AppColors.textMuted),
                  ),
                  const SizedBox(height: 6),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceDark,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Text(
                      k.detail.trim(),
                      style: const TextStyle(
                        fontSize: 14,
                        height: 1.5,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: AppColors.surfaceElevated,
        content: Text(msg, style: const TextStyle(color: AppColors.textPrimary)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = _videoController;
    final hasVideo = controller != null && controller.value.isInitialized;
    final bool canResume = _segments.isNotEmpty && !_isComplete;
    final bool isEn = _sourceLang == 'en';

    return Scaffold(
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        title: Text(
          _videoName,
          style: const TextStyle(fontSize: 15, color: AppColors.textPrimary),
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.delete_sweep_outlined, color: AppColors.silver),
            tooltip: 'Hapus Cache Video Ini',
            onPressed: _isProcessing
                ? null
                : () async {
                    final confirm = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('Hapus Cache Video Ini?'),
                        content: const Text(
                          'Cache terjemahan untuk video ini akan dihapus agar bisa diterjemahkan ulang dari awal.',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text('Batal'),
                          ),
                          ElevatedButton(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.danger,
                              foregroundColor: Colors.white,
                            ),
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('Hapus'),
                          ),
                        ],
                      ),
                    );
                    if (confirm == true) {
                      final cf = await _getCacheFile(_selectedVideo.path);
                      if (await cf.exists()) await cf.delete();
                      setState(() {
                        _segments = [];
                        _isComplete = false;
                        _completedChunks = 0;
                        _itemKeys.clear();
                        _activeSegNotifier.value = -1;
                        _activeKotobaNotifier.value = -1;
                        _statusText = 'Cache dihapus. Tekan "Terjemahkan" untuk mulai ulang.';
                      });
                      _showSnack('Cache video berhasil dihapus.');
                    }
                  },
          ),
          IconButton(
            icon: Icon(
              Icons.tune,
              color: _syncOffsetMs != 0
                  ? AppColors.accentSoft
                  : AppColors.silver,
            ),
            tooltip: 'Offset Shadow (${_syncOffsetMs.round()} ms)',
            onPressed: _showOffsetDialog,
          ),
          IconButton(
            icon: Icon(
              _autoScroll ? Icons.sync : Icons.sync_disabled,
              color: _autoScroll ? AppColors.accentSoft : AppColors.textMuted,
            ),
            tooltip: 'Auto-Scroll',
            onPressed: () => setState(() => _autoScroll = !_autoScroll),
          ),
        ],
      ),
      floatingActionButton: _segments.isNotEmpty
          ? ValueListenableBuilder<int>(
              valueListenable: _activeSegNotifier,
              builder: (context, activeIdx, _) {
                if (activeIdx < 0) return const SizedBox.shrink();
                return FloatingActionButton.small(
                  backgroundColor: AppColors.accent,
                  onPressed: () => _scrollToSegment(activeIdx),
                  tooltip: 'Ke Posisi Video',
                  child: const Icon(
                    Icons.my_location,
                    color: AppColors.textPrimary,
                  ),
                );
              },
            )
          : null,
      body: Column(
        children: [
          RepaintBoundary(
            child: Container(
              color: Colors.black,
              width: double.infinity,
              height: 205,
              child: hasVideo
                  ? Center(
                      child: AspectRatio(
                        aspectRatio: controller.value.aspectRatio,
                        child: VideoPlayer(controller),
                      ),
                    )
                  : const Center(
                      child: CircularProgressIndicator(
                        color: AppColors.accentSoft,
                      ),
                    ),
            ),
          ),
          if (hasVideo)
            Container(
              color: AppColors.surfaceDark,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ValueListenableBuilder<double>(
                    valueListenable: _positionNotifier,
                    builder: (context, posVal, _) {
                      final double maxDur =
                          _videoDuration > 0 ? _videoDuration : 1.0;
                      final double remaining =
                          (_videoDuration - posVal).clamp(0.0, maxDur).toDouble();
                      return Row(
                        children: [
                          Text(
                            fmtDuration(posVal),
                            style: const TextStyle(
                              fontSize: 11,
                              color: AppColors.silver,
                            ),
                          ),
                          Expanded(
                            child: SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                trackHeight: 3,
                                thumbShape: const RoundSliderThumbShape(
                                  enabledThumbRadius: 6,
                                ),
                                overlayShape: const RoundSliderOverlayShape(
                                  overlayRadius: 12,
                                ),
                              ),
                              child: Slider(
                                activeColor: AppColors.accentSoft,
                                inactiveColor: AppColors.border,
                                min: 0.0,
                                max: maxDur,
                                value: posVal.clamp(0.0, maxDur).toDouble(),
                                onChangeStart: (_) {
                                  _isDraggingSlider = true;
                                },
                                onChanged: (val) {
                                  _sliderValue = val;
                                  _positionNotifier.value = val;
                                },
                                onChangeEnd: (val) {
                                  controller.seekTo(
                                    Duration(
                                        milliseconds: (val * 1000).round()),
                                  );
                                  _isDraggingSlider = false;
                                },
                              ),
                            ),
                          ),
                          Text(
                            '-${fmtDuration(remaining)}',
                            style: const TextStyle(
                              fontSize: 11,
                              color: AppColors.silver,
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      TextButton(
                        onPressed: _cycleSpeed,
                        style: TextButton.styleFrom(
                          backgroundColor: AppColors.accentDeep,
                          minimumSize: const Size(52, 30),
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                        ),
                        child: Text(
                          '${_playbackSpeed == _playbackSpeed.roundToDouble() ? _playbackSpeed.toInt() : _playbackSpeed}x',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: AppColors.accentSoft,
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.replay_10,
                            size: 26, color: AppColors.silver),
                        tooltip: 'Mundur 10 detik',
                        onPressed: () => _seekRelative(-10),
                      ),
                      IconButton.filled(
                        style: IconButton.styleFrom(
                          backgroundColor: AppColors.accent,
                          foregroundColor: AppColors.textPrimary,
                        ),
                        iconSize: 28,
                        icon: Icon(
                          controller.value.isPlaying
                              ? Icons.pause
                              : Icons.play_arrow,
                        ),
                        onPressed: () {
                          setState(() {
                            controller.value.isPlaying
                                ? controller.pause()
                                : controller.play();
                          });
                          _syncWakelock();
                        },
                      ),
                      IconButton(
                        icon: const Icon(Icons.forward_10,
                            size: 26, color: AppColors.silver),
                        tooltip: 'Maju 10 detik',
                        onPressed: () => _seekRelative(10),
                      ),
                      const SizedBox(width: 52),
                    ],
                  ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        Container(
                          margin: const EdgeInsets.only(right: 6),
                          decoration: BoxDecoration(
                            color: AppColors.surface,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: AppColors.border),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              InkWell(
                                borderRadius: BorderRadius.circular(7),
                                onTap: _isProcessing
                                    ? null
                                    : () => setState(() => _sourceLang = 'ja'),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 5),
                                  decoration: BoxDecoration(
                                    color: !isEn
                                        ? AppColors.accent
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(7),
                                  ),
                                  child: Text(
                                    'JP',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: !isEn
                                          ? AppColors.textPrimary
                                          : AppColors.textMuted,
                                    ),
                                  ),
                                ),
                              ),
                              InkWell(
                                borderRadius: BorderRadius.circular(7),
                                onTap: _isProcessing
                                    ? null
                                    : () => setState(() => _sourceLang = 'en'),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 5),
                                  decoration: BoxDecoration(
                                    color: isEn
                                        ? AppColors.accent
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(7),
                                  ),
                                  child: Text(
                                    'EN',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: isEn
                                          ? AppColors.textPrimary
                                          : AppColors.textMuted,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (!isEn) ...[
                          FilterChip(
                            visualDensity: VisualDensity.compact,
                            label: const Text('Furigana',
                                style: TextStyle(fontSize: 11)),
                            selectedColor: AppColors.accentDeep,
                            checkmarkColor: AppColors.accentSoft,
                            selected: _showReading,
                            onSelected: (v) => setState(() => _showReading = v),
                          ),
                          const SizedBox(width: 4),
                          FilterChip(
                            visualDensity: VisualDensity.compact,
                            label: const Text('Romaji',
                                style: TextStyle(fontSize: 11)),
                            selectedColor: AppColors.accentDeep,
                            checkmarkColor: AppColors.accentSoft,
                            selected: _showRomaji,
                            onSelected: (v) => setState(() => _showRomaji = v),
                          ),
                          const SizedBox(width: 4),
                        ],
                        FilterChip(
                          visualDensity: VisualDensity.compact,
                          label: const Text('Arti Kata',
                              style: TextStyle(fontSize: 11)),
                          selectedColor: AppColors.accentDeep,
                          checkmarkColor: AppColors.accentSoft,
                          selected: _showKotobaMeaning,
                          onSelected: (v) =>
                              setState(() => _showKotobaMeaning = v),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                _isProcessing
                    ? ElevatedButton.icon(
                        onPressed: _stopProcessing,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.danger,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                        icon: const Icon(Icons.stop, size: 16),
                        label: const Text(
                          'Berhenti',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      )
                    : ElevatedButton.icon(
                        onPressed: () => _processVideo(resume: canResume),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: canResume
                              ? const Color(0xFF2D5E9E)
                              : AppColors.accent,
                          foregroundColor: AppColors.textPrimary,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                        icon: Icon(
                          canResume ? Icons.play_arrow : Icons.translate,
                          size: 16,
                        ),
                        label: Text(
                          canResume
                              ? 'Lanjutkan'
                              : (_segments.isEmpty ? 'Terjemahkan' : 'Ulang'),
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _statusText,
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textSecondary,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (_isProcessing) ...[
                  const SizedBox(height: 4),
                  LinearProgressIndicator(
                    value: _progress,
                    color: AppColors.accentSoft,
                    backgroundColor: AppColors.border,
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child: _segments.isEmpty
                ? Center(
                    child: Text(
                      isEn
                          ? 'Mode Inggris → Indonesia aktif.\nTekan "Terjemahkan" untuk mulai.'
                          : 'Mode Jepang → Indonesia aktif.\nTekan "Terjemahkan" untuk mulai.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: AppColors.textMuted,
                        fontSize: 13,
                      ),
                    ),
                  )
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.fromLTRB(10, 6, 10, 80),
                    cacheExtent: 250,
                    itemCount: _segments.length,
                    itemBuilder: (context, index) {
                      final seg = _segments[index];
                      final activeIdx = _activeSegNotifier.value;
                      final bool nearActive = activeIdx >= 0 &&
                          (index - activeIdx).abs() <= 3;
                      final Key? itemKey = nearActive
                          ? _keyForSegment(index, focusIndex: activeIdx)
                          : null;
                      return _SubtitleCard(
                        key: itemKey,
                        index: index,
                        seg: seg,
                        sourceLang: _sourceLang,
                        activeSegNotifier: _activeSegNotifier,
                        activeKotobaNotifier: _activeKotobaNotifier,
                        showReading: _showReading,
                        showRomaji: _showRomaji,
                        showKotobaMeaning: _showKotobaMeaning,
                        onTapCard: () {
                          controller?.seekTo(
                            Duration(
                                milliseconds: (seg.start * 1000).round()),
                          );
                        },
                        onTapKotoba: _showKotobaDetail,
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

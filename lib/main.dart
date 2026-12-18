import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;
import 'package:video_player/video_player.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  sherpa_onnx.initBindings();
  runApp(const JpVideoTranslatorApp());
}

class JpVideoTranslatorApp extends StatelessWidget {
  const JpVideoTranslatorApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'JP Video Translator',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF6B8E23),
          brightness: Brightness.dark,
        ),
        scaffoldBackgroundColor: const Color(0xFF10140E),
        cardColor: const Color(0xFF1B2217),
      ),
      home: const HomePage(),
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
}

class TranslatedVideoRecord {
  final String videoPath;
  final String videoName;
  final String cacheFileName;
  final String? folderId;
  final int segmentCount;
  final double durationSec;
  final bool isComplete;
  final bool hasOfflineAlignment;
  final int updatedAt;

  TranslatedVideoRecord({
    required this.videoPath,
    required this.videoName,
    required this.cacheFileName,
    this.folderId,
    required this.segmentCount,
    required this.durationSec,
    required this.isComplete,
    required this.hasOfflineAlignment,
    required this.updatedAt,
  });

  factory TranslatedVideoRecord.fromJson(Map<String, dynamic> json) =>
      TranslatedVideoRecord(
        videoPath: (json['videoPath'] ?? '').toString(),
        videoName: (json['videoName'] ?? '').toString(),
        cacheFileName: (json['cacheFileName'] ?? '').toString(),
        folderId: json['folderId']?.toString(),
        segmentCount: (json['segmentCount'] ?? 0) as int,
        durationSec: ((json['durationSec'] ?? 0) as num).toDouble(),
        isComplete: (json['isComplete'] ?? false) as bool,
        hasOfflineAlignment: (json['hasOfflineAlignment'] ?? false) as bool,
        updatedAt: (json['updatedAt'] ?? 0) as int,
      );

  Map<String, dynamic> toJson() => {
        'videoPath': videoPath,
        'videoName': videoName,
        'cacheFileName': cacheFileName,
        'folderId': folderId,
        'segmentCount': segmentCount,
        'durationSec': durationSec,
        'isComplete': isComplete,
        'hasOfflineAlignment': hasOfflineAlignment,
        'updatedAt': updatedAt,
      };

  TranslatedVideoRecord copyWith({String? folderId, bool clearFolder = false}) {
    return TranslatedVideoRecord(
      videoPath: videoPath,
      videoName: videoName,
      cacheFileName: cacheFileName,
      folderId: clearFolder ? null : (folderId ?? this.folderId),
      segmentCount: segmentCount,
      durationSec: durationSec,
      isComplete: isComplete,
      hasOfflineAlignment: hasOfflineAlignment,
      updatedAt: updatedAt,
    );
  }
}

class KotobaItem {
  final String surface;
  final String reading;
  final String romaji;
  final String meaning;
  double start;
  double end;

  KotobaItem({
    required this.surface,
    required this.reading,
    required this.romaji,
    required this.meaning,
    this.start = 0.0,
    this.end = 0.0,
  });

  factory KotobaItem.fromJson(Map<String, dynamic> json) {
    return KotobaItem(
      surface: (json['surface'] ?? '').toString(),
      reading: (json['reading'] ?? '').toString(),
      romaji: (json['romaji'] ?? '').toString(),
      meaning: (json['meaning'] ?? '').toString(),
      start: ((json['start'] ?? 0) as num).toDouble(),
      end: ((json['end'] ?? 0) as num).toDouble(),
    );
  }

  Map<String, dynamic> toJson() => {
        'surface': surface,
        'reading': reading,
        'romaji': romaji,
        'meaning': meaning,
        'start': start,
        'end': end,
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

  factory SubtitleSegment.fromJson(Map<String, dynamic> json, double offset) {
    final rawKotoba = json['kotoba'];
    final List<KotobaItem> items = [];
    if (rawKotoba is List) {
      for (final k in rawKotoba) {
        if (k is Map<String, dynamic>) {
          items.add(KotobaItem.fromJson(k));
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
      _assignLinearKotobaTiming(seg);
    }

    return seg;
  }

  static void _assignLinearKotobaTiming(SubtitleSegment seg) {
    final totalDur = (seg.end - seg.start).clamp(0.1, 60.0);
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

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  static const int _chunkSeconds = 180; // 3 menit per potongan audio
  static const int _overlapSeconds = 15; // 15 detik overlap untuk dialog anime
  static const String _modelName = 'gemini-3.5-flash-lite';

  static const String _whisperArchiveUrl =
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-whisper-tiny.tar.bz2';
  static const String _whisperFolderName = 'sherpa-onnx-whisper-tiny';

  static const List<double> _speedOptions = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

  VideoPlayerController? _videoController;
  File? _selectedVideo;
  String _videoName = '';
  double _currentPosition = 0.0;
  double _videoDuration = 0.0;
  bool _isDraggingSlider = false;
  double _sliderValue = 0.0;
  double _playbackSpeed = 1.0;

  int _activeIndex = -1;
  int _activeKotobaIndex = -1;

  List<SubtitleSegment> _segments = [];
  List<String> _apiKeys = [];
  int _currentKeyIndex = 0;

  List<ProjectFolder> _folders = [];
  List<TranslatedVideoRecord> _library = [];
  String? _activeFolderId;

  bool _isProcessing = false;
  bool _isDownloadingModel = false;
  bool _modelReady = false;
  double _modelDownloadProgress = 0.0;
  String _modelStatusText = 'Belum diunduh';

  bool _showRomaji = true;
  bool _showReading = true;
  bool _autoScroll = true;
  String _statusText = 'Pilih video Jepang/anime atau buka Folder.';
  double _progress = 0.0;

  final ScrollController _scrollController = ScrollController();
  final Map<int, GlobalKey> _itemKeys = {};

  @override
  void initState() {
    super.initState();
    _loadApiKeys();
    _loadLibraryAndFolders();
    _checkOfflineModel();
  }

  @override
  void dispose() {
    _videoController?.removeListener(_onVideoTick);
    _videoController?.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  // ---------- Penyimpanan Folder & Riwayat Video ----------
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
      if (!mounted) return;
      setState(() {
        _folders = fList;
        _library = lList;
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

  Future<void> _upsertVideoRecord({
    required String videoPath,
    required String videoName,
    required String cacheFileName,
    required int segmentCount,
    required double durationSec,
    required bool isComplete,
    required bool hasOfflineAlignment,
  }) async {
    final existingIdx = _library.indexWhere((r) => r.videoPath == videoPath);
    final String? keptFolderId = existingIdx >= 0
        ? _library[existingIdx].folderId
        : _activeFolderId;

    final record = TranslatedVideoRecord(
      videoPath: videoPath,
      videoName: videoName,
      cacheFileName: cacheFileName,
      folderId: keptFolderId,
      segmentCount: segmentCount,
      durationSec: durationSec,
      isComplete: isComplete,
      hasOfflineAlignment: hasOfflineAlignment,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );

    if (existingIdx >= 0) {
      _library[existingIdx] = record;
    } else {
      _library.insert(0, record);
    }
    _library.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    await _saveLibrary();
    if (mounted) setState(() {});
  }

  // ---------- Offline Model ----------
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
      _modelStatusText = 'Menghubungkan ke server model...';
    });

    try {
      final doc = await getApplicationDocumentsDirectory();
      final archivePath = '${doc.path}/whisper_tiny.tar.bz2';
      final archiveFile = File(archivePath);

      final client = http.Client();
      final req = http.Request('GET', Uri.parse(_whisperArchiveUrl));
      final res = await client.send(req);

      if (res.statusCode != 200) {
        throw Exception('Gagal mengunduh model (${res.statusCode})');
      }

      final totalBytes = res.contentLength ?? 0;
      int received = 0;
      final sink = archiveFile.openWrite();

      await for (final chunk in res.stream) {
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
      await sink.close();
      client.close();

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

  Future<void> _loadApiKeys() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('gemini_api_keys') ?? '';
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

  // ---------- Video Player ----------
  void _onVideoTick() {
    final controller = _videoController;
    if (controller == null || !controller.value.isInitialized) return;
    final pos = controller.value.position.inMilliseconds / 1000.0;
    final dur = controller.value.duration.inMilliseconds / 1000.0;
    if ((pos - _currentPosition).abs() < 0.08 && dur == _videoDuration) return;

    int foundSeg = -1;
    int foundKotoba = -1;

    for (int i = 0; i < _segments.length; i++) {
      final seg = _segments[i];
      if (pos >= seg.start && pos <= seg.end) {
        foundSeg = i;
        for (int j = 0; j < seg.kotoba.length; j++) {
          final k = seg.kotoba[j];
          if (pos >= k.start && pos <= k.end) {
            foundKotoba = j;
            break;
          }
        }
        break;
      }
    }

    final segChanged = foundSeg != _activeIndex;
    final kotobaChanged = foundKotoba != _activeKotobaIndex;

    if (mounted) {
      setState(() {
        _currentPosition = pos;
        _videoDuration = dur;
        if (!_isDraggingSlider) {
          _sliderValue = dur > 0 ? pos.clamp(0.0, dur) : 0.0;
        }
        _activeIndex = foundSeg;
        _activeKotobaIndex = foundKotoba;
      });
    }

    if (segChanged && _autoScroll && foundSeg >= 0) {
      _scrollToSegment(foundSeg);
    }
    if (kotobaChanged) {}
  }

  void _cycleSpeed() {
    final controller = _videoController;
    if (controller == null || !controller.value.isInitialized) return;
    final nextIdx =
        (_speedOptions.indexOf(_playbackSpeed) + 1) % _speedOptions.length;
    final nextSpeed = _speedOptions[nextIdx];
    controller.setPlaybackSpeed(nextSpeed);
    setState(() {
      _playbackSpeed = nextSpeed;
    });
  }

  void _seekRelative(double seconds) {
    final controller = _videoController;
    if (controller == null || !controller.value.isInitialized) return;
    final target = (_currentPosition + seconds).clamp(0.0, _videoDuration);
    controller.seekTo(Duration(milliseconds: (target * 1000).round()));
  }

  void _scrollToSegment(int index) {
    final key = _itemKeys[index];
    if (key == null) return;
    final ctx = key.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
      alignment: 0.2,
    );
  }

  String _cacheFileNameFor(String videoPath) {
    final safeName = videoPath.hashCode.abs().toString();
    return 'sub_v2_$safeName.json';
  }

  Future<File> _getCacheFile(String videoPath) async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/${_cacheFileNameFor(videoPath)}');
  }

  Future<void> _saveCache(
    String videoPath,
    String videoName,
    List<SubtitleSegment> segments, {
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
        cacheFileName: _cacheFileNameFor(videoPath),
        segmentCount: segments.length,
        durationSec: _videoDuration,
        isComplete: isComplete,
        hasOfflineAlignment: hasOfflineAlignment,
      );
    } catch (_) {}
  }

  Future<void> _openVideoFile(File file, String displayName) async {
    if (!await file.exists()) {
      _showSnack('File video asli sudah dipindah atau dihapus dari HP.');
      return;
    }

    _videoController?.removeListener(_onVideoTick);
    await _videoController?.dispose();

    final controller = VideoPlayerController.file(file);
    await controller.initialize();
    await controller.setPlaybackSpeed(_playbackSpeed);
    controller.addListener(_onVideoTick);

    setState(() {
      _selectedVideo = file;
      _videoName = displayName;
      _videoController = controller;
      _videoDuration = controller.value.duration.inMilliseconds / 1000.0;
      _currentPosition = 0.0;
      _sliderValue = 0.0;
      _segments = [];
      _itemKeys.clear();
      _activeIndex = -1;
      _activeKotobaIndex = -1;
      _statusText = 'Video dimuat: $displayName';
    });

    final cacheFile = await _getCacheFile(file.path);
    if (await cacheFile.exists()) {
      try {
        final raw = await cacheFile.readAsString();
        final decoded = jsonDecode(raw) as List<dynamic>;
        final loaded = decoded
            .map((e) => SubtitleSegment.fromJson(e as Map<String, dynamic>, 0))
            .toList();
        _itemKeys.clear();
        for (int i = 0; i < loaded.length; i++) {
          _itemKeys[i] = GlobalKey();
        }
        setState(() {
          _segments = loaded;
          _statusText = 'Dimuat dari cache lokal (${loaded.length} kalimat).';
        });
      } catch (_) {}
    }
  }

  Future<void> _pickVideo() async {
    final result = await FilePicker.platform.pickFiles(type: FileType.video);
    if (result == null || result.files.single.path == null) return;
    await _openVideoFile(
      File(result.files.single.path!),
      result.files.single.name,
    );
  }

  // ---------- Proses Translasi & Alignment ----------
  Future<double> _getMediaDurationSeconds(String path) async {
    final session = await FFprobeKit.getMediaInformation(path);
    final info = session.getMediaInformation();
    final durationStr = info?.getDuration();
    if (durationStr != null) {
      return double.tryParse(durationStr) ?? 0.0;
    }
    return 0.0;
  }

  Future<void> _runOfflineAlignmentIfReady(
    List<SubtitleSegment> segments,
    String fullAudioPath,
    Directory tempDir,
  ) async {
    if (!_modelReady || segments.isEmpty) return;

    setState(() {
      _statusText = 'Menjalankan Offline Word Alignment (Sherpa-ONNX)...';
    });

    final dir = await _getModelDir();
    final config = sherpa_onnx.OfflineRecognizerConfig(
      model: sherpa_onnx.OfflineModelConfig(
        whisper: sherpa_onnx.OfflineWhisperModelConfig(
          encoder: '${dir.path}/tiny-encoder.int8.onnx',
          decoder: '${dir.path}/tiny-decoder.int8.onnx',
          language: 'ja',
          task: 'transcribe',
        ),
        tokens: '${dir.path}/tiny-tokens.txt',
        numThreads: 2,
        provider: 'cpu',
      ),
    );

    final recognizer = sherpa_onnx.OfflineRecognizer(config);

    try {
      for (int i = 0; i < segments.length; i++) {
        final seg = segments[i];
        if (seg.kotoba.isEmpty) continue;
        final dur = (seg.end - seg.start).clamp(0.3, 30.0);
        final wavPath = '${tempDir.path}/align_$i.wav';
        final wavFile = File(wavPath);
        if (await wavFile.exists()) await wavFile.delete();

        final cmd =
            '-y -ss ${seg.start} -t $dur -i "$fullAudioPath" -ar 16000 -ac 1 -c:a pcm_s16le "$wavPath"';
        final session = await FFmpegKit.execute(cmd);
        final rc = await session.getReturnCode();
        if (!ReturnCode.isSuccess(rc) || !await wavFile.exists()) continue;

        final waveData = sherpa_onnx.readWave(wavPath);
        final stream = recognizer.createStream();
        stream.acceptWaveform(
          samples: waveData.samples,
          sampleRate: waveData.sampleRate,
        );
        recognizer.decode(stream);
        final result = recognizer.getResult(stream);
        stream.free();

        if (result.timestamps.isNotEmpty) {
          final ts = result.timestamps;
          final int nKotoba = seg.kotoba.length;
          for (int k = 0; k < nKotoba; k++) {
            final startIdx =
                (k * ts.length / nKotoba).floor().clamp(0, ts.length - 1);
            seg.kotoba[k].start = seg.start + ts[startIdx];
            final double nextStart = (k + 1 < nKotoba)
                ? seg.start +
                    ts[(((k + 1) * ts.length / nKotoba).floor())
                        .clamp(0, ts.length - 1)]
                : seg.end;
            seg.kotoba[k].end =
                nextStart.clamp(seg.kotoba[k].start + 0.05, seg.end);
          }
        }

        if (await wavFile.exists()) await wavFile.delete();

        if (i % 5 == 0 && mounted) {
          setState(() {
            _statusText =
                'Offline Alignment kalimat ${i + 1} / ${segments.length}...';
          });
        }
      }
    } finally {
      recognizer.free();
    }
  }

  Future<void> _processVideo() async {
    if (_selectedVideo == null) {
      _showSnack('Pilih video terlebih dahulu.');
      return;
    }
    if (_apiKeys.isEmpty) {
      _showSnack('Masukkan minimal 1 API Key Gemini di menu Pengaturan.');
      _openSettingsDialog();
      return;
    }

    setState(() {
      _isProcessing = true;
      _progress = 0.0;
      _segments = [];
      _itemKeys.clear();
      _statusText = 'Membaca durasi video...';
    });

    final tempDir = await getTemporaryDirectory();
    final fullAudioPath = '${tempDir.path}/extracted_audio.mp3';

    try {
      final duration = await _getMediaDurationSeconds(_selectedVideo!.path);
      if (duration <= 0) {
        throw Exception('Gagal membaca durasi video.');
      }

      setState(() {
        _statusText = 'Mengekstrak audio ringan dari video...';
      });

      final extractFile = File(fullAudioPath);
      if (await extractFile.exists()) await extractFile.delete();

      final extractCmd =
          '-y -i "${_selectedVideo!.path}" -vn -ac 1 -ar 16000 -b:a 48k "$fullAudioPath"';
      final extractSession = await FFmpegKit.execute(extractCmd);
      final extractRc = await extractSession.getReturnCode();
      if (!ReturnCode.isSuccess(extractRc)) {
        throw Exception('Gagal mengekstrak audio dari video.');
      }

      final int totalChunks = (duration / _chunkSeconds).ceil();
      final List<SubtitleSegment> allSegments = [];
      String carryOverContext = '';

      for (int i = 0; i < totalChunks; i++) {
        final double startSec = (i * _chunkSeconds).toDouble();
        final double chunkLen =
            (startSec + _chunkSeconds + _overlapSeconds > duration)
                ? (duration - startSec)
                : (_chunkSeconds + _overlapSeconds).toDouble();

        setState(() {
          _statusText =
              'Memproses potongan ${i + 1} / $totalChunks (${_fmtTime(startSec)} - ${_fmtTime(startSec + chunkLen)})...';
          _progress = i / totalChunks;
        });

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

        final chunkSegments = await _sendToGeminiWithRotation(
          base64Audio: base64Audio,
          offsetSec: startSec,
          carryOverContext: carryOverContext,
          chunkIndex: i + 1,
          totalChunks: totalChunks,
        );

        for (final seg in chunkSegments) {
          final bool isDuplicate = allSegments.any((existing) =>
              (existing.start - seg.start).abs() < 1.2 &&
              existing.japanese == seg.japanese);
          if (!isDuplicate && seg.japanese.trim().isNotEmpty) {
            allSegments.add(seg);
          }
        }

        allSegments.sort((a, b) => a.start.compareTo(b.start));

        if (allSegments.isNotEmpty) {
          final lastThree = allSegments.length >= 3
              ? allSegments.sublist(allSegments.length - 3)
              : allSegments;
          carryOverContext = lastThree
              .map((s) => '${s.japanese} => ${s.translation}')
              .join('\n');
        }

        if (await chunkFile.exists()) await chunkFile.delete();

        // SIMPAN CACHE BERTAHAP + MASUKKAN KE FOLDER VIDEO TERJEMAHAN
        await _saveCache(
          _selectedVideo!.path,
          _videoName,
          allSegments,
          isComplete: false,
          hasOfflineAlignment: false,
        );

        _itemKeys.clear();
        for (int idx = 0; idx < allSegments.length; idx++) {
          _itemKeys[idx] = GlobalKey();
        }

        setState(() {
          _segments = List.from(allSegments);
          _progress = (i + 1) / totalChunks;
        });

        if (i < totalChunks - 1) {
          await Future.delayed(const Duration(seconds: 2));
        }
      }

      await _runOfflineAlignmentIfReady(allSegments, fullAudioPath, tempDir);
      await _saveCache(
        _selectedVideo!.path,
        _videoName,
        allSegments,
        isComplete: true,
        hasOfflineAlignment: _modelReady,
      );

      if (await extractFile.exists()) await extractFile.delete();

      setState(() {
        _segments = List.from(allSegments);
        _statusText = _modelReady
            ? 'Selesai! ${_segments.length} kalimat + Offline Alignment tersimpan di Folder.'
            : 'Selesai! ${_segments.length} kalimat tersimpan di Folder.';
        _progress = 1.0;
      });
    } catch (e) {
      setState(() {
        _statusText =
            'Terhenti (${_segments.length} kalimat sudah tersimpan di Folder): $e';
      });
      _showSnack('Error: $e');
    } finally {
      setState(() {
        _isProcessing = false;
      });
    }
  }

  Future<List<SubtitleSegment>> _sendToGeminiWithRotation({
    required String base64Audio,
    required double offsetSec,
    required String carryOverContext,
    required int chunkIndex,
    required int totalChunks,
  }) async {
    int keyAttempts = 0;
    while (keyAttempts < _apiKeys.length) {
      final apiKey = _apiKeys[_currentKeyIndex % _apiKeys.length];
      final uri = Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models/$_modelName:generateContent?key=$apiKey',
      );

      final contextNote = carryOverContext.isEmpty
          ? ''
          : '\nKonteks 3 kalimat terakhir dari bagian sebelumnya (jangan diulang, gunakan hanya agar subjek dan arti tetap konsisten):\n$carryOverContext\n';

      final prompt = '''
Transkrip semua dialog bahasa Jepang dari audio anime/video ini secara akurat.
Abaikan musik latar (BGM) dan efek suara. Pisahkan ucapan antar karakter menjadi item terpisah.
$contextNote
Kembalikan HANYA JSON array valid tanpa markdown/penjelasan tambahan dengan format persis:
[
  {
    "start": 0.0,
    "end": 3.5,
    "japanese": "言われたくない！",
    "reading": "いわれたくない！",
    "romaji": "iwaretakunai!",
    "translation": "Aku tidak mau dibilang begitu!",
    "kotoba": [
      {
        "surface": "言われたくない",
        "reading": "いわれたくない",
        "romaji": "iwaretakunai",
        "meaning": "tidak mau dikatakan / dibilang"
      }
    ]
  }
]
Aturan:
- "start" dan "end" adalah detik relatif mulai dari awal potongan audio ini.
- "reading" harus berupa Hiragana atau Katakana sesuai bacaan aslinya.
- Pecah "kotoba" berurutan sesuai ucapan asli beserta arti bahasa Indonesia yang natural.
''';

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
          'temperature': 0.2,
          'response_mime_type': 'application/json',
        }
      });

      const List<int> retryDelaysSec = [5, 8, 12];
      http.Response? response;

      for (int attempt = 0; attempt <= retryDelaysSec.length; attempt++) {
        response = await http.post(
          uri,
          headers: {'Content-Type': 'application/json'},
          body: body,
        );

        final isServerBusy = response.statusCode == 503 ||
            response.statusCode == 500 ||
            response.statusCode == 502 ||
            response.statusCode == 504;

        if (!isServerBusy) break;

        if (attempt < retryDelaysSec.length) {
          final waitSec = retryDelaysSec[attempt];
          if (mounted) {
            setState(() {
              _statusText =
                  'Server Gemini sibuk (${response!.statusCode}) di bagian $chunkIndex/$totalChunks. Coba ulang ${attempt + 1}/${retryDelaysSec.length} dalam $waitSec detik...';
            });
          }
          await Future.delayed(Duration(seconds: waitSec));
        }
      }

      if (response == null) {
        throw Exception('Tidak mendapat respons dari server Gemini.');
      }

      if (response.statusCode == 429) {
        _currentKeyIndex = (_currentKeyIndex + 1) % _apiKeys.length;
        keyAttempts++;
        continue;
      }

      if (response.statusCode != 200) {
        throw Exception('Gemini API (${response.statusCode}): ${response.body}');
      }

      final jsonResp = jsonDecode(response.body) as Map<String, dynamic>;
      final candidates = jsonResp['candidates'] as List<dynamic>?;
      if (candidates == null || candidates.isEmpty) return [];

      final text = candidates[0]['content']['parts'][0]['text'] as String;
      final cleaned = text
          .replaceAll(RegExp(r'^```json\s*'), '')
          .replaceAll(RegExp(r'\s*```$'), '')
          .trim();

      final list = jsonDecode(cleaned) as List<dynamic>;
      return list
          .map((e) =>
              SubtitleSegment.fromJson(e as Map<String, dynamic>, offsetSec))
          .toList();
    }

    throw Exception('Semua API Key Gemini sedang terkena limit (429).');
  }

  // ---------- Dialog Folder Projek & Video Terjemahan ----------
  Future<void> _openLibrarySheet() async {
    await _loadLibraryAndFolders();
    if (!mounted) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF151B12),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => DefaultTabController(
        length: 2,
        child: DraggableScrollableSheet(
          initialChildSize: 0.78,
          minChildSize: 0.45,
          maxChildSize: 0.95,
          expand: false,
          builder: (ctx, scrollCtrl) => StatefulBuilder(
            builder: (ctx, setSheetState) {
              final visibleVideos = _activeFolderId == null
                  ? _library
                  : _library
                      .where((v) => v.folderId == _activeFolderId)
                      .toList();

              String folderNameById(String? id) {
                if (id == null) return 'Tanpa Folder';
                final f = _folders.where((e) => e.id == id);
                return f.isEmpty ? 'Tanpa Folder' : f.first.name;
              }

              return Column(
                children: [
                  const SizedBox(height: 10),
                  Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const TabBar(
                    indicatorColor: Color(0xFF8BC34A),
                    labelColor: Color(0xFFB2FF59),
                    unselectedLabelColor: Colors.white54,
                    tabs: [
                      Tab(icon: Icon(Icons.video_library), text: 'Video Terjemahan'),
                      Tab(icon: Icon(Icons.folder), text: 'Folder Projek'),
                    ],
                  ),
                  Expanded(
                    child: TabBarView(
                      children: [
                        // TAB 1: Daftar Video yang Sudah Diterjemahkan
                        Column(
                          children: [
                            if (_activeFolderId != null)
                              Container(
                                color: Colors.black26,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 6,
                                ),
                                child: Row(
                                  children: [
                                    const Icon(Icons.filter_list,
                                        size: 16, color: Color(0xFF8BC34A)),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        'Filter: ${folderNameById(_activeFolderId)}',
                                        style: const TextStyle(fontSize: 12),
                                      ),
                                    ),
                                    TextButton(
                                      onPressed: () {
                                        setState(() => _activeFolderId = null);
                                        setSheetState(() {});
                                      },
                                      child: const Text('Semua'),
                                    ),
                                  ],
                                ),
                              ),
                            Expanded(
                              child: visibleVideos.isEmpty
                                  ? const Center(
                                      child: Text(
                                        'Belum ada video yang diterjemahkan.',
                                        style: TextStyle(color: Colors.white38),
                                      ),
                                    )
                                  : ListView.builder(
                                      controller: scrollCtrl,
                                      itemCount: visibleVideos.length,
                                      itemBuilder: (ctx, i) {
                                        final rec = visibleVideos[i];
                                        return ListTile(
                                          leading: Icon(
                                            rec.isComplete
                                                ? Icons.check_circle
                                                : Icons.timelapse,
                                            color: rec.isComplete
                                                ? const Color(0xFF8BC34A)
                                                : Colors.amberAccent,
                                          ),
                                          title: Text(
                                            rec.videoName,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          subtitle: Text(
                                            '${rec.segmentCount} kalimat • ${_fmtTime(rec.durationSec)} • ${folderNameById(rec.folderId)}',
                                            style: const TextStyle(
                                              fontSize: 11,
                                              color: Colors.white54,
                                            ),
                                          ),
                                          onTap: () async {
                                            Navigator.pop(ctx);
                                            await _openVideoFile(
                                              File(rec.videoPath),
                                              rec.videoName,
                                            );
                                          },
                                          trailing: PopupMenuButton<String>(
                                            onSelected: (val) async {
                                              if (val == 'move') {
                                                await _showMoveToFolderDialog(
                                                  rec,
                                                  () => setSheetState(() {}),
                                                );
                                              } else if (val == 'delete') {
                                                final doc =
                                                    await getApplicationDocumentsDirectory();
                                                final f = File(
                                                    '${doc.path}/${rec.cacheFileName}');
                                                if (await f.exists()) {
                                                  await f.delete();
                                                }
                                                _library.removeWhere((e) =>
                                                    e.videoPath ==
                                                    rec.videoPath);
                                                await _saveLibrary();
                                                setState(() {});
                                                setSheetState(() {});
                                              }
                                            },
                                            itemBuilder: (ctx) => const [
                                              PopupMenuItem(
                                                value: 'move',
                                                child: Text(
                                                    'Pindah ke Folder Projek'),
                                              ),
                                              PopupMenuItem(
                                                value: 'delete',
                                                child: Text(
                                                  'Hapus Riwayat & Cache',
                                                  style: TextStyle(
                                                      color: Colors.redAccent),
                                                ),
                                              ),
                                            ],
                                          ),
                                        );
                                      },
                                    ),
                            ),
                          ],
                        ),

                        // TAB 2: Folder Projek
                        Column(
                          children: [
                            Padding(
                              padding: const EdgeInsets.all(10),
                              child: SizedBox(
                                width: double.infinity,
                                child: ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: const Color(0xFF556B2F),
                                    foregroundColor: Colors.white,
                                  ),
                                  icon: const Icon(Icons.create_new_folder),
                                  label: const Text('Buat Folder Projek Baru'),
                                  onPressed: () async {
                                    await _showCreateFolderDialog(
                                      () => setSheetState(() {}),
                                    );
                                  },
                                ),
                              ),
                            ),
                            Expanded(
                              child: _folders.isEmpty
                                  ? const Center(
                                      child: Text(
                                        'Belum ada folder projek.',
                                        style: TextStyle(color: Colors.white38),
                                      ),
                                    )
                                  : ListView.builder(
                                      itemCount: _folders.length,
                                      itemBuilder: (ctx, i) {
                                        final folder = _folders[i];
                                        final count = _library
                                            .where(
                                                (v) => v.folderId == folder.id)
                                            .length;
                                        return ListTile(
                                          leading: const Icon(
                                            Icons.folder,
                                            color: Colors.amberAccent,
                                          ),
                                          title: Text(folder.name),
                                          subtitle: Text('$count video'),
                                          onTap: () {
                                            setState(() =>
                                                _activeFolderId = folder.id);
                                            setSheetState(() {});
                                            DefaultTabController.of(ctx)
                                                .animateTo(0);
                                          },
                                          trailing: IconButton(
                                            icon: const Icon(
                                              Icons.delete_outline,
                                              color: Colors.redAccent,
                                            ),
                                            onPressed: () async {
                                              _library = _library
                                                  .map((v) =>
                                                      v.folderId == folder.id
                                                          ? v.copyWith(
                                                              clearFolder: true)
                                                          : v)
                                                  .toList();
                                              _folders.removeAt(i);
                                              if (_activeFolderId ==
                                                  folder.id) {
                                                _activeFolderId = null;
                                              }
                                              await _saveFolders();
                                              await _saveLibrary();
                                              setState(() {});
                                              setSheetState(() {});
                                            },
                                          ),
                                        );
                                      },
                                    ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Future<void> _showCreateFolderDialog(VoidCallback onDone) async {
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
            hintText: 'Contoh: Anime Tsuritama',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Batal'),
          ),
          ElevatedButton(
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
              onDone();
            },
            child: const Text('Buat'),
          ),
        ],
      ),
    );
  }

  Future<void> _showMoveToFolderDialog(
    TranslatedVideoRecord rec,
    VoidCallback onDone,
  ) async {
    await showDialog(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Pilih Folder Projek'),
        children: [
          SimpleDialogOption(
            onPressed: () async {
              final idx =
                  _library.indexWhere((e) => e.videoPath == rec.videoPath);
              if (idx >= 0) {
                _library[idx] = _library[idx].copyWith(clearFolder: true);
                await _saveLibrary();
              }
              if (mounted) setState(() {});
              if (ctx.mounted) Navigator.pop(ctx);
              onDone();
            },
            child: const Text('Tanpa Folder'),
          ),
          ..._folders.map(
            (f) => SimpleDialogOption(
              onPressed: () async {
                final idx =
                    _library.indexWhere((e) => e.videoPath == rec.videoPath);
                if (idx >= 0) {
                  _library[idx] = _library[idx].copyWith(folderId: f.id);
                  await _saveLibrary();
                }
                if (mounted) setState(() {});
                if (ctx.mounted) Navigator.pop(ctx);
                onDone();
              },
              child: Row(
                children: [
                  const Icon(Icons.folder, color: Colors.amberAccent, size: 18),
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

  void _showKotobaDetail(KotobaItem k) {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1D2419),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              k.reading,
              style: const TextStyle(fontSize: 15, color: Colors.amberAccent),
            ),
            const SizedBox(height: 2),
            Text(
              k.surface,
              style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold),
            ),
            Text(
              k.romaji,
              style: const TextStyle(
                fontSize: 15,
                fontStyle: FontStyle.italic,
                color: Colors.lightBlueAccent,
              ),
            ),
            const Divider(height: 20, color: Colors.white24),
            Text(
              k.meaning,
              style: const TextStyle(fontSize: 17, color: Colors.white),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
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
                  style: TextStyle(fontSize: 11, color: Colors.white70),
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
                const Divider(height: 24, color: Colors.white24),
                const Text(
                  'Model Offline Alignment (Sherpa-ONNX)',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
                const SizedBox(height: 4),
                Text(
                  _modelStatusText,
                  style: TextStyle(
                    fontSize: 12,
                    color: _modelReady ? Colors.lightGreenAccent : Colors.white70,
                  ),
                ),
                if (_isDownloadingModel) ...[
                  const SizedBox(height: 8),
                  LinearProgressIndicator(
                    value: _modelDownloadProgress > 0
                        ? _modelDownloadProgress
                        : null,
                  ),
                ],
                const SizedBox(height: 8),
                ElevatedButton.icon(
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

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  String _fmtTime(double seconds) {
    final total = seconds.round().clamp(0, 999999);
    final m = total ~/ 60;
    final s = total % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final controller = _videoController;
    final hasVideo = controller != null && controller.value.isInitialized;
    final remaining = (_videoDuration - _sliderValue).clamp(0.0, _videoDuration);

    return Scaffold(
      appBar: AppBar(
        title: const Text('JP Video Translator'),
        backgroundColor: const Color(0xFF1A2116),
        actions: [
          IconButton(
            icon: const Icon(Icons.folder_copy),
            tooltip: 'Folder Projek & Video Terjemahan',
            onPressed: _openLibrarySheet,
          ),
          IconButton(
            icon: Icon(
              _autoScroll ? Icons.sync : Icons.sync_disabled,
              color: _autoScroll ? const Color(0xFF8BC34A) : Colors.white54,
            ),
            tooltip: 'Auto-Scroll',
            onPressed: () => setState(() => _autoScroll = !_autoScroll),
          ),
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: 'Pengaturan',
            onPressed: _openSettingsDialog,
          ),
        ],
      ),
      floatingActionButton: (_segments.isNotEmpty && _activeIndex >= 0)
          ? FloatingActionButton.small(
              backgroundColor: const Color(0xFF556B2F),
              onPressed: () => _scrollToSegment(_activeIndex),
              tooltip: 'Ke Posisi Video',
              child: const Icon(Icons.my_location, color: Colors.white),
            )
          : null,
      body: Column(
        children: [
          // Layar Video
          Container(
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
                    child: Text(
                      'Belum ada video dipilih',
                      style: TextStyle(color: Colors.white54),
                    ),
                  ),
          ),

          // Kontrol Video Lengkap (Seekbar + Play/Pause + ±10s + Kecepatan)
          if (hasVideo)
            Container(
              color: const Color(0xFF141911),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Text(
                        _fmtTime(_sliderValue),
                        style: const TextStyle(fontSize: 11, color: Colors.white70),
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
                            activeColor: const Color(0xFF8BC34A),
                            inactiveColor: Colors.white24,
                            min: 0.0,
                            max: _videoDuration > 0 ? _videoDuration : 1.0,
                            value: _sliderValue.clamp(
                              0.0,
                              _videoDuration > 0 ? _videoDuration : 1.0,
                            ),
                            onChangeStart: (_) {
                              setState(() => _isDraggingSlider = true);
                            },
                            onChanged: (val) {
                              setState(() => _sliderValue = val);
                            },
                            onChangeEnd: (val) {
                              controller.seekTo(
                                Duration(milliseconds: (val * 1000).round()),
                              );
                              setState(() => _isDraggingSlider = false);
                            },
                          ),
                        ),
                      ),
                      Text(
                        '-${_fmtTime(remaining)}',
                        style: const TextStyle(fontSize: 11, color: Colors.white70),
                      ),
                    ],
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      TextButton(
                        onPressed: _cycleSpeed,
                        style: TextButton.styleFrom(
                          backgroundColor: Colors.white10,
                          minimumSize: const Size(52, 30),
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                        ),
                        child: Text(
                          '${_playbackSpeed == _playbackSpeed.roundToDouble() ? _playbackSpeed.toInt() : _playbackSpeed}x',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFFB2FF59),
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.replay_10, size: 26),
                        tooltip: 'Mundur 10 detik',
                        onPressed: () => _seekRelative(-10),
                      ),
                      IconButton.filled(
                        style: IconButton.styleFrom(
                          backgroundColor: const Color(0xFF556B2F),
                          foregroundColor: Colors.white,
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
                        },
                      ),
                      IconButton(
                        icon: const Icon(Icons.forward_10, size: 26),
                        tooltip: 'Maju 10 detik',
                        onPressed: () => _seekRelative(10),
                      ),
                      const SizedBox(width: 52),
                    ],
                  ),
                ],
              ),
            ),

          // Tombol Kontrol Utama
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: _isProcessing ? null : _pickVideo,
                    icon: const Icon(Icons.video_library, size: 18),
                    label: const Text('Pilih Video'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: _isProcessing ? null : _processVideo,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF556B2F),
                      foregroundColor: Colors.white,
                    ),
                    icon: const Icon(Icons.translate, size: 18),
                    label: const Text('Terjemahkan'),
                  ),
                ),
              ],
            ),
          ),

          // Filter Tampilan
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                FilterChip(
                  label: const Text('Furigana'),
                  selected: _showReading,
                  onSelected: (v) => setState(() => _showReading = v),
                ),
                const SizedBox(width: 6),
                FilterChip(
                  label: const Text('Romaji'),
                  selected: _showRomaji,
                  onSelected: (v) => setState(() => _showRomaji = v),
                ),
                const SizedBox(width: 6),
                Chip(
                  avatar: Icon(
                    _modelReady ? Icons.verified : Icons.cloud_off,
                    size: 16,
                    color: _modelReady ? Colors.lightGreenAccent : Colors.amber,
                  ),
                  label: Text(
                    _modelReady ? 'Alignment: Offline' : 'Alignment: Linear',
                    style: const TextStyle(fontSize: 11),
                  ),
                ),
              ],
            ),
          ),

          // Status & Progress Bar
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _statusText,
                  style: const TextStyle(fontSize: 11, color: Colors.white70),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (_isProcessing || _isDownloadingModel) ...[
                  const SizedBox(height: 4),
                  LinearProgressIndicator(
                    value: _isDownloadingModel
                        ? (_modelDownloadProgress > 0
                            ? _modelDownloadProgress
                            : null)
                        : _progress,
                  ),
                ],
              ],
            ),
          ),

          // Daftar Kalimat Compact ala Miraa
          Expanded(
            child: _segments.isEmpty
                ? const Center(
                    child: Text(
                      'Hasil terjemahan akan muncul di sini.',
                      style: TextStyle(color: Colors.white38),
                    ),
                  )
                : SingleChildScrollView(
                    controller: _scrollController,
                    padding: const EdgeInsets.fromLTRB(10, 4, 10, 80),
                    child: Column(
                      children: List.generate(_segments.length, (index) {
                        final seg = _segments[index];
                        final isActive = index == _activeIndex;

                        return Container(
                          key: _itemKeys[index],
                          width: double.infinity,
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: isActive
                                ? const Color(0xFF28371E)
                                : const Color(0xFF1A2016),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: isActive
                                  ? const Color(0xFF8BC34A)
                                  : Colors.white10,
                              width: isActive ? 1.4 : 1.0,
                            ),
                          ),
                          child: InkWell(
                            onTap: () {
                              controller?.seekTo(
                                Duration(
                                    milliseconds: (seg.start * 1000).round()),
                              );
                            },
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${_fmtTime(seg.start)} - ${_fmtTime(seg.end)}',
                                  style: TextStyle(
                                    fontSize: 10,
                                    color: isActive
                                        ? const Color(0xFFB2FF59)
                                        : Colors.white38,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                seg.kotoba.isNotEmpty
                                    ? Wrap(
                                        spacing: 6,
                                        runSpacing: 6,
                                        children: List.generate(
                                            seg.kotoba.length, (kIdx) {
                                          final k = seg.kotoba[kIdx];
                                          final isWordActive = isActive &&
                                              kIdx == _activeKotobaIndex;
                                          return GestureDetector(
                                            onTap: () => _showKotobaDetail(k),
                                            child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 5,
                                                vertical: 2,
                                              ),
                                              decoration: BoxDecoration(
                                                color: isWordActive
                                                    ? const Color(0xFF8BC34A)
                                                        .withOpacity(0.32)
                                                    : Colors.transparent,
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                              ),
                                              child: Column(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  if (_showReading &&
                                                      k.reading.isNotEmpty)
                                                    Text(
                                                      k.reading,
                                                      style: TextStyle(
                                                        fontSize: 10,
                                                        color: isWordActive
                                                            ? Colors.amber
                                                            : Colors.amberAccent
                                                                .withOpacity(
                                                                    0.85),
                                                      ),
                                                    ),
                                                  Text(
                                                    k.surface,
                                                    style: TextStyle(
                                                      fontSize: 17,
                                                      fontWeight: isWordActive
                                                          ? FontWeight.w900
                                                          : FontWeight.bold,
                                                      color: isWordActive
                                                          ? const Color(
                                                              0xFFE6FF9A)
                                                          : Colors.white,
                                                    ),
                                                  ),
                                                  if (_showRomaji &&
                                                      k.romaji.isNotEmpty)
                                                    Text(
                                                      k.romaji,
                                                      style: const TextStyle(
                                                        fontSize: 10,
                                                        fontStyle:
                                                            FontStyle.italic,
                                                        color: Colors
                                                            .lightBlueAccent,
                                                      ),
                                                    ),
                                                ],
                                              ),
                                            ),
                                          );
                                        }),
                                      )
                                    : Text(
                                        seg.japanese,
                                        style: const TextStyle(
                                          fontSize: 17,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                const SizedBox(height: 5),
                                Text(
                                  seg.translation,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    color: Colors.white70,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      }),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

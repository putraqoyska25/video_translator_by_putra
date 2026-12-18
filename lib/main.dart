import 'dart:convert';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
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
        scaffoldBackgroundColor: const Color(0xFF121610),
        cardColor: const Color(0xFF1D2419),
      ),
      home: const HomePage(),
    );
  }
}

class KotobaItem {
  final String surface;
  final String reading;
  final String romaji;
  final String meaning;

  KotobaItem({
    required this.surface,
    required this.reading,
    required this.romaji,
    required this.meaning,
  });

  factory KotobaItem.fromJson(Map<String, dynamic> json) {
    return KotobaItem(
      surface: (json['surface'] ?? '').toString(),
      reading: (json['reading'] ?? '').toString(),
      romaji: (json['romaji'] ?? '').toString(),
      meaning: (json['meaning'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'surface': surface,
        'reading': reading,
        'romaji': romaji,
        'meaning': meaning,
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
    return SubtitleSegment(
      start: ((json['start'] ?? 0) as num).toDouble() + offset,
      end: ((json['end'] ?? 0) as num).toDouble() + offset,
      japanese: (json['japanese'] ?? '').toString(),
      reading: (json['reading'] ?? '').toString(),
      romaji: (json['romaji'] ?? '').toString(),
      translation: (json['translation'] ?? '').toString(),
      kotoba: items,
    );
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

  VideoPlayerController? _videoController;
  File? _selectedVideo;
  String _videoName = '';
  double _currentPosition = 0.0;
  int _activeIndex = -1;

  List<SubtitleSegment> _segments = [];
  List<String> _apiKeys = [];
  int _currentKeyIndex = 0;

  bool _isProcessing = false;
  bool _showRomaji = true;
  bool _showReading = true;
  bool _showKotoba = true;
  String _statusText = 'Pilih video Jepang/anime untuk mulai.';
  double _progress = 0.0;

  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _loadApiKeys();
  }

  @override
  void dispose() {
    _videoController?.removeListener(_onVideoTick);
    _videoController?.dispose();
    _scrollController.dispose();
    super.dispose();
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

  void _onVideoTick() {
    final controller = _videoController;
    if (controller == null || !controller.value.isInitialized) return;
    final pos = controller.value.position.inMilliseconds / 1000.0;
    if ((pos - _currentPosition).abs() < 0.2) return;

    int found = -1;
    for (int i = 0; i < _segments.length; i++) {
      if (pos >= _segments[i].start && pos <= _segments[i].end) {
        found = i;
        break;
      }
    }

    setState(() {
      _currentPosition = pos;
      _activeIndex = found;
    });
  }

  Future<File> _getCacheFile(String videoPath) async {
    final dir = await getApplicationDocumentsDirectory();
    final safeName = videoPath.hashCode.abs().toString();
    return File('${dir.path}/sub_$safeName.json');
  }

  Future<void> _pickVideo() async {
    final result = await FilePicker.platform.pickFiles(type: FileType.video);
    if (result == null || result.files.single.path == null) return;

    final file = File(result.files.single.path!);
    _videoController?.removeListener(_onVideoTick);
    await _videoController?.dispose();

    final controller = VideoPlayerController.file(file);
    await controller.initialize();
    controller.addListener(_onVideoTick);

    setState(() {
      _selectedVideo = file;
      _videoName = result.files.single.name;
      _videoController = controller;
      _segments = [];
      _activeIndex = -1;
      _statusText = 'Video dimuat: $_videoName';
    });

    // Cek apakah sudah pernah diterjemahkan (cache lokal)
    final cacheFile = await _getCacheFile(file.path);
    if (await cacheFile.exists()) {
      try {
        final raw = await cacheFile.readAsString();
        final decoded = jsonDecode(raw) as List<dynamic>;
        final loaded = decoded
            .map((e) => SubtitleSegment.fromJson(e as Map<String, dynamic>, 0))
            .toList();
        setState(() {
          _segments = loaded;
          _statusText = 'Dimuat dari cache lokal (${loaded.length} kalimat).';
        });
      } catch (_) {}
    }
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

      // Ekstrak audio mono 16kHz 48kbps agar ukuran sangat kecil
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
        );

        // Hapus potongan duplikat pada area overlap
        for (final seg in chunkSegments) {
          final bool isDuplicate = allSegments.any((existing) =>
              (existing.start - seg.start).abs() < 1.2 &&
              existing.japanese == seg.japanese);
          if (!isDuplicate && seg.japanese.trim().isNotEmpty) {
            allSegments.add(seg);
          }
        }

        allSegments.sort((a, b) => a.start.compareTo(b.start));

        // Ambil 3 kalimat terakhir sebagai konteks estafet (Context Carry-Over)
        if (allSegments.isNotEmpty) {
          final lastThree = allSegments.length >= 3
              ? allSegments.sublist(allSegments.length - 3)
              : allSegments;
          carryOverContext = lastThree
              .map((s) => '${s.japanese} => ${s.translation}')
              .join('\n');
        }

        // Simpan cache bertahap agar progres tidak hilang
        final cacheFile = await _getCacheFile(_selectedVideo!.path);
        await cacheFile.writeAsString(
          jsonEncode(allSegments.map((e) => e.toJson()).toList()),
        );

        if (await chunkFile.exists()) await chunkFile.delete();

        setState(() {
          _segments = List.from(allSegments);
          _progress = (i + 1) / totalChunks;
        });

        // Jeda ringan untuk menghindari rate limit
        if (i < totalChunks - 1) {
          await Future.delayed(const Duration(seconds: 2));
        }
      }

      if (await extractFile.exists()) await extractFile.delete();

      setState(() {
        _statusText =
            'Selesai! ${_segments.length} kalimat berhasil diterjemahkan & disimpan di cache.';
        _progress = 1.0;
      });
    } catch (e) {
      setState(() {
        _statusText = 'Terjadi kesalahan: $e';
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
  }) async {
    int attempts = 0;
    while (attempts < _apiKeys.length) {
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
- Pecah "kotoba" per kata penting/frasa bermakna beserta arti bahasa Indonesia yang natural.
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

      final response = await http.post(
        uri,
        headers: {'Content-Type': 'application/json'},
        body: body,
      );

      if (response.statusCode == 429) {
        // Quota habis untuk key ini, putar ke key berikutnya
        _currentKeyIndex = (_currentKeyIndex + 1) % _apiKeys.length;
        attempts++;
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

  void _openSettingsDialog() {
    final controller = TextEditingController(text: _apiKeys.join('\n'));
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Pengaturan API Key Gemini'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Tempel API Key dari aistudio.google.com.\nJika punya lebih dari 1 key, pisahkan dengan baris baru (Enter) untuk rotasi otomatis saat limit.',
              style: TextStyle(fontSize: 12, color: Colors.white70),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              maxLines: 5,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                hintText: 'AIzaSy...\nAIzaSy...',
              ),
            ),
          ],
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
    );
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  String _fmtTime(double seconds) {
    final total = seconds.round();
    final m = total ~/ 60;
    final s = total % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final controller = _videoController;

    return Scaffold(
      appBar: AppBar(
        title: const Text('JP Video Translator'),
        backgroundColor: const Color(0xFF1A2116),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: 'API Key Gemini',
            onPressed: _openSettingsDialog,
          ),
        ],
      ),
      body: Column(
        children: [
          // Pemutar Video
          Container(
            color: Colors.black,
            width: double.infinity,
            height: 220,
            child: controller != null && controller.value.isInitialized
                ? Stack(
                    alignment: Alignment.bottomCenter,
                    children: [
                      Center(
                        child: AspectRatio(
                          aspectRatio: controller.value.aspectRatio,
                          child: VideoPlayer(controller),
                        ),
                      ),
                      VideoProgressIndicator(
                        controller,
                        allowScrubbing: true,
                        colors: const VideoProgressColors(
                          playedColor: Color(0xFF8BC34A),
                        ),
                      ),
                      Positioned(
                        top: 8,
                        right: 8,
                        child: IconButton(
                          style: IconButton.styleFrom(
                            backgroundColor: Colors.black54,
                          ),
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
                      ),
                    ],
                  )
                : const Center(
                    child: Text(
                      'Belum ada video dipilih',
                      style: TextStyle(color: Colors.white54),
                    ),
                  ),
          ),

          // Tombol Kontrol
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: _isProcessing ? null : _pickVideo,
                    icon: const Icon(Icons.video_library),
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
                    icon: const Icon(Icons.translate),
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
                  label: const Text('Hiragana/Katakana'),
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
                FilterChip(
                  label: const Text('Kotoba'),
                  selected: _showKotoba,
                  onSelected: (v) => setState(() => _showKotoba = v),
                ),
              ],
            ),
          ),

          // Status & Progress Bar
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _statusText,
                  style: const TextStyle(fontSize: 12, color: Colors.white70),
                ),
                if (_isProcessing) ...[
                  const SizedBox(height: 6),
                  LinearProgressIndicator(value: _progress),
                ],
              ],
            ),
          ),

          // Daftar Kartu Terjemahan & Kotoba
          Expanded(
            child: _segments.isEmpty
                ? const Center(
                    child: Text(
                      'Hasil terjemahan akan muncul di sini.',
                      style: TextStyle(color: Colors.white38),
                    ),
                  )
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.all(12),
                    itemCount: _segments.length,
                    itemBuilder: (context, index) {
                      final seg = _segments[index];
                      final isActive = index == _activeIndex;

                      return GestureDetector(
                        onTap: () {
                          controller?.seekTo(
                            Duration(milliseconds: (seg.start * 1000).round()),
                          );
                        },
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 10),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: isActive
                                ? const Color(0xFF2B3A21)
                                : const Color(0xFF1D2419),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isActive
                                  ? const Color(0xFF8BC34A)
                                  : Colors.white12,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${_fmtTime(seg.start)} - ${_fmtTime(seg.end)}',
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: Color(0xFF9CCC65),
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                seg.japanese,
                                style: const TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              if (_showReading && seg.reading.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Text(
                                    seg.reading,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      color: Colors.amberAccent,
                                    ),
                                  ),
                                ),
                              if (_showRomaji && seg.romaji.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Text(
                                    seg.romaji,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontStyle: FontStyle.italic,
                                      color: Colors.lightBlueAccent,
                                    ),
                                  ),
                                ),
                              const SizedBox(height: 6),
                              Text(
                                seg.translation,
                                style: const TextStyle(
                                  fontSize: 14,
                                  color: Colors.white,
                                ),
                              ),
                              if (_showKotoba && seg.kotoba.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: seg.kotoba.map((k) {
                                    return Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Colors.black26,
                                        borderRadius: BorderRadius.circular(8),
                                        border:
                                            Border.all(color: Colors.white12),
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            k.surface,
                                            style: const TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                          if (_showReading)
                                            Text(
                                              k.reading,
                                              style: const TextStyle(
                                                fontSize: 11,
                                                color: Colors.amberAccent,
                                              ),
                                            ),
                                          if (_showRomaji)
                                            Text(
                                              k.romaji,
                                              style: const TextStyle(
                                                fontSize: 11,
                                                color: Colors.lightBlueAccent,
                                              ),
                                            ),
                                          Text(
                                            k.meaning,
                                            style: const TextStyle(
                                              fontSize: 11,
                                              color: Colors.white70,
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  }).toList(),
                                ),
                              ],
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

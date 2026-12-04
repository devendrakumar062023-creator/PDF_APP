import 'dart:io';
import 'dart:ui' as ui show ImageByteFormat, PictureRecorder;
import 'dart:ui' show PlatformDispatcher, Rect, Size;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:google_mlkit_document_scanner/google_mlkit_document_scanner.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:share_plus/share_plus.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

/// Reusable, connection-pooled API client for the SaaS backend.
class PdfApiService {
  PdfApiService._();
  static final PdfApiService instance = PdfApiService._();

  final http.Client _client = http.Client();
  String baseUrl = const String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://10.0.2.2:8000/api/v1',
  );

  Future<http.Response> healthCheck() =>
      _client.get(Uri.parse(baseUrl.replaceFirst('/api/v1', '/health')));

  Future<File> processPdfEndpoint({
    required String endpoint,
    required List<String> filePaths,
    Map<String, String>? fields,
    String outputName = 'output.pdf',
    String fileFieldName = 'file',
  }) async {
    final uri = Uri.parse('$baseUrl/pdf/$endpoint');
    final request = http.MultipartRequest('POST', uri);
    if (fields != null) request.fields.addAll(fields);
    for (final path in filePaths) {
      request.files.add(await http.MultipartFile.fromPath(fileFieldName, path));
    }
    final streamed = await _client.send(request);
    final res = await http.Response.fromStream(streamed);
    if (res.statusCode != 200) {
      throw Exception('Server error ${res.statusCode}: ${res.body}');
    }
    final dir = await getTemporaryDirectory();
    final outFile = File('${dir.path}/$outputName');
    await outFile.writeAsBytes(res.bodyBytes);
    return outFile;
  }

  void dispose() => _client.close();
}

/// 100% Offline, On-Device PDF processing (zero server dependency).
class LocalPdfService {
  static Future<File> _saveTemp(List<int> bytes, String name) async {
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/$name');
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  static Future<File> compress(String path) async {
    final doc = sf.PdfDocument(inputBytes: await File(path).readAsBytes());
    doc.compressionLevel = sf.PdfCompressionLevel.best;
    final bytes = await doc.save();
    doc.dispose();
    return _saveTemp(bytes, 'compressed.pdf');
  }

  static Future<File> merge(List<String> paths) async {
    final out = sf.PdfDocument();
    out.pageSettings.margins.all = 0;
    for (final p in paths) {
      final src = sf.PdfDocument(inputBytes: await File(p).readAsBytes());
      for (int i = 0; i < src.pages.count; i++) {
        final tpl = src.pages[i].createTemplate();
        out.pageSettings.size = tpl.size;
        final page = out.pages.add();
        page.graphics.drawPdfTemplate(tpl, Offset.zero, tpl.size);
      }
      src.dispose();
    }
    final bytes = await out.save();
    out.dispose();
    return _saveTemp(bytes, 'merged.pdf');
  }

  static Future<File> splitPages(String path, String pagesExpr) async {
    final src = sf.PdfDocument(inputBytes: await File(path).readAsBytes());
    final out = sf.PdfDocument();
    final total = src.pages.count;
    final selected = <int>[];

    for (final raw in pagesExpr.split(',')) {
      final part = raw.trim();
      if (part.isEmpty) continue;
      if (part.contains('-')) {
        final bounds = part.split('-');
        final start = (int.tryParse(bounds[0].trim()) ?? 1) - 1;
        final end = (int.tryParse(bounds[1].trim()) ?? total) - 1;
        for (int i = start; i <= end; i++) {
          if (i >= 0 && i < total) selected.add(i);
        }
      } else {
        final idx = (int.tryParse(part) ?? 1) - 1;
        if (idx >= 0 && idx < total) selected.add(idx);
      }
    }

    if (selected.isEmpty) {
      src.dispose();
      out.dispose();
      throw Exception('Invalid page range "$pagesExpr" for $total-page PDF.');
    }

    out.pageSettings.margins.all = 0;
    for (final idx in selected) {
      final tpl = src.pages[idx].createTemplate();
      out.pageSettings.size = tpl.size;
      final page = out.pages.add();
      page.graphics.drawPdfTemplate(tpl, Offset.zero, tpl.size);
    }
    src.dispose();
    final bytes = await out.save();
    out.dispose();
    return _saveTemp(bytes, 'split_pages.pdf');
  }

  static Future<File> rotate90(String path) async {
    final doc = sf.PdfDocument(inputBytes: await File(path).readAsBytes());
    for (int i = 0; i < doc.pages.count; i++) {
      final p = doc.pages[i];
      p.rotation = sf.PdfPageRotateAngle.rotateAngle90;
    }
    final bytes = await doc.save();
    doc.dispose();
    return _saveTemp(bytes, 'rotated.pdf');
  }

  static Future<File> watermark(String path, {String text = 'CONFIDENTIAL'}) async {
    final doc = sf.PdfDocument(inputBytes: await File(path).readAsBytes());
    final font = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 36);
    final brush = sf.PdfSolidBrush(sf.PdfColor(180, 180, 180, 128));
    for (int i = 0; i < doc.pages.count; i++) {
      final p = doc.pages[i];
      p.graphics.drawString(text, font, brush: brush, bounds: Rect.fromLTWH(60, p.size.height / 2, 400, 60));
    }
    final bytes = await doc.save();
    doc.dispose();
    return _saveTemp(bytes, 'watermarked.pdf');
  }

  static Future<File> pageNumbers(String path) async {
    final doc = sf.PdfDocument(inputBytes: await File(path).readAsBytes());
    final font = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 11);
    final brush = sf.PdfSolidBrush(sf.PdfColor(80, 80, 80));
    final total = doc.pages.count;
    for (int i = 0; i < total; i++) {
      final p = doc.pages[i];
      p.graphics.drawString(
        '${i + 1} / $total',
        font,
        brush: brush,
        bounds: Rect.fromLTWH(p.size.width / 2 - 20, p.size.height - 30, 80, 20),
      );
    }
    final bytes = await doc.save();
    doc.dispose();
    return _saveTemp(bytes, 'numbered.pdf');
  }

  static Future<File> deletePages(String path, String pagesExpr) async {
    final doc = sf.PdfDocument(inputBytes: await File(path).readAsBytes());
    final total = doc.pages.count;
    final toDelete = <int>{};
    for (final raw in pagesExpr.split(',')) {
      final part = raw.trim();
      if (part.isEmpty) continue;
      if (part.contains('-')) {
        final bounds = part.split('-');
        final start = (int.tryParse(bounds[0].trim()) ?? 1) - 1;
        final end = (int.tryParse(bounds[1].trim()) ?? total) - 1;
        for (int i = start; i <= end; i++) {
          if (i >= 0 && i < total) toDelete.add(i);
        }
      } else {
        final idx = (int.tryParse(part) ?? 0) - 1;
        if (idx >= 0 && idx < total) toDelete.add(idx);
      }
    }
    if (toDelete.isEmpty) {
      doc.dispose();
      throw Exception('Invalid page(s) "$pagesExpr" for $total-page PDF.');
    }
    for (final idx in toDelete.toList()..sort((a, b) => b.compareTo(a))) {
      doc.pages.removeAt(idx);
    }
    final bytes = await doc.save();
    doc.dispose();
    return _saveTemp(bytes, 'deleted_pages.pdf');
  }

  static Future<File> reorderPages(String path, String orderExpr) async {
    return splitPages(path, orderExpr);
  }

  static Future<File> signWithImage(String pdfPath, Uint8List sigPngBytes) async {
    final doc = sf.PdfDocument(inputBytes: await File(pdfPath).readAsBytes());
    if (doc.pages.count > 0) {
      final page = doc.pages[0];
      page.graphics.drawImage(
        sf.PdfBitmap(sigPngBytes),
        Rect.fromLTWH(page.size.width - 170, page.size.height - 90, 140, 60),
      );
    }
    final bytes = await doc.save();
    doc.dispose();
    return _saveTemp(bytes, 'signed.pdf');
  }

  static Future<File> protectPdf(String path, String password) async {
    final doc = sf.PdfDocument(inputBytes: await File(path).readAsBytes());
    doc.security.userPassword = password;
    doc.security.ownerPassword = password;
    final bytes = await doc.save();
    doc.dispose();
    return _saveTemp(bytes, 'protected.pdf');
  }

  static Future<File> unlockPdf(String path, String password) async {
    final doc = sf.PdfDocument(inputBytes: await File(path).readAsBytes(), password: password);
    doc.security.userPassword = '';
    doc.security.ownerPassword = '';
    final bytes = await doc.save();
    doc.dispose();
    return _saveTemp(bytes, 'unlocked.pdf');
  }

  static Future<String> ocrImage(String imagePath) async {
    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final input = InputImage.fromFilePath(imagePath);
      final result = await recognizer.processImage(input);
      return result.text.trim();
    } finally {
      await recognizer.close();
    }
  }

  static Future<File> imagesToPdf(List<String> imagePaths) async {
    final doc = sf.PdfDocument();
    doc.pageSettings.margins.all = 0;
    for (final p in imagePaths) {
      final bytes = await File(p).readAsBytes();
      final bmp = sf.PdfBitmap(bytes);
      final page = doc.pages.add();
      final pageW = page.getClientSize().width;
      final pageH = page.getClientSize().height;
      final scaleX = pageW / bmp.width;
      final scaleY = pageH / bmp.height;
      final scale = scaleX < scaleY ? scaleX : scaleY;
      final drawW = bmp.width * scale;
      final drawH = bmp.height * scale;
      final dx = (pageW - drawW) / 2;
      final dy = (pageH - drawH) / 2;
      page.graphics.drawImage(bmp, Rect.fromLTWH(dx, dy, drawW, drawH));
    }
    final outBytes = await doc.save();
    doc.dispose();
    return _saveTemp(outBytes, 'images_to_pdf.pdf');
  }

  static Future<String> extractText(String path) async {
    final bytes = await File(path).readAsBytes();
    return compute(_extractTextIsolate, bytes);
  }

  static String _extractTextIsolate(Uint8List bytes) {
    final doc = sf.PdfDocument(inputBytes: bytes);
    final text = sf.PdfTextExtractor(doc).extractText();
    doc.dispose();
    return text.trim();
  }

  static Future<File> idCardToPdf(String frontPath, String backPath) async {
    final frontBytes = await File(frontPath).readAsBytes();
    final backBytes = await File(backPath).readAsBytes();
    final pdfBytes = await compute(_buildIdCardIsolate, [frontBytes, backBytes]);
    return _saveTemp(pdfBytes, 'id_card_a4.pdf');
  }

  static Future<Uint8List> _buildIdCardIsolate(List<Uint8List> imgs) async {
    final doc = sf.PdfDocument();
    final page = doc.pages.add();
    final font = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 16, style: sf.PdfFontStyle.bold);
    page.graphics.drawString('ID Card / Document (Front & Back)', font, bounds: const Rect.fromLTWH(40, 30, 400, 30));
    page.graphics.drawImage(sf.PdfBitmap(imgs[0]), const Rect.fromLTWH(60, 80, 380, 240));
    page.graphics.drawImage(sf.PdfBitmap(imgs[1]), const Rect.fromLTWH(60, 360, 380, 240));
    final bytes = await doc.save();
    doc.dispose();
    return Uint8List.fromList(bytes);
  }

  static Future<String> comparePdfs(String pathA, String pathB) async {
    final textA = await extractText(pathA);
    final textB = await extractText(pathB);
    final linesA = textA.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toSet();
    final linesB = textB.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toSet();
    final added = linesB.difference(linesA).take(15).map((e) => '+ $e').join('\n');
    final removed = linesA.difference(linesB).take(15).map((e) => '- $e').join('\n');
    if (added.isEmpty && removed.isEmpty) return 'Both PDFs have identical text.';
    return '${added.isNotEmpty ? "Added:\n$added\n\n" : ""}${removed.isNotEmpty ? "Removed:\n$removed" : ""}';
  }

  static Future<Map<String, String>> extractReceiptFields(String path) async {
    final text = await extractText(path);
    final totalMatch = RegExp(r'(?:total|amount|grand total)[:\s₹$]*([0-9,]+\.\d{2})', caseSensitive: false).firstMatch(text);
    final dateMatch = RegExp(r'\b(\d{1,2}[/-]\d{1,2}[/-]\d{2,4})\b').firstMatch(text);
    final gstMatch = RegExp(r'\b(\d{2}[A-Z]{5}\d{4}[A-Z]{1}[A-Z\d]{1}[Z]{1}[A-Z\d]{1})\b').firstMatch(text);
    return {
      'Total': totalMatch?.group(1) ?? 'Not detected',
      'Date': dateMatch?.group(1) ?? 'Not detected',
      'GST / Tax ID': gstMatch?.group(1) ?? 'Not detected',
    };
  }
}

Future<void> sharePdf(String filePath, {String? text}) async {
  await Share.shareXFiles(
    [XFile(filePath)],
    text: text ?? 'Shared from PDF & Scanner SaaS',
  );
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    debugPrint('Uncaught error: $error');
    return true;
  };
  runApp(const PdfScannerSaaSApp());
}

class PdfScannerSaaSApp extends StatelessWidget {
  const PdfScannerSaaSApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PDF & Scanner SaaS',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF4F46E5),
          brightness: Brightness.light,
        ),
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xFFF8FAFC),
      ),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF4F46E5),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      themeMode: ThemeMode.system,
      home: const HomeScreen(),
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _selectedIndex = 0;

  static const List<Widget> _pages = [
    DashboardTab(),
    PdfToolsTab(),
    CloudAiTab(),
    ProPlanTab(),
  ];

  @override
  void dispose() {
    PdfApiService.instance.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('PDF & Scanner', style: TextStyle(fontWeight: FontWeight.w700)),
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        actions: [
          IconButton(
            icon: const Icon(Icons.settings_ethernet),
            tooltip: 'Server URL',
            onPressed: () => _showServerDialog(context),
          ),
        ],
      ),
      body: IndexedStack(index: _selectedIndex, children: _pages),
      bottomNavigationBar: NavigationBar(
        backgroundColor: Colors.white,
        selectedIndex: _selectedIndex,
        onDestinationSelected: (index) {
          if (index != _selectedIndex) setState(() => _selectedIndex = index);
        },
        destinations: const [
          NavigationDestination(icon: Icon(Icons.dashboard_rounded), label: 'Home'),
          NavigationDestination(icon: Icon(Icons.picture_as_pdf_rounded), label: 'Tools'),
          NavigationDestination(icon: Icon(Icons.auto_awesome_rounded), label: 'Cloud AI'),
          NavigationDestination(icon: Icon(Icons.workspace_premium_rounded), label: 'Pro'),
        ],
      ),
    );
  }

  void _showServerDialog(BuildContext context) {
    final controller = TextEditingController(text: PdfApiService.instance.baseUrl);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Backend Server URL'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(
            hintText: 'http://192.168.1.102:8000/api/v1',
            labelText: 'API Base URL',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              PdfApiService.instance.baseUrl = controller.text.trim();
              Navigator.pop(ctx);
              try {
                final res = await PdfApiService.instance.healthCheck();
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Server OK (${res.statusCode})')),
                );
              } catch (e) {
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Connection failed: $e')),
                );
              }
            },
            child: const Text('Save & Test'),
          ),
        ],
      ),
    );
  }
}

class PdfViewerScreen extends StatefulWidget {
  final String filePath;
  final String title;

  const PdfViewerScreen({super.key, required this.filePath, required this.title});

  @override
  State<PdfViewerScreen> createState() => _PdfViewerScreenState();
}

class _PdfViewerScreenState extends State<PdfViewerScreen> {
  final FlutterTts _tts = FlutterTts();
  bool _speaking = false;

  Future<void> _toggleTts() async {
    if (_speaking) {
      await _tts.stop();
      if (mounted) setState(() => _speaking = false);
      return;
    }
    try {
      final text = await LocalPdfService.extractText(widget.filePath);
      if (text.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No readable text found in this PDF.')),
        );
        return;
      }
      if (mounted) setState(() => _speaking = true);
      _tts.setCompletionHandler(() {
        if (mounted) setState(() => _speaking = false);
      });
      await _tts.speak(text.length > 3500 ? text.substring(0, 3500) : text);
    } catch (e) {
      if (mounted) setState(() => _speaking = false);
    }
  }

  @override
  void dispose() {
    _tts.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            icon: Icon(_speaking ? Icons.stop_circle_rounded : Icons.volume_up_rounded),
            tooltip: _speaking ? 'Stop Audio' : 'Read Aloud (TTS)',
            onPressed: _toggleTts,
          ),
          IconButton(
            icon: const Icon(Icons.share),
            onPressed: () => sharePdf(widget.filePath),
          ),
        ],
      ),
      body: PdfViewer.file(widget.filePath),
    );
  }
}

class DashboardTab extends StatefulWidget {
  const DashboardTab({super.key});

  @override
  State<DashboardTab> createState() => _DashboardTabState();
}

class _DashboardTabState extends State<DashboardTab> {
  String? _lastScannedPdf;

  Future<void> _startScan() async {
    try {
      final scanner = DocumentScanner(
        options: DocumentScannerOptions(
          documentFormat: DocumentFormat.pdf,
          mode: ScannerMode.full,
          isGalleryImport: true,
          pageLimit: 10,
        ),
      );
      final result = await scanner.scanDocument();
      await scanner.close();
      if (result.pdf != null && mounted) {
        setState(() => _lastScannedPdf = result.pdf!.uri);
      }
    } catch (e) {
      // Fallback: open native Camera directly and convert captured photo to PDF
      final photo = await ImagePicker().pickImage(source: ImageSource.camera, imageQuality: 90);
      if (photo != null) {
        final pdfFile = await LocalPdfService.imagesToPdf([photo.path]);
        if (mounted) setState(() => _lastScannedPdf = pdfFile.path);
      }
    }
  }

  Future<void> _openPdfViewer() async {
    try {
      final res = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['pdf']);
      if (res == null || res.files.single.path == null || !mounted) return;
      final path = res.files.single.path!;
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => PdfViewerScreen(filePath: path, title: res.files.single.name)),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not open PDF: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF4F46E5), Color(0xFF7C3AED)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Scan & Manage PDFs',
                style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              const Text(
                'Auto-crop documents, compress, merge, and share in seconds.',
                style: TextStyle(color: Colors.white70, fontSize: 13),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: const Color(0xFF4F46E5),
                      ),
                      onPressed: _startScan,
                      icon: const Icon(Icons.camera_alt_rounded),
                      label: const Text('Scan Doc'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Colors.white54),
                      ),
                      onPressed: _openPdfViewer,
                      icon: const Icon(Icons.folder_open_rounded),
                      label: const Text('Open PDF'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (_lastScannedPdf != null) ...[
          const SizedBox(height: 16),
          Card(
            color: Colors.white,
            child: ListTile(
              leading: const CircleAvatar(
                backgroundColor: Color(0xFFEEF2FF),
                child: Icon(Icons.picture_as_pdf, color: Color(0xFF4F46E5)),
              ),
              title: const Text('Last Scanned Document', style: TextStyle(fontWeight: FontWeight.w600)),
              subtitle: const Text('Tap to view or share'),
              trailing: IconButton(
                icon: const Icon(Icons.share),
                onPressed: () => sharePdf(_lastScannedPdf!),
              ),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => PdfViewerScreen(filePath: _lastScannedPdf!, title: 'Scanned PDF'),
                ),
              ),
            ),
          ),
        ],
        const SizedBox(height: 20),
        const Text('Quick Actions', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        const SizedBox(height: 10),
        Row(
          children: [
            _QuickActionChip(icon: Icons.menu_book_rounded, label: 'Read PDF', color: Colors.indigo, onTap: _openPdfViewer),
            const SizedBox(width: 10),
            _QuickActionChip(icon: Icons.document_scanner_rounded, label: 'CamScan', color: Colors.teal, onTap: _startScan),
          ],
        ),
      ],
    );
  }
}

class _QuickActionChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _QuickActionChip({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFE2E8F0)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: color),
              const SizedBox(width: 8),
              Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
            ],
          ),
        ),
      ),
    );
  }
}

class PdfToolsTab extends StatefulWidget {
  const PdfToolsTab({super.key});

  @override
  State<PdfToolsTab> createState() => _PdfToolsTabState();
}

class _PdfToolsTabState extends State<PdfToolsTab> {
  bool _busy = false;

  Future<void> _openPdfViewer() async {
    try {
      final res = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['pdf']);
      if (res == null || res.files.single.path == null || !mounted) return;
      final path = res.files.single.path!;
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => PdfViewerScreen(filePath: path, title: res.files.single.name)),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not open PDF: $e')));
    }
  }

  Future<void> _runLocalTool({
    required Future<File> Function(List<String> paths) action,
    required String outputName,
    bool allowMultiple = false,
  }) async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
      allowMultiple: allowMultiple,
    );
    if (res == null || res.paths.whereType<String>().isEmpty) return;

    setState(() => _busy = true);
    try {
      final outFile = await action(res.paths.whereType<String>().toList());
      if (!mounted) return;
      _showResultSheet(outFile, outputName);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showResultSheet(File outFile, String outputName) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Ready: $outputName', style: Theme.of(ctx).textTheme.titleMedium),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                if (outputName.endsWith('.pdf'))
                  FilledButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => PdfViewerScreen(filePath: outFile.path, title: outputName),
                        ),
                      );
                    },
                    icon: const Icon(Icons.visibility),
                    label: const Text('View'),
                  ),
                OutlinedButton.icon(
                  onPressed: () {
                    Navigator.pop(ctx);
                    sharePdf(outFile.path);
                  },
                  icon: const Icon(Icons.share),
                  label: const Text('Share'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _runIdCardTool() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.image, allowMultiple: true);
    final paths = res?.paths.whereType<String>().toList() ?? [];
    if (paths.length < 2) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select 2 images (Front & Back).')),
      );
      return;
    }
    setState(() => _busy = true);
    try {
      final out = await LocalPdfService.idCardToPdf(paths[0], paths[1]);
      if (mounted) _showResultSheet(out, 'id_card_a4.pdf');
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runCompareTool() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['pdf'], allowMultiple: true);
    final paths = res?.paths.whereType<String>().toList() ?? [];
    if (paths.length < 2) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Please select 2 PDFs to compare.')));
      return;
    }
    setState(() => _busy = true);
    try {
      final diff = await LocalPdfService.comparePdfs(paths[0], paths[1]);
      if (!mounted) return;
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('PDF Diff'),
          content: SingleChildScrollView(child: Text(diff)),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
        ),
      );
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runReceiptTool() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['pdf']);
    final path = res?.files.single.path;
    if (path == null) return;
    setState(() => _busy = true);
    try {
      final fields = await LocalPdfService.extractReceiptFields(path);
      if (!mounted) return;
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Receipt / Invoice Data'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: fields.entries.map((e) => Text('${e.key}: ${e.value}')).toList(),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
        ),
      );
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runDeletePagesTool() async {
    final controller = TextEditingController(text: '1');
    final pages = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Pages'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(labelText: 'Pages to Delete', hintText: 'e.g. 1, 3'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('Next')),
        ],
      ),
    );
    if (pages == null || pages.isEmpty) return;
    await _runLocalTool(
      action: (p) => LocalPdfService.deletePages(p.first, pages),
      outputName: 'deleted_pages.pdf',
    );
  }

  Future<void> _runReorderPagesTool() async {
    final controller = TextEditingController(text: '2,1');
    final order = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reorder Pages'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(labelText: 'New Page Order', hintText: 'e.g. 3, 1, 2 or 2-4, 1'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('Next')),
        ],
      ),
    );
    if (order == null || order.isEmpty) return;
    await _runLocalTool(
      action: (p) => LocalPdfService.reorderPages(p.first, order),
      outputName: 'reordered.pdf',
    );
  }

  Future<void> _runLocalImageTool({
    required Future<File> Function(List<String> paths) action,
    required String outputName,
  }) async {
    final res = await FilePicker.platform.pickFiles(type: FileType.image, allowMultiple: true);
    final paths = res?.paths.whereType<String>().toList() ?? [];
    if (paths.isEmpty) return;
    setState(() => _busy = true);
    try {
      final out = await action(paths);
      if (mounted) _showResultSheet(out, outputName);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runPasswordTool({required bool protect}) async {
    final controller = TextEditingController();
    final pw = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(protect ? 'Protect PDF with Password' : 'Unlock PDF'),
        content: TextField(
          controller: controller,
          obscureText: true,
          decoration: const InputDecoration(labelText: 'Password'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text), child: const Text('Next')),
        ],
      ),
    );
    if (pw == null || pw.isEmpty) return;
    await _runLocalTool(
      action: (p) => protect ? LocalPdfService.protectPdf(p.first, pw) : LocalPdfService.unlockPdf(p.first, pw),
      outputName: protect ? 'protected.pdf' : 'unlocked.pdf',
    );
  }

  Future<void> _runOcrTool() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.image);
    final path = res?.files.single.path;
    if (path == null) return;
    setState(() => _busy = true);
    try {
      final text = await LocalPdfService.ocrImage(path);
      if (!mounted) return;
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Extracted Text (OCR)'),
          content: SingleChildScrollView(child: SelectableText(text.isEmpty ? 'No text detected.' : text)),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
        ),
      );
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('OCR error: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runESignTool() async {
    final sigBytes = await showDialog<Uint8List>(
      context: context,
      builder: (_) => const _SignaturePadDialog(),
    );
    if (sigBytes == null) return;
    await _runLocalTool(
      action: (p) => LocalPdfService.signWithImage(p.first, sigBytes),
      outputName: 'signed.pdf',
    );
  }

  Future<void> _runCustomSplitTool() async {
    final controller = TextEditingController(text: '1-2');
    final pages = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Split / Extract Pages'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(
            labelText: 'Page(s) or Range',
            hintText: 'e.g. 1, 2-4, 1,3-5',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('Next')),
        ],
      ),
    );
    if (pages == null || pages.isEmpty) return;
    await _runLocalTool(
      action: (p) => LocalPdfService.splitPages(p.first, pages),
      outputName: 'split_pages.pdf',
    );
  }

  Future<void> _runCustomWatermarkTool() async {
    final controller = TextEditingController(text: 'CONFIDENTIAL');
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add Custom Watermark'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(labelText: 'Watermark Text', hintText: 'e.g. DRAFT, CONFIDENTIAL'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('Next')),
        ],
      ),
    );
    if (text == null || text.isEmpty) return;
    await _runLocalTool(
      action: (p) => LocalPdfService.watermark(p.first, text: text),
      outputName: 'watermarked.pdf',
    );
  }

  Future<void> _runRemoveWatermarkTool() async {
    final controller = TextEditingController(text: 'CONFIDENTIAL');
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove Watermark'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(labelText: 'Watermark Text to Remove'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('Next')),
        ],
      ),
    );
    if (text == null) return;
    await _runTool(endpoint: 'remove-watermark', outputName: 'unwatermarked.pdf', fields: {'text': text});
  }

  Future<void> _runTool({
    required String endpoint,
    required String outputName,
    bool allowMultiple = false,
    String fileFieldName = 'file',
    Map<String, String>? fields,
  }) async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
      allowMultiple: allowMultiple,
    );
    if (res == null || res.paths.whereType<String>().isEmpty) return;

    setState(() => _busy = true);
    try {
      final outFile = await PdfApiService.instance.processPdfEndpoint(
        endpoint: endpoint,
        filePaths: res.paths.whereType<String>().toList(),
        fields: fields,
        outputName: outputName,
        fileFieldName: fileFieldName,
      );
      if (!mounted) return;
      showModalBottomSheet(
        context: context,
        builder: (ctx) => Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Ready: $outputName', style: Theme.of(ctx).textTheme.titleMedium),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  if (outputName.endsWith('.pdf'))
                    FilledButton.icon(
                      onPressed: () {
                        Navigator.pop(ctx);
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => PdfViewerScreen(filePath: outFile.path, title: outputName),
                          ),
                        );
                      },
                      icon: const Icon(Icons.visibility),
                      label: const Text('View'),
                    ),
                  OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      sharePdf(outFile.path);
                    },
                    icon: const Icon(Icons.share),
                    label: const Text('Share'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sections = [
      (
        'Organize (Offline)',
        [
          ('View / Read', Icons.menu_book_rounded, Colors.indigo, _openPdfViewer),
          ('Merge PDFs', Icons.merge_type_rounded, Colors.orange, () => _runLocalTool(action: LocalPdfService.merge, outputName: 'merged.pdf', allowMultiple: true)),
          ('Split Pages', Icons.call_split_rounded, Colors.purple, _runCustomSplitTool),
          ('Delete Pages', Icons.delete_sweep_rounded, Colors.red, _runDeletePagesTool),
          ('Reorder Pages', Icons.swap_vert_rounded, Colors.amber.shade800, _runReorderPagesTool),
          ('Image to PDF', Icons.photo_library_rounded, Colors.teal, () => _runLocalImageTool(action: LocalPdfService.imagesToPdf, outputName: 'images_to_pdf.pdf')),
          ('ID Card A4', Icons.badge_rounded, Colors.brown, _runIdCardTool),
        ],
      ),
      (
        'Edit & Optimize (Offline)',
        [
          ('Compress', Icons.compress_rounded, Colors.green, () => _runLocalTool(action: (p) => LocalPdfService.compress(p.first), outputName: 'compressed.pdf')),
          ('Rotate 90°', Icons.rotate_right_rounded, Colors.teal, () => _runLocalTool(action: (p) => LocalPdfService.rotate90(p.first), outputName: 'rotated.pdf')),
          ('Watermark', Icons.branding_watermark_rounded, Colors.pink, _runCustomWatermarkTool),
          ('Remove Mark', Icons.layers_clear_rounded, Colors.redAccent, _runRemoveWatermarkTool),
          ('Page Numbers', Icons.format_list_numbered_rounded, Colors.blue, () => _runLocalTool(action: (p) => LocalPdfService.pageNumbers(p.first), outputName: 'numbered.pdf')),
          ('E-Sign PDF', Icons.draw_rounded, Colors.indigo, _runESignTool),
          ('Lock PDF', Icons.lock_rounded, Colors.deepPurple, () => _runPasswordTool(protect: true)),
          ('Unlock PDF', Icons.lock_open_rounded, Colors.green.shade700, () => _runPasswordTool(protect: false)),
        ],
      ),
      (
        'Smart Tools (Offline)',
        [
          ('OCR Scan', Icons.document_scanner_outlined, Colors.indigo, _runOcrTool),
          ('Compare PDFs', Icons.compare_rounded, Colors.deepPurple, _runCompareTool),
          ('Receipt Scan', Icons.receipt_long_rounded, Colors.teal, _runReceiptTool),
        ],
      ),
      (
        'Convert (Cloud)',
        [
          ('PDF to Word', Icons.description_rounded, Colors.blue.shade700, () => _runTool(endpoint: 'to-word', outputName: 'converted.docx')),
          ('PDF to JPGs', Icons.image_rounded, Colors.deepOrange, () => _runTool(endpoint: 'to-images', outputName: 'pdf_images.zip')),
          ('Long Picture', Icons.view_day_rounded, Colors.indigoAccent, () => _runTool(endpoint: 'to-long-image', outputName: 'long_picture.jpg')),
          ('PDF to Text', Icons.text_snippet_rounded, Colors.cyan, () => _runTool(endpoint: 'to-text', outputName: 'extracted.txt')),
        ],
      ),
    ];

    return Stack(
      children: [
        ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: sections.length,
          itemBuilder: (context, sIdx) {
            final (sectionTitle, tools) = sections[sIdx];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (sIdx > 0) const SizedBox(height: 16),
                Text(sectionTitle, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                const SizedBox(height: 10),
                GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    childAspectRatio: 1.45,
                  ),
                  itemCount: tools.length,
                  itemBuilder: (context, i) {
                    final (label, icon, color, onTap) = tools[i];
                    return Card(
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                        side: BorderSide(color: Theme.of(context).dividerColor.withOpacity(0.25)),
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: _busy ? null : onTap,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            CircleAvatar(
                              backgroundColor: color.withOpacity(0.12),
                              radius: 22,
                              child: Icon(icon, size: 24, color: color),
                            ),
                            const SizedBox(height: 8),
                            Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ],
            );
          },
        ),
        if (_busy)
          Container(
            color: Colors.black26,
            child: const Center(child: CircularProgressIndicator()),
          ),
      ],
    );
  }
}

class _SignaturePadDialog extends StatefulWidget {
  const _SignaturePadDialog();

  @override
  State<_SignaturePadDialog> createState() => _SignaturePadDialogState();
}

class _SignaturePadDialogState extends State<_SignaturePadDialog> {
  final List<Offset?> _points = [];

  Future<Uint8List> _exportPng() async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, 300, 150));
    final paint = Paint()
      ..color = Colors.black
      ..strokeWidth = 3.0
      ..strokeCap = StrokeCap.round;
    for (int i = 0; i < _points.length - 1; i++) {
      if (_points[i] != null && _points[i + 1] != null) {
        canvas.drawLine(_points[i]!, _points[i + 1]!, paint);
      }
    }
    final img = await recorder.endRecording().toImage(300, 150);
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Draw Signature'),
      content: Container(
        width: 300,
        height: 150,
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(color: Colors.grey.shade400),
          borderRadius: BorderRadius.circular(8),
        ),
        child: GestureDetector(
          onPanUpdate: (d) => setState(() => _points.add(d.localPosition)),
          onPanEnd: (_) => setState(() => _points.add(null)),
          child: CustomPaint(painter: _SigPainter(_points)),
        ),
      ),
      actions: [
        TextButton(onPressed: () => setState(_points.clear), child: const Text('Clear')),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () async {
            final png = await _exportPng();
            if (context.mounted) Navigator.pop(context, png);
          },
          child: const Text('Apply'),
        ),
      ],
    );
  }
}

class _SigPainter extends CustomPainter {
  final List<Offset?> points;
  _SigPainter(this.points);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.black
      ..strokeWidth = 3.0
      ..strokeCap = StrokeCap.round;
    for (int i = 0; i < points.length - 1; i++) {
      if (points[i] != null && points[i + 1] != null) {
        canvas.drawLine(points[i]!, points[i + 1]!, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SigPainter old) => true;
}

class CloudAiTab extends StatelessWidget {
  const CloudAiTab({super.key});

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.auto_awesome, size: 64, color: Color(0xFF4F46E5)),
            SizedBox(height: 12),
            Text('Cloud AI & OCR', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
            SizedBox(height: 8),
            Text('Connect your Gemini/OpenAI key in backend/app/routers/saas_ai.py to enable Chat with PDF & Cloud OCR.', textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }
}

class ProPlanTab extends StatelessWidget {
  const ProPlanTab({super.key});

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.workspace_premium, size: 64, color: Colors.amber),
            SizedBox(height: 12),
            Text('Pro SaaS Plan', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
            SizedBox(height: 8),
            Text('Unlimited Cloud OCR, AI Chat, E-Signatures & 10 GB Cloud Sync.', textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }
}

import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:google_mlkit_document_scanner/google_mlkit_document_scanner.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:share_plus/share_plus.dart';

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

Future<void> sharePdf(String filePath, {String? text}) async {
  await Share.shareXFiles(
    [XFile(filePath)],
    text: text ?? 'Shared from PDF & Scanner SaaS',
  );
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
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

class PdfViewerScreen extends StatelessWidget {
  final String filePath;
  final String title;

  const PdfViewerScreen({super.key, required this.filePath, required this.title});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(title, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            icon: const Icon(Icons.share),
            onPressed: () => sharePdf(filePath),
          ),
        ],
      ),
      body: PdfViewer.file(filePath),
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
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Scanner error: $e')),
      );
    }
  }

  Future<void> _openPdfViewer() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['pdf']);
    if (res == null || res.files.single.path == null || !mounted) return;
    final path = res.files.single.path!;
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => PdfViewerScreen(filePath: path, title: res.files.single.name)),
    );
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
    final res = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['pdf']);
    if (res == null || res.files.single.path == null || !mounted) return;
    final path = res.files.single.path!;
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => PdfViewerScreen(filePath: path, title: res.files.single.name)),
    );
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
    final tools = [
      ('View / Read', Icons.menu_book_rounded, Colors.indigo, _openPdfViewer),
      ('Compress', Icons.compress_rounded, Colors.green, () => _runTool(endpoint: 'compress', outputName: 'compressed.pdf')),
      ('Merge PDFs', Icons.merge_type_rounded, Colors.orange, () => _runTool(endpoint: 'merge', outputName: 'merged.pdf', allowMultiple: true, fileFieldName: 'files')),
      ('Split (P1)', Icons.call_split_rounded, Colors.purple, () => _runTool(endpoint: 'split', outputName: 'split.pdf', fields: {'pages': '1'})),
      ('Rotate 90°', Icons.rotate_right_rounded, Colors.teal, () => _runTool(endpoint: 'rotate', outputName: 'rotated.pdf', fields: {'angle': '90'})),
      ('Watermark', Icons.branding_watermark_rounded, Colors.pink, () => _runTool(endpoint: 'watermark', outputName: 'watermarked.pdf', fields: {'text': 'CONFIDENTIAL'})),
      ('Page Numbers', Icons.format_list_numbered_rounded, Colors.blue, () => _runTool(endpoint: 'page-numbers', outputName: 'numbered.pdf')),
      ('PDF to JPGs', Icons.image_rounded, Colors.deepOrange, () => _runTool(endpoint: 'to-images', outputName: 'pdf_images.zip')),
    ];

    return Stack(
      children: [
        GridView.builder(
          padding: const EdgeInsets.all(16),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            childAspectRatio: 1.35,
          ),
          itemCount: tools.length,
          itemBuilder: (context, i) {
            final (label, icon, color, onTap) = tools[i];
            return Card(
              color: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: const BorderSide(color: Color(0xFFE2E8F0)),
              ),
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: _busy ? null : onTap,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    CircleAvatar(
                      backgroundColor: color.withOpacity(0.12),
                      radius: 24,
                      child: Icon(icon, size: 26, color: color),
                    ),
                    const SizedBox(height: 10),
                    Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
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

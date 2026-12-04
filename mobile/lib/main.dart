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
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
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
    ScanTab(),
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
        title: const Text('PDF & Scanner SaaS'),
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
        selectedIndex: _selectedIndex,
        onDestinationSelected: (index) {
          if (index != _selectedIndex) setState(() => _selectedIndex = index);
        },
        destinations: const [
          NavigationDestination(icon: Icon(Icons.document_scanner), label: 'Scan'),
          NavigationDestination(icon: Icon(Icons.picture_as_pdf), label: 'PDF Tools'),
          NavigationDestination(icon: Icon(Icons.auto_awesome), label: 'Cloud AI'),
          NavigationDestination(icon: Icon(Icons.workspace_premium), label: 'Pro'),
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

class ScanTab extends StatefulWidget {
  const ScanTab({super.key});

  @override
  State<ScanTab> createState() => _ScanTabState();
}

class _ScanTabState extends State<ScanTab> {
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
      scanner.close();
      if (result.pdf != null && mounted) {
        setState(() => _lastScannedPdf = result.pdf!.uri);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Scan error: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.document_scanner, size: 72, color: Colors.indigo),
            const SizedBox(height: 16),
            Text('CamScanner', style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 8),
            const Text('Auto-crop, Magic Color, Batch Scan to PDF', textAlign: TextAlign.center),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _startScan,
              icon: const Icon(Icons.camera_alt),
              label: const Text('Scan Document'),
            ),
            if (_lastScannedPdf != null) ...[
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => PdfViewerScreen(filePath: _lastScannedPdf!, title: 'Scanned PDF'),
                  ),
                ),
                icon: const Icon(Icons.picture_as_pdf),
                label: const Text('View Last Scan'),
              ),
            ],
          ],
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
      ('View / Read PDF', Icons.menu_book, _openPdfViewer),
      ('Compress PDF', Icons.compress, () => _runTool(endpoint: 'compress', outputName: 'compressed.pdf')),
      ('Merge PDFs', Icons.merge_type, () => _runTool(endpoint: 'merge', outputName: 'merged.pdf', allowMultiple: true, fileFieldName: 'files')),
      ('Split (Page 1)', Icons.call_split, () => _runTool(endpoint: 'split', outputName: 'split.pdf', fields: {'pages': '1'})),
      ('Rotate 90°', Icons.rotate_right, () => _runTool(endpoint: 'rotate', outputName: 'rotated.pdf', fields: {'angle': '90'})),
      ('Watermark', Icons.branding_watermark, () => _runTool(endpoint: 'watermark', outputName: 'watermarked.pdf', fields: {'text': 'CONFIDENTIAL'})),
      ('Page Numbers', Icons.format_list_numbered, () => _runTool(endpoint: 'page-numbers', outputName: 'numbered.pdf')),
      ('PDF to JPGs', Icons.image, () => _runTool(endpoint: 'to-images', outputName: 'pdf_images.zip')),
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
            final (label, icon, onTap) = tools[i];
            return Card(
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: _busy ? null : onTap,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(icon, size: 36, color: Colors.indigo),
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
            Icon(Icons.auto_awesome, size: 64, color: Colors.indigo),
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

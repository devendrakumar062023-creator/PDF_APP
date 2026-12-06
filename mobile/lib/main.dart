import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui show ImageByteFormat, PictureRecorder;
import 'dart:ui' show PlatformDispatcher, Rect, Size;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:google_mlkit_barcode_scanning/google_mlkit_barcode_scanning.dart';
import 'package:google_mlkit_document_scanner/google_mlkit_document_scanner.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:qr_flutter/qr_flutter.dart';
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
    doc.security.algorithm = sf.PdfEncryptionAlgorithm.rc4x128Bit;
    doc.security.userPassword = password;
    doc.security.ownerPassword = password;
    final bytes = await doc.save();
    doc.dispose();
    return _saveTemp(bytes, 'protected.pdf');
  }

  static Future<File> unlockPdf(String path, String password) async {
    final src = sf.PdfDocument(inputBytes: await File(path).readAsBytes(), password: password);
    final out = sf.PdfDocument();
    out.pageSettings.margins.all = 0;
    for (int i = 0; i < src.pages.count; i++) {
      final tpl = src.pages[i].createTemplate();
      out.pageSettings.size = tpl.size;
      final page = out.pages.add();
      page.graphics.drawPdfTemplate(tpl, Offset.zero, tpl.size);
    }
    src.dispose();
    final bytes = await out.save();
    out.dispose();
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

  static Future<List<Map<String, dynamic>>> loadInvoices() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/invoices.json');
      if (!await file.exists()) return [];
      final raw = await file.readAsString();
      return List<Map<String, dynamic>>.from(jsonDecode(raw));
    } catch (_) {
      return [];
    }
  }

  static Future<void> saveInvoices(List<Map<String, dynamic>> list) async {
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/invoices.json');
    await file.writeAsString(jsonEncode(list), flush: true);
  }

  static Future<Map<String, String>> loadBusinessProfile() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/business_profile.json');
      if (!await file.exists()) return {};
      return Map<String, String>.from(jsonDecode(await file.readAsString()));
    } catch (_) {
      return {};
    }
  }

  static Future<void> saveBusinessProfile(Map<String, String> profile) async {
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/business_profile.json');
    await file.writeAsString(jsonEncode(profile), flush: true);
  }

  static Future<List<Map<String, String>>> loadRecentFiles() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/recent_files.json');
      if (!await file.exists()) return [];
      return List<Map<String, String>>.from(
        (jsonDecode(await file.readAsString()) as List).map((e) => Map<String, String>.from(e)),
      );
    } catch (_) {
      return [];
    }
  }

  static Future<void> addRecentFile(String path, String name) async {
    final list = await loadRecentFiles();
    list.removeWhere((e) => e['path'] == path);
    list.insert(0, {'path': path, 'name': name});
    if (list.length > 5) list.removeRange(5, list.length);
    final dir = await getApplicationDocumentsDirectory();
    await File('${dir.path}/recent_files.json').writeAsString(jsonEncode(list), flush: true);
  }

  static Future<List<String>> loadClients() async {
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/clients.json');
    if (!await file.exists()) return [];
    return List<String>.from(jsonDecode(await file.readAsString()));
  }

  static Future<void> addClient(String name) async {
    if (name.trim().isEmpty) return;
    final list = await loadClients();
    list.remove(name.trim());
    list.insert(0, name.trim());
    if (list.length > 20) list.removeRange(20, list.length);
    final dir = await getApplicationDocumentsDirectory();
    await File('${dir.path}/clients.json').writeAsString(jsonEncode(list), flush: true);
  }

  static Future<String?> loadAppPin() async {
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/app_pin.txt');
    if (!await file.exists()) return null;
    final pin = (await file.readAsString()).trim();
    return pin.isEmpty ? null : pin;
  }

  static Future<void> saveAppPin(String? pin) async {
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/app_pin.txt');
    if (pin == null || pin.isEmpty) {
      if (await file.exists()) await file.delete();
    } else {
      await file.writeAsString(pin, flush: true);
    }
  }

  static Future<File> exportSalesGstReportCsv(List<Map<String, dynamic>> invoices) async {
    final buf = StringBuffer();
    buf.writeln('Invoice #,Type,Customer,Subtotal,Discount,GST,Grand Total');
    double totalRev = 0;
    double totalGst = 0;
    for (final inv in invoices) {
      double sub = 0;
      for (final it in (inv['items'] as List? ?? [])) {
        sub += ((it['qty'] as num).toDouble()) * ((it['price'] as num).toDouble());
      }
      final disc = sub * (((inv['discountPercent'] as num?)?.toDouble() ?? 0) / 100);
      final tax = (sub - disc) * (((inv['gstPercent'] as num?)?.toDouble() ?? 18) / 100);
      final grand = (sub - disc) + tax;
      if ((inv['docType'] ?? 'Invoice') == 'Invoice') {
        totalRev += grand;
        totalGst += tax;
      }
      buf.writeln('${inv['invoiceNo']},${inv['docType'] ?? 'Invoice'},"${inv['customerName']}",${sub.toStringAsFixed(2)},${disc.toStringAsFixed(2)},${tax.toStringAsFixed(2)},${grand.toStringAsFixed(2)}');
    }
    buf.writeln('');
    buf.writeln('Total Invoice Revenue,,,,,,"${totalRev.toStringAsFixed(2)}"');
    buf.writeln('Total GST Collected,,,,,,"${totalGst.toStringAsFixed(2)}"');
    return _saveTemp(utf8.encode(buf.toString()), 'sales_gst_report.csv');
  }

  static Future<File> exportInvoiceCsv(Map<String, dynamic> inv) async {
    final buf = StringBuffer();
    buf.writeln('Invoice #,${inv['invoiceNo']}');
    buf.writeln('Company,${inv['companyName']}');
    buf.writeln('Customer,${inv['customerName']}');
    buf.writeln('Template,${inv['template']}');
    buf.writeln('Item,Qty,Price,Total');
    for (final it in (inv['items'] as List)) {
      final q = (it['qty'] as num).toDouble();
      final p = (it['price'] as num).toDouble();
      buf.writeln('"${it['name']}",$q,$p,${(q * p).toStringAsFixed(2)}');
    }
    return _saveTemp(utf8.encode(buf.toString()), '${inv['invoiceNo']}.csv');
  }

  static Future<File> generateChecklistPdf({
    required String title,
    required String companyName,
    required String customerName,
    required List<(String, bool)> steps,
    Uint8List? logoBytes,
  }) async {
    final doc = sf.PdfDocument();
    final page = doc.pages.add();
    final g = page.graphics;
    final accent = sf.PdfColor(2, 132, 199);
    final boldFont = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 11, style: sf.PdfFontStyle.bold);
    final regularFont = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 10);
    final titleFont = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 15, style: sf.PdfFontStyle.bold);

    // 1. Clean White Header: Logo (left) + Company Name (right)
    if (logoBytes != null) {
      g.drawImage(sf.PdfBitmap(logoBytes), const Rect.fromLTWH(0, 0, 56, 56));
    }
    g.drawString(
      companyName,
      sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 16, style: sf.PdfFontStyle.bold),
      brush: sf.PdfSolidBrush(accent),
      bounds: const Rect.fromLTWH(220, 8, 295, 24),
      format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.right),
    );

    // 2. Centered Title with divider lines
    g.drawLine(sf.PdfPen(sf.PdfColor(220, 220, 220)), const Offset(0, 74), const Offset(115, 74));
    g.drawString(
      title.toUpperCase(),
      titleFont,
      brush: sf.PdfSolidBrush(accent),
      bounds: const Rect.fromLTWH(115, 64, 285, 24),
      format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.center),
    );
    g.drawLine(sf.PdfPen(sf.PdfColor(220, 220, 220)), const Offset(400, 74), const Offset(515, 74));

    // 3. Target / Customer (left) + Metadata Table (right)
    g.drawString('Target / Customer', regularFont, bounds: const Rect.fromLTWH(0, 100, 200, 16));
    g.drawString(customerName, boldFont, brush: sf.PdfSolidBrush(accent), bounds: const Rect.fromLTWH(0, 118, 240, 20));

    final now = DateTime.now();
    final dateTimeStr = '${now.toIso8601String().split('T').first} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    final doneCount = steps.where((s) => s.$2).length;
    final metaRows = [('Date & Time', dateTimeStr), ('Completed', '$doneCount / ${steps.length}')];
    for (int i = 0; i < metaRows.length; i++) {
      final ry = 100.0 + (i * 22.0);
      g.drawRectangle(brush: sf.PdfSolidBrush(accent), bounds: Rect.fromLTWH(295, ry, 90, 22));
      g.drawRectangle(pen: sf.PdfPen(sf.PdfColor(220, 220, 220)), bounds: Rect.fromLTWH(385, ry, 130, 22));
      g.drawString(metaRows[i].$1, boldFont, brush: sf.PdfBrushes.white, bounds: Rect.fromLTWH(301, ry + 4, 80, 16));
      g.drawString(metaRows[i].$2, regularFont, bounds: Rect.fromLTWH(391, ry + 4, 120, 16));
    }

    // 4. Padded Checklist Table
    final grid = sf.PdfGrid();
    grid.columns.add(count: 3);
    grid.columns[0].width = 45;
    grid.columns[1].width = 365;
    grid.columns[2].width = 105;
    grid.style.cellPadding = sf.PdfPaddings(left: 8, right: 8, top: 7, bottom: 7);
    grid.headers.add(1);
    grid.headers[0].cells[0].value = '#';
    grid.headers[0].cells[1].value = 'Task / Inspection Step';
    grid.headers[0].cells[2].value = 'Status';
    grid.headers[0].style = sf.PdfGridRowStyle(
      backgroundBrush: sf.PdfSolidBrush(accent),
      textBrush: sf.PdfBrushes.white,
      font: boldFont,
    );

    for (int i = 0; i < steps.length; i++) {
      final (label, done) = steps[i];
      final row = grid.rows.add();
      row.cells[0].value = '${i + 1}';
      row.cells[1].value = label;
      row.cells[2].value = done ? 'DONE' : 'PENDING';
      row.cells[2].style = sf.PdfGridCellStyle(
        textBrush: sf.PdfSolidBrush(done ? sf.PdfColor(22, 163, 74) : sf.PdfColor(180, 83, 9)),
        font: boldFont,
      );
    }
    final gridRes = grid.draw(page: page, bounds: const Rect.fromLTWH(0, 175, 515, 520));
    final bottomY = (gridRes?.bounds.bottom ?? 260) + 24;

    g.drawLine(sf.PdfPen(sf.PdfColor(200, 200, 200)), Offset(330, bottomY + 30), Offset(515, bottomY + 30));
    g.drawString('Authorized Signature', regularFont, bounds: Rect.fromLTWH(330, bottomY + 36, 185, 18));

    final bytes = await doc.save();
    doc.dispose();
    return _saveTemp(bytes, 'service_checklist.pdf');
  }

  static Future<File> generateInvoice({
    required String template,
    required String companyName,
    required String customerName,
    required List<Map<String, dynamic>> items,
    String invoiceNo = 'INV-0001',
    String currency = 'INR ',
    String notes = 'Thank you for your business.',
    String paymentLink = '',
    Uint8List? logoBytes,
    double discountPercent = 0,
    double gstPercent = 18,
  }) async {
    final doc = sf.PdfDocument();
    final page = doc.pages.add();
    final g = page.graphics;

    final presets = <String, (sf.PdfColor, String)>{
      'Service': (sf.PdfColor(180, 83, 9), 'PROFORMA INVOICE'),
      'Retail': (sf.PdfColor(30, 58, 138), 'TAX INVOICE'),
      'Construction': (sf.PdfColor(6, 95, 70), 'CONSTRUCTION INVOICE'),
      'Medical': (sf.PdfColor(22, 163, 74), 'MEDICAL INVOICE'),
      'Hotel': (sf.PdfColor(37, 99, 235), 'HOTEL INVOICE'),
      'Delivery': (sf.PdfColor(29, 78, 216), 'DELIVERY INVOICE'),
      'Travel': (sf.PdfColor(14, 116, 144), 'TRAVEL INVOICE'),
      'Taxi / Cab': (sf.PdfColor(202, 138, 4), 'TAXI / CAB RECEIPT'),
      'Student Fees': (sf.PdfColor(124, 58, 237), 'FEE RECEIPT'),
      'Tank Cleaning': (sf.PdfColor(2, 132, 199), 'SERVICE BILL'),
      'Consulting': (sf.PdfColor(51, 65, 85), 'CONSULTING INVOICE'),
    };
    final (accent, titleText) = presets[template] ?? (sf.PdfColor(180, 83, 9), 'PROFORMA INVOICE');
    final boldFont = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 11, style: sf.PdfFontStyle.bold);
    final regularFont = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 10);
    final titleFont = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 16, style: sf.PdfFontStyle.bold);

    // 1. Clean White Header: Logo (left) + Company Name (right)
    if (logoBytes != null) {
      g.drawImage(sf.PdfBitmap(logoBytes), const Rect.fromLTWH(0, 0, 56, 56));
    }
    g.drawString(
      companyName,
      sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 16, style: sf.PdfFontStyle.bold),
      brush: sf.PdfSolidBrush(accent),
      bounds: const Rect.fromLTWH(250, 8, 265, 24),
      format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.right),
    );

    // 2. Centered Invoice Title with divider lines
    g.drawLine(sf.PdfPen(sf.PdfColor(220, 220, 220)), const Offset(0, 74), const Offset(150, 74));
    g.drawString(
      titleText,
      titleFont,
      brush: sf.PdfSolidBrush(accent),
      bounds: const Rect.fromLTWH(150, 64, 215, 24),
      format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.center),
    );
    g.drawLine(sf.PdfPen(sf.PdfColor(220, 220, 220)), const Offset(365, 74), const Offset(515, 74));

    // 3. Bill To (left) + Invoice Metadata (right)
    g.drawString('Bill To', regularFont, bounds: const Rect.fromLTWH(0, 100, 200, 16));
    g.drawString(customerName, boldFont, brush: sf.PdfSolidBrush(accent), bounds: const Rect.fromLTWH(0, 118, 240, 20));

    final today = DateTime.now().toIso8601String().split('T').first;
    final metaRows = [('Invoice #', invoiceNo), ('Date', today), ('Terms', 'Due on Receipt')];
    for (int i = 0; i < metaRows.length; i++) {
      final ry = 100.0 + (i * 22.0);
      g.drawRectangle(brush: sf.PdfSolidBrush(accent), bounds: Rect.fromLTWH(295, ry, 90, 22));
      g.drawRectangle(pen: sf.PdfPen(sf.PdfColor(220, 220, 220)), bounds: Rect.fromLTWH(385, ry, 130, 22));
      g.drawString(metaRows[i].$1, boldFont, brush: sf.PdfBrushes.white, bounds: Rect.fromLTWH(301, ry + 4, 80, 16));
      g.drawString(metaRows[i].$2, regularFont, bounds: Rect.fromLTWH(391, ry + 4, 120, 16));
    }

    // 4. Padded Items Table
    final grid = sf.PdfGrid();
    grid.columns.add(count: 4);
    grid.columns[0].width = 235;
    grid.columns[1].width = 65;
    grid.columns[2].width = 105;
    grid.columns[3].width = 110;
    grid.style.cellPadding = sf.PdfPaddings(left: 8, right: 8, top: 7, bottom: 7);
    grid.headers.add(1);
    grid.headers[0].cells[0].value = 'Item & Description';
    grid.headers[0].cells[1].value = 'Qty';
    grid.headers[0].cells[2].value = 'Rate';
    grid.headers[0].cells[3].value = 'Amount';
    grid.headers[0].style = sf.PdfGridRowStyle(
      backgroundBrush: sf.PdfSolidBrush(accent),
      textBrush: sf.PdfBrushes.white,
      font: boldFont,
    );

    double subtotal = 0;
    for (final item in items) {
      final lineTotal = (item['qty'] as num) * (item['price'] as num);
      subtotal += lineTotal;
      final row = grid.rows.add();
      row.cells[0].value = item['name'].toString();
      row.cells[1].value = item['qty'].toString();
      row.cells[2].value = '$currency${item['price']}';
      row.cells[3].value = '$currency${lineTotal.toStringAsFixed(2)}';
    }
    final gridRes = grid.draw(page: page, bounds: const Rect.fromLTWH(0, 195, 515, 450));
    final bottomY = (gridRes?.bounds.bottom ?? 260) + 18;

    // 5. Dynamic Totals & Balance Due right below the table
    final discount = subtotal * (discountPercent / 100);
    final taxable = subtotal - discount;
    final gst = taxable * (gstPercent / 100);
    final grandTotal = taxable + gst;

    g.drawString(
      'Sub Total: $currency${subtotal.toStringAsFixed(2)}\n'
      'Discount ($discountPercent%): -$currency${discount.toStringAsFixed(2)}\n'
      'GST ($gstPercent%): +$currency${gst.toStringAsFixed(2)}',
      regularFont,
      bounds: Rect.fromLTWH(295, bottomY, 220, 52),
      format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.right),
    );
    g.drawRectangle(brush: sf.PdfSolidBrush(accent), bounds: Rect.fromLTWH(295, bottomY + 56, 220, 28));
    g.drawString(
      'Balance Due: $currency${grandTotal.toStringAsFixed(2)}',
      boldFont,
      brush: sf.PdfBrushes.white,
      bounds: Rect.fromLTWH(303, bottomY + 62, 204, 20),
      format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.right),
    );
    g.drawString(
      'Terms & Conditions\n$notes',
      regularFont,
      bounds: Rect.fromLTWH(0, bottomY + 12, 270, 60),
    );
    if (paymentLink.trim().isNotEmpty) {
      final link = paymentLink.trim();
      final linkRect = Rect.fromLTWH(295, bottomY + 92, 220, 28);
      g.drawRectangle(brush: sf.PdfSolidBrush(sf.PdfColor(22, 163, 74)), bounds: linkRect);
      g.drawString(
        'Pay Now',
        boldFont,
        brush: sf.PdfBrushes.white,
        bounds: Rect.fromLTWH(295, bottomY + 98, 220, 20),
        format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.center),
      );
      page.annotations.add(sf.PdfUriAnnotation(bounds: linkRect, uri: link));

      // Generate scannable QR Code for UPI / Payment Link
      final qrPainter = QrPainter(data: link, version: QrVersions.auto, gapless: true);
      final qrData = await qrPainter.toImageData(180);
      if (qrData != null) {
        g.drawImage(
          sf.PdfBitmap(qrData.buffer.asUint8List()),
          Rect.fromLTWH(195, bottomY + 56, 80, 80),
        );
        g.drawString('Scan to Pay', regularFont, bounds: Rect.fromLTWH(195, bottomY + 138, 80, 16));
      }
    }

    final bytes = await doc.save();
    doc.dispose();
    return _saveTemp(bytes, 'invoice.pdf');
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

/// Global language toggle: false = English, true = Hindi.
final ValueNotifier<bool> appIsHindi = ValueNotifier<bool>(false);
final ValueNotifier<ThemeMode> appThemeMode = ValueNotifier<ThemeMode>(ThemeMode.system);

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
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: appThemeMode,
      builder: (context, mode, _) => MaterialApp(
        title: 'QuickPDF & Invoice',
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
        themeMode: mode,
        home: const HomeScreen(),
      ),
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
    return ValueListenableBuilder<bool>(
      valueListenable: appIsHindi,
      builder: (context, hi, _) => Scaffold(
        appBar: AppBar(
          title: Text(hi ? 'PDF और स्कैनर' : 'PDF & Scanner', style: const TextStyle(fontWeight: FontWeight.w700)),
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.white,
          actions: [
            IconButton(
              icon: Icon(Theme.of(context).brightness == Brightness.dark ? Icons.light_mode_rounded : Icons.dark_mode_rounded),
              tooltip: 'Toggle Dark/Light Mode',
              onPressed: () {
                final isDark = Theme.of(context).brightness == Brightness.dark;
                appThemeMode.value = isDark ? ThemeMode.light : ThemeMode.dark;
              },
            ),
            TextButton(
              onPressed: () => appIsHindi.value = !hi,
              child: Text(hi ? 'EN' : 'हिं', style: const TextStyle(fontWeight: FontWeight.bold)),
            ),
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
          destinations: [
            NavigationDestination(icon: const Icon(Icons.dashboard_rounded), label: hi ? 'होम' : 'Home'),
            NavigationDestination(icon: const Icon(Icons.picture_as_pdf_rounded), label: hi ? 'टूल्स' : 'Tools'),
            NavigationDestination(icon: const Icon(Icons.auto_awesome_rounded), label: 'Cloud AI'),
            NavigationDestination(icon: const Icon(Icons.workspace_premium_rounded), label: 'Pro'),
          ],
        ),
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
  final PdfViewerController _viewerController = PdfViewerController();
  late final PdfTextSearcher _textSearcher = PdfTextSearcher(_viewerController);
  bool _speaking = false;
  bool _searching = false;
  final _searchCtrl = TextEditingController();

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
    _textSearcher.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: _searching
            ? TextField(
                controller: _searchCtrl,
                autofocus: true,
                decoration: const InputDecoration(hintText: 'Search in PDF...', border: InputBorder.none),
                onSubmitted: (q) => _textSearcher.startTextSearch(q),
              )
            : Text(widget.title, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            icon: Icon(_searching ? Icons.close : Icons.search_rounded),
            tooltip: 'Search PDF',
            onPressed: () {
              setState(() {
                _searching = !_searching;
                if (!_searching) {
                  _searchCtrl.clear();
                  _textSearcher.resetTextSearch();
                }
              });
            },
          ),
          if (_searching) ...[
            IconButton(icon: const Icon(Icons.keyboard_arrow_up), onPressed: () => _textSearcher.goToPrevMatch()),
            IconButton(icon: const Icon(Icons.keyboard_arrow_down), onPressed: () => _textSearcher.goToNextMatch()),
          ],
          IconButton(
            icon: Icon(_speaking ? Icons.stop_circle_rounded : Icons.volume_up_rounded),
            tooltip: _speaking ? 'Stop Audio' : 'Read Aloud (TTS)',
            onPressed: _toggleTts,
          ),
          IconButton(
            icon: const Icon(Icons.add_to_drive_rounded),
            tooltip: 'Save to Google Drive',
            onPressed: () => sharePdf(widget.filePath, text: 'Save ${widget.title} to Google Drive'),
          ),
          IconButton(
            icon: const Icon(Icons.share),
            onPressed: () => sharePdf(widget.filePath),
          ),
        ],
      ),
      body: PdfViewer.file(
        widget.filePath,
        controller: _viewerController,
        params: PdfViewerParams(
          pagePaintCallbacks: [_textSearcher.pageTextMatchPaintCallback],
        ),
      ),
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
  List<Map<String, String>> _recentFiles = [];

  @override
  void initState() {
    super.initState();
    _loadRecents();
  }

  Future<void> _loadRecents() async {
    final list = await LocalPdfService.loadRecentFiles();
    if (mounted) setState(() => _recentFiles = list);
  }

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
      // Multi-page batch camera scan fallback
      final captured = <String>[];
      while (true) {
        final photo = await ImagePicker().pickImage(source: ImageSource.camera, imageQuality: 90);
        if (photo == null) break;
        captured.add(photo.path);
        if (!mounted) break;
        final more = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Captured ${captured.length} page(s)'),
            content: const Text('Scan another page into this PDF?'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Finish')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add Page')),
            ],
          ),
        );
        if (more != true) break;
      }
      if (captured.isNotEmpty) {
        final pdfFile = await LocalPdfService.imagesToPdf(captured);
        if (mounted) setState(() => _lastScannedPdf = pdfFile.path);
      }
    }
  }

  Future<void> _openPdfViewer() async {
    try {
      final res = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['pdf']);
      if (res == null || res.files.single.path == null || !mounted) return;
      final path = res.files.single.path!;
      await LocalPdfService.addRecentFile(path, res.files.single.name);
      if (!mounted) return;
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
        if (_recentFiles.isNotEmpty) ...[
          const SizedBox(height: 20),
          const Text('Recent Files', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          ..._recentFiles.map((f) => Card(
                child: ListTile(
                  leading: const Icon(Icons.picture_as_pdf, color: Color(0xFF4F46E5)),
                  title: Text(f['name'] ?? 'Document.pdf', overflow: TextOverflow.ellipsis),
                  trailing: IconButton(
                    icon: const Icon(Icons.share),
                    onPressed: () => sharePdf(f['path']!),
                  ),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => PdfViewerScreen(filePath: f['path']!, title: f['name'] ?? 'PDF'),
                    ),
                  ),
                ),
              )),
        ],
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
      await LocalPdfService.addRecentFile(path, res.files.single.name);
      if (!mounted) return;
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

  Future<void> _runCompressPresetTool() async {
    final preset = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('Choose Compression Preset', style: TextStyle(fontWeight: FontWeight.bold))),
            ListTile(
              leading: const Icon(Icons.high_quality_rounded, color: Colors.indigo),
              title: const Text('Best Quality (Offline)'),
              onTap: () => Navigator.pop(ctx, 'best'),
            ),
            ListTile(
              leading: const Icon(Icons.chat_rounded, color: Colors.green),
              title: const Text('WhatsApp Ready (< 5 MB)'),
              onTap: () => Navigator.pop(ctx, 'whatsapp'),
            ),
            ListTile(
              leading: const Icon(Icons.public_rounded, color: Colors.orange),
              title: const Text('Portal / Govt Ready (< 2 MB)'),
              onTap: () => Navigator.pop(ctx, 'portal'),
            ),
          ],
        ),
      ),
    );
    if (preset == null) return;
    await _runLocalTool(action: (p) => LocalPdfService.compress(p.first), outputName: 'compressed_$preset.pdf');
  }

  Future<void> _runPasswordTool({required bool protect}) async {
    final res = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['pdf']);
    final path = res?.files.single.path;
    if (path == null || !mounted) return;

    final controller = TextEditingController();
    final pw = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(protect ? 'Set Password to Lock PDF' : 'Enter PDF Password to Unlock'),
        content: TextField(
          controller: controller,
          obscureText: true,
          decoration: const InputDecoration(labelText: 'Password'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text), child: Text(protect ? 'Lock' : 'Unlock')),
        ],
      ),
    );
    if (pw == null || pw.isEmpty) return;

    setState(() => _busy = true);
    try {
      final outFile = protect
          ? await LocalPdfService.protectPdf(path, pw)
          : await LocalPdfService.unlockPdf(path, pw);
      if (mounted) _showResultSheet(outFile, protect ? 'protected.pdf' : 'unlocked.pdf');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${protect ? "Lock" : "Unlock"} failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runChecklistTool() async {
    final profile = await LocalPdfService.loadBusinessProfile();
    if (!mounted) return;
    final companyCtrl = TextEditingController(text: profile['companyName'] ?? 'My Company');
    final titleCtrl = TextEditingController(text: 'Service Completion Checklist');
    final customerCtrl = TextEditingController();
    final newStepCtrl = TextEditingController();
    final steps = <(String, bool)>[];
    Uint8List? logoBytes;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Create Checklist PDF'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                OutlinedButton.icon(
                  onPressed: () async {
                    final res = await FilePicker.platform.pickFiles(type: FileType.image);
                    final p = res?.files.single.path;
                    if (p != null) {
                      final b = await File(p).readAsBytes();
                      setS(() => logoBytes = b);
                    }
                  },
                  icon: const Icon(Icons.image),
                  label: Text(logoBytes == null ? 'Pick Company Logo (Optional)' : 'Logo Selected'),
                ),
                TextField(controller: companyCtrl, decoration: const InputDecoration(labelText: 'Company Name')),
                TextField(controller: titleCtrl, decoration: const InputDecoration(labelText: 'Checklist Title')),
                TextField(controller: customerCtrl, decoration: const InputDecoration(labelText: 'Target / Customer / Society')),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: newStepCtrl,
                        decoration: const InputDecoration(labelText: 'Add Step', hintText: 'e.g. Water Drained'),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.add_circle, color: Colors.indigo),
                      onPressed: () {
                        final t = newStepCtrl.text.trim();
                        if (t.isEmpty) return;
                        setS(() {
                          steps.add((t, true));
                          newStepCtrl.clear();
                        });
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ...steps.asMap().entries.map((e) => Row(
                      children: [
                        Checkbox(
                          value: e.value.$2,
                          onChanged: (v) => setS(() => steps[e.key] = (e.value.$1, v ?? false)),
                        ),
                        Expanded(child: Text(e.value.$1)),
                        IconButton(
                          icon: const Icon(Icons.delete_outline, size: 20),
                          onPressed: () => setS(() => steps.removeAt(e.key)),
                        ),
                      ],
                    )),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: steps.isEmpty ? null : () => Navigator.pop(ctx, true),
              child: const Text('Generate PDF'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || steps.isEmpty) return;
    final out = await LocalPdfService.generateChecklistPdf(
      title: titleCtrl.text.trim().isEmpty ? 'Checklist' : titleCtrl.text.trim(),
      companyName: companyCtrl.text.trim().isEmpty ? 'My Company' : companyCtrl.text.trim(),
      customerName: customerCtrl.text.trim().isEmpty ? 'Customer' : customerCtrl.text.trim(),
      steps: steps,
      logoBytes: logoBytes,
    );
    if (mounted) _showResultSheet(out, 'service_checklist.pdf');
  }

  Future<void> _runQrScanTool() async {
    final photo = await ImagePicker().pickImage(source: ImageSource.camera, imageQuality: 85);
    if (photo == null) return;
    setState(() => _busy = true);
    final scanner = BarcodeScanner();
    try {
      final barcodes = await scanner.processImage(InputImage.fromFilePath(photo.path));
      final text = barcodes.map((b) => b.rawValue ?? '').where((s) => s.isNotEmpty).join('\n');
      if (!mounted) return;
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('QR / Barcode Result'),
          content: SelectableText(text.isEmpty ? 'No QR or barcode detected.' : text),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
        ),
      );
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('QR scan error: $e')));
    } finally {
      await scanner.close();
      if (mounted) setState(() => _busy = false);
    }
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
          ('Compress', Icons.compress_rounded, Colors.green, _runCompressPresetTool),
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
          ('QR / Barcode', Icons.qr_code_scanner_rounded, Colors.black87, _runQrScanTool),
          ('Service Checklist', Icons.fact_check_rounded, Colors.lightBlue, _runChecklistTool),
          ('Invoice Maker', Icons.request_quote_rounded, Colors.green.shade800, () {
            Navigator.push(context, MaterialPageRoute(builder: (_) => const InvoiceGeneratorScreen()));
          }),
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

class InvoiceGeneratorScreen extends StatefulWidget {
  const InvoiceGeneratorScreen({super.key});

  @override
  State<InvoiceGeneratorScreen> createState() => _InvoiceGeneratorScreenState();
}

class _InvoiceGeneratorScreenState extends State<InvoiceGeneratorScreen> {
  final _companyCtrl = TextEditingController(text: 'My Company');
  final _customerCtrl = TextEditingController(text: 'Customer Name');
  final _invoiceNoCtrl = TextEditingController(text: 'INV-0001');
  final _discountCtrl = TextEditingController(text: '0');
  final _gstCtrl = TextEditingController(text: '18');
  final _notesCtrl = TextEditingController(text: 'Thank you for your business.');
  final _paymentLinkCtrl = TextEditingController();
  String _template = 'Service';
  String _docType = 'Invoice';
  String _currency = 'INR ';
  Uint8List? _logoBytes;
  String? _editingId;
  List<Map<String, dynamic>> _savedInvoices = [];
  final List<Map<String, dynamic>> _items = [
    {'name': 'Web Design / Service', 'qty': 1, 'price': 1000.0},
  ];

  static const _templates = [
    'Service',
    'Retail',
    'Construction',
    'Medical',
    'Hotel',
    'Delivery',
    'Travel',
    'Taxi / Cab',
    'Student Fees',
    'Tank Cleaning',
    'Consulting',
  ];

  static const _defaultItemsByTemplate = <String, Map<String, dynamic>>{
    'Service': {'name': 'Web Design / Service', 'qty': 1, 'price': 1000.0},
    'Retail': {'name': 'Product / Hardware', 'qty': 1, 'price': 1500.0},
    'Construction': {'name': 'Labor & Materials', 'qty': 1, 'price': 5000.0},
    'Medical': {'name': 'Consultation & Lab', 'qty': 1, 'price': 800.0},
    'Hotel': {'name': 'Room Stay & Services', 'qty': 1, 'price': 2500.0},
    'Delivery': {'name': 'Freight & Delivery', 'qty': 1, 'price': 450.0},
    'Travel': {'name': 'Tour & Flight Package', 'qty': 1, 'price': 12000.0},
    'Taxi / Cab': {'name': 'Cab Fare (Trip / Km)', 'qty': 1, 'price': 650.0},
    'Student Fees': {'name': 'Tuition & Lab Fees', 'qty': 1, 'price': 3500.0},
    'Tank Cleaning': {'name': 'Water Tank Cleaning', 'qty': 1, 'price': 2000.0},
    'Consulting': {'name': 'Advisory / Consulting', 'qty': 1, 'price': 3000.0},
  };

  @override
  void initState() {
    super.initState();
    _refreshSaved();
    _loadProfile();
  }

  Future<void> _loadProfile() async {
    final p = await LocalPdfService.loadBusinessProfile();
    if (!mounted || p.isEmpty) return;
    setState(() {
      if ((p['companyName'] ?? '').isNotEmpty) _companyCtrl.text = p['companyName']!;
      if ((p['paymentLink'] ?? '').isNotEmpty) _paymentLinkCtrl.text = p['paymentLink']!;
    });
  }

  Future<void> _refreshSaved() async {
    final list = await LocalPdfService.loadInvoices();
    if (mounted) {
      setState(() {
        _savedInvoices = list;
        if (_editingId == null) {
          _invoiceNoCtrl.text = 'INV-${(list.length + 1).toString().padLeft(4, '0')}';
        }
      });
    }
  }

  void _loadIntoEditor(Map<String, dynamic> inv, {required bool duplicate}) {
    setState(() {
      _editingId = duplicate ? null : inv['id'] as String?;
      _template = inv['template'] ?? 'Service';
      _currency = inv['currency'] ?? 'INR ';
      _companyCtrl.text = inv['companyName'] ?? 'My Company';
      _customerCtrl.text = inv['customerName'] ?? 'Customer';
      _invoiceNoCtrl.text = duplicate ? '${inv['invoiceNo']}-COPY' : (inv['invoiceNo'] ?? 'INV-0001');
      _discountCtrl.text = (inv['discountPercent'] ?? 0).toString();
      _gstCtrl.text = (inv['gstPercent'] ?? 18).toString();
      _notesCtrl.text = inv['notes'] ?? '';
      _paymentLinkCtrl.text = inv['paymentLink'] ?? '';
      _items
        ..clear()
        ..addAll(List<Map<String, dynamic>>.from(inv['items'] ?? []));
    });
  }

  Future<void> _pickLogo() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.image);
    final path = res?.files.single.path;
    if (path != null) {
      final bytes = await File(path).readAsBytes();
      if (mounted) setState(() => _logoBytes = bytes);
    }
  }

  Future<void> _addItemDialog() async {
    final nameCtrl = TextEditingController();
    final qtyCtrl = TextEditingController(text: '1');
    final priceCtrl = TextEditingController(text: '100');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add Item'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Item Name')),
            TextField(controller: qtyCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Qty')),
            TextField(controller: priceCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Price')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add')),
        ],
      ),
    );
    if (ok == true && nameCtrl.text.trim().isNotEmpty) {
      setState(() {
        _items.add({
          'name': nameCtrl.text.trim(),
          'qty': double.tryParse(qtyCtrl.text) ?? 1,
          'price': double.tryParse(priceCtrl.text) ?? 0,
        });
      });
    }
  }

  Future<void> _generate() async {
    final invData = <String, dynamic>{
      'id': _editingId ?? DateTime.now().millisecondsSinceEpoch.toString(),
      'docType': _docType,
      'template': _template,
      'companyName': _companyCtrl.text.trim(),
      'customerName': _customerCtrl.text.trim(),
      'invoiceNo': _invoiceNoCtrl.text.trim(),
      'currency': _currency,
      'notes': _notesCtrl.text.trim(),
      'paymentLink': _paymentLinkCtrl.text.trim(),
      'discountPercent': double.tryParse(_discountCtrl.text) ?? 0,
      'gstPercent': double.tryParse(_gstCtrl.text) ?? 18,
      'items': List<Map<String, dynamic>>.from(_items),
    };
    final list = await LocalPdfService.loadInvoices();
    final idx = list.indexWhere((e) => e['id'] == invData['id']);
    if (idx >= 0) {
      list[idx] = invData;
    } else {
      list.insert(0, invData);
    }
    await LocalPdfService.saveInvoices(list);
    await LocalPdfService.addClient(_customerCtrl.text.trim());
    await _refreshSaved();

    final file = await LocalPdfService.generateInvoice(
      template: _template,
      companyName: _companyCtrl.text.trim(),
      customerName: _customerCtrl.text.trim(),
      invoiceNo: _invoiceNoCtrl.text.trim(),
      currency: _currency,
      notes: _notesCtrl.text.trim(),
      paymentLink: _paymentLinkCtrl.text.trim(),
      items: _items,
      logoBytes: _logoBytes,
      discountPercent: double.tryParse(_discountCtrl.text) ?? 0,
      gstPercent: double.tryParse(_gstCtrl.text) ?? 18,
    );
    if (!mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => PdfViewerScreen(filePath: file.path, title: '${_invoiceNoCtrl.text.trim()}.pdf')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Invoice & Quote Maker'),
        actions: [
          IconButton(
            icon: const Icon(Icons.save_as_rounded),
            tooltip: 'Save Business Profile',
            onPressed: () async {
              await LocalPdfService.saveBusinessProfile({
                'companyName': _companyCtrl.text.trim(),
                'paymentLink': _paymentLinkCtrl.text.trim(),
              });
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Business Profile saved for future invoices!')),
              );
            },
          ),
          IconButton(
            icon: const Icon(Icons.bar_chart_rounded),
            tooltip: 'Sales & GST Report',
            onPressed: () async {
              if (_savedInvoices.isEmpty) return;
              final report = await LocalPdfService.exportSalesGstReportCsv(_savedInvoices);
              await sharePdf(report.path, text: 'Monthly Sales & GST Report');
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'Invoice', label: Text('Invoice')),
              ButtonSegment(value: 'Quotation', label: Text('Quotation')),
            ],
            selected: {_docType},
            onSelectionChanged: (s) => setState(() => _docType = s.first),
          ),
          const SizedBox(height: 12),
          const Text('1. Choose Template', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: _templates.map((t) {
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(t),
                    selected: _template == t,
                    onSelected: (_) => setState(() {
                      _template = t;
                      if (_editingId == null && _items.length <= 1) {
                        _items
                          ..clear()
                          ..add(Map<String, dynamic>.from(_defaultItemsByTemplate[t]!));
                      }
                    }),
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _pickLogo,
                  icon: const Icon(Icons.image),
                  label: Text(_logoBytes == null ? 'Pick Logo' : 'Logo Ready'),
                ),
              ),
              const SizedBox(width: 8),
              DropdownButton<String>(
                value: _currency,
                items: const [
                  DropdownMenuItem(value: 'INR ', child: Text('INR')),
                  DropdownMenuItem(value: '\$', child: Text('USD (\$)')),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _currency = v);
                },
              ),
            ],
          ),
          const SizedBox(height: 8),
          TextField(controller: _invoiceNoCtrl, decoration: const InputDecoration(labelText: 'Invoice #')),
          TextField(controller: _companyCtrl, decoration: const InputDecoration(labelText: 'Company Name')),
          Row(
            children: [
              Expanded(child: TextField(controller: _customerCtrl, decoration: const InputDecoration(labelText: 'Customer Name'))),
              IconButton(
                icon: const Icon(Icons.people_alt_rounded),
                tooltip: 'Pick Saved Client',
                onPressed: () async {
                  final clients = await LocalPdfService.loadClients();
                  if (!context.mounted) return;
                  if (clients.isEmpty) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No saved clients yet.')));
                    return;
                  }
                  final picked = await showDialog<String>(
                    context: context,
                    builder: (ctx) => SimpleDialog(
                      title: const Text('Select Client'),
                      children: clients.map((c) => SimpleDialogOption(onPressed: () => Navigator.pop(ctx, c), child: Text(c))).toList(),
                    ),
                  );
                  if (picked != null) setState(() => _customerCtrl.text = picked);
                },
              ),
            ],
          ),
          TextField(controller: _notesCtrl, decoration: const InputDecoration(labelText: 'Notes / Terms')),
          TextField(
            controller: _paymentLinkCtrl,
            decoration: const InputDecoration(
              labelText: 'Payment Link / UPI URL (Optional)',
              hintText: 'https://rzp.io/... or upi://pay?pa=...',
            ),
          ),
          Row(
            children: [
              Expanded(child: TextField(controller: _discountCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Discount %'))),
              const SizedBox(width: 12),
              Expanded(child: TextField(controller: _gstCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'GST %'))),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Items', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              TextButton.icon(onPressed: _addItemDialog, icon: const Icon(Icons.add), label: const Text('Add Item')),
            ],
          ),
          ..._items.asMap().entries.map((e) => ListTile(
                title: Text(e.value['name'].toString()),
                subtitle: Text('Qty: ${e.value['qty']} × ${e.value['price']}'),
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => setState(() => _items.removeAt(e.key)),
                ),
              )),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: _generate,
            icon: const Icon(Icons.picture_as_pdf),
            label: Text(_editingId == null ? 'Save & Generate PDF' : 'Update & Generate PDF'),
          ),
          if (_savedInvoices.isNotEmpty) ...[
            const SizedBox(height: 24),
            const Text('Saved Invoices', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            ..._savedInvoices.map((inv) => Card(
                  child: ListTile(
                    title: Text('${inv['invoiceNo']} — ${inv['customerName']}'),
                    subtitle: Text('${inv['template']} • ${(inv['items'] as List).length} item(s)'),
                    trailing: PopupMenuButton<String>(
                      onSelected: (action) async {
                        if (action == 'edit') {
                          _loadIntoEditor(inv, duplicate: false);
                        } else if (action == 'convert') {
                          _loadIntoEditor(inv, duplicate: true);
                          setState(() => _docType = 'Invoice');
                        } else if (action == 'duplicate') {
                          _loadIntoEditor(inv, duplicate: true);
                        } else if (action == 'reminder') {
                          final msg = 'Hi ${inv['customerName']}, friendly reminder for ${inv['docType'] ?? 'Invoice'} ${inv['invoiceNo']} from ${inv['companyName']}. Thank you!';
                          await Share.share(msg);
                        } else if (action == 'csv') {
                          final csv = await LocalPdfService.exportInvoiceCsv(inv);
                          await sharePdf(csv.path, text: 'Invoice ${inv['invoiceNo']} (Excel/CSV)');
                        } else if (action == 'delete') {
                          final list = await LocalPdfService.loadInvoices();
                          list.removeWhere((e) => e['id'] == inv['id']);
                          await LocalPdfService.saveInvoices(list);
                          await _refreshSaved();
                        }
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem(value: 'edit', child: Text('Edit')),
                        if ((inv['docType'] ?? 'Invoice') == 'Quotation')
                          const PopupMenuItem(value: 'convert', child: Text('Convert to Invoice')),
                        const PopupMenuItem(value: 'duplicate', child: Text('Duplicate')),
                        PopupMenuItem(value: 'csv', child: Text('Share Excel / CSV')),
                        PopupMenuItem(value: 'delete', child: Text('Delete')),
                      ],
                    ),
                  ),
                )),
          ],
        ],
      ),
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

class ProPlanTab extends StatefulWidget {
  const ProPlanTab({super.key});

  @override
  State<ProPlanTab> createState() => _ProPlanTabState();
}

class _ProPlanTabState extends State<ProPlanTab> {
  String? _pin;

  @override
  void initState() {
    super.initState();
    LocalPdfService.loadAppPin().then((v) {
      if (mounted) setState(() => _pin = v);
    });
  }

  Future<void> _configurePin() async {
    final ctrl = TextEditingController();
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_pin == null ? 'Set 4-Digit App PIN' : 'Change or Clear PIN'),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          maxLength: 4,
          obscureText: true,
          decoration: const InputDecoration(labelText: '4-Digit PIN (leave empty to disable)'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    if (res == null) return;
    await LocalPdfService.saveAppPin(res.isEmpty ? null : res);
    if (mounted) setState(() => _pin = res.isEmpty ? null : res);
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.workspace_premium, size: 64, color: Colors.amber),
            const SizedBox(height: 12),
            const Text('Pro SaaS Plan', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            const Text('Unlimited Cloud OCR, AI Chat, E-Signatures & 10 GB Cloud Sync.', textAlign: TextAlign.center),
            const SizedBox(height: 24),
            OutlinedButton.icon(
              onPressed: _configurePin,
              icon: Icon(_pin == null ? Icons.lock_open_rounded : Icons.lock_rounded),
              label: Text(_pin == null ? 'Enable App Lock (PIN)' : 'App Lock Enabled (Tap to Edit)'),
            ),
          ],
        ),
      ),
    );
  }
}

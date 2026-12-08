import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui show ImageByteFormat, PictureRecorder;
import 'dart:ui' show PlatformDispatcher, Rect, Size;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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
import 'package:url_launcher/url_launcher.dart';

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

  static Future<File> watermark(String path, {String text = 'CONFIDENTIAL', double? normX, double? normY}) async {
    final doc = sf.PdfDocument(inputBytes: await File(path).readAsBytes());
    final font = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 28);
    final brush = sf.PdfSolidBrush(sf.PdfColor(180, 180, 180, 128));
    for (int i = 0; i < doc.pages.count; i++) {
      final p = doc.pages[i];
      final x = (normX != null) ? (normX * p.size.width).clamp(10.0, p.size.width - 120) : 60.0;
      final y = (normY != null) ? (normY * p.size.height).clamp(10.0, p.size.height - 40) : p.size.height / 2;
      p.graphics.drawString(text, font, brush: brush, bounds: Rect.fromLTWH(x, y, 400, 60));
    }
    final bytes = await doc.save();
    doc.dispose();
    return _saveTemp(bytes, 'watermarked.pdf');
  }

  static Future<File> highlightText(String path, String query) async {
    final doc = sf.PdfDocument(inputBytes: await File(path).readAsBytes());
    final matches = sf.PdfTextExtractor(doc).findText([query]);
    final brush = sf.PdfSolidBrush(sf.PdfColor(255, 235, 59, 120));
    for (final m in matches) {
      doc.pages[m.pageIndex].graphics.drawRectangle(brush: brush, bounds: m.bounds);
    }
    final bytes = await doc.save();
    doc.dispose();
    return _saveTemp(bytes, 'highlighted.pdf');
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

  static Future<File> signWithImage(String pdfPath, Uint8List sigPngBytes, {double? normX, double? normY}) async {
    final doc = sf.PdfDocument(inputBytes: await File(pdfPath).readAsBytes());
    if (doc.pages.count > 0) {
      final page = doc.pages[0];
      final x = (normX != null) ? (normX * page.size.width).clamp(10.0, page.size.width - 150) : page.size.width - 170;
      final y = (normY != null) ? (normY * page.size.height).clamp(10.0, page.size.height - 70) : page.size.height - 90;
      page.graphics.drawImage(
        sf.PdfBitmap(sigPngBytes),
        Rect.fromLTWH(x, y, 140, 60),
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

  static Future<File> generateBusinessCardPdf({
    required String name,
    required String businessName,
    required String phone,
    required String email,
    required String websiteOrWhatsapp,
    String theme = 'Dark Slate',
    String qrType = 'WhatsApp',
    Uint8List? logoBytes,
  }) async {
    final doc = sf.PdfDocument();
    doc.pageSettings.orientation = sf.PdfPageOrientation.landscape;
    doc.pageSettings.size = const Size(504, 288); // 7 x 4 inch visiting card
    doc.pageSettings.margins.all = 0;
    final page = doc.pages.add();
    final g = page.graphics;

    final themes = <String, (sf.PdfColor, sf.PdfColor, sf.PdfColor)>{
      'Dark Slate': (sf.PdfColor(20, 20, 22), sf.PdfColor(212, 175, 55), sf.PdfColor(255, 255, 255)),
      'Royal Blue': (sf.PdfColor(15, 23, 74), sf.PdfColor(212, 175, 55), sf.PdfColor(255, 255, 255)),
      'Emerald': (sf.PdfColor(6, 78, 59), sf.PdfColor(212, 175, 55), sf.PdfColor(255, 255, 255)),
      'Burgundy': (sf.PdfColor(255, 255, 255), sf.PdfColor(185, 28, 28), sf.PdfColor(15, 23, 42)),
      'Classic White': (sf.PdfColor(255, 255, 255), sf.PdfColor(15, 38, 76), sf.PdfColor(15, 23, 42)),
    };
    final (bg, accent, textCol) = themes[theme] ?? themes['Dark Slate']!;

    g.drawRectangle(brush: sf.PdfSolidBrush(bg), bounds: const Rect.fromLTWH(0, 0, 504, 288));
    // Luxury outer border & geometric accent ribbon
    g.drawRectangle(pen: sf.PdfPen(accent, width: 2), bounds: const Rect.fromLTWH(10, 10, 484, 268));
    g.drawRectangle(brush: sf.PdfSolidBrush(accent), bounds: const Rect.fromLTWH(0, 0, 16, 288));
    g.drawRectangle(brush: sf.PdfSolidBrush(accent), bounds: const Rect.fromLTWH(0, 266, 504, 22));

    if (logoBytes != null) {
      g.drawImage(sf.PdfBitmap(logoBytes), const Rect.fromLTWH(34, 28, 54, 54));
    }
    g.drawString(
      name,
      sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 22, style: sf.PdfFontStyle.bold),
      brush: sf.PdfSolidBrush(textCol),
      bounds: const Rect.fromLTWH(34, 96, 290, 30),
    );
    g.drawString(
      businessName,
      sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 14),
      brush: sf.PdfSolidBrush(accent),
      bounds: const Rect.fromLTWH(34, 128, 290, 22),
    );
    g.drawString(
      'Phone: $phone\nEmail: $email',
      sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 11),
      brush: sf.PdfSolidBrush(textCol),
      bounds: const Rect.fromLTWH(34, 175, 290, 45),
    );
    final qrTarget = qrType == 'Phone'
        ? 'tel:$phone'
        : (websiteOrWhatsapp.trim().isNotEmpty ? websiteOrWhatsapp.trim() : 'tel:$phone');
    if (websiteOrWhatsapp.trim().isNotEmpty) {
      final linkRect = const Rect.fromLTWH(34, 218, 160, 22);
      g.drawRectangle(brush: sf.PdfSolidBrush(accent), bounds: linkRect);
      g.drawString(
        'Open $qrType',
        sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 10, style: sf.PdfFontStyle.bold),
        brush: sf.PdfBrushes.white,
        bounds: const Rect.fromLTWH(34, 223, 160, 16),
        format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.center),
      );
      page.annotations.add(sf.PdfUriAnnotation(bounds: linkRect, uri: qrTarget));
    }
    final qrPainter = QrPainter(data: qrTarget, version: QrVersions.auto, gapless: true);
    final qrData = await qrPainter.toImageData(200);
    if (qrData != null) {
      g.drawRectangle(brush: sf.PdfBrushes.white, bounds: const Rect.fromLTWH(354, 64, 118, 118));
      g.drawImage(sf.PdfBitmap(qrData.buffer.asUint8List()), const Rect.fromLTWH(360, 70, 106, 106));
      g.drawString(
        'Scan for $qrType',
        sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 10),
        brush: sf.PdfSolidBrush(textCol),
        bounds: const Rect.fromLTWH(354, 190, 118, 18),
        format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.center),
      );
    }

    final bytes = await doc.save();
    doc.dispose();
    return _saveTemp(bytes, 'business_card.pdf');
  }

  static Future<List<Map<String, dynamic>>> loadCatalogs() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final file = File('${dir.path}/catalogs.json');
      if (!await file.exists()) return [];
      return List<Map<String, dynamic>>.from(jsonDecode(await file.readAsString()));
    } catch (_) {
      return [];
    }
  }

  static Future<void> saveCatalogs(List<Map<String, dynamic>> list) async {
    final dir = await getApplicationDocumentsDirectory();
    await File('${dir.path}/catalogs.json').writeAsString(jsonEncode(list), flush: true);
  }

  static Future<File> generateCatalogPdf({
    required String businessName,
    required String whatsappNumber,
    required String instagramUrl,
    required String facebookUrl,
    required List<Map<String, dynamic>> products,
    String address = '',
    String mapUrl = '',
    String theme = 'Indigo',
    Uint8List? logoBytes,
  }) async {
    final doc = sf.PdfDocument();
    final bold = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 12, style: sf.PdfFontStyle.bold);
    final regular = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 10);
    final themes = <String, sf.PdfColor>{
      'Indigo': sf.PdfColor(79, 70, 229),
      'Emerald': sf.PdfColor(5, 150, 105),
      'Crimson': sf.PdfColor(185, 28, 28),
      'Royal Blue': sf.PdfColor(30, 58, 138),
      'Dark Slate': sf.PdfColor(15, 23, 42),
    };
    final accent = themes[theme] ?? themes['Indigo']!;

    sf.PdfPage page = doc.pages.add();
    sf.PdfGraphics g = page.graphics;

    void drawHeader(sf.PdfGraphics gr) {
      gr.drawRectangle(brush: sf.PdfSolidBrush(accent), bounds: const Rect.fromLTWH(0, 0, 515, 64));
      if (logoBytes != null) {
        gr.drawImage(sf.PdfBitmap(logoBytes), const Rect.fromLTWH(12, 12, 40, 40));
      }
      gr.drawString(businessName, sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 16, style: sf.PdfFontStyle.bold),
          brush: sf.PdfBrushes.white, bounds: Rect.fromLTWH(logoBytes != null ? 62 : 16, 12, 300, 22));
      if (address.trim().isNotEmpty) {
        gr.drawString(address.trim(), regular, brush: sf.PdfBrushes.white, bounds: Rect.fromLTWH(logoBytes != null ? 62 : 16, 36, 320, 18));
      }
      gr.drawString('CATALOG', bold, brush: sf.PdfBrushes.white, bounds: const Rect.fromLTWH(400, 22, 100, 20), format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.right));
    }

    drawHeader(g);

    for (int i = 0; i < products.length; i++) {
      final idxOnPage = i % 6;
      if (i > 0 && idxOnPage == 0) {
        page = doc.pages.add();
        g = page.graphics;
        drawHeader(g);
      }
      final col = idxOnPage % 2;
      final row = idxOnPage ~/ 2;
      final x = col * 262.0;
      final y = 76.0 + row * 210.0;

      g.drawRectangle(brush: sf.PdfBrushes.white, pen: sf.PdfPen(accent, width: 1.2), bounds: Rect.fromLTWH(x, y, 250, 198));
      final imgPath = products[i]['imagePath'] as String?;
      if (imgPath != null && imgPath.isNotEmpty && await File(imgPath).exists()) {
        final imgBytes = await File(imgPath).readAsBytes();
        g.drawImage(sf.PdfBitmap(imgBytes), Rect.fromLTWH(x + 8, y + 8, 234, 90));
      }
      g.drawLine(sf.PdfPen(sf.PdfColor(230, 230, 230)), Offset(x + 8, y + 102), Offset(x + 242, y + 102));
      final pName = products[i]['name'].toString();
      final pPrice = products[i]['price'].toString();
      final pDesc = products[i]['desc']?.toString() ?? '';
      g.drawString(pName, bold, bounds: Rect.fromLTWH(x + 8, y + 108, 145, 18));
      g.drawRectangle(brush: sf.PdfSolidBrush(accent), bounds: Rect.fromLTWH(x + 158, y + 106, 84, 18));
      g.drawString('INR $pPrice', regular,
          brush: sf.PdfBrushes.white,
          bounds: Rect.fromLTWH(x + 158, y + 108, 84, 16),
          format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.center));
      g.drawString(pDesc, regular, bounds: Rect.fromLTWH(x + 8, y + 132, 234, 30));

      final cleanWa = whatsappNumber.replaceAll(RegExp(r'[^0-9]'), '');
      if (cleanWa.isNotEmpty) {
        final waRect = Rect.fromLTWH(x + 8, y + 168, 234, 22);
        g.drawRectangle(brush: sf.PdfSolidBrush(sf.PdfColor(22, 163, 74)), bounds: waRect);
        g.drawString('Order on WhatsApp', regular,
            brush: sf.PdfBrushes.white,
            bounds: Rect.fromLTWH(x + 8, y + 172, 234, 16),
            format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.center));
        final msg = Uri.encodeComponent('Hi, I want to order $pName (INR $pPrice)');
        page.annotations.add(sf.PdfUriAnnotation(bounds: waRect, uri: 'https://wa.me/$cleanWa?text=$msg'));
      }
    }

    final footerBtns = <(String, String, sf.PdfColor)>[
      if (instagramUrl.trim().isNotEmpty) ('Instagram', instagramUrl.trim(), sf.PdfColor(219, 39, 119)),
      if (facebookUrl.trim().isNotEmpty) ('Facebook', facebookUrl.trim(), sf.PdfColor(24, 119, 242)),
      if (mapUrl.trim().isNotEmpty) ('View Map / Location', mapUrl.trim(), sf.PdfColor(220, 38, 38)),
    ];
    for (int i = 0; i < footerBtns.length; i++) {
      final bx = i * 172.0;
      final rect = Rect.fromLTWH(bx, 718, 162, 26);
      g.drawRectangle(brush: sf.PdfSolidBrush(footerBtns[i].$3), bounds: rect);
      g.drawString(footerBtns[i].$1, regular,
          brush: sf.PdfBrushes.white,
          bounds: Rect.fromLTWH(bx, 724, 162, 16),
          format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.center));
      page.annotations.add(sf.PdfUriAnnotation(bounds: rect, uri: footerBtns[i].$2));
    }

    final bytes = await doc.save();
    doc.dispose();
    return _saveTemp(bytes, 'catalog.pdf');
  }

  static Future<File> generateUpiPosterPdf({
    required String businessName,
    required String upiId,
    required String phone,
    String amount = '',
    String theme = 'Indigo',
    String whatsappUrl = '',
    String instagramUrl = '',
    String facebookUrl = '',
    Uint8List? logoBytes,
  }) async {
    final doc = sf.PdfDocument();
    final page = doc.pages.add();
    final g = page.graphics;

    final themes = <String, sf.PdfColor>{
      'GPay Classic': sf.PdfColor(66, 133, 244),
      'Indigo': sf.PdfColor(79, 70, 229),
      'Emerald': sf.PdfColor(5, 150, 105),
      'Royal Blue': sf.PdfColor(30, 58, 138),
      'Crimson': sf.PdfColor(185, 28, 28),
      'Dark Slate': sf.PdfColor(15, 23, 42),
    };
    final accent = themes[theme] ?? themes['GPay Classic']!;
    final bold = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 18, style: sf.PdfFontStyle.bold);
    final regular = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 12);

    // Outer colored standee background + crisp white card
    g.drawRectangle(brush: sf.PdfSolidBrush(accent), bounds: const Rect.fromLTWH(0, 0, 515, 760));
    g.drawRectangle(brush: sf.PdfBrushes.white, bounds: const Rect.fromLTWH(20, 20, 475, 680));
    if (theme == 'GPay Classic') {
      if (logoBytes != null) {
        g.drawImage(sf.PdfBitmap(logoBytes), const Rect.fromLTWH(230, 36, 54, 54));
      }
      g.drawString(businessName, bold, bounds: const Rect.fromLTWH(40, 100, 435, 26), format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.center));
      g.drawString('ACCEPTED HERE  •  SCAN & PAY', regular, bounds: const Rect.fromLTWH(40, 128, 435, 20), format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.center));
    } else {
      g.drawRectangle(brush: sf.PdfSolidBrush(accent), bounds: const Rect.fromLTWH(20, 20, 475, 95));
      if (logoBytes != null) {
        g.drawImage(sf.PdfBitmap(logoBytes), const Rect.fromLTWH(36, 40, 54, 54));
      }
      g.drawString(businessName, bold, brush: sf.PdfBrushes.white, bounds: Rect.fromLTWH(logoBytes != null ? 104 : 40, 42, 380, 26));
      g.drawString('SCAN & PAY (GPay • PhonePe • Paytm • BHIM)', regular,
          brush: sf.PdfBrushes.white, bounds: Rect.fromLTWH(logoBytes != null ? 104 : 40, 72, 380, 20));
    }

    final encodedPn = Uri.encodeComponent(businessName);
    final amtParam = amount.trim().isNotEmpty ? '&am=${amount.trim()}' : '';
    final upiUri = 'upi://pay?pa=${upiId.trim()}&pn=$encodedPn$amtParam&cu=INR';

    final qrPainter = QrPainter(data: upiUri, version: QrVersions.auto, gapless: true);
    final qrData = await qrPainter.toImageData(320);
    if (qrData != null) {
      g.drawRectangle(pen: sf.PdfPen(accent, width: 2), bounds: const Rect.fromLTWH(127, 165, 260, 260));
      g.drawImage(sf.PdfBitmap(qrData.buffer.asUint8List()), const Rect.fromLTWH(137, 175, 240, 240));
    }

    g.drawString(
      'UPI ID: ${upiId.trim()}${amount.trim().isNotEmpty ? "\nAmount: INR ${amount.trim()}" : ""}${phone.trim().isNotEmpty ? "\nPhone: ${phone.trim()}" : ""}',
      sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 13, style: sf.PdfFontStyle.bold),
      bounds: const Rect.fromLTWH(40, 440, 435, 70),
      format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.center),
    );

    final links = <(String, String)>[
      if (whatsappUrl.trim().isNotEmpty) ('WhatsApp', whatsappUrl.trim()),
      if (instagramUrl.trim().isNotEmpty) ('Instagram', instagramUrl.trim()),
      if (facebookUrl.trim().isNotEmpty) ('Facebook', facebookUrl.trim()),
    ];
    for (int i = 0; i < links.length; i++) {
      final lx = 40.0 + (i * 150.0);
      final rect = Rect.fromLTWH(lx, 530, 135, 30);
      g.drawRectangle(brush: sf.PdfSolidBrush(accent), bounds: rect);
      g.drawString(links[i].$1, regular,
          brush: sf.PdfBrushes.white,
          bounds: Rect.fromLTWH(lx, 538, 135, 18),
          format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.center));
      page.annotations.add(sf.PdfUriAnnotation(bounds: rect, uri: links[i].$2));
    }
    g.drawString(
      'GPay  •  PhonePe  •  Paytm  •  BHIM  •  UPI',
      sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 11, style: sf.PdfFontStyle.bold),
      bounds: const Rect.fromLTWH(40, 650, 435, 20),
      format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.center),
    );

    // 4-Color Google / UPI Bottom Bar
    g.drawRectangle(brush: sf.PdfSolidBrush(sf.PdfColor(234, 67, 53)), bounds: const Rect.fromLTWH(20, 688, 119, 12));
    g.drawRectangle(brush: sf.PdfSolidBrush(sf.PdfColor(251, 188, 5)), bounds: const Rect.fromLTWH(139, 688, 119, 12));
    g.drawRectangle(brush: sf.PdfSolidBrush(sf.PdfColor(52, 168, 83)), bounds: const Rect.fromLTWH(258, 688, 119, 12));
    g.drawRectangle(brush: sf.PdfSolidBrush(sf.PdfColor(66, 133, 244)), bounds: const Rect.fromLTWH(377, 688, 118, 12));

    final bytes = await doc.save();
    doc.dispose();
    return _saveTemp(bytes, 'upi_pay_qr.pdf');
  }

  static Future<File> generateGoogleReviewPosterPdf({
    required String businessName,
    required String reviewUrl,
    String theme = 'Indigo',
    Uint8List? logoBytes,
  }) async {
    final doc = sf.PdfDocument();
    final page = doc.pages.add();
    final g = page.graphics;

    final isBlack = theme == 'Google Black';
    final isWhite = theme == 'Google White';
    final themes = <String, sf.PdfColor>{
      'Google White': sf.PdfColor(66, 133, 244),
      'Google Black': sf.PdfColor(17, 24, 39),
      'Indigo': sf.PdfColor(79, 70, 229),
      'Emerald': sf.PdfColor(5, 150, 105),
      'Royal Blue': sf.PdfColor(30, 58, 138),
      'Crimson': sf.PdfColor(185, 28, 28),
    };
    final accent = themes[theme] ?? themes['Google White']!;
    final bold = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 20, style: sf.PdfFontStyle.bold);
    final regular = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 12);

    if (isBlack) {
      g.drawRectangle(brush: sf.PdfSolidBrush(sf.PdfColor(17, 24, 39)), bounds: const Rect.fromLTWH(20, 20, 475, 680));
    } else {
      g.drawRectangle(pen: sf.PdfPen(sf.PdfColor(220, 220, 220), width: 1.5), bounds: const Rect.fromLTWH(20, 20, 475, 680));
    }

    final textCol = isBlack ? sf.PdfBrushes.white : sf.PdfBrushes.black;
    if (isBlack || isWhite) {
      if (logoBytes != null) {
        g.drawImage(sf.PdfBitmap(logoBytes), const Rect.fromLTWH(230, 36, 54, 54));
      }
      g.drawString(businessName, bold, brush: textCol, bounds: const Rect.fromLTWH(40, 100, 435, 28), format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.center));
      g.drawString('REVIEW US ON GOOGLE', regular, brush: sf.PdfSolidBrush(sf.PdfColor(251, 188, 5)), bounds: const Rect.fromLTWH(40, 130, 435, 20), format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.center));
    } else {
      g.drawRectangle(brush: sf.PdfSolidBrush(accent), bounds: const Rect.fromLTWH(20, 20, 475, 95));
      if (logoBytes != null) {
        g.drawImage(sf.PdfBitmap(logoBytes), const Rect.fromLTWH(36, 40, 54, 54));
      }
      g.drawString(businessName, bold, brush: sf.PdfBrushes.white, bounds: Rect.fromLTWH(logoBytes != null ? 104 : 40, 42, 380, 28));
      g.drawString('LOVED OUR SERVICE? RATE US ON GOOGLE!', regular,
          brush: sf.PdfBrushes.white, bounds: Rect.fromLTWH(logoBytes != null ? 104 : 40, 74, 380, 20));
    }

    final qrPainter = QrPainter(data: reviewUrl.trim(), version: QrVersions.auto, gapless: true);
    final qrData = await qrPainter.toImageData(320);
    if (qrData != null) {
      g.drawRectangle(brush: sf.PdfBrushes.white, pen: sf.PdfPen(accent, width: 2), bounds: const Rect.fromLTWH(127, 165, 260, 260));
      g.drawImage(sf.PdfBitmap(qrData.buffer.asUint8List()), const Rect.fromLTWH(137, 175, 240, 240));
    }

    g.drawString(
      'TAP / SCAN QR  •  5-STAR GOOGLE REVIEW',
      sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 13, style: sf.PdfFontStyle.bold),
      brush: textCol,
      bounds: const Rect.fromLTWH(40, 445, 435, 30),
      format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.center),
    );

    final btnRect = const Rect.fromLTWH(157, 490, 200, 34);
    g.drawRectangle(brush: sf.PdfSolidBrush(sf.PdfColor(66, 133, 244)), bounds: btnRect);
    g.drawString('Leave a Google Review', regular,
        brush: sf.PdfBrushes.white,
        bounds: const Rect.fromLTWH(157, 500, 200, 18),
        format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.center));
    page.annotations.add(sf.PdfUriAnnotation(bounds: btnRect, uri: reviewUrl.trim()));

    // 4-Color Google Bottom Bar
    g.drawRectangle(brush: sf.PdfSolidBrush(sf.PdfColor(234, 67, 53)), bounds: const Rect.fromLTWH(20, 688, 119, 12));
    g.drawRectangle(brush: sf.PdfSolidBrush(sf.PdfColor(251, 188, 5)), bounds: const Rect.fromLTWH(139, 688, 119, 12));
    g.drawRectangle(brush: sf.PdfSolidBrush(sf.PdfColor(52, 168, 83)), bounds: const Rect.fromLTWH(258, 688, 119, 12));
    g.drawRectangle(brush: sf.PdfSolidBrush(sf.PdfColor(66, 133, 244)), bounds: const Rect.fromLTWH(377, 688, 118, 12));

    final bytes = await doc.save();
    doc.dispose();
    return _saveTemp(bytes, 'google_review_qr.pdf');
  }

  static Future<File> generateBeforeAfterPdf({
    required String companyName,
    required String customerName,
    required List<String> beforePaths,
    required List<String> afterPaths,
    String notes = '',
  }) async {
    final doc = sf.PdfDocument();
    final accent = sf.PdfColor(2, 132, 199);
    final bold = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 14, style: sf.PdfFontStyle.bold);
    final regular = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 11);
    final now = DateTime.now();
    final dateStr = '${now.toIso8601String().split('T').first} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

    final count = beforePaths.length > afterPaths.length ? beforePaths.length : afterPaths.length;
    for (int i = 0; i < count; i++) {
      final page = doc.pages.add();
      final g = page.graphics;
      g.drawRectangle(brush: sf.PdfSolidBrush(accent), bounds: const Rect.fromLTWH(0, 0, 515, 65));
      g.drawString(companyName, bold, brush: sf.PdfBrushes.white, bounds: const Rect.fromLTWH(16, 12, 480, 22));
      g.drawString('BEFORE & AFTER WORK REPORT (${i + 1}/$count)', regular, brush: sf.PdfBrushes.white, bounds: const Rect.fromLTWH(16, 38, 350, 18));
      g.drawString('Customer / Site: $customerName   |   Date: $dateStr', regular, bounds: const Rect.fromLTWH(0, 78, 515, 20));

      if (i < beforePaths.length) {
        g.drawRectangle(brush: sf.PdfSolidBrush(sf.PdfColor(185, 28, 28)), bounds: const Rect.fromLTWH(0, 108, 248, 24));
        g.drawString('BEFORE', regular, brush: sf.PdfBrushes.white, bounds: const Rect.fromLTWH(0, 113, 248, 18), format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.center));
        g.drawImage(sf.PdfBitmap(await File(beforePaths[i]).readAsBytes()), const Rect.fromLTWH(0, 136, 248, 260));
      }
      if (i < afterPaths.length) {
        g.drawRectangle(brush: sf.PdfSolidBrush(sf.PdfColor(22, 163, 74)), bounds: const Rect.fromLTWH(267, 108, 248, 24));
        g.drawString('AFTER', regular, brush: sf.PdfBrushes.white, bounds: const Rect.fromLTWH(267, 113, 248, 18), format: sf.PdfStringFormat(alignment: sf.PdfTextAlignment.center));
        g.drawImage(sf.PdfBitmap(await File(afterPaths[i]).readAsBytes()), const Rect.fromLTWH(267, 136, 248, 260));
      }
      if (i == 0 && notes.trim().isNotEmpty) {
        g.drawString('Notes: ${notes.trim()}', regular, bounds: const Rect.fromLTWH(0, 415, 515, 60));
      }
    }

    final bytes = await doc.save();
    doc.dispose();
    return _saveTemp(bytes, 'before_after_report.pdf');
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

  Future<void> _showMarkSheet() async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('Mark Document', style: TextStyle(fontWeight: FontWeight.bold))),
            ListTile(
              leading: const Icon(Icons.draw_rounded, color: Colors.indigo),
              title: const Text('Add Signature'),
              onTap: () => Navigator.pop(ctx, 'sign'),
            ),
            ListTile(
              leading: const Icon(Icons.edit_rounded, color: Colors.teal),
              title: const Text('Add Annotation'),
              onTap: () => Navigator.pop(ctx, 'annotate'),
            ),
            ListTile(
              leading: const Icon(Icons.branding_watermark_rounded, color: Colors.pink),
              title: const Text('Add Watermark'),
              onTap: () => Navigator.pop(ctx, 'watermark'),
            ),
            ListTile(
              leading: const Icon(Icons.highlight_rounded, color: Colors.amber),
              title: const Text('Highlight Text'),
              onTap: () => Navigator.pop(ctx, 'highlight'),
            ),
          ],
        ),
      ),
    );
    if (action == null || !mounted) return;

    if (action == 'highlight') {
      final ctrl = TextEditingController();
      final query = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Highlight Text in PDF'),
          content: TextField(controller: ctrl, decoration: const InputDecoration(labelText: 'Word or Phrase to Highlight')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Highlight')),
          ],
        ),
      );
      if (query != null && query.isNotEmpty) {
        final updated = await LocalPdfService.highlightText(widget.filePath, query);
        if (mounted) {
          Navigator.pushReplacement(
            context,
            MaterialPageRoute(builder: (_) => PdfViewerScreen(filePath: updated.path, title: widget.title)),
          );
        }
      }
      return;
    }

    // Let user tap anywhere on the PDF to choose placement
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Tap anywhere on the PDF to place it (or wait for default).'), duration: Duration(seconds: 2)),
    );

    File? updated;
    if (action == 'sign') {
      final sig = await showDialog<Uint8List>(context: context, builder: (_) => const _SignaturePadDialog());
      if (sig != null) updated = await LocalPdfService.signWithImage(widget.filePath, sig);
    } else if (action == 'annotate') {
      final ctrl = TextEditingController();
      final note = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Add Annotation'),
          content: TextField(controller: ctrl, decoration: const InputDecoration(labelText: 'Note / Comment')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Add')),
          ],
        ),
      );
      if (note != null && note.isNotEmpty) {
        updated = await LocalPdfService.watermark(widget.filePath, text: note);
      }
    } else if (action == 'watermark') {
      final ctrl = TextEditingController(text: 'CONFIDENTIAL');
      final wm = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Add Watermark'),
          content: TextField(controller: ctrl, decoration: const InputDecoration(labelText: 'Watermark Text')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Apply')),
          ],
        ),
      );
      if (wm != null && wm.isNotEmpty) {
        updated = await LocalPdfService.watermark(widget.filePath, text: wm);
      }
    }

    if (updated != null && mounted) {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (_) => PdfViewerScreen(filePath: updated!.path, title: widget.title)),
      );
    }
  }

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
            icon: const Icon(Icons.edit_note_rounded),
            tooltip: 'Mark (Sign / Annotate / Watermark)',
            onPressed: _showMarkSheet,
          ),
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
          linkHandlerParams: PdfLinkHandlerParams(
            onLinkTap: (link) async {
              if (link.url != null) {
                await launchUrl(link.url!, mode: LaunchMode.externalApplication);
              }
            },
          ),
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
      // Multi-page batch camera scan with Interactive Crop & Rotate
      final captured = <String>[];
      while (true) {
        final photo = await ImagePicker().pickImage(source: ImageSource.camera, imageQuality: 90);
        if (photo == null) break;
        if (!mounted) break;
        final editedPath = await Navigator.push<String>(
          context,
          MaterialPageRoute(builder: (_) => ImageCropScreen(imagePath: photo.path)),
        );
        if (editedPath != null) captured.add(editedPath);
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
        const SizedBox(height: 10),
        Row(
          children: [
            _QuickActionChip(
              icon: Icons.request_quote_rounded,
              label: 'Invoice',
              color: Colors.green.shade700,
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const InvoiceGeneratorScreen())),
            ),
            const SizedBox(width: 10),
            _QuickActionChip(
              icon: Icons.storefront_rounded,
              label: 'Catalog',
              color: Colors.deepOrange,
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const CatalogScreen())),
            ),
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

  Future<void> _runBeforeAfterTool() async {
    final profile = await LocalPdfService.loadBusinessProfile();
    if (!mounted) return;
    final compCtrl = TextEditingController(text: profile['companyName'] ?? 'My Company');
    final custCtrl = TextEditingController();
    final notesCtrl = TextEditingController();
    List<String> beforePaths = [];
    List<String> afterPaths = [];

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Before & After Report'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(controller: compCtrl, decoration: const InputDecoration(labelText: 'Company Name')),
                TextField(controller: custCtrl, decoration: const InputDecoration(labelText: 'Customer / Site Name')),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () async {
                    final res = await FilePicker.platform.pickFiles(type: FileType.image, allowMultiple: true);
                    final paths = res?.paths.whereType<String>().toList() ?? [];
                    if (paths.isNotEmpty) setS(() => beforePaths = paths);
                  },
                  icon: const Icon(Icons.photo),
                  label: Text(beforePaths.isEmpty ? 'Pick BEFORE Photos' : '${beforePaths.length} BEFORE Selected'),
                ),
                OutlinedButton.icon(
                  onPressed: () async {
                    final res = await FilePicker.platform.pickFiles(type: FileType.image, allowMultiple: true);
                    final paths = res?.paths.whereType<String>().toList() ?? [];
                    if (paths.isNotEmpty) setS(() => afterPaths = paths);
                  },
                  icon: const Icon(Icons.photo_library),
                  label: Text(afterPaths.isEmpty ? 'Pick AFTER Photos' : '${afterPaths.length} AFTER Selected'),
                ),
                TextField(controller: notesCtrl, decoration: const InputDecoration(labelText: 'Work Notes (Optional)')),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: (beforePaths.isNotEmpty && afterPaths.isNotEmpty) ? () => Navigator.pop(ctx, true) : null,
              child: const Text('Generate PDF'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || beforePaths.isEmpty || afterPaths.isEmpty) return;
    final out = await LocalPdfService.generateBeforeAfterPdf(
      companyName: compCtrl.text.trim(),
      customerName: custCtrl.text.trim().isEmpty ? 'Customer' : custCtrl.text.trim(),
      beforePaths: beforePaths,
      afterPaths: afterPaths,
      notes: notesCtrl.text.trim(),
    );
    if (mounted) _showResultSheet(out, 'before_after_report.pdf');
  }

  Future<void> _runGoogleReviewTool() async {
    final profile = await LocalPdfService.loadBusinessProfile();
    if (!mounted) return;
    final bizCtrl = TextEditingController(text: profile['companyName'] ?? 'My Business');
    final urlCtrl = TextEditingController(text: 'https://g.page/r/');
    String theme = 'GPay Classic';
    Uint8List? logoBytes;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Google Review QR Poster'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  value: theme,
                  decoration: const InputDecoration(labelText: 'Poster Color Theme'),
                  items: ['GPay Classic', 'Indigo', 'Emerald', 'Royal Blue', 'Crimson', 'Dark Slate']
                      .map((t) => DropdownMenuItem(value: t, child: Text(t)))
                      .toList(),
                  onChanged: (v) => setS(() => theme = v ?? 'GPay Classic'),
                ),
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
                  label: Text(logoBytes == null ? 'Pick Brand Logo (Optional)' : 'Logo Selected'),
                ),
                TextField(controller: bizCtrl, decoration: const InputDecoration(labelText: 'Business Name')),
                TextField(controller: urlCtrl, decoration: const InputDecoration(labelText: 'Google Review Link')),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, urlCtrl.text.trim().isNotEmpty),
              child: const Text('Generate PDF'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || urlCtrl.text.trim().isEmpty) return;
    final out = await LocalPdfService.generateGoogleReviewPosterPdf(
      businessName: bizCtrl.text.trim(),
      reviewUrl: urlCtrl.text.trim(),
      theme: theme,
      logoBytes: logoBytes,
    );
    if (mounted) _showResultSheet(out, 'google_review_qr.pdf');
  }

  Future<void> _runUpiPosterTool() async {
    final profile = await LocalPdfService.loadBusinessProfile();
    if (!mounted) return;
    final bizCtrl = TextEditingController(text: profile['companyName'] ?? 'My Business');
    final upiCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    final amtCtrl = TextEditingController();
    final waCtrl = TextEditingController();
    final igCtrl = TextEditingController();
    final fbCtrl = TextEditingController();
    String theme = 'GPay Classic';
    Uint8List? logoBytes;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('UPI Scan & Pay Poster'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  value: theme,
                  decoration: const InputDecoration(labelText: 'Poster Color Theme'),
                  items: ['GPay Classic', 'Indigo', 'Emerald', 'Royal Blue', 'Crimson', 'Dark Slate']
                      .map((t) => DropdownMenuItem(value: t, child: Text(t)))
                      .toList(),
                  onChanged: (v) => setS(() => theme = v ?? 'GPay Classic'),
                ),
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
                  label: Text(logoBytes == null ? 'Pick Brand Logo (Optional)' : 'Logo Selected'),
                ),
                TextField(controller: bizCtrl, decoration: const InputDecoration(labelText: 'Business Name')),
                TextField(controller: upiCtrl, decoration: const InputDecoration(labelText: 'UPI ID', hintText: 'name@okicici')),
                TextField(controller: amtCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Amount (Optional)')),
                TextField(controller: phoneCtrl, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'Phone (Optional)')),
                TextField(controller: waCtrl, decoration: const InputDecoration(labelText: 'WhatsApp Link (Optional)')),
                TextField(controller: igCtrl, decoration: const InputDecoration(labelText: 'Instagram Link (Optional)')),
                TextField(controller: fbCtrl, decoration: const InputDecoration(labelText: 'Facebook Link (Optional)')),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, upiCtrl.text.trim().isNotEmpty),
              child: const Text('Generate PDF'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || upiCtrl.text.trim().isEmpty) return;
    final out = await LocalPdfService.generateUpiPosterPdf(
      businessName: bizCtrl.text.trim(),
      upiId: upiCtrl.text.trim(),
      phone: phoneCtrl.text.trim(),
      amount: amtCtrl.text.trim(),
      theme: theme,
      whatsappUrl: waCtrl.text.trim(),
      instagramUrl: igCtrl.text.trim(),
      facebookUrl: fbCtrl.text.trim(),
      logoBytes: logoBytes,
    );
    if (mounted) _showResultSheet(out, 'upi_pay_qr.pdf');
  }

  Future<void> _runBusinessCardTool() async {
    final profile = await LocalPdfService.loadBusinessProfile();
    if (!mounted) return;
    final nameCtrl = TextEditingController();
    final bizCtrl = TextEditingController(text: profile['companyName'] ?? 'My Business');
    final phoneCtrl = TextEditingController();
    final emailCtrl = TextEditingController();
    final webCtrl = TextEditingController(text: 'https://wa.me/91');
    String selectedTheme = 'Dark Slate';
    String selectedQrType = 'WhatsApp';
    Uint8List? logoBytes;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Digital Business Card'),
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
                  label: Text(logoBytes == null ? 'Pick Logo (Optional)' : 'Logo Selected'),
                ),
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Your Name')),
                TextField(controller: bizCtrl, decoration: const InputDecoration(labelText: 'Business Name')),
                TextField(controller: phoneCtrl, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'Phone')),
                TextField(controller: emailCtrl, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'Email')),
                DropdownButtonFormField<String>(
                  value: selectedTheme,
                  decoration: const InputDecoration(labelText: 'Card Color Theme'),
                  items: ['Dark Slate', 'Royal Blue', 'Emerald', 'Burgundy', 'Classic White']
                      .map((t) => DropdownMenuItem(value: t, child: Text(t)))
                      .toList(),
                  onChanged: (v) => setS(() => selectedTheme = v ?? 'Dark Slate'),
                ),
                DropdownButtonFormField<String>(
                  value: selectedQrType,
                  decoration: const InputDecoration(labelText: 'QR Code For'),
                  items: ['WhatsApp', 'Website', 'Phone', 'UPI Payment']
                      .map((q) => DropdownMenuItem(value: q, child: Text(q)))
                      .toList(),
                  onChanged: (v) => setS(() => selectedQrType = v ?? 'WhatsApp'),
                ),
                TextField(controller: webCtrl, decoration: InputDecoration(labelText: '$selectedQrType Link / Value')),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Generate Card')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    final out = await LocalPdfService.generateBusinessCardPdf(
      name: nameCtrl.text.trim().isEmpty ? 'Your Name' : nameCtrl.text.trim(),
      businessName: bizCtrl.text.trim(),
      phone: phoneCtrl.text.trim(),
      email: emailCtrl.text.trim(),
      websiteOrWhatsapp: webCtrl.text.trim(),
      theme: selectedTheme,
      qrType: selectedQrType,
      logoBytes: logoBytes,
    );
    if (mounted) _showResultSheet(out, 'business_card.pdf');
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
                        Expanded(child: Text(e.value.$1)),
                        ActionChip(
                          label: Text(
                            e.value.$2 ? 'DONE' : 'PENDING',
                            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.white),
                          ),
                          backgroundColor: e.value.$2 ? Colors.green : Colors.orange,
                          onPressed: () => setS(() => steps[e.key] = (e.value.$1, !e.value.$2)),
                        ),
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
        'Organize PDFs',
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
        'Edit & Security',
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
        'Business & Smart Tools',
        [
          ('OCR Scan', Icons.document_scanner_outlined, Colors.indigo, _runOcrTool),
          ('QR / Barcode', Icons.qr_code_scanner_rounded, Colors.black87, _runQrScanTool),
          ('Service Checklist', Icons.fact_check_rounded, Colors.lightBlue, _runChecklistTool),
          ('Business Card', Icons.contact_mail_rounded, Colors.deepPurple, _runBusinessCardTool),
          ('PDF Catalog', Icons.storefront_rounded, Colors.deepOrange, () {
            Navigator.push(context, MaterialPageRoute(builder: (_) => const CatalogScreen()));
          }),
          ('GPay / UPI QR', Icons.qr_code_2_rounded, Colors.green.shade700, _runUpiPosterTool),
          ('Google Review', Icons.star_rate_rounded, Colors.amber.shade700, _runGoogleReviewTool),
          ('Before & After', Icons.compare_arrows_rounded, Colors.cyan.shade700, _runBeforeAfterTool),
          ('Invoice Maker', Icons.request_quote_rounded, Colors.green.shade800, () {
            Navigator.push(context, MaterialPageRoute(builder: (_) => const InvoiceGeneratorScreen()));
          }),
          ('Receipt Scan', Icons.receipt_long_rounded, Colors.teal, _runReceiptTool),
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
                    crossAxisCount: 3,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                    childAspectRatio: 1.0,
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
                              radius: 20,
                              child: Icon(icon, size: 22, color: color),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              label,
                              textAlign: TextAlign.center,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                            ),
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

class ImageCropScreen extends StatefulWidget {
  final String imagePath;
  const ImageCropScreen({super.key, required this.imagePath});

  @override
  State<ImageCropScreen> createState() => _ImageCropScreenState();
}

class _ImageCropScreenState extends State<ImageCropScreen> {
  final GlobalKey _repaintKey = GlobalKey();
  final TransformationController _transformCtrl = TransformationController();
  int _quarterTurns = 0;
  bool _saving = false;

  @override
  void dispose() {
    _transformCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveAndNext() async {
    setState(() => _saving = true);
    try {
      final boundary = _repaintKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) {
        if (mounted) Navigator.pop(context, widget.imagePath);
        return;
      }
      final image = await boundary.toImage(pixelRatio: 2.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = await getTemporaryDirectory();
      final out = File('${dir.path}/cropped_${DateTime.now().millisecondsSinceEpoch}.png');
      await out.writeAsBytes(byteData!.buffer.asUint8List(), flush: true);
      if (mounted) Navigator.pop(context, out.path);
    } catch (_) {
      if (mounted) Navigator.pop(context, widget.imagePath);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text('Crop & Rotate'),
      ),
      body: Center(
        child: RepaintBoundary(
          key: _repaintKey,
          child: InteractiveViewer(
            transformationController: _transformCtrl,
            minScale: 0.8,
            maxScale: 4.0,
            child: RotatedBox(
              quarterTurns: _quarterTurns,
              child: Image.file(File(widget.imagePath), fit: BoxFit.contain),
            ),
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Container(
          color: const Color(0xFF111827),
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              TextButton.icon(
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.arrow_back, color: Colors.white),
                label: const Text('Back', style: TextStyle(color: Colors.white)),
              ),
              TextButton.icon(
                onPressed: () => setState(() => _quarterTurns = (_quarterTurns - 1) % 4),
                icon: const Icon(Icons.rotate_left, color: Colors.white),
                label: const Text('Left', style: TextStyle(color: Colors.white)),
              ),
              TextButton.icon(
                onPressed: () => setState(() => _quarterTurns = (_quarterTurns + 1) % 4),
                icon: const Icon(Icons.rotate_right, color: Colors.white),
                label: const Text('Right', style: TextStyle(color: Colors.white)),
              ),
              TextButton.icon(
                onPressed: () => setState(() {
                  _quarterTurns = 0;
                  _transformCtrl.value = Matrix4.identity();
                }),
                icon: const Icon(Icons.fit_screen, color: Colors.white),
                label: const Text('All', style: TextStyle(color: Colors.white)),
              ),
              FilledButton.icon(
                onPressed: _saving ? null : _saveAndNext,
                icon: const Icon(Icons.arrow_forward),
                label: const Text('Next'),
              ),
            ],
          ),
        ),
      ),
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
        TextButton(
          onPressed: () async {
            final res = await FilePicker.platform.pickFiles(type: FileType.image);
            final path = res?.files.single.path;
            if (path != null && context.mounted) {
              final bytes = await File(path).readAsBytes();
              if (context.mounted) Navigator.pop(context, bytes);
            }
          },
          child: const Text('Import'),
        ),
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

class CatalogScreen extends StatefulWidget {
  const CatalogScreen({super.key});

  @override
  State<CatalogScreen> createState() => _CatalogScreenState();
}

class _CatalogScreenState extends State<CatalogScreen> {
  final _bizCtrl = TextEditingController(text: 'My Store');
  final _waCtrl = TextEditingController(text: '91');
  final _igCtrl = TextEditingController();
  final _fbCtrl = TextEditingController();
  final _addrCtrl = TextEditingController();
  final _mapCtrl = TextEditingController();
  String? _editingId;
  String _selectedTheme = 'Indigo';
  Uint8List? _logoBytes;
  List<Map<String, dynamic>> _products = [];
  List<Map<String, dynamic>> _drafts = [];

  @override
  void initState() {
    super.initState();
    _loadDrafts();
  }

  Future<void> _loadDrafts() async {
    final list = await LocalPdfService.loadCatalogs();
    if (mounted) setState(() => _drafts = list);
  }

  Future<void> _addProductDialog() async {
    final nameCtrl = TextEditingController();
    final priceCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    String? imgPath;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Add Product'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                OutlinedButton.icon(
                  onPressed: () async {
                    final res = await FilePicker.platform.pickFiles(type: FileType.image);
                    final p = res?.files.single.path;
                    if (p != null) setS(() => imgPath = p);
                  },
                  icon: const Icon(Icons.image),
                  label: Text(imgPath == null ? 'Pick Product Photo' : 'Photo Selected'),
                ),
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'Product Name')),
                TextField(controller: priceCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Price (INR)')),
                TextField(controller: descCtrl, decoration: const InputDecoration(labelText: 'Short Description')),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add')),
          ],
        ),
      ),
    );
    if (ok == true && nameCtrl.text.trim().isNotEmpty) {
      setState(() {
        _products.add({
          'name': nameCtrl.text.trim(),
          'price': priceCtrl.text.trim().isEmpty ? '0' : priceCtrl.text.trim(),
          'desc': descCtrl.text.trim(),
          'imagePath': imgPath ?? '',
        });
      });
    }
  }

  Future<void> _saveDraft({bool generate = false}) async {
    final data = <String, dynamic>{
      'id': _editingId ?? DateTime.now().millisecondsSinceEpoch.toString(),
      'businessName': _bizCtrl.text.trim(),
      'wa': _waCtrl.text.trim(),
      'ig': _igCtrl.text.trim(),
      'fb': _fbCtrl.text.trim(),
      'products': List<Map<String, dynamic>>.from(_products),
    };
    final list = await LocalPdfService.loadCatalogs();
    final idx = list.indexWhere((e) => e['id'] == data['id']);
    if (idx >= 0) {
      list[idx] = data;
    } else {
      list.insert(0, data);
    }
    await LocalPdfService.saveCatalogs(list);
    await _loadDrafts();

    if (!generate) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Catalog draft saved!')));
      return;
    }
    final pdf = await LocalPdfService.generateCatalogPdf(
      businessName: _bizCtrl.text.trim(),
      whatsappNumber: _waCtrl.text.trim(),
      instagramUrl: _igCtrl.text.trim(),
      facebookUrl: _fbCtrl.text.trim(),
      address: _addrCtrl.text.trim(),
      mapUrl: _mapCtrl.text.trim(),
      products: _products,
      theme: _selectedTheme,
      logoBytes: _logoBytes,
    );
    if (!mounted) return;
    Navigator.push(context, MaterialPageRoute(builder: (_) => PdfViewerScreen(filePath: pdf.path, title: 'catalog.pdf')));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Digital PDF Catalog'),
        actions: [
          IconButton(icon: const Icon(Icons.save_outlined), tooltip: 'Save Draft', onPressed: () => _saveDraft(generate: false)),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          DropdownButtonFormField<String>(
            value: _selectedTheme,
            decoration: const InputDecoration(labelText: 'Catalog Color Theme'),
            items: ['Indigo', 'Emerald', 'Crimson', 'Royal Blue', 'Dark Slate']
                .map((t) => DropdownMenuItem(value: t, child: Text(t)))
                .toList(),
            onChanged: (v) => setState(() => _selectedTheme = v ?? 'Indigo'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () async {
              final res = await FilePicker.platform.pickFiles(type: FileType.image);
              final p = res?.files.single.path;
              if (p != null) {
                final b = await File(p).readAsBytes();
                if (mounted) setState(() => _logoBytes = b);
              }
            },
            icon: const Icon(Icons.image),
            label: Text(_logoBytes == null ? 'Pick Brand Logo (Optional)' : 'Brand Logo Selected'),
          ),
          TextField(controller: _bizCtrl, decoration: const InputDecoration(labelText: 'Business / Store Name')),
          TextField(controller: _waCtrl, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'WhatsApp Number (with 91)')),
          TextField(controller: _igCtrl, decoration: const InputDecoration(labelText: 'Instagram Link (Optional)')),
          TextField(controller: _fbCtrl, decoration: const InputDecoration(labelText: 'Facebook Link (Optional)')),
          TextField(controller: _addrCtrl, decoration: const InputDecoration(labelText: 'Store Address (Optional)')),
          TextField(controller: _mapCtrl, decoration: const InputDecoration(labelText: 'Google Maps Link (Optional)')),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Products (${_products.length})', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              TextButton.icon(onPressed: _addProductDialog, icon: const Icon(Icons.add), label: const Text('Add Product')),
            ],
          ),
          ..._products.asMap().entries.map((e) => ListTile(
                title: Text(e.value['name'].toString()),
                subtitle: Text('INR ${e.value['price']}'),
                trailing: IconButton(icon: const Icon(Icons.delete_outline), onPressed: () => setState(() => _products.removeAt(e.key))),
              )),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _products.isEmpty ? null : () => _saveDraft(generate: true),
            icon: const Icon(Icons.picture_as_pdf),
            label: const Text('Save & Generate Catalog PDF'),
          ),
          if (_drafts.isNotEmpty) ...[
            const SizedBox(height: 24),
            const Text('Saved Catalog Drafts', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ..._drafts.map((d) => Card(
                  child: ListTile(
                    title: Text(d['businessName'] ?? 'Catalog'),
                    subtitle: Text('${(d['products'] as List).length} product(s)'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.edit),
                          onPressed: () => setState(() {
                            _editingId = d['id'];
                            _bizCtrl.text = d['businessName'] ?? '';
                            _waCtrl.text = d['wa'] ?? '';
                            _igCtrl.text = d['ig'] ?? '';
                            _fbCtrl.text = d['fb'] ?? '';
                            _products = List<Map<String, dynamic>>.from(d['products'] ?? []);
                          }),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () async {
                            final list = await LocalPdfService.loadCatalogs();
                            list.removeWhere((e) => e['id'] == d['id']);
                            await LocalPdfService.saveCatalogs(list);
                            await _loadDrafts();
                          },
                        ),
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

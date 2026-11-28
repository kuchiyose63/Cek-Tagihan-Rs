import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'rs_billing_engine.dart';

class RekapExportBundle {
  final List<Uint8List> jpegPages;
  final Uint8List pdfBytes;
  final String fileBaseName;

  RekapExportBundle({
    required this.jpegPages,
    required this.pdfBytes,
    required this.fileBaseName,
  });
}

class RekapExporter {
  static const int pageWidth = 1600;
  static const int pageHeight = 1130;

  static String _formatRp(int amount) {
    final isNeg = amount < 0;
    final digits = amount.abs().toString();
    final buffer = StringBuffer();
    for (int i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) {
        buffer.write('.');
      }
      buffer.write(digits[i]);
    }
    return '${isNeg ? "-Rp " : "Rp "}${buffer.toString()}';
  }

  static String _formatDateTimeNow() {
    final now = DateTime.now();
    final d = now.day.toString().padLeft(2, '0');
    final m = now.month.toString().padLeft(2, '0');
    final h = now.hour.toString().padLeft(2, '0');
    final min = now.minute.toString().padLeft(2, '0');
    return '$d/$m/${now.year} $h:$min WIB';
  }

  static String _buildFileBaseName() {
    final now = DateTime.now();
    final d = now.day.toString().padLeft(2, '0');
    final m = now.month.toString().padLeft(2, '0');
    final h = now.hour.toString().padLeft(2, '0');
    final min = now.minute.toString().padLeft(2, '0');
    return 'Rekap_FollowUp_${now.year}$m${d}_$h$min';
  }

  static TextPainter _makePainter(
    String text, {
    required double maxWidth,
    required double fontSize,
    Color color = const Color(0xFF1E293B),
    FontWeight fontWeight = FontWeight.normal,
    int? maxLines,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontSize: fontSize,
          fontWeight: fontWeight,
          height: 1.32,
        ),
      ),
      textDirection: ui.TextDirection.ltr,
      maxLines: maxLines,
    );
    tp.layout(maxWidth: maxWidth);
    return tp;
  }

  /// Merender daftar RS pilihan menjadi kumpulan halaman JPG dan 1 dokumen PDF multi-halaman
  static Future<RekapExportBundle> generateReport(
      List<ResellerSummary> items) async {
    const double margin = 44.0;
    const double tableWidth = pageWidth - (margin * 2); // 1512 px
    const double colNoW = 56.0;
    const double colRsW = 340.0;
    const double colTagihanW = 200.0;
    const double colStatusW = 250.0;
    const double colKetW =
        tableWidth - colNoW - colRsW - colTagihanW - colStatusW; // 666 px
    const double cellPadX = 12.0;
    const double cellPadY = 11.0;

    final int totalTagihan = items.fold<int>(0, (sum, rs) => sum + rs.tagihan);
    final int janjiCount = items
        .where((rs) =>
            rs.latestNote != null &&
            (rs.latestNote!.statusFollowup.toLowerCase().contains('janji') ||
                rs.latestNote!.janjiBayarDate.isNotEmpty))
        .length;
    final String printedAt = _formatDateTimeNow();

    final List<_PreparedRow> prepared = [];
    for (int i = 0; i < items.length; i++) {
      final rs = items[i];
      final note = rs.latestNote;

      final rsTitle = '${rs.kode} • ${rs.nama}';
      final uplineLabel = rs.kodeUpline.isEmpty ? '-' : rs.kodeUpline;
      final statusTags =
          '${rs.statusAkunLabel}${rs.isSuspend ? " • SUSPEND" : ""} | Upline: $uplineLabel';
      final rsSub = rs.namaPemilik.isNotEmpty && rs.namaPemilik != '-'
          ? '$statusTags\nPemilik: ${rs.namaPemilik}'
          : statusTags;

      final tagihanMain = rs.tagihan > 0
          ? _formatRp(rs.tagihan)
          : 'Saldo: ${_formatRp(rs.saldo)}';
      final tagihanSub = rs.daysSinceLastDeposit != null
          ? 'Depo: ${rs.daysSinceLastDeposit} hari lalu'
          : 'Belum ada depo';

      final statusMain =
          note != null ? note.statusFollowup : 'Belum Diinput Catatan';
      final statusSub = (note != null && note.janjiBayarDate.isNotEmpty)
          ? 'Janji Tgl: ${note.janjiBayarDate}'
          : (rs.phones.isNotEmpty ? 'WA: ${rs.phones.first}' : '-');

      final ketMain = note != null
          ? note.catatan
          : (rs.keterangan.isNotEmpty && rs.keterangan != '-'
              ? rs.keterangan
              : 'Belum ada keterangan follow-up.');
      final ketSub = note != null ? 'Dicatat: ${note.createdAt}' : '';

      final tpRsTitle = _makePainter(
        rsTitle,
        maxWidth: colRsW - cellPadX * 2,
        fontSize: 16,
        fontWeight: FontWeight.bold,
      );
      final tpRsSub = _makePainter(
        rsSub,
        maxWidth: colRsW - cellPadX * 2,
        fontSize: 13.5,
        color: const Color(0xFF475569),
      );

      final tpTagMain = _makePainter(
        tagihanMain,
        maxWidth: colTagihanW - cellPadX * 2,
        fontSize: 16,
        fontWeight: FontWeight.bold,
        color: rs.tagihan > 0
            ? const Color(0xFFB91C1C)
            : const Color(0xFF15803D),
      );
      final tpTagSub = _makePainter(
        tagihanSub,
        maxWidth: colTagihanW - cellPadX * 2,
        fontSize: 13.5,
        color: rs.isOverdue7Days
            ? const Color(0xFFB91C1C)
            : const Color(0xFF475569),
      );

      final tpStatMain = _makePainter(
        statusMain,
        maxWidth: colStatusW - cellPadX * 2,
        fontSize: 15.5,
        fontWeight: FontWeight.bold,
        color: const Color(0xFF1E3A8A),
      );
      final tpStatSub = _makePainter(
        statusSub,
        maxWidth: colStatusW - cellPadX * 2,
        fontSize: 14,
        fontWeight: (note != null && note.janjiBayarDate.isNotEmpty)
            ? FontWeight.w600
            : FontWeight.normal,
        color: (note != null && note.janjiBayarDate.isNotEmpty)
            ? const Color(0xFFB45309)
            : const Color(0xFF475569),
      );

      final tpKetMain = _makePainter(
        ketMain,
        maxWidth: colKetW - cellPadX * 2,
        fontSize: 15.5,
        color: const Color(0xFF0F172A),
      );
      final tpKetSub = ketSub.isNotEmpty
          ? _makePainter(
              ketSub,
              maxWidth: colKetW - cellPadX * 2,
              fontSize: 13,
              color: const Color(0xFF64748B),
            )
          : null;

      final hCol2 = tpRsTitle.height + 4 + tpRsSub.height;
      final hCol3 = tpTagMain.height + 4 + tpTagSub.height;
      final hCol4 = tpStatMain.height + 4 + tpStatSub.height;
      final hCol5 =
          tpKetMain.height + (tpKetSub != null ? 4 + tpKetSub.height : 0);

      final contentH = math.max(
        math.max(hCol2, hCol3),
        math.max(hCol4, hCol5),
      );
      final rowHeight = math.max(58.0, contentH + cellPadY * 2);

      prepared.add(
        _PreparedRow(
          number: i + 1,
          rs: rs,
          rowHeight: rowHeight,
          tpRsTitle: tpRsTitle,
          tpRsSub: tpRsSub,
          tpTagMain: tpTagMain,
          tpTagSub: tpTagSub,
          tpStatMain: tpStatMain,
          tpStatSub: tpStatSub,
          tpKetMain: tpKetMain,
          tpKetSub: tpKetSub,
        ),
      );
    }

    const double headerBannerH = 98.0;
    const double summaryStripH = 66.0;
    const double tableHeaderH = 44.0;
    const double footerAreaH = 46.0;
    const double maxBottomY = pageHeight - margin - footerAreaH;

    final List<List<_PreparedRow>> pagesRows = [];
    List<_PreparedRow> currentPage = [];
    double currentY =
        margin + headerBannerH + 14 + summaryStripH + 14 + tableHeaderH;

    for (final row in prepared) {
      if (currentPage.isNotEmpty && currentY + row.rowHeight > maxBottomY) {
        pagesRows.add(currentPage);
        currentPage = [];
        currentY = margin + headerBannerH + 16 + tableHeaderH;
      }
      currentPage.add(row);
      currentY += row.rowHeight;
    }
    if (currentPage.isNotEmpty) {
      pagesRows.add(currentPage);
    }

    final int totalPages = pagesRows.length;
    final List<Uint8List> jpegPages = [];
    final List<Uint8List> rawRgbPages = [];

    for (int pIdx = 0; pIdx < totalPages; pIdx++) {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(
        recorder,
        Rect.fromLTWH(0, 0, pageWidth.toDouble(), pageHeight.toDouble()),
      );

      canvas.drawRect(
        Rect.fromLTWH(0, 0, pageWidth.toDouble(), pageHeight.toDouble()),
        Paint()..color = Colors.white,
      );

      final headerRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(margin, margin, tableWidth, headerBannerH),
        const Radius.circular(12),
      );
      canvas.drawRRect(
        headerRect,
        Paint()..color = const Color(0xFF312E81),
      );

      final tpBannerTitle = _makePainter(
        'REKAP HASIL FOLLOW-UP & PENAGIHAN RS',
        maxWidth: 1050,
        fontSize: 28,
        fontWeight: FontWeight.bold,
        color: Colors.white,
      );
      tpBannerTitle.paint(canvas, const Offset(margin + 24, margin + 18));

      final tpBannerSub = _makePainter(
        'OtoMax Collection Tool  •  Dicetak: $printedAt',
        maxWidth: 1050,
        fontSize: 16,
        color: const Color(0xFFC7D2FE),
      );
      tpBannerSub.paint(canvas, const Offset(margin + 24, margin + 58));

      final tpPageBadge = _makePainter(
        'Halaman ${pIdx + 1} dari $totalPages',
        maxWidth: 260,
        fontSize: 17,
        fontWeight: FontWeight.bold,
        color: Colors.white,
      );
      tpPageBadge.paint(
        canvas,
        Offset(pageWidth - margin - tpPageBadge.width - 24, margin + 36),
      );

      double yCursor = margin + headerBannerH + 14;

      if (pIdx == 0) {
        final summaryRect = RRect.fromRectAndRadius(
          Rect.fromLTWH(margin, yCursor, tableWidth, summaryStripH),
          const Radius.circular(10),
        );
        canvas.drawRRect(
          summaryRect,
          Paint()..color = const Color(0xFFEEF2FF),
        );
        canvas.drawRRect(
          summaryRect,
          Paint()
            ..color = const Color(0xFFC7D2FE)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5,
        );

        final tpSum1 = _makePainter(
          'Total RS Direkap: ${items.length} Akun',
          maxWidth: 420,
          fontSize: 18,
          fontWeight: FontWeight.bold,
          color: const Color(0xFF1E1B4B),
        );
        tpSum1.paint(canvas, Offset(margin + 24, yCursor + 20));

        final tpSum2 = _makePainter(
          'Total Tagihan Terpilih: ${_formatRp(totalTagihan)}',
          maxWidth: 560,
          fontSize: 18,
          fontWeight: FontWeight.bold,
          color: const Color(0xFFB91C1C),
        );
        tpSum2.paint(canvas, Offset(margin + 460, yCursor + 20));

        final tpSum3 = _makePainter(
          'Janji Bayar: $janjiCount Akun',
          maxWidth: 360,
          fontSize: 18,
          fontWeight: FontWeight.bold,
          color: const Color(0xFFB45309),
        );
        tpSum3.paint(canvas, Offset(margin + 1080, yCursor + 20));

        yCursor += summaryStripH + 14;
      } else {
        yCursor += 2;
      }

      final thRect = Rect.fromLTWH(margin, yCursor, tableWidth, tableHeaderH);
      canvas.drawRect(thRect, Paint()..color = const Color(0xFF1E293B));

      final headers = [
        MapEntry('No', colNoW),
        MapEntry('Kode & Nama RS', colRsW),
        MapEntry('Tagihan / Saldo', colTagihanW),
        MapEntry('Status & Janji Bayar', colStatusW),
        MapEntry('Keterangan Hasil Follow-Up', colKetW),
      ];

      double xCol = margin;
      for (final h in headers) {
        final tpTh = _makePainter(
          h.key,
          maxWidth: h.value - cellPadX * 2,
          fontSize: 16,
          fontWeight: FontWeight.bold,
          color: Colors.white,
        );
        tpTh.paint(canvas, Offset(xCol + cellPadX, yCursor + 11));
        xCol += h.value;
      }

      yCursor += tableHeaderH;

      final borderPaint = Paint()
        ..color = const Color(0xFFCBD5E1)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0;

      final pageRows = pagesRows[pIdx];
      for (int rIdx = 0; rIdx < pageRows.length; rIdx++) {
        final row = pageRows[rIdx];
        final rowRect =
            Rect.fromLTWH(margin, yCursor, tableWidth, row.rowHeight);

        if (rIdx.isOdd) {
          canvas.drawRect(rowRect, Paint()..color = const Color(0xFFF8FAFC));
        }

        canvas.drawRect(rowRect, borderPaint);
        double vx = margin;
        for (final w in [colNoW, colRsW, colTagihanW, colStatusW]) {
          vx += w;
          canvas.drawLine(
            Offset(vx, yCursor),
            Offset(vx, yCursor + row.rowHeight),
            borderPaint,
          );
        }

        final tpNo = _makePainter(
          '${row.number}',
          maxWidth: colNoW - 8,
          fontSize: 15.5,
          fontWeight: FontWeight.bold,
          color: const Color(0xFF334155),
        );
        tpNo.paint(
          canvas,
          Offset(margin + (colNoW - tpNo.width) / 2, yCursor + cellPadY),
        );

        double cx = margin + colNoW + cellPadX;
        row.tpRsTitle.paint(canvas, Offset(cx, yCursor + cellPadY));
        row.tpRsSub.paint(
          canvas,
          Offset(cx, yCursor + cellPadY + row.tpRsTitle.height + 4),
        );

        cx = margin + colNoW + colRsW + cellPadX;
        row.tpTagMain.paint(canvas, Offset(cx, yCursor + cellPadY));
        row.tpTagSub.paint(
          canvas,
          Offset(cx, yCursor + cellPadY + row.tpTagMain.height + 4),
        );

        cx = margin + colNoW + colRsW + colTagihanW + cellPadX;
        row.tpStatMain.paint(canvas, Offset(cx, yCursor + cellPadY));
        row.tpStatSub.paint(
          canvas,
          Offset(cx, yCursor + cellPadY + row.tpStatMain.height + 4),
        );

        cx = margin + colNoW + colRsW + colTagihanW + colStatusW + cellPadX;
        row.tpKetMain.paint(canvas, Offset(cx, yCursor + cellPadY));
        if (row.tpKetSub != null) {
          row.tpKetSub!.paint(
            canvas,
            Offset(cx, yCursor + cellPadY + row.tpKetMain.height + 4),
          );
        }

        yCursor += row.rowHeight;
      }

      final footerY = pageHeight - margin - 24;
      final tpFooterLeft = _makePainter(
        'Rekap Follow-Up Penagihan RS • New Label Store Dev',
        maxWidth: 900,
        fontSize: 14,
        color: const Color(0xFF64748B),
      );
      tpFooterLeft.paint(canvas, Offset(margin, footerY));

      final tpFooterRight = _makePainter(
        'Halaman ${pIdx + 1} / $totalPages',
        maxWidth: 300,
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: const Color(0xFF475569),
      );
      tpFooterRight.paint(
        canvas,
        Offset(pageWidth - margin - tpFooterRight.width, footerY),
      );

      final picture = recorder.endRecording();
      final uiImage = await picture.toImage(pageWidth, pageHeight);
      final byteData =
          await uiImage.toByteData(format: ui.ImageByteFormat.rawRgba);
      uiImage.dispose();

      if (byteData == null) {
        throw Exception('Gagal merender gambar halaman ${pIdx + 1}.');
      }

      final rgbaBytes = byteData.buffer.asUint8List();

      // Ekstrak RGB untuk PDF lossless FlateDecode
      final int pixelCount = pageWidth * pageHeight;
      final rgbBytes = Uint8List(pixelCount * 3);
      for (int p = 0, q = 0; p < rgbaBytes.length; p += 4, q += 3) {
        rgbBytes[q] = rgbaBytes[p];
        rgbBytes[q + 1] = rgbaBytes[p + 1];
        rgbBytes[q + 2] = rgbaBytes[p + 2];
      }
      rawRgbPages.add(rgbBytes);

      // Encode JPG dengan tabel Huffman kanonik dinamis
      final jpgBytes = _DynamicJpegEncoder.encodeRgba(
        rgbaBytes,
        pageWidth,
        pageHeight,
        quality: 88,
      );
      jpegPages.add(jpgBytes);
    }

    final pdfBytes = _FlatePdfBuilder.buildFromRgbPages(
      rawRgbPages,
      pageWidth,
      pageHeight,
    );

    return RekapExportBundle(
      jpegPages: jpegPages,
      pdfBytes: pdfBytes,
      fileBaseName: _buildFileBaseName(),
    );
  }
}

class _PreparedRow {
  final int number;
  final ResellerSummary rs;
  final double rowHeight;
  final TextPainter tpRsTitle;
  final TextPainter tpRsSub;
  final TextPainter tpTagMain;
  final TextPainter tpTagSub;
  final TextPainter tpStatMain;
  final TextPainter tpStatSub;
  final TextPainter tpKetMain;
  final TextPainter? tpKetSub;

  _PreparedRow({
    required this.number,
    required this.rs,
    required this.rowHeight,
    required this.tpRsTitle,
    required this.tpRsSub,
    required this.tpTagMain,
    required this.tpTagSub,
    required this.tpStatMain,
    required this.tpStatSub,
    required this.tpKetMain,
    required this.tpKetSub,
  });
}

// ============================================================================
// PDF 1.4 BUILDER DENGAN KOMPRESI ZLIB FLATEDECODE (TEKS ULTRA TAJAM)
// ============================================================================
class _FlatePdfBuilder {
  static Uint8List buildFromRgbPages(
    List<Uint8List> rgbPages,
    int imgW,
    int imgH,
  ) {
    const double pageW = 842.0;
    const double pageH = 595.0;
    final out = BytesBuilder(copy: false);
    final List<int> offsets = [0];

    void writeStr(String s) {
      out.add(latin1.encode(s));
    }

    void beginObj() {
      offsets.add(out.length);
      writeStr('${offsets.length - 1} 0 obj\n');
    }

    void endObj() {
      writeStr('\nendobj\n');
    }

    out.add(latin1.encode('%PDF-1.4\n'));
    out.add(const [0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]);

    final int n = rgbPages.length;
    final pageIds = List<int>.generate(n, (i) => 3 + i * 3);

    beginObj();
    writeStr('<< /Type /Catalog /Pages 2 0 R >>');
    endObj();

    final kidsStr = pageIds.map((id) => '$id 0 R').join(' ');
    beginObj();
    writeStr('<< /Type /Pages /Kids [ $kidsStr ] /Count $n >>');
    endObj();

    for (int i = 0; i < n; i++) {
      final int pageId = 3 + i * 3;
      final int contentId = pageId + 1;
      final int imgId = pageId + 2;

      beginObj();
      writeStr(
        '<< /Type /Page /Parent 2 0 R '
        '/MediaBox [ 0 0 ${pageW.toStringAsFixed(0)} ${pageH.toStringAsFixed(0)} ] '
        '/Resources << /XObject << /Im0 $imgId 0 R >> >> '
        '/Contents $contentId 0 R >>',
      );
      endObj();

      final streamCmd = latin1.encode(
        'q ${pageW.toStringAsFixed(2)} 0 0 ${pageH.toStringAsFixed(2)} 0 0 cm /Im0 Do Q\n',
      );
      beginObj();
      writeStr('<< /Length ${streamCmd.length} >>\nstream\n');
      out.add(streamCmd);
      writeStr('endstream');
      endObj();

      final compressedRgb = zlib.encode(rgbPages[i]);
      beginObj();
      writeStr(
        '<< /Type /XObject /Subtype /Image '
        '/Width $imgW /Height $imgH '
        '/ColorSpace /DeviceRGB /BitsPerComponent 8 '
        '/Filter /FlateDecode /Length ${compressedRgb.length} >>\nstream\n',
      );
      out.add(compressedRgb);
      writeStr('\nendstream');
      endObj();
    }

    final int xrefPos = out.length;
    writeStr('xref\n0 ${offsets.length}\n');
    writeStr('0000000000 65535 f \n');
    for (int i = 1; i < offsets.length; i++) {
      writeStr('${offsets[i].toString().padLeft(10, '0')} 00000 n \n');
    }

    writeStr(
      'trailer\n<< /Size ${offsets.length} /Root 1 0 R >>\n'
      'startxref\n$xrefPos\n%%EOF\n',
    );
    return out.toBytes();
  }
}

// ============================================================================
// BASELINE JPEG ENCODER DENGAN HUFFMAN KANONIK DINAMIS (PURE DART)
// ============================================================================
class _DynamicJpegEncoder {
  static const List<int> _zigzagOrder = [
    0, 1, 5, 6, 14, 15, 27, 28,
    2, 4, 7, 13, 16, 26, 29, 42,
    3, 8, 12, 17, 25, 30, 41, 43,
    9, 11, 18, 24, 31, 40, 44, 53,
    10, 19, 23, 32, 39, 45, 52, 54,
    20, 22, 33, 38, 46, 51, 55, 60,
    21, 34, 37, 47, 50, 56, 59, 61,
    35, 36, 48, 49, 57, 58, 62, 63,
  ];

  static const List<int> _baseLumQuant = [
    16, 11, 10, 16, 24, 40, 51, 61,
    12, 12, 14, 19, 26, 58, 60, 55,
    14, 13, 16, 24, 40, 57, 69, 56,
    14, 17, 22, 29, 51, 87, 80, 62,
    18, 22, 37, 56, 68, 109, 103, 77,
    24, 35, 55, 64, 81, 104, 113, 92,
    49, 64, 78, 87, 103, 121, 120, 101,
    72, 92, 95, 98, 112, 100, 103, 99,
  ];

  static const List<int> _baseChrQuant = [
    17, 18, 24, 47, 99, 99, 99, 99,
    18, 21, 26, 66, 99, 99, 99, 99,
    24, 26, 56, 99, 99, 99, 99, 99,
    47, 66, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
  ];

  static final List<List<double>> _cosTable = List.generate(
    8,
    (u) => List.generate(
      8,
      (x) => math.cos(((2 * x + 1) * u * math.pi) / 16.0),
    ),
  );

  static const List<double> _alpha = [
    0.7071067811865475,
    1.0,
    1.0,
    1.0,
    1.0,
    1.0,
    1.0,
    1.0,
  ];

  static _CanonicalTable _buildCanonicalTable(Map<int, int> freqs) {
    final List<MapEntry<int, List<int>>> nodes = [];
    final Map<int, int> lengths = {};

    freqs.forEach((sym, f) {
      if (f > 0) {
        nodes.add(MapEntry(f, [sym]));
        lengths[sym] = 0;
      }
    });

    if (nodes.isEmpty) {
      nodes.add(const MapEntry(1, [0]));
      nodes.add(const MapEntry(1, [1]));
      lengths[0] = 0;
      lengths[1] = 0;
    } else if (nodes.length == 1) {
      final existing = nodes.first.value.first;
      final extra = existing == 0 ? 1 : 0;
      nodes.add(MapEntry(1, [extra]));
      lengths[extra] = 0;
    }

    while (nodes.length > 1) {
      nodes.sort((a, b) => a.key.compareTo(b.key));
      final a = nodes.removeAt(0);
      final b = nodes.removeAt(0);
      for (final s in a.value) {
        lengths[s] = (lengths[s] ?? 0) + 1;
      }
      for (final s in b.value) {
        lengths[s] = (lengths[s] ?? 0) + 1;
      }
      nodes.add(MapEntry(a.key + b.key, [...a.value, ...b.value]));
    }

    final int maxLen = lengths.values.reduce(math.max);
    if (maxLen > 16) {
      final sortedSyms = lengths.keys.toList()
        ..sort((a, b) {
          final cmp = (freqs[b] ?? 0).compareTo(freqs[a] ?? 0);
          return cmp != 0 ? cmp : a.compareTo(b);
        });
      for (final s in sortedSyms) {
        if ((lengths[s] ?? 0) > 16) lengths[s] = 16;
      }
      int kraftSum() => lengths.values
          .fold<int>(0, (acc, len) => acc + (1 << (16 - len)));
      while (kraftSum() > 65536) {
        for (int i = sortedSyms.length - 1; i >= 0; i--) {
          final s = sortedSyms[i];
          if ((lengths[s] ?? 0) < 16) {
            lengths[s] = (lengths[s] ?? 0) + 1;
            break;
          }
        }
      }
    }

    final nrCodes = List<int>.filled(16, 0);
    for (final len in lengths.values) {
      nrCodes[len - 1]++;
    }

    final orderedSyms = lengths.keys.toList()
      ..sort((a, b) {
        final cmp = lengths[a]!.compareTo(lengths[b]!);
        return cmp != 0 ? cmp : a.compareTo(b);
      });

    final Map<int, int> codeMap = {};
    final Map<int, int> sizeMap = {};
    int code = 0;
    int idx = 0;
    for (int bitLen = 1; bitLen <= 16; bitLen++) {
      for (int c = 0; c < nrCodes[bitLen - 1]; c++) {
        final sym = orderedSyms[idx++];
        codeMap[sym] = code;
        sizeMap[sym] = bitLen;
        code++;
      }
      code <<= 1;
    }

    return _CanonicalTable(
      nrCodes: nrCodes,
      values: orderedSyms,
      codes: codeMap,
      sizes: sizeMap,
    );
  }

  static void _fdct8x8(Float64List block, Int32List quantZigzag, Int32List outZigzag) {
    final temp = Float64List(64);
    for (int y = 0; y < 8; y++) {
      final rowOff = y * 8;
      for (int u = 0; u < 8; u++) {
        double sum = 0.0;
        final cosU = _cosTable[u];
        for (int x = 0; x < 8; x++) {
          sum += block[rowOff + x] * cosU[x];
        }
        temp[rowOff + u] = sum * _alpha[u] * 0.5;
      }
    }

    for (int x = 0; x < 8; x++) {
      for (int v = 0; v < 8; v++) {
        double sum = 0.0;
        final cosV = _cosTable[v];
        for (int y = 0; y < 8; y++) {
          sum += temp[y * 8 + x] * cosV[y];
        }
        final coeff = sum * _alpha[v] * 0.5;
        final zIdx = _zigzagOrder[v * 8 + x];
        outZigzag[zIdx] = (coeff / quantZigzag[zIdx]).round();
      }
    }
  }

  static int _bitCategory(int val) {
    int v = val.abs();
    int bits = 0;
    while (v > 0) {
      bits++;
      v >>= 1;
    }
    return bits;
  }

  static int _bitValue(int val, int nbits) {
    return val >= 0 ? val : ((1 << nbits) - 1 + val);
  }

  static Uint8List encodeRgba(
    Uint8List rgba,
    int width,
    int height, {
    int quality = 88,
  }) {
    final int scaleFactor = quality < 50 ? (5000 ~/ quality) : (200 - quality * 2);
    final yQuant = Int32List(64);
    final uvQuant = Int32List(64);
    for (int i = 0; i < 64; i++) {
      final yq = ((_baseLumQuant[i] * scaleFactor + 50) ~/ 100).clamp(1, 255);
      final uvq = ((_baseChrQuant[i] * scaleFactor + 50) ~/ 100).clamp(1, 255);
      yQuant[_zigzagOrder[i]] = yq;
      uvQuant[_zigzagOrder[i]] = uvq;
    }

    final int blocksX = (width + 7) ~/ 8;
    final int blocksY = (height + 7) ~/ 8;
    final int totalBlocks = blocksX * blocksY;

    final List<Int32List> yBlocks = List.generate(totalBlocks, (_) => Int32List(64));
    final List<Int32List> uBlocks = List.generate(totalBlocks, (_) => Int32List(64));
    final List<Int32List> vBlocks = List.generate(totalBlocks, (_) => Int32List(64));

    final yIn = Float64List(64);
    final uIn = Float64List(64);
    final vIn = Float64List(64);

    int bIdx = 0;
    for (int by = 0; by < height; by += 8) {
      for (int bx = 0; bx < width; bx += 8) {
        int p = 0;
        for (int dy = 0; dy < 8; dy++) {
          final sy = (by + dy < height) ? (by + dy) : (height - 1);
          final rowStart = sy * width * 4;
          for (int dx = 0; dx < 8; dx++) {
            final sx = (bx + dx < width) ? (bx + dx) : (width - 1);
            final off = rowStart + sx * 4;
            final r = rgba[off];
            final g = rgba[off + 1];
            final b = rgba[off + 2];
            yIn[p] = 0.299 * r + 0.587 * g + 0.114 * b - 128.0;
            uIn[p] = -0.16874 * r - 0.33126 * g + 0.5 * b;
            vIn[p] = 0.5 * r - 0.41869 * g - 0.08131 * b;
            p++;
          }
        }
        _fdct8x8(yIn, yQuant, yBlocks[bIdx]);
        _fdct8x8(uIn, uvQuant, uBlocks[bIdx]);
        _fdct8x8(vIn, uvQuant, vBlocks[bIdx]);
        bIdx++;
      }
    }

    // Pass 1: Hitung frekuensi simbol DC & AC untuk tabel Huffman kanonik
    final Map<int, int> yDcFreq = {};
    final Map<int, int> yAcFreq = {};
    final Map<int, int> uvDcFreq = {};
    final Map<int, int> uvAcFreq = {};

    void countStats(
      Int32List du,
      int prevDc,
      Map<int, int> dcFreq,
      Map<int, int> acFreq,
    ) {
      final diff = du[0] - prevDc;
      final cat = _bitCategory(diff);
      dcFreq[cat] = (dcFreq[cat] ?? 0) + 1;

      int end0 = 63;
      while (end0 > 0 && du[end0] == 0) {
        end0--;
      }
      if (end0 == 0) {
        acFreq[0x00] = (acFreq[0x00] ?? 0) + 1;
        return;
      }
      int i = 1;
      while (i <= end0) {
        final start = i;
        while (i <= end0 && du[i] == 0) {
          i++;
        }
        int zeros = i - start;
        while (zeros >= 16) {
          acFreq[0xF0] = (acFreq[0xF0] ?? 0) + 1;
          zeros -= 16;
        }
        final acCat = _bitCategory(du[i]);
        final sym = (zeros << 4) | acCat;
        acFreq[sym] = (acFreq[sym] ?? 0) + 1;
        i++;
      }
      if (end0 != 63) {
        acFreq[0x00] = (acFreq[0x00] ?? 0) + 1;
      }
    }

    int prevY = 0, prevU = 0, prevV = 0;
    for (int i = 0; i < totalBlocks; i++) {
      countStats(yBlocks[i], prevY, yDcFreq, yAcFreq);
      prevY = yBlocks[i][0];
      countStats(uBlocks[i], prevU, uvDcFreq, uvAcFreq);
      prevU = uBlocks[i][0];
      countStats(vBlocks[i], prevV, uvDcFreq, uvAcFreq);
      prevV = vBlocks[i][0];
    }

    final yDcTbl = _buildCanonicalTable(yDcFreq);
    final yAcTbl = _buildCanonicalTable(yAcFreq);
    final uvDcTbl = _buildCanonicalTable(uvDcFreq);
    final uvAcTbl = _buildCanonicalTable(uvAcFreq);

    // Pass 2: Tulis header JFIF & bitstream terkompresi
    final out = BytesBuilder(copy: false);
    out.add(const [0xFF, 0xD8]); // SOI
    out.add(const [
      0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00,
      0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
    ]); // APP0

    // DQT
    out.add(const [0xFF, 0xDB, 0x00, 0x84, 0x00]);
    out.add(Uint8List.fromList(yQuant));
    out.addByte(0x01);
    out.add(Uint8List.fromList(uvQuant));

    // SOF0 (4:4:4)
    out.add([
      0xFF, 0xC0, 0x00, 0x11, 0x08,
      (height >> 8) & 0xFF, height & 0xFF,
      (width >> 8) & 0xFF, width & 0xFF,
      0x03, 0x01, 0x11, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01,
    ]);

    void writeDht(int tcTh, _CanonicalTable tbl) {
      final int len = 2 + 1 + 16 + tbl.values.length;
      out.add([0xFF, 0xC4, (len >> 8) & 0xFF, len & 0xFF, tcTh]);
      out.add(Uint8List.fromList(tbl.nrCodes));
      out.add(Uint8List.fromList(tbl.values));
    }

    writeDht(0x00, yDcTbl);
    writeDht(0x10, yAcTbl);
    writeDht(0x01, uvDcTbl);
    writeDht(0x11, uvAcTbl);

    // SOS
    out.add(const [
      0xFF, 0xDA, 0x00, 0x0C, 0x03,
      0x01, 0x00, 0x02, 0x11, 0x03, 0x11,
      0x00, 0x3F, 0x00,
    ]);

    int byteNew = 0;
    int bytePos = 7;

    void writeBits(int code, int size) {
      int posVal = 1 << (size - 1);
      while (posVal > 0) {
        if ((code & posVal) != 0) {
          byteNew |= (1 << bytePos);
        }
        posVal >>= 1;
        bytePos--;
        if (bytePos < 0) {
          out.addByte(byteNew);
          if (byteNew == 0xFF) {
            out.addByte(0x00);
          }
          bytePos = 7;
          byteNew = 0;
        }
      }
    }

    void encodeBlock(
      Int32List du,
      int prevDc,
      _CanonicalTable dcTbl,
      _CanonicalTable acTbl,
    ) {
      final diff = du[0] - prevDc;
      final cat = _bitCategory(diff);
      writeBits(dcTbl.codes[cat]!, dcTbl.sizes[cat]!);
      if (cat > 0) {
        writeBits(_bitValue(diff, cat), cat);
      }

      int end0 = 63;
      while (end0 > 0 && du[end0] == 0) {
        end0--;
      }
      if (end0 == 0) {
        writeBits(acTbl.codes[0x00]!, acTbl.sizes[0x00]!);
        return;
      }

      int i = 1;
      while (i <= end0) {
        final start = i;
        while (i <= end0 && du[i] == 0) {
          i++;
        }
        int zeros = i - start;
        while (zeros >= 16) {
          writeBits(acTbl.codes[0xF0]!, acTbl.sizes[0xF0]!);
          zeros -= 16;
        }
        final acCat = _bitCategory(du[i]);
        final sym = (zeros << 4) | acCat;
        writeBits(acTbl.codes[sym]!, acTbl.sizes[sym]!);
        writeBits(_bitValue(du[i], acCat), acCat);
        i++;
      }

      if (end0 != 63) {
        writeBits(acTbl.codes[0x00]!, acTbl.sizes[0x00]!);
      }
    }

    prevY = 0;
    prevU = 0;
    prevV = 0;
    for (int i = 0; i < totalBlocks; i++) {
      encodeBlock(yBlocks[i], prevY, yDcTbl, yAcTbl);
      prevY = yBlocks[i][0];
      encodeBlock(uBlocks[i], prevU, uvDcTbl, uvAcTbl);
      prevU = uBlocks[i][0];
      encodeBlock(vBlocks[i], prevV, uvDcTbl, uvAcTbl);
      prevV = vBlocks[i][0];
    }

    if (bytePos >= 0 && bytePos < 7) {
      writeBits((1 << (bytePos + 1)) - 1, bytePos + 1);
    }

    out.add(const [0xFF, 0xD9]); // EOI
    return out.toBytes();
  }
}

class _CanonicalTable {
  final List<int> nrCodes;
  final List<int> values;
  final Map<int, int> codes;
  final Map<int, int> sizes;

  _CanonicalTable({
    required this.nrCodes,
    required this.values,
    required this.codes,
    required this.sizes,
  });
}

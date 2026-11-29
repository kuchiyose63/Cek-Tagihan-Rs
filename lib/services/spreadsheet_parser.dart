import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import '../models/billing_models.dart';

class SpreadsheetParser {
  // ==========================================================================
  // DOWNLOAD OTOMATIS FILE EXCEL (.XLSX) DARI LINK PUBLIK ONEDRIVE (1drv.ms)
  // ==========================================================================
  static Future<Uint8List> downloadExcelFromOneDrive(String shareUrl) async {
    final cleanUrl = shareUrl.trim();
    if (cleanUrl.isEmpty) {
      throw Exception('Link OneDrive belum diisi.');
    }

    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 25);
    client.autoUncompress = true;

    final Map<String, String> cookieJar = {};

    void storeCookies(HttpClientResponse res) {
      for (final c in res.cookies) {
        if (c.name.isNotEmpty) {
          cookieJar[c.name] = c.value;
        }
      }
    }

    String buildCookieHeader() {
      if (cookieJar.isEmpty) return '';
      return cookieJar.entries.map((e) => '${e.key}=${e.value}').join('; ');
    }

    Future<MapEntry<Uri, Uint8List>> fetchFollowingRedirects(Uri startUri) async {
      Uri current = startUri;
      for (int hop = 0; hop < 14; hop++) {
        final req = await client.getUrl(current);
        req.followRedirects = false;
        req.headers.set(
          HttpHeaders.userAgentHeader,
          'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36',
        );
        req.headers.set(
          HttpHeaders.acceptHeader,
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet,application/octet-stream,text/html,*/*',
        );
        final cookieStr = buildCookieHeader();
        if (cookieStr.isNotEmpty) {
          req.headers.set(HttpHeaders.cookieHeader, cookieStr);
        }

        final res = await req.close().timeout(const Duration(seconds: 30));
        storeCookies(res);

        if (res.statusCode >= 300 && res.statusCode < 400) {
          await res.drain<void>();
          final loc = res.headers.value(HttpHeaders.locationHeader);
          if (loc == null || loc.isEmpty) break;
          current = current.resolve(loc);
          continue;
        }

        final builder = BytesBuilder(copy: false);
        await for (final chunk in res) {
          builder.add(chunk);
        }
        return MapEntry(current, builder.toBytes());
      }
      return MapEntry(current, Uint8List(0));
    }

    bool isZipXlsx(Uint8List b) =>
        b.length >= 4 &&
        b[0] == 0x50 &&
        b[1] == 0x4B &&
        b[2] == 0x03 &&
        b[3] == 0x04;

    try {
      // Strategi 1: Endpoint resmi OneDrive Public Shares API (u!base64url)
      try {
        final b64 =
            base64Url.encode(utf8.encode(cleanUrl)).replaceAll('=', '');
        final apiUri = Uri.parse(
            'https://api.onedrive.com/v1.0/shares/u!$b64/root/content');
        final apiRes = await fetchFollowingRedirects(apiUri);
        if (isZipXlsx(apiRes.value)) {
          return apiRes.value;
        }
      } catch (_) {}

      // Strategi 2: Ikuti redirect 1drv.ms sambil menyimpan session cookie
      final initialUri = Uri.parse(cleanUrl);
      final firstResult = await fetchFollowingRedirects(initialUri);
      if (isZipXlsx(firstResult.value)) {
        return firstResult.value;
      }

      final resolvedUri = firstResult.key;
      final List<Uri> candidateUris = [];

      final pathLower = resolvedUri.path.toLowerCase();
      if (pathLower.contains('onedrive') ||
          resolvedUri.host.toLowerCase().contains('onedrive.live.com') ||
          resolvedUri.host.toLowerCase().contains('sharepoint.com')) {
        if (pathLower.endsWith('/edit.aspx') ||
            pathLower.endsWith('/view.aspx') ||
            pathLower.endsWith('/redir')) {
          final basePath = resolvedUri.path.replaceAll(
            RegExp(r'/(edit\.aspx|view\.aspx|redir)$', caseSensitive: false),
            '',
          );
          candidateUris.add(resolvedUri.replace(path: '$basePath/download'));
          candidateUris
              .add(resolvedUri.replace(path: '$basePath/download.aspx'));
        }

        final qp = Map<String, String>.from(resolvedUri.queryParameters);
        qp['download'] = '1';
        candidateUris.add(resolvedUri.replace(queryParameters: qp));
      }

      final initQp = Map<String, String>.from(initialUri.queryParameters);
      initQp['download'] = '1';
      candidateUris.add(initialUri.replace(queryParameters: initQp));

      for (final cand in candidateUris) {
        try {
          final res = await fetchFollowingRedirects(cand);
          if (isZipXlsx(res.value)) {
            return res.value;
          }
        } catch (_) {}
      }

      // Strategi 3: Ekstrak URL download langsung dari halaman HTML OneDrive
      if (firstResult.value.isNotEmpty) {
        final html = utf8.decode(firstResult.value, allowMalformed: true);
        final urlPatterns = [
          RegExp(r'"downloadUrl"\s*:\s*"([^"]+)"'),
          RegExp(r'"FileGetUrl"\s*:\s*"([^"]+)"'),
          RegExp(r'https://[^"\\\s]+/download\.aspx\?[^"\\\s]+'),
        ];

        for (final pat in urlPatterns) {
          final m = pat.firstMatch(html);
          if (m != null) {
            String rawFound = m.groupCount >= 1
                ? (m.group(1) ?? '')
                : (m.group(0) ?? '');
            rawFound = rawFound
                .replaceAll(r'\u0026', '&')
                .replaceAll(r'\/', '/')
                .replaceAll('&amp;', '&');
            if (rawFound.startsWith('http')) {
              try {
                final res = await fetchFollowingRedirects(Uri.parse(rawFound));
                if (isZipXlsx(res.value)) {
                  return res.value;
                }
              } catch (_) {}
            }
          }
        }
      }

      throw Exception(
        'File Excel belum berhasil diunduh dari OneDrive.\n'
        'Pastikan:\n'
        '1. Koneksi internet / DNS HP aktif.\n'
        '2. Link OneDrive disetel ke "Anyone with the link can view" (Siapa saja yang memiliki tautan dapat melihat).',
      );
    } on SocketException catch (e) {
      throw Exception(
        'Koneksi ke server OneDrive gagal (${e.message}).\n'
        'Periksa koneksi internet/data seluler HP atau pastikan izin INTERNET aktif.',
      );
    } finally {
      client.close(force: true);
    }
  }

  // ==========================================================================
  // PARSER SPREADSHEET (.XLSX DIRECT XML, .XLS HTML/TEKS, .CSV)
  // ==========================================================================
  static Map<String, List<List<String>>> parseSpreadsheetBytes(
    Uint8List bytes,
    String fileName,
  ) {
    if (bytes.isEmpty) {
      throw Exception('File kosong (0 byte).');
    }

    if (bytes.length >= 4 &&
        bytes[0] == 0x50 &&
        bytes[1] == 0x4B &&
        bytes[2] == 0x03 &&
        bytes[3] == 0x04) {
      return _parseXlsxDirectXml(bytes, fileName);
    }

    if (bytes.length >= 4 &&
        bytes[0] == 0xD0 &&
        bytes[1] == 0xCF &&
        bytes[2] == 0x11 &&
        bytes[3] == 0xE0) {
      throw Exception(
        'File "$fileName" menggunakan format biner Excel 97-2003 (.xls lama).\n'
        'Buka file ini di WPS Office / Excel lalu pilih "Simpan Sebagai (Save As)" ke format .xlsx atau .csv.',
      );
    }

    String content = utf8.decode(bytes, allowMalformed: true);
    if (content.startsWith('\uFEFF')) {
      content = content.substring(1);
    }

    final lowerPreview = content.length > 2000
        ? content.substring(0, 2000).toLowerCase()
        : content.toLowerCase();

    if (lowerPreview.contains('<table') || lowerPreview.contains('<tr')) {
      final rows = _parseHtmlTableRows(content);
      if (rows.isEmpty) {
        throw Exception('Tabel HTML di dalam file "$fileName" kosong.');
      }
      return {'Sheet1': rows};
    }

    final rows = _parseDelimitedTextRows(content);
    if (rows.isEmpty) {
      throw Exception('Tidak ada baris data terbaca dari file "$fileName".');
    }
    return {'Sheet1': rows};
  }

  static String _decodeXmlEntities(String input) {
    var out = input
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&#39;', "'")
        .replaceAll('&nbsp;', ' ');
    out = out.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
      final code = int.tryParse(m.group(1) ?? '', radix: 16);
      return code != null ? String.fromCharCode(code) : '';
    });
    out = out.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
      final code = int.tryParse(m.group(1) ?? '');
      return code != null ? String.fromCharCode(code) : '';
    });
    return out;
  }

  static int _colRefToIndex(String cellRef) {
    final letters = cellRef.replaceAll(RegExp(r'[^A-Za-z]'), '').toUpperCase();
    if (letters.isEmpty) return -1;
    int col = 0;
    for (int i = 0; i < letters.length; i++) {
      col = col * 26 + (letters.codeUnitAt(i) - 64);
    }
    return col - 1;
  }

  static Map<String, List<List<String>>> _parseXlsxDirectXml(
    Uint8List bytes,
    String fileName,
  ) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final Map<String, ArchiveFile> fileMap = {};
    for (final file in archive.files) {
      if (file.isFile) {
        final normPath = file.name.replaceAll('\\', '/');
        fileMap[normPath] = file;
      }
    }

    String readEntryText(String path) {
      final f = fileMap[path];
      if (f == null) return '';
      final raw = f.content as List<int>;
      return utf8.decode(raw, allowMalformed: true);
    }

    final List<String> sharedStrings = [];
    final ssXml = readEntryText('xl/sharedStrings.xml');
    if (ssXml.isNotEmpty) {
      final siRegex = RegExp(r'<si\b[^>]*>(.*?)</si>', dotAll: true);
      final tRegex = RegExp(r'<t\b[^>]*>(.*?)</t>', dotAll: true);
      for (final siMatch in siRegex.allMatches(ssXml)) {
        final siBody = siMatch.group(1) ?? '';
        final buf = StringBuffer();
        for (final tMatch in tRegex.allMatches(siBody)) {
          buf.write(_decodeXmlEntities(tMatch.group(1) ?? ''));
        }
        sharedStrings.add(buf.toString().trim());
      }
    }

    final Map<String, String> relTargets = {};
    final relsXml = readEntryText('xl/_rels/workbook.xml.rels');
    if (relsXml.isNotEmpty) {
      final relRegex = RegExp(r'<Relationship\b([^>]*)/?>', dotAll: true);
      final idAttr = RegExp(r'''\bId\s*=\s*["']([^"']+)["']''');
      final targetAttr = RegExp(r'''\bTarget\s*=\s*["']([^"']+)["']''');
      for (final m in relRegex.allMatches(relsXml)) {
        final attrs = m.group(1) ?? '';
        final id = idAttr.firstMatch(attrs)?.group(1) ?? '';
        var target = targetAttr.firstMatch(attrs)?.group(1) ?? '';
        if (id.isNotEmpty && target.isNotEmpty) {
          target = target.replaceAll('\\', '/');
          if (target.startsWith('/')) {
            target = target.substring(1);
          } else if (!target.startsWith('xl/')) {
            target = 'xl/$target';
          }
          relTargets[id] = target;
        }
      }
    }

    final List<MapEntry<String, String>> orderedSheets = [];
    final wbXml = readEntryText('xl/workbook.xml');
    if (wbXml.isNotEmpty) {
      final sheetRegex = RegExp(r'<sheet\b([^>]*)/?>', dotAll: true);
      final nameAttr = RegExp(r'''\bname\s*=\s*["']([^"']+)["']''');
      final ridAttr = RegExp(r'''\b(?:r:)?id\s*=\s*["']([^"']+)["']''');
      for (final m in sheetRegex.allMatches(wbXml)) {
        final attrs = m.group(1) ?? '';
        final name =
            _decodeXmlEntities(nameAttr.firstMatch(attrs)?.group(1) ?? '');
        final rid = ridAttr.firstMatch(attrs)?.group(1) ?? '';
        final target = relTargets[rid] ?? '';
        if (name.isNotEmpty &&
            target.isNotEmpty &&
            fileMap.containsKey(target)) {
          orderedSheets.add(MapEntry(name, target));
        }
      }
    }

    if (orderedSheets.isEmpty) {
      final wsKeys = fileMap.keys
          .where((k) => k.startsWith('xl/worksheets/sheet') && k.endsWith('.xml'))
          .toList()
        ..sort();
      for (int i = 0; i < wsKeys.length; i++) {
        orderedSheets.add(MapEntry('Sheet${i + 1}', wsKeys[i]));
      }
    }

    if (orderedSheets.isEmpty) {
      throw Exception('Tidak ditemukan worksheet di dalam file "$fileName".');
    }

    final Map<String, List<List<String>>> result = {};
    final rowRegex = RegExp(r'<row\b[^>]*>(.*?)</row>', dotAll: true);
    final cellRegex = RegExp(r'<c\b([^>/]*)(?:>(.*?)</c>|/>)', dotAll: true);
    final rAttrRegex = RegExp(r'''\br\s*=\s*["']([^"']+)["']''');
    final tAttrRegex = RegExp(r'''\bt\s*=\s*["']([^"']+)["']''');
    final vRegex = RegExp(r'<v\b[^>]*>(.*?)</v>', dotAll: true);
    final inlineTRegex = RegExp(r'<t\b[^>]*>(.*?)</t>', dotAll: true);

    for (final entry in orderedSheets) {
      final sheetXml = readEntryText(entry.value);
      if (sheetXml.isEmpty) continue;

      final List<List<String>> parsedRows = [];
      for (final rowMatch in rowRegex.allMatches(sheetXml)) {
        final rowBody = rowMatch.group(1) ?? '';
        final Map<int, String> rowCells = {};
        int fallbackCol = 0;

        for (final cMatch in cellRegex.allMatches(rowBody)) {
          final attrs = cMatch.group(1) ?? '';
          final cBody = cMatch.group(2) ?? '';
          final ref = rAttrRegex.firstMatch(attrs)?.group(1) ?? '';
          final type = tAttrRegex.firstMatch(attrs)?.group(1) ?? '';

          int colIdx = _colRefToIndex(ref);
          if (colIdx < 0) colIdx = fallbackCol;
          fallbackCol = colIdx + 1;

          if (cBody.isEmpty) {
            rowCells[colIdx] = '';
            continue;
          }

          String val = '';
          if (type == 's') {
            final idxStr = vRegex.firstMatch(cBody)?.group(1)?.trim() ?? '';
            final sIdx = int.tryParse(idxStr);
            if (sIdx != null && sIdx >= 0 && sIdx < sharedStrings.length) {
              val = sharedStrings[sIdx];
            }
          } else if (type == 'b') {
            final bStr = vRegex.firstMatch(cBody)?.group(1)?.trim() ?? '';
            val = (bStr == '1' || bStr.toLowerCase() == 'true')
                ? 'TRUE'
                : 'FALSE';
          } else if (type == 'inlineStr') {
            final buf = StringBuffer();
            for (final tm in inlineTRegex.allMatches(cBody)) {
              buf.write(_decodeXmlEntities(tm.group(1) ?? ''));
            }
            val = buf.toString().trim();
          } else {
            val = _decodeXmlEntities(vRegex.firstMatch(cBody)?.group(1) ?? '')
                .trim();
          }

          rowCells[colIdx] = val;
        }

        if (rowCells.isNotEmpty) {
          final maxCol = rowCells.keys.reduce((a, b) => a > b ? a : b);
          final List<String> denseRow = List.generate(
            maxCol + 1,
            (i) => rowCells[i] ?? '',
          );
          if (denseRow.any((c) => c.isNotEmpty)) {
            parsedRows.add(denseRow);
          }
        }
      }

      if (parsedRows.isNotEmpty) {
        result[entry.key] = parsedRows;
      }
    }

    if (result.isEmpty) {
      throw Exception('Seluruh sheet di dalam "$fileName" kosong.');
    }

    return result;
  }

  static List<List<String>> _parseHtmlTableRows(String html) {
    final List<List<String>> rows = [];
    final trRegex =
        RegExp(r'<tr[^>]*>(.*?)</tr>', caseSensitive: false, dotAll: true);
    final tdRegex =
        RegExp(r'<t[dh][^>]*>(.*?)</t[dh]>', caseSensitive: false, dotAll: true);
    final tagRegex = RegExp(r'<[^>]*>');

    for (final trMatch in trRegex.allMatches(html)) {
      final trContent = trMatch.group(1) ?? '';
      final List<String> cells = [];
      for (final tdMatch in tdRegex.allMatches(trContent)) {
        String cellText = _decodeXmlEntities(
          (tdMatch.group(1) ?? '').replaceAll(tagRegex, ' '),
        ).replaceAll(RegExp(r'\s+'), ' ').trim();
        cells.add(cellText);
      }
      if (cells.isNotEmpty && cells.any((c) => c.isNotEmpty)) {
        rows.add(cells);
      }
    }
    return rows;
  }

  static List<List<String>> _parseDelimitedTextRows(String text) {
    final lines = text
        .split(RegExp(r'\r?\n'))
        .where((l) => l.trim().isNotEmpty)
        .toList();
    if (lines.isEmpty) return [];

    final headerLine = lines.first;
    int tabCount = '\t'.allMatches(headerLine).length;
    int semiCount = ';'.allMatches(headerLine).length;
    int commaCount = ','.allMatches(headerLine).length;

    String delimiter = ',';
    if (tabCount >= semiCount && tabCount >= commaCount && tabCount > 0) {
      delimiter = '\t';
    } else if (semiCount >= commaCount && semiCount > 0) {
      delimiter = ';';
    }

    final List<List<String>> rows = [];
    for (final line in lines) {
      final List<String> cells = [];
      final StringBuffer current = StringBuffer();
      bool inQuotes = false;

      for (int i = 0; i < line.length; i++) {
        final ch = line[i];
        if (ch == '"') {
          if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
            current.write('"');
            i++;
          } else {
            inQuotes = !inQuotes;
          }
        } else if (ch == delimiter && !inQuotes) {
          cells.add(current.toString().trim());
          current.clear();
        } else {
          current.write(ch);
        }
      }
      cells.add(current.toString().trim());
      if (cells.any((c) => c.isNotEmpty)) {
        rows.add(cells);
      }
    }
    return rows;
  }

  // ==========================================================================
  // EKSTRAKSI KHUSUS TABEL "BELUM TUNTAS" (DI BAWAH TABEL JADWAL ONEDRIVE)
  // ==========================================================================
  static ParsedBelumTuntasTable? tryExtractBelumTuntasTable(
    Map<String, List<List<String>>> sheetsMap,
  ) {
    final Map<String, List<String>> extraPhoneMap = {};
    for (final entry in sheetsMap.entries) {
      final sUpper = entry.key.toUpperCase();
      final preview =
          entry.value.take(4).map((r) => r.join(' ')).join(' ').toUpperCase();
      if (sUpper.contains('PENGIRIM') || preview.contains('PENGIRIM')) {
        for (final row in entry.value.skip(1)) {
          if (row.length >= 3) {
            final tipe = row[0].trim().toUpperCase();
            if (tipe == 'YM') continue;
            final phone = normalizePhone(row[1]);
            final kode = row[2].trim().toUpperCase();
            if (kode.isNotEmpty && phone.startsWith('08') && phone.length >= 9) {
              extraPhoneMap.putIfAbsent(kode, () => []);
              if (!extraPhoneMap[kode]!.contains(phone)) {
                extraPhoneMap[kode]!.add(phone);
              }
            }
          }
        }
      }
    }

    bool isBelumTuntasBannerRow(List<String> row) {
      final nonEmpty =
          row.map((c) => c.trim()).where((c) => c.isNotEmpty).toList();
      if (nonEmpty.isEmpty || nonEmpty.length > 4) return false;
      final joined = nonEmpty.join(' ').toUpperCase();
      return joined.contains('BELUM TUNTAS');
    }

    bool isSummaryOrTotalRow(List<String> row) {
      final nonEmpty =
          row.map((c) => c.trim()).where((c) => c.isNotEmpty).toList();
      if (nonEmpty.isEmpty) return true;
      final firstTwo = nonEmpty.take(2).join(' ').toUpperCase();
      return firstTwo == 'TOTAL' ||
          firstTwo.startsWith('TOTAL ') ||
          firstTwo.startsWith('JUMLAH ') ||
          firstTwo.startsWith('GRAND TOTAL');
    }

    for (final entry in sheetsMap.entries) {
      final rows = entry.value;
      int markerIdx = -1;
      for (int r = 0; r < rows.length; r++) {
        if (isBelumTuntasBannerRow(rows[r])) {
          markerIdx = r;
          break;
        }
      }

      if (markerIdx != -1 && markerIdx + 1 < rows.length) {
        final rawHeaderRow = rows[markerIdx + 1];
        int lastNonEmptyCol = rawHeaderRow.length - 1;
        while (lastNonEmptyCol >= 0 &&
            rawHeaderRow[lastNonEmptyCol].trim().isEmpty) {
          lastNonEmptyCol--;
        }
        final headers = lastNonEmptyCol >= 0
            ? rawHeaderRow
                .sublist(0, lastNonEmptyCol + 1)
                .map((h) => h.trim())
                .toList()
            : rawHeaderRow.map((h) => h.trim()).toList();

        final List<List<String>> dataRows = [];
        for (int r = markerIdx + 2; r < rows.length; r++) {
          final row = rows[r];
          if (isBelumTuntasBannerRow(row)) break;
          if (isSummaryOrTotalRow(row)) continue;

          final normalizedRow = List<String>.generate(
            headers.length,
            (c) => c < row.length ? row[c].trim() : '',
          );
          if (normalizedRow.any((c) => c.isNotEmpty)) {
            dataRows.add(normalizedRow);
          }
        }

        return ParsedBelumTuntasTable(
          sourceSheet: entry.key,
          headers: headers,
          rows: dataRows,
          extraPhoneMap: extraPhoneMap,
        );
      }
    }

    for (final entry in sheetsMap.entries) {
      if (entry.key.toUpperCase().contains('BELUM TUNTAS') &&
          entry.value.length >= 2) {
        final rows = entry.value;
        final rawHeaderRow = rows.first;
        int lastNonEmptyCol = rawHeaderRow.length - 1;
        while (lastNonEmptyCol >= 0 &&
            rawHeaderRow[lastNonEmptyCol].trim().isEmpty) {
          lastNonEmptyCol--;
        }
        final headers = lastNonEmptyCol >= 0
            ? rawHeaderRow
                .sublist(0, lastNonEmptyCol + 1)
                .map((h) => h.trim())
                .toList()
            : rawHeaderRow.map((h) => h.trim()).toList();

        final List<List<String>> dataRows = [];
        for (int r = 1; r < rows.length; r++) {
          final row = rows[r];
          if (isSummaryOrTotalRow(row)) continue;
          final normalizedRow = List<String>.generate(
            headers.length,
            (c) => c < row.length ? row[c].trim() : '',
          );
          if (normalizedRow.any((c) => c.isNotEmpty)) {
            dataRows.add(normalizedRow);
          }
        }

        return ParsedBelumTuntasTable(
          sourceSheet: entry.key,
          headers: headers,
          rows: dataRows,
          extraPhoneMap: extraPhoneMap,
        );
      }
    }

    return null;
  }

  static ParsedBelumTuntasTable extractBelumTuntasTable(
    Map<String, List<List<String>>> sheetsMap,
  ) {
    final res = tryExtractBelumTuntasTable(sheetsMap);
    if (res == null) {
      throw Exception(
        'Tabel "BELUM TUNTAS" tidak ditemukan di dalam file.\n'
        'Pastikan di dalam sheet terdapat judul bagian bertuliskan "BELUM TUNTAS" tepat di atas baris nama kolom tabelnya.',
      );
    }
    return res;
  }

  static int parseOtomaxNumber(String raw) {
    String str = raw.trim();
    if (str.isEmpty) return 0;

    bool isAccountingNeg = false;
    if (str.startsWith('(') && str.endsWith(')')) {
      isAccountingNeg = true;
      str = str.substring(1, str.length - 1).trim();
    }

    str = str.replaceAll(RegExp(r'[Rr][Pp]'), '').replaceAll(' ', '');

    int val = 0;
    if (RegExp(r'^-?\d+\.\d{1,2}$').hasMatch(str)) {
      val = double.tryParse(str)?.round() ?? 0;
    } else if (RegExp(r'^-?\d+,\d{1,2}$').hasMatch(str)) {
      val = double.tryParse(str.replaceAll(',', '.'))?.round() ?? 0;
    } else {
      str = str.replaceAll('.', '').replaceAll(',', '');
      val = int.tryParse(str) ?? 0;
    }

    return isAccountingNeg ? -val.abs() : val;
  }

  static DateTime? parseOtomaxDate(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;

    final serialNum = double.tryParse(s);
    if (serialNum != null && serialNum > 30000 && serialNum < 80000) {
      final wholeDays = serialNum.floor();
      final fracSeconds = ((serialNum - wholeDays) * 86400).round();
      return DateTime(1899, 12, 30)
          .add(Duration(days: wholeDays, seconds: fracSeconds));
    }

    final isoTry = DateTime.tryParse(s);
    if (isoTry != null) return isoTry;

    final datePart = s.split(' ').first;
    final sep =
        datePart.contains('/') ? '/' : (datePart.contains('-') ? '-' : '');
    if (sep.isNotEmpty) {
      final parts = datePart.split(sep);
      if (parts.length == 3) {
        final p0 = int.tryParse(parts[0]);
        final p1 = int.tryParse(parts[1]);
        final p2 = int.tryParse(parts[2]);
        if (p0 != null && p1 != null && p2 != null) {
          if (parts[0].length == 4) {
            return DateTime(p0, p1, p2);
          }
          final fullYear = p2 < 100 ? 2000 + p2 : p2;
          return DateTime(fullYear, p1, p0);
        }
      }
    }
    return null;
  }

  static String formatDisplayDate(String raw, DateTime? parsedDt) {
    final s = raw.trim();
    final serialNum = double.tryParse(s);
    if (serialNum != null &&
        serialNum > 30000 &&
        serialNum < 80000 &&
        parsedDt != null) {
      final d = parsedDt.day.toString().padLeft(2, '0');
      final m = parsedDt.month.toString().padLeft(2, '0');
      final h = parsedDt.hour.toString().padLeft(2, '0');
      final min = parsedDt.minute.toString().padLeft(2, '0');
      return '$d/$m/${parsedDt.year} $h:$min';
    }
    return s;
  }

  static String normalizePhone(String raw) {
    String stripped = raw.trim().replaceAll(RegExp(r'\.0+$'), '');
    String clean = stripped.replaceAll(RegExp(r'[^0-9+]'), '');
    if (clean.startsWith('62')) {
      clean = '0${clean.substring(2)}';
    } else if (clean.startsWith('+62')) {
      clean = '0${clean.substring(3)}';
    }
    return clean;
  }

  static bool isTruthy(String val) {
    final v = val.trim().toUpperCase();
    return v == 'TRUE' ||
        v == '1' ||
        v == 'YA' ||
        v == 'YES' ||
        v == 'Y' ||
        v == 'SUSPEND' ||
        v == 'V' ||
        v == '✓';
  }
}

// ============================================================================
// EKSPOR CADANGAN EXCEL (.XLSX) PERSIS STRUKTUR TABEL BELUM TUNTAS
// ============================================================================
class BelumTuntasExcelExporter {
  static String _escapeXml(String input) {
    final cleaned = input.replaceAll(
      RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F]'),
      '',
    );
    return cleaned
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }

  static String _colIndexToLetters(int index) {
    int n = index + 1;
    final buf = StringBuffer();
    while (n > 0) {
      final rem = (n - 1) % 26;
      buf.writeCharCode(65 + rem);
      n = (n - 1) ~/ 26;
    }
    return buf.toString().split('').reversed.join();
  }

  static Uint8List buildBackupXlsx({
    required List<String> headers,
    required List<BelumTuntasItem> items,
  }) {
    final effectiveHeaders = headers.isNotEmpty
        ? headers
        : const [
            'NO',
            'SUS',
            'UPLINE',
            'ID',
            'NAMA TOKO',
            'PENJAB',
            'JADWAL',
            'AKTIVITAS TERAKHIR',
            'LIMIT',
            'SALDO',
          ];

    final sheetBuf = StringBuffer();
    sheetBuf.writeln('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>');
    sheetBuf.writeln(
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">');
    sheetBuf.writeln('<sheetData>');

    sheetBuf.writeln(
        '<row r="1"><c r="A1" t="inlineStr" s="1"><is><t>BELUM TUNTAS</t></is></c></row>');

    sheetBuf.write('<row r="2">');
    for (int c = 0; c < effectiveHeaders.length; c++) {
      final ref = '${_colIndexToLetters(c)}2';
      final val = _escapeXml(effectiveHeaders[c]);
      sheetBuf.write(
          '<c r="$ref" t="inlineStr" s="1"><is><t xml:space="preserve">$val</t></is></c>');
    }
    sheetBuf.writeln('</row>');

    for (int i = 0; i < items.length; i++) {
      final rowNum = i + 3;
      final item = items[i];
      final values = item.rawValues.isNotEmpty
          ? item.rawValues
          : [
              '${i + 1}',
              item.isSuspend ? 'TRUE' : 'FALSE',
              item.kodeUpline,
              item.kode,
              item.nama,
              item.namaPemilik,
              item.jadwal,
              item.tglAktivitas,
              '${item.limitSaldo}',
              '${item.saldo}',
            ];

      sheetBuf.write('<row r="$rowNum">');
      for (int c = 0; c < effectiveHeaders.length; c++) {
        final ref = '${_colIndexToLetters(c)}$rowNum';
        final rawCell = c < values.length ? values[c] : '';
        final escaped = _escapeXml(rawCell);
        sheetBuf.write(
            '<c r="$ref" t="inlineStr"><is><t xml:space="preserve">$escaped</t></is></c>');
      }
      sheetBuf.writeln('</row>');
    }

    sheetBuf.writeln('</sheetData>');
    sheetBuf.writeln('</worksheet>');

    const contentTypesXml = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
  <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
  <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
</Types>''';

    const rootRelsXml = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
</Relationships>''';

    const workbookXml = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
  <sheets>
    <sheet name="BELUM TUNTAS" sheetId="1" r:id="rId1"/>
  </sheets>
</workbook>''';

    const workbookRelsXml = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
</Relationships>''';

    const stylesXml = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><b/><sz val="11"/><name val="Calibri"/></font>
  </fonts>
  <fills count="3">
    <fill><patternFill patternType="none"/></fill>
    <fill><patternFill patternType="gray125"/></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FFE0E7FF"/></patternFill></fill>
  </fills>
  <borders count="1">
    <border><left/><right/><top/><bottom/><diagonal/></border>
  </borders>
  <cellStyleXfs count="1">
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
  </cellStyleXfs>
  <cellXfs count="2">
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
    <xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1"/>
  </cellXfs>
</styleSheet>''';

    final archive = Archive();
    void addXml(String path, String xml) {
      final bytes = utf8.encode(xml);
      archive.addFile(ArchiveFile(path, bytes.length, bytes));
    }

    addXml('[Content_Types].xml', contentTypesXml);
    addXml('_rels/.rels', rootRelsXml);
    addXml('xl/workbook.xml', workbookXml);
    addXml('xl/_rels/workbook.xml.rels', workbookRelsXml);
    addXml('xl/styles.xml', stylesXml);
    addXml('xl/worksheets/sheet1.xml', sheetBuf.toString());

    final zipped = ZipEncoder().encode(archive);
    if (zipped == null) {
      throw Exception('Gagal mengemas file Excel (.xlsx).');
    }
    return Uint8List.fromList(zipped);
  }
}

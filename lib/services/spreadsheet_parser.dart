import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;

const String kDefaultOneDriveUrl =
    '';

class ParsedBelumTuntasTable {
  final String sourceSheet;
  final List<String> headers;
  final List<List<String>> rows;
  final dynamic extraPhoneMap;

  ParsedBelumTuntasTable({
    required this.sourceSheet,
    required this.headers,
    required this.rows,
    required this.extraPhoneMap,
  });
}

class SpreadsheetParser {
  static bool isTruthy(String val) {
    final v = val.trim().toLowerCase();
    return v == '1' ||
        v == 'true' ||
        v == 'ya' ||
        v == 'yes' ||
        v == 'aktif' ||
        v == 'y' ||
        v == 'v' ||
        v == '✓' ||
        v == '✔';
  }

  static int parseOtomaxNumber(String raw) {
    var s = raw.trim();
    if (s.isEmpty || s == '-') return 0;

    bool isNeg = false;
    if (s.startsWith('(') && s.endsWith(')')) {
      isNeg = true;
      s = s.substring(1, s.length - 1);
    }
    if (s.contains('-')) {
      isNeg = true;
    }

    s = s.replaceAll(RegExp(r'rp', caseSensitive: false), '').trim();
    s = s.replaceAll(RegExp(r'[.,]00$'), '');
    final digits = s.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.isEmpty) return 0;

    final val = int.tryParse(digits) ?? 0;
    return isNeg ? -val : val;
  }

  static DateTime? parseOtomaxDate(String raw) {
    final s = raw.trim();
    if (s.isEmpty || s == '-') return null;

    // Excel serial number
    final serial = double.tryParse(s);
    if (serial != null && serial > 20000 && serial < 90000) {
      return DateTime(1899, 12, 30).add(Duration(days: serial.floor()));
    }

    // ISO yyyy-MM-dd
    final isoMatch = RegExp(r'^(\d{4})[-/](\d{1,2})[-/](\d{1,2})').firstMatch(s);
    if (isoMatch != null) {
      final y = int.parse(isoMatch.group(1)!);
      final m = int.parse(isoMatch.group(2)!);
      final d = int.parse(isoMatch.group(3)!);
      return DateTime(y, m, d);
    }

    // dd/MM/yyyy atau dd-MM-yyyy
    final dmyMatch =
        RegExp(r'^(\d{1,2})[-/.](\d{1,2})[-/.](\d{2,4})').firstMatch(s);
    if (dmyMatch != null) {
      final d = int.parse(dmyMatch.group(1)!);
      final m = int.parse(dmyMatch.group(2)!);
      var y = int.parse(dmyMatch.group(3)!);
      if (y < 100) y += 2000;
      if (m >= 1 && m <= 12 && d >= 1 && d <= 31) {
        return DateTime(y, m, d);
      }
    }

    return DateTime.tryParse(s);
  }

  static String formatDisplayDate(String raw, DateTime? dt) {
    final trimmed = raw.trim();
    if (dt == null) return trimmed;
    final d = dt.day.toString().padLeft(2, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final timeMatch = RegExp(r'(\d{1,2}[:.]\d{2})').firstMatch(trimmed);
    if (timeMatch != null) {
      return '$d/$m/${dt.year} ${timeMatch.group(1)}';
    }
    return '$d/$m/${dt.year}';
  }

  static String normalizePhone(String raw) {
    var digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.isEmpty) return '';
    if (digits.startsWith('62')) {
      digits = '0${digits.substring(2)}';
    } else if (digits.startsWith('8')) {
      digits = '0$digits';
    }
    return digits;
  }

  // ==========================================================================
  // UNDUH FILE DARI ONEDRIVE (1drv.ms / onedrive.live.com)
  // ==========================================================================
  static String _toOneDriveShareApiUrl(String shareUrl) {
    final trimmed = shareUrl.trim();
    final b64 = base64Url.encode(utf8.encode(trimmed)).replaceAll('=', '');
    return 'https://api.onedrive.com/v1.0/shares/u!$b64/root/content';
  }

  static Future<Uint8List> downloadOneDriveBytes(String url) async {
    final cleanUrl = url.trim();
    if (cleanUrl.isEmpty) {
      throw Exception('Link OneDrive masih kosong.');
    }

    final client = http.Client();
    try {
      // 1. Coba jalur langsung Microsoft Shares API (cepat & tanpa halaman HTML)
      try {
        final apiUri = Uri.parse(_toOneDriveShareApiUrl(cleanUrl));
        final apiRes = await client
            .get(apiUri, headers: {'User-Agent': 'Mozilla/5.0'})
            .timeout(const Duration(seconds: 20));
        if (apiRes.statusCode == 200 &&
            apiRes.bodyBytes.length > 200 &&
            !_looksLikeHtml(apiRes.bodyBytes)) {
          return apiRes.bodyBytes;
        }
      } catch (_) {}

      // 2. Fallback: ikuti redirect HTTP dari 1drv.ms dengan cookie
      var currentUri = Uri.parse(cleanUrl);
      if (currentUri.host.contains('onedrive.live.com') &&
          !currentUri.queryParameters.containsKey('download')) {
        final qp = Map<String, String>.from(currentUri.queryParameters);
        qp['download'] = '1';
        currentUri = currentUri.replace(queryParameters: qp);
      }

      final cookies = <String, String>{};
      for (int hop = 0; hop < 8; hop++) {
        final req = http.Request('GET', currentUri);
        req.followRedirects = false;
        req.headers['User-Agent'] =
            'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/124.0 Mobile Safari/537.36';
        if (cookies.isNotEmpty) {
          req.headers['Cookie'] =
              cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');
        }

        final streamed =
            await client.send(req).timeout(const Duration(seconds: 20));
        final setCookie = streamed.headers['set-cookie'];
        if (setCookie != null) {
          for (final part in setCookie.split(',')) {
            final kv = part.split(';').first.trim();
            final eq = kv.indexOf('=');
            if (eq > 0) {
              cookies[kv.substring(0, eq).trim()] = kv.substring(eq + 1).trim();
            }
          }
        }

        final status = streamed.statusCode;
        final loc = streamed.headers['location'];
        if (status >= 300 && status < 400 && loc != null && loc.isNotEmpty) {
          await streamed.stream.drain();
          currentUri = currentUri.resolve(loc);
          continue;
        }

        final bytes = await streamed.stream
            .toBytes()
            .timeout(const Duration(seconds: 25));
        if (status != 200) {
          throw Exception('Server OneDrive merespons HTTP $status.');
        }
        if (_looksLikeHtml(bytes)) {
          throw Exception(
            'OneDrive mengembalikan halaman web, bukan file Excel. Pastikan link berbagi diatur ke "Anyone with the link can view".',
          );
        }
        return bytes;
      }

      throw Exception('Terlalu banyak pengalihan (redirect) dari OneDrive.');
    } finally {
      client.close();
    }
  }

  static bool _looksLikeHtml(Uint8List bytes) {
    if (bytes.length < 20) return false;
    if (bytes[0] == 0x50 && bytes[1] == 0x4B) return false; // ZIP / .xlsx
    final head = utf8
        .decode(bytes.sublist(0, bytes.length > 300 ? 300 : bytes.length),
            allowMalformed: true)
        .trimLeft()
        .toLowerCase();
    return head.startsWith('<!doctype') ||
        head.startsWith('<html') ||
        head.contains('<head');
  }

  static Future>>> downloadAndParseOneDrive(
      String url) async {
    final bytes = await downloadOneDriveBytes(url);
    return parseSpreadsheetBytes(bytes, fileName: 'onedrive.xlsx');
  }

  static Future>>> downloadFromOneDrive(
      String url) async {
    return downloadAndParseOneDrive(url);
  }

  // ==========================================================================
  // BACA FILE .XLSX / .CSV / .XLS DI BACKGROUND ISOLATE (ANTI-MACET)
  // ==========================================================================
  static Future>>> parseSpreadsheetBytes(
    Uint8List bytes, {
    String fileName = 'data.xlsx',
  }) async {
    if (bytes.isEmpty) {
      throw Exception('File kosong (0 byte).');
    }
    return Isolate.run(() => _decodeBytesSync(bytes, fileName));
  }

  static Map<String, List<List<String>>> _decodeBytesSync(
    Uint8List bytes,
    String fileName,
  ) {
    // Cek signature ZIP (PK\x03\x04) untuk .xlsx
    if (bytes.length >= 4 &&
        bytes[0] == 0x50 &&
        bytes[1] == 0x4B &&
        bytes[2] == 0x03 &&
        bytes[3] == 0x04) {
      return _decodeXlsxZip(bytes);
    }

    // Fallback CSV / TSV / teks
    final text = utf8.decode(bytes, allowMalformed: true);
    final lines = const LineSplitter().convert(text);
    final rows = <List<String>>[];
    final sep = text.contains('\t')
        ? '\t'
        : (text.contains(';') ? ';' : ',');
    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      rows.add(line.split(sep).map((c) => c.trim()).toList());
    }
    final cleanName = fileName.replaceAll(RegExp(r'\.[^.]+$'), '');
    return {cleanName.isEmpty ? 'Sheet1' : cleanName: rows};
  }

  static Map<String, List<List<String>>> _decodeXlsxZip(Uint8List bytes) {
    final lt = String.fromCharCode(60); // aman dari pemotongan clipboard
    final gt = String.fromCharCode(62);

    final archive = ZipDecoder().decodeBytes(bytes);
    final fileMap = <String, ArchiveFile>{};
    for (final f in archive.files) {
      if (f.isFile) {
        fileMap[f.name.replaceAll('\\', '/')] = f;
      }
    }

    // 1. Baca sharedStrings.xml
    final sharedStrings = <String>[];
    final ssFile = fileMap['xl/sharedStrings.xml'];
    if (ssFile != null) {
      final ssXml =
          utf8.decode(ssFile.content as List<int>, allowMalformed: true);
      final siOpen = '${lt}si';
      final siClose = '$lt/si$gt';
      int pos = 0;
      int guard = 0;
      while (guard++ < 300000) {
        final s = ssXml.indexOf(siOpen, pos);
        if (s == -1) break;
        final e = ssXml.indexOf(siClose, s);
        if (e == -1) break;
        final block = ssXml.substring(s, e + siClose.length);
        sharedStrings.add(_extractTextNodes(block, lt, gt));
        pos = e + siClose.length;
      }
    }

    // 2. Petakan nama sheet dari workbook.xml & rels
    final relTargets = <String, String>{};
    final relsFile = fileMap['xl/_rels/workbook.xml.rels'];
    if (relsFile != null) {
      final relsXml =
          utf8.decode(relsFile.content as List<int>, allowMalformed: true);
      final relOpen = '${lt}Relationship';
      int pos = 0;
      int guard = 0;
      while (guard++ < 500) {
        final s = relsXml.indexOf(relOpen, pos);
        if (s == -1) break;
        final e = relsXml.indexOf(gt, s);
        if (e == -1) break;
        final tag = relsXml.substring(s, e + 1);
        final id = _attr(tag, 'Id');
        var target = _attr(tag, 'Target');
        if (id.isNotEmpty && target.isNotEmpty) {
          if (target.startsWith('/')) target = target.substring(1);
          if (!target.startsWith('xl/')) target = 'xl/$target';
          relTargets[id] = target;
        }
        pos = e + 1;
      }
    }

    final sheetEntries = <MapEntry<String, String>>[];
    final wbFile = fileMap['xl/workbook.xml'];
    if (wbFile != null) {
      final wbXml =
          utf8.decode(wbFile.content as List<int>, allowMalformed: true);
      final shOpen = '${lt}sheet ';
      int pos = 0;
      int guard = 0;
      while (guard++ < 200) {
        final s = wbXml.indexOf(shOpen, pos);
        if (s == -1) break;
        final e = wbXml.indexOf(gt, s);
        if (e == -1) break;
        final tag = wbXml.substring(s, e + 1);
        final name = _unescapeXml(_attr(tag, 'name'));
        final rId = _attr(tag, 'r:id');
        final path = relTargets[rId] ?? '';
        if (name.isNotEmpty && path.isNotEmpty && fileMap.containsKey(path)) {
          sheetEntries.add(MapEntry(name, path));
        }
        pos = e + 1;
      }
    }

    if (sheetEntries.isEmpty) {
      final wsPaths = fileMap.keys
          .where((k) => k.startsWith('xl/worksheets/sheet') && k.endsWith('.xml'))
          .toList()
        ..sort();
      for (int i = 0; i < wsPaths.length; i++) {
        sheetEntries.add(MapEntry('Sheet${i + 1}', wsPaths[i]));
      }
    }

    // 3. Parse setiap worksheet
    final result = <String, List<List<String>>>{};
    for (final entry in sheetEntries) {
      final wsFile = fileMap[entry.value];
      if (wsFile == null) continue;
      final wsXml =
          utf8.decode(wsFile.content as List<int>, allowMalformed: true);
      result[entry.key] = _parseWorksheetXml(wsXml, sharedStrings, lt, gt);
    }

    if (result.isEmpty) {
      throw Exception('Tidak ada sheet yang terbaca di dalam file .xlsx.');
    }
    return result;
  }

  static List<List<String>> _parseWorksheetXml(
    String xml,
    List<String> sharedStrings,
    String lt,
    String gt,
  ) {
    final rows = <List<String>>[];
    final rowOpen = '${lt}row';
    final rowClose = '$lt/row$gt';
    final cellOpen = '${lt}c';
    final cellClose = '$lt/c$gt';
    final vOpen = '$lt' 'v$gt';
    final vClose = '$lt/v$gt';

    int pos = 0;
    int rowGuard = 0;
    int emptyStreak = 0;

    while (rowGuard++ < 35000) {
      final rStart = xml.indexOf(rowOpen, pos);
      if (rStart == -1) break;
      final rTagEnd = xml.indexOf(gt, rStart);
      if (rTagEnd == -1) break;

      // Lewati self-closing <row .../>
      if (xml[rTagEnd - 1] == '/') {
        pos = rTagEnd + 1;
        continue;
      }

      final rEnd = xml.indexOf(rowClose, rTagEnd);
      if (rEnd == -1) break;

      final rowContent = xml.substring(rTagEnd + 1, rEnd);
      pos = rEnd + rowClose.length;

      final rowCells = <int, String>{};
      int maxCol = -1;
      int cPos = 0;
      int cellGuard = 0;

      while (cellGuard++ < 250) {
        final cStart = rowContent.indexOf(cellOpen, cPos);
        if (cStart == -1) break;
        final nextChar = cStart + cellOpen.length < rowContent.length
            ? rowContent[cStart + cellOpen.length]
            : '';
        if (nextChar != ' ' && nextChar != gt && nextChar != '/') {
          cPos = cStart + cellOpen.length;
          continue;
        }

        final cTagEnd = rowContent.indexOf(gt, cStart);
        if (cTagEnd == -1) break;
        final cTag = rowContent.substring(cStart, cTagEnd + 1);
        final ref = _attr(cTag, 'r');
        final type = _attr(cTag, 't');
        final colIdx = ref.isNotEmpty ? _colLettersToIndex(ref) : (maxCol + 1);

        if (rowContent[cTagEnd - 1] == '/') {
          cPos = cTagEnd + 1;
          continue;
        }

        final cEnd = rowContent.indexOf(cellClose, cTagEnd);
        if (cEnd == -1) break;
        final cellBody = rowContent.substring(cTagEnd + 1, cEnd);
        cPos = cEnd + cellClose.length;

        if (colIdx < 0 || colIdx > 80) continue;

        String val = '';
        if (type == 'inlineStr') {
          val = _extractTextNodes(cellBody, lt, gt);
        } else {
          final vs = cellBody.indexOf(vOpen);
          if (vs != -1) {
            final ve = cellBody.indexOf(vClose, vs + vOpen.length);
            if (ve != -1) {
              val = cellBody.substring(vs + vOpen.length, ve).trim();
            }
          }
          if (type == 's') {
            final idx = int.tryParse(val) ?? -1;
            val = (idx >= 0 && idx < sharedStrings.length)
                ? sharedStrings[idx]
                : '';
          } else if (type == 'str') {
            val = _unescapeXml(val);
          } else if (type == 'b') {
            val = val == '1' ? 'TRUE' : 'FALSE';
          }
        }

        if (val.isNotEmpty) {
          rowCells[colIdx] = val;
          if (colIdx > maxCol) maxCol = colIdx;
        }
      }

      if (maxCol == -1) {
        emptyStreak++;
        if (emptyStreak > 40) break; // hentikan scan baris kosong panjang di bawah
        continue;
      }

      emptyStreak = 0;
      final rowList = List<String>.filled(maxCol + 1, '');
      rowCells.forEach((k, v) => rowList[k] = v);
      rows.add(rowList);
    }

    return rows;
  }

  static String _extractTextNodes(String xml, String lt, String gt) {
    final tOpen = '${lt}t';
    final tClose = '$lt/t$gt';
    final buf = StringBuffer();
    int pos = 0;
    int guard = 0;
    while (guard++ < 500) {
      final s = xml.indexOf(tOpen, pos);
      if (s == -1) break;
      final after = s + tOpen.length < xml.length ? xml[s + tOpen.length] : '';
      if (after != gt && after != ' ' && after != '/') {
        pos = s + tOpen.length;
        continue;
      }
      final tagEnd = xml.indexOf(gt, s);
      if (tagEnd == -1) break;
      if (xml[tagEnd - 1] == '/') {
        pos = tagEnd + 1;
        continue;
      }
      final e = xml.indexOf(tClose, tagEnd);
      if (e == -1) break;
      buf.write(xml.substring(tagEnd + 1, e));
      pos = e + tClose.length;
    }
    return _unescapeXml(buf.toString());
  }

  static String _attr(String tag, String name) {
    final pat = RegExp('$name\\s*=\\s*["\']([^"\']*)["\']');
    final m = pat.firstMatch(tag);
    return m != null ? m.group(1)! : '';
  }

  static int _colLettersToIndex(String cellRef) {
    int col = 0;
    for (int i = 0; i < cellRef.length; i++) {
      final code = cellRef.codeUnitAt(i);
      if (code >= 65 && code <= 90) {
        col = col * 26 + (code - 64);
      } else if (code >= 97 && code <= 122) {
        col = col * 26 + (code - 96);
      } else {
        break;
      }
    }
    return col - 1;
  }

  static String _unescapeXml(String s) {
    if (!s.contains('&')) return s;
    return s
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', String.fromCharCode(60))
        .replaceAll('&gt;', String.fromCharCode(62))
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&#10;', '\n')
        .replaceAll('&#13;', '');
  }

  // ==========================================================================
  // EKSTRAK TABEL KHUSUS "BELUM TUNTAS"
  // ==========================================================================
  static ParsedBelumTuntasTable? tryExtractBelumTuntasTable(
      Map<String, List<List<String>>> sheetsMap) {
    try {
      return extractBelumTuntasTable(sheetsMap);
    } catch (_) {
      return null;
    }
  }

  static ParsedBelumTuntasTable extractBelumTuntasTable(
      Map<String, List<List<String>>> sheetsMap) {
    // Kumpulkan peta nomor HP dari sheet Pengirim jika tersedia
    final extraPhones = <String, List<String>>{};
    for (final entry in sheetsMap.entries) {
      final rows = entry.value;
      if (rows.length < 2) continue;
      final headLower = rows.first.map((e) => e.toLowerCase().trim()).toList();
      final idxNo = headLower.indexWhere((h) =>
          h.contains('pengirim') || h.contains('nomor') || h == 'hp' || h == 'no hp');
      final idxKd = headLower.indexWhere(
          (h) => h.contains('kode') || h == 'id' || h.contains('id rs'));
      if (idxNo >= 0 && idxKd >= 0) {
        for (final r in rows.skip(1)) {
          if (idxKd >= r.length || idxNo >= r.length) continue;
          final k = r[idxKd].trim().toUpperCase();
          final p = normalizePhone(r[idxNo]);
          if (k.isNotEmpty && p.startsWith('08') && p.length >= 9) {
            extraPhones.putIfAbsent(k, () => []);
            if (!extraPhones[k]!.contains(p)) extraPhones[k]!.add(p);
          }
        }
      }
    }

    for (final entry in sheetsMap.entries) {
      final sheetName = entry.key;
      final rows = entry.value;
      if (rows.isEmpty) continue;

      int markerRow = -1;
      for (int r = 0; r < rows.length; r++) {
        final joined = rows[r].join(' ').toUpperCase();
        if (joined.contains('BELUM TUNTAS')) {
          markerRow = r;
          break;
        }
      }

      if (markerRow == -1 &&
          !sheetName.toUpperCase().contains('BELUM TUNTAS') &&
          !sheetName.toUpperCase().contains('TAGIHAN')) {
        continue;
      }

      int headerRow = markerRow >= 0 ? markerRow + 1 : 0;
      for (int r = headerRow; r < rows.length && r <= headerRow + 4; r++) {
        final joined = rows[r].join(' ').toLowerCase();
        if (joined.contains('id') ||
            joined.contains('kode') ||
            joined.contains('nama') ||
            joined.contains('saldo') ||
            joined.contains('tagihan')) {
          headerRow = r;
          break;
        }
      }

      if (headerRow >= rows.length) continue;
      final headers = rows[headerRow].map((h) => h.trim()).toList();
      final dataRows = <List<String>>[];

      for (int r = headerRow + 1; r < rows.length; r++) {
        final row = rows[r];
        final nonEmpty = row.where((c) => c.trim().isNotEmpty).toList();
        if (nonEmpty.isEmpty) {
          if (dataRows.isNotEmpty) break;
          continue;
        }
        final upperFirst = nonEmpty.first.trim().toUpperCase();
        if (upperFirst == 'TOTAL' ||
            upperFirst.startsWith('TOTAL ') ||
            upperFirst.startsWith('JUMLAH')) {
          break;
        }
        dataRows.add(row);
      }

      if (dataRows.isNotEmpty) {
        return ParsedBelumTuntasTable(
          sourceSheet: sheetName,
          headers: headers,
          rows: dataRows,
          extraPhoneMap: extraPhones,
        );
      }
    }

    throw Exception(
      'Tabel "BELUM TUNTAS" tidak ditemukan di sheet mana pun (${sheetsMap.keys.join(", ")}).',
    );
  }
}

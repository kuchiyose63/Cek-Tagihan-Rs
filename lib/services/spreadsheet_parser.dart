import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import '../models/billing_models.dart';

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

    final serial = double.tryParse(s);
    if (serial != null && serial > 20000 && serial < 90000) {
      return DateTime(1899, 12, 30).add(Duration(days: serial.floor()));
    }

    final isoMatch =
        RegExp(r'^(\d{4})[-/](\d{1,2})[-/](\d{1,2})').firstMatch(s);
    if (isoMatch != null) {
      final y = int.parse(isoMatch.group(1)!);
      final m = int.parse(isoMatch.group(2)!);
      final d = int.parse(isoMatch.group(3)!);
      return DateTime(y, m, d);
    }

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
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.contains('@')) return '';
    var digits = trimmed.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.isEmpty) return '';
    if (digits.startsWith('62')) {
      digits = '0${digits.substring(2)}';
    } else if (digits.startsWith('8')) {
      digits = '0$digits';
    }
    return digits;
  }

  // ==========================================================================
  // UNDUH FILE EXCEL DARI ONEDRIVE (MENDUKUNG FORMAT BARU 1drv.ms/x/c/...)
  // ==========================================================================
  static String _toOneDriveShareApiUrl(String shareUrl) {
    final trimmed = shareUrl.trim();
    final b64 = base64Url.encode(utf8.encode(trimmed)).replaceAll('=', '');
    return 'https://api.onedrive.com/v1.0/shares/u!$b64/root/content';
  }

  static Future<Uint8List> _readResponseBytes(HttpClientResponse res) async {
    final chunks = await res
        .fold<List<int>>(<int>[], (prev, element) => prev..addAll(element))
        .timeout(const Duration(seconds: 25));
    return Uint8List.fromList(chunks);
  }

  static Future<String?> _fetchBadgerToken(HttpClient client) async {
    try {
      final req = await client
          .postUrl(Uri.parse('https://api.badger.store.core.windows.net/v1.0/token'))
          .timeout(const Duration(seconds: 12));
      req.headers.contentType = ContentType.json;
      req.write('{"appId":"5cbed6ac-a083-4e14-b191-b4ba07653de2"}');
      final res = await req.close().timeout(const Duration(seconds: 12));
      if (res.statusCode == 200) {
        final body = await utf8.decoder.bind(res).join();
        final data = jsonDecode(body);
        if (data is Map && data['token'] != null) {
          return data['token'].toString();
        }
      } else {
        await res.drain<void>();
      }
    } catch (_) {}
    return null;
  }

  static Uri _forceDirectDownloadUri(Uri uri) {
    final host = uri.host.toLowerCase();
    final path = uri.path;

    // Format SharePoint-migrated OneDrive (/personal/<cid>/_layouts/15/Doc.aspx)
    if (path.toLowerCase().contains('/_layouts/15/doc.aspx')) {
      final newPath = path.replaceAll(
        RegExp(r'/_layouts/15/doc\.aspx', caseSensitive: false),
        '/_layouts/15/download.aspx',
      );
      return uri.replace(path: newPath);
    }

    // Format onedrive.live.com viewer (view.aspx / edit.aspx / redir)
    if (host.contains('onedrive.live.com')) {
      var newPath = path;
      if (newPath.toLowerCase().endsWith('/view.aspx') ||
          newPath.toLowerCase().endsWith('/edit.aspx')) {
        newPath = newPath.replaceAll(
          RegExp(r'/(view|edit)\.aspx$', caseSensitive: false),
          '/download.aspx',
        );
      }
      final qp = Map<String, String>.from(uri.queryParameters);
      qp['download'] = '1';
      return uri.replace(path: newPath, queryParameters: qp);
    }

    return uri;
  }

  static String? _extractDownloadUrlFromHtml(String html) {
    final patterns = <RegExp>[
      RegExp(r'"@content\.downloadUrl"\s*:\s*"([^"]+)"'),
      RegExp(r'"downloadUrl"\s*:\s*"([^"]+)"'),
      RegExp(r'"FileGetUrl"\s*:\s*"([^"]+)"'),
      RegExp(r'"download"\s*:\s*"(https:[^"]+)"'),
    ];
    for (final pat in patterns) {
      final m = pat.firstMatch(html);
      if (m != null && m.group(1) != null) {
        var u = m.group(1)!;
        u = u
            .replaceAll(r'\u0026', '&')
            .replaceAll(r'\u003d', '=')
            .replaceAll(r'\u002f', '/')
            .replaceAll(r'\/', '/')
            .replaceAll('&amp;', '&');
        if (u.startsWith('http')) return u;
      }
    }
    return null;
  }

  static Future<Uint8List> _downloadWithRedirects(
    HttpClient client,
    Uri startUri, {
    Map<String, String>? extraHeaders,
    bool forceDownloadParam = true,
  }) async {
    var currentUri =
        forceDownloadParam ? _forceDirectDownloadUri(startUri) : startUri;
    final cookies = <Cookie>[];

    for (int hop = 0; hop < 10; hop++) {
      final req =
          await client.getUrl(currentUri).timeout(const Duration(seconds: 20));
      req.followRedirects = false;
      if (extraHeaders != null) {
        extraHeaders.forEach((k, v) => req.headers.set(k, v));
      }
      if (cookies.isNotEmpty) {
        req.cookies.addAll(cookies);
      }

      final res = await req.close().timeout(const Duration(seconds: 20));
      if (res.cookies.isNotEmpty) {
        cookies.addAll(res.cookies);
      }

      final status = res.statusCode;
      final loc = res.headers.value(HttpHeaders.locationHeader);
      if (status >= 300 && status < 400 && loc != null && loc.isNotEmpty) {
        await res.drain<void>();
        var nextUri = currentUri.resolve(loc);
        if (forceDownloadParam) {
          nextUri = _forceDirectDownloadUri(nextUri);
        }
        currentUri = nextUri;
        continue;
      }

      final bytes = await _readResponseBytes(res);
      if (status == 200 && bytes.length > 200 && !_looksLikeHtml(bytes)) {
        return bytes;
      }

      // Jika masih berupa halaman HTML, coba ekstrak URL unduhan di dalam HTML
      if (_looksLikeHtml(bytes)) {
        final htmlText = utf8.decode(bytes, allowMalformed: true);
        final embeddedUrl = _extractDownloadUrlFromHtml(htmlText);
        if (embeddedUrl != null) {
          final directUri = Uri.parse(embeddedUrl);
          if (directUri.toString() != currentUri.toString()) {
            currentUri = directUri;
            forceDownloadParam = false;
            continue;
          }
        }
      }

      throw Exception(
        'HTTP $status dari ${currentUri.host}${currentUri.path}',
      );
    }

    throw Exception('Terlalu banyak pengalihan (redirect) dari OneDrive.');
  }

  static Future<Uint8List> downloadExcelFromOneDrive(String url) async {
    final cleanUrl = url.trim();
    if (cleanUrl.isEmpty) {
      throw Exception(
          'Link OneDrive masih kosong. Ketuk tombol "OneDrive" untuk mengisi link.');
    }

    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 20);
    client.userAgent =
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

    String lastErr = '';
    try {
      // 1. Jalur Microsoft Shares API + Badger Anonymous Token (mendukung 1drv.ms/x/c/...)
      final apiUri = Uri.parse(_toOneDriveShareApiUrl(cleanUrl));
      final badgerToken = await _fetchBadgerToken(client);
      if (badgerToken != null && badgerToken.isNotEmpty) {
        try {
          return await _downloadWithRedirects(
            client,
            apiUri,
            extraHeaders: <String, String>{
              'Authorization': 'Badger $badgerToken',
              'Prefer': 'autoredeem',
            },
            forceDownloadParam: false,
          );
        } catch (e) {
          lastErr = e.toString();
        }
      }

      // 2. Jalur Microsoft Shares API tanpa token
      try {
        return await _downloadWithRedirects(
          client,
          apiUri,
          extraHeaders: const <String, String>{'Prefer': 'autoredeem'},
          forceDownloadParam: false,
        );
      } catch (e) {
        lastErr = e.toString();
      }

      // 3. Jalur redirect langsung dengan transformasi download=1 / download.aspx
      try {
        return await _downloadWithRedirects(
          client,
          Uri.parse(cleanUrl),
          forceDownloadParam: true,
        );
      } catch (e) {
        lastErr = e.toString();
      }

      throw Exception(
        'Gagal mengunduh file Excel dari OneDrive ($lastErr). '
        'Coba salin ulang link dari tombol "Share -> Copy link" di OneDrive lalu simpan di menu OneDrive.',
      );
    } finally {
      client.close(force: true);
    }
  }

  static bool _looksLikeHtml(Uint8List bytes) {
    if (bytes.length < 20) return false;
    if (bytes[0] == 0x50 && bytes[1] == 0x4B) return false;
    final sample = bytes.sublist(0, bytes.length > 400 ? 400 : bytes.length);
    final head =
        utf8.decode(sample, allowMalformed: true).trimLeft().toLowerCase();
    final lt = String.fromCharCode(60);
    return head.startsWith('$lt!doctype') ||
        head.startsWith('${lt}html') ||
        head.contains('${lt}head') ||
        head.contains('${lt}script');
  }

  // ==========================================================================
  // BACA FILE .XLSX / .CSV
  // ==========================================================================
  static dynamic parseSpreadsheetBytes(
    Uint8List bytes, [
    String fileName = 'data.xlsx',
  ]) {
    if (bytes.isEmpty) {
      throw Exception('File kosong (0 byte).');
    }
    return _decodeBytesSync(bytes, fileName);
  }

  static dynamic _decodeBytesSync(
    Uint8List bytes,
    String fileName,
  ) {
    if (bytes.length >= 4 &&
        bytes[0] == 0x50 &&
        bytes[1] == 0x4B &&
        bytes[2] == 0x03 &&
        bytes[3] == 0x04) {
      return _decodeXlsxZip(bytes);
    }

    final text = utf8.decode(bytes, allowMalformed: true);
    final lines = const LineSplitter().convert(text);
    final List<dynamic> rows = [];
    final sep = text.contains('\t')
        ? '\t'
        : (text.contains(';') ? ';' : ',');
    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      rows.add(line.split(sep).map((c) => c.trim()).toList());
    }
    final cleanName = fileName.replaceAll(RegExp(r'\.[^.]+$'), '');
    final Map<String, dynamic> csvResult = {
      cleanName.isEmpty ? 'Sheet1' : cleanName: rows.cast<List<String>>(),
    };
    return csvResult.cast<String, List<List<String>>>();
  }

  static dynamic _decodeXlsxZip(Uint8List bytes) {
    final lt = String.fromCharCode(60);
    final gt = String.fromCharCode(62);

    final archive = ZipDecoder().decodeBytes(bytes);
    final fileMap = <String, ArchiveFile>{};
    for (final f in archive.files) {
      if (f.isFile) {
        fileMap[f.name.replaceAll('\\', '/')] = f;
      }
    }

    // 1. sharedStrings.xml
    final sharedStrings = <String>[];
    final ssFile = fileMap['xl/sharedStrings.xml'];
    if (ssFile != null) {
      final ssXml =
          utf8.decode(ssFile.content as List<int>, allowMalformed: true);
      final siOpen = '${lt}si';
      final siClose = '$lt/si$gt';
      int pos = 0;
      int guard = 0;
      while (guard++ < 500000) {
        final s = ssXml.indexOf(siOpen, pos);
        if (s == -1) break;
        final e = ssXml.indexOf(siClose, s);
        if (e == -1) break;
        final block = ssXml.substring(s, e + siClose.length);
        sharedStrings.add(_extractTextNodes(block, lt, gt));
        pos = e + siClose.length;
      }
    }

    // 2. workbook.xml & rels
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

    final sheetNames = <String>[];
    final sheetPaths = <String>[];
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
          sheetNames.add(name);
          sheetPaths.add(path);
        }
        pos = e + 1;
      }
    }

    if (sheetNames.isEmpty) {
      final wsPaths = fileMap.keys
          .where((k) => k.startsWith('xl/worksheets/sheet') && k.endsWith('.xml'))
          .toList()
        ..sort();
      for (int i = 0; i < wsPaths.length; i++) {
        sheetNames.add('Sheet${i + 1}');
        sheetPaths.add(wsPaths[i]);
      }
    }

    // 3. Parse setiap worksheet (batas 150.000 baris agar sheet Pengirim besar terbaca penuh)
    final Map<String, dynamic> result = {};
    for (int i = 0; i < sheetNames.length; i++) {
      final wsFile = fileMap[sheetPaths[i]];
      if (wsFile == null) continue;
      final wsXml =
          utf8.decode(wsFile.content as List<int>, allowMalformed: true);
      result[sheetNames[i]] = _parseWorksheetXml(wsXml, sharedStrings, lt, gt);
    }

    if (result.isEmpty) {
      throw Exception('Tidak ada sheet yang terbaca di dalam file .xlsx.');
    }
    return result.cast<String, List<List<String>>>();
  }

  static dynamic _parseWorksheetXml(
    String xml,
    List<String> sharedStrings,
    String lt,
    String gt,
  ) {
    final List<dynamic> rows = [];
    final rowOpen = '${lt}row';
    final rowClose = '$lt/row$gt';
    final cellOpen = '${lt}c';
    final cellClose = '$lt/c$gt';
    final vOpen = '$lt' 'v$gt';
    final vClose = '$lt/v$gt';

    int pos = 0;
    int rowGuard = 0;
    int emptyStreak = 0;

    while (rowGuard++ < 150000) {
      final rStart = xml.indexOf(rowOpen, pos);
      if (rStart == -1) break;
      final rTagEnd = xml.indexOf(gt, rStart);
      if (rTagEnd == -1) break;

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
        if (emptyStreak > 100) break;
        continue;
      }

      emptyStreak = 0;
      final rowList = List<String>.filled(maxCol + 1, '');
      rowCells.forEach((k, v) => rowList[k] = v);
      rows.add(rowList);
    }

    return rows.cast<List<String>>();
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
  static ParsedBelumTuntasTable? tryExtractBelumTuntasTable(dynamic sheetsMap) {
    try {
      return extractBelumTuntasTable(sheetsMap);
    } catch (_) {
      return null;
    }
  }

  static ParsedBelumTuntasTable extractBelumTuntasTable(dynamic sheetsMap) {
    final map = sheetsMap as Map<String, dynamic>;
    final extraPhones = <String, List<String>>{};

    for (final entry in map.entries) {
      final rows = entry.value as List<List<String>>;
      if (rows.length < 2) continue;
      final headLower = rows.first.map((e) => e.toLowerCase().trim()).toList();
      final idxNo = headLower.indexWhere((h) =>
          h != 'tipe pengirim' &&
          (h.contains('pengirim') ||
              h.contains('nomor') ||
              h == 'hp' ||
              h == 'no hp'));
      final idxKd = headLower.indexWhere(
          (h) => h.contains('kode') || h == 'id' || h.contains('id rs'));
      if (idxNo >= 0 && idxKd >= 0) {
        for (final r in rows.skip(1)) {
          if (idxKd >= r.length || idxNo >= r.length) continue;
          final k = r[idxKd].trim().toUpperCase();
          final p = normalizePhone(r[idxNo]);
          if (k.isNotEmpty && p.startsWith('0') && p.length >= 8) {
            extraPhones.putIfAbsent(k, () => []);
            if (!extraPhones[k]!.contains(p)) extraPhones[k]!.add(p);
          }
        }
      }
    }

    for (final entry in map.entries) {
      final sheetName = entry.key;
      final rows = entry.value as List<List<String>>;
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
      final List<dynamic> dataRows = [];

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
          rows: dataRows.cast<List<String>>(),
          extraPhoneMap: extraPhones,
        );
      }
    }

    throw Exception(
      'Tabel "BELUM TUNTAS" tidak ditemukan di sheet mana pun (${map.keys.join(", ")}).',
    );
  }
}

// ============================================================================
// EXPORTER BACKUP .XLSX UNTUK TABEL BELUM TUNTAS
// ============================================================================
class BelumTuntasExcelExporter {
  static Uint8List buildBackupXlsx({
    required List<BelumTuntasItem> items,
    List<String>? headers,
  }) {
    final lt = String.fromCharCode(60);
    final gt = String.fromCharCode(62);

    final cols = (headers != null && headers.isNotEmpty)
        ? headers
        : (items.isNotEmpty && items.first.rawHeaders.isNotEmpty)
            ? items.first.rawHeaders
            : <String>[
                'ID',
                'Nama Toko',
                'Upline',
                'Penjab',
                'Jadwal',
                'Keterangan',
                'Aktivitas',
                'Saldo',
                'Tagihan',
                'No HP',
              ];

    final List<dynamic> allRows = [
      <String>['BELUM TUNTAS'],
      cols,
    ];

    for (final item in items) {
      if (item.rawValues.isNotEmpty && item.rawValues.length >= cols.length) {
        allRows.add(item.rawValues);
      } else {
        allRows.add(<String>[
          item.kode,
          item.nama,
          item.kodeUpline,
          item.namaPemilik,
          item.jadwal,
          item.keterangan,
          item.tglAktivitas,
          item.saldo.toString(),
          item.tagihan.toString(),
          item.phones.join(', '),
        ]);
      }
    }

    final sheetBuf = StringBuffer();
    sheetBuf
        .write('$lt?xml version="1.0" encoding="UTF-8" standalone="yes"?$gt');
    sheetBuf.write(
        '${lt}worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"$gt');
    sheetBuf.write('${lt}sheetData$gt');

    for (int r = 0; r < allRows.length; r++) {
      final rowNum = r + 1;
      sheetBuf.write('${lt}row r="$rowNum"$gt');
      final row = allRows[r] as List<String>;
      for (int c = 0; c < row.length; c++) {
        final colRef = '${_colIndexToLetters(c)}$rowNum';
        final rawVal = row[c];
        final asNum = num.tryParse(rawVal);
        if (asNum != null &&
            !rawVal.startsWith('0') &&
            rawVal.trim().isNotEmpty) {
          sheetBuf
              .write('${lt}c r="$colRef"$gt${lt}v$gt$rawVal$lt/v$gt$lt/c$gt');
        } else {
          final escaped = _escapeXml(rawVal);
          sheetBuf.write(
              '${lt}c r="$colRef" t="inlineStr"$gt${lt}is$gt${lt}t$gt$escaped$lt/t$gt$lt/is$gt$lt/c$gt');
        }
      }
      sheetBuf.write('$lt/row$gt');
    }
    sheetBuf.write('$lt/sheetData$gt$lt/worksheet$gt');

    final contentTypes =
        '$lt?xml version="1.0" encoding="UTF-8" standalone="yes"?$gt'
        '${lt}Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"$gt'
        '${lt}Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/$gt'
        '${lt}Default Extension="xml" ContentType="application/xml"/$gt'
        '${lt}Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/$gt'
        '${lt}Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/$gt'
        '$lt/Types$gt';

    final rootRels =
        '$lt?xml version="1.0" encoding="UTF-8" standalone="yes"?$gt'
        '${lt}Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"$gt'
        '${lt}Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/$gt'
        '$lt/Relationships$gt';

    final workbookXml =
        '$lt?xml version="1.0" encoding="UTF-8" standalone="yes"?$gt'
        '${lt}workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"$gt'
        '${lt}sheets$gt${lt}sheet name="BELUM TUNTAS" sheetId="1" r:id="rId1"/$gt$lt/sheets$gt'
        '$lt/workbook$gt';

    final wbRels =
        '$lt?xml version="1.0" encoding="UTF-8" standalone="yes"?$gt'
        '${lt}Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"$gt'
        '${lt}Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/$gt'
        '$lt/Relationships$gt';

    final archive = Archive();
    _addUtf8File(archive, '[Content_Types].xml', contentTypes);
    _addUtf8File(archive, '_rels/.rels', rootRels);
    _addUtf8File(archive, 'xl/workbook.xml', workbookXml);
    _addUtf8File(archive, 'xl/_rels/workbook.xml.rels', wbRels);
    _addUtf8File(archive, 'xl/worksheets/sheet1.xml', sheetBuf.toString());

    final encoded = ZipEncoder().encode(archive);
    return Uint8List.fromList(encoded ?? <int>[]);
  }

  static void _addUtf8File(Archive archive, String path, String content) {
    final bytes = utf8.encode(content);
    archive.addFile(ArchiveFile(path, bytes.length, bytes));
  }

  static String _colIndexToLetters(int index) {
    var n = index + 1;
    var s = '';
    while (n > 0) {
      final rem = (n - 1) % 26;
      s = String.fromCharCode(65 + rem) + s;
      n = (n - 1) ~/ 26;
    }
    return s;
  }

  static String _escapeXml(String s) {
    return s
        .replaceAll('&', '&amp;')
        .replaceAll(String.fromCharCode(60), '&lt;')
        .replaceAll(String.fromCharCode(62), '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }
}

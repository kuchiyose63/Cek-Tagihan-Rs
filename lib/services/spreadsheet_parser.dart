import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import '../models/billing_models.dart';

class SpreadsheetParser {
  // ==========================================================================
  // UNDUH FILE .XLSX DARI ONEDRIVE (PAKSA IPv4 + PARALEL + TIMEOUT 15 DETIK)
  // ==========================================================================
  static Future<Uint8List> downloadExcelFromOneDrive(String shareUrl) async {
    final cleanUrl = shareUrl.trim();
    if (cleanUrl.isEmpty) {
      throw Exception(
          'Link OneDrive masih kosong. Silakan atur link terlebih dahulu.');
    }

    final uri = Uri.tryParse(cleanUrl);
    if (uri == null || (!uri.isScheme('http') && !uri.isScheme('https'))) {
      throw Exception('Format URL OneDrive tidak valid.');
    }

    try {
      return await _downloadExcelInternal(cleanUrl, uri)
          .timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw Exception(
        'Koneksi ke OneDrive habis waktu (15 detik) pada jaringan saat ini.\n\n'
        'Tips: Pastikan link OneDrive berizin "Siapa saja yang memiliki link dapat melihat", atau unduh file lewat browser lalu pakai "Impor Data Sekaligus".',
      );
    }
  }

  static Future<Uint8List> _downloadExcelInternal(
    String cleanUrl,
    Uri initialUri,
  ) async {
    final candidateUrls = <String>{};

    // 1. Endpoint Shares API v1.0 dari link awal
    final base64Raw =
        base64Url.encode(utf8.encode(cleanUrl)).replaceAll('=', '');
    candidateUrls.add(
      'https://api.onedrive.com/v1.0/shares/u!$base64Raw/root/content',
    );
    for (final u in _buildDirectDownloadCandidates(initialUri)) {
      candidateUrls.add(u.toString());
    }

    // 2. Jika link pendek (1drv.ms), ikuti redirect cepat (maks 4 detik) untuk dapat URL penuh
    if (initialUri.host.toLowerCase().contains('1drv.ms')) {
      final resolved = await _resolveRedirectUri(initialUri);
      if (resolved != null && resolved.toString() != initialUri.toString()) {
        final resolvedB64 = base64Url
            .encode(utf8.encode(resolved.toString()))
            .replaceAll('=', '');
        candidateUrls.add(
          'https://api.onedrive.com/v1.0/shares/u!$resolvedB64/root/content',
        );
        for (final u in _buildDirectDownloadCandidates(resolved)) {
          candidateUrls.add(u.toString());
        }
      }
    }

    // 3. Jalankan semua kandidat URL secara PARALEL — ambil yang paling cepat berhasil
    final completer = Completer<Uint8List>();
    final errors = <String>[];
    int pending = candidateUrls.length;

    for (final urlStr in candidateUrls) {
      _tryDownloadSingleCandidate(Uri.parse(urlStr)).then((bytes) {
        if (!completer.isCompleted) {
          completer.complete(bytes);
        }
      }).catchError((Object err) {
        errors.add(err.toString().replaceFirst('Exception: ', ''));
        pending--;
        if (pending <= 0 && !completer.isCompleted) {
          final detail = errors.isNotEmpty
              ? errors.first
              : 'Server OneDrive tidak mengembalikan file Excel.';
          completer.completeError(
            Exception(
              'Gagal mengunduh file Excel dari OneDrive.\n\nPenyebab: $detail',
            ),
          );
        }
      });
    }

    return completer.future;
  }

  static Future<Uint8List> _tryDownloadSingleCandidate(Uri targetUri) async {
    final bytes = await _fetchBytesIpv4(targetUri);
    if (_isZipXlsxBytes(bytes)) {
      return bytes;
    }
    final snippet = utf8
        .decode(bytes.take(300).toList(), allowMalformed: true)
        .toLowerCase();
    if (snippet.contains('<html') || snippet.contains('<!doctype')) {
      throw Exception(
        'OneDrive mengembalikan halaman web/login, bukan file .xlsx. Pastikan izin berbagi diset ke publik (Anyone with the link).',
      );
    }
    throw Exception('Respons OneDrive bukan format Excel .xlsx yang valid.');
  }

  static HttpClient _createIpv4HttpClient() {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 7)
      ..idleTimeout = const Duration(seconds: 5)
      ..autoUncompress = true;

    // Paksa resolusi DNS ke IPv4 agar tidak macet di rute IPv6 jaringan 4G+
    client.connectionFactory =
        (Uri uri, String? proxyHost, int? proxyPort) async {
      try {
        final addresses = await InternetAddress.lookup(
          uri.host,
          type: InternetAddressType.IPv4,
        ).timeout(const Duration(seconds: 3));
        if (addresses.isNotEmpty) {
          return Socket.startConnect(addresses.first, uri.port);
        }
      } catch (_) {}
      return Socket.startConnect(uri.host, uri.port);
    };

    return client;
  }

  static List<Uri> _buildDirectDownloadCandidates(Uri uri) {
    final results = <Uri>[];
    final host = uri.host.toLowerCase();
    final str = uri.toString();

    if (host.contains('sharepoint.com')) {
      final segments = List<String>.from(uri.pathSegments);
      if (segments.length >= 5 &&
          segments[0].startsWith(':') &&
          segments[2] == 'personal') {
        final personalUser = segments[3];
        final shareToken = segments[4];
        results.add(
          Uri.https(
            uri.host,
            '/personal/$personalUser/_layouts/15/download.aspx',
            {'share': shareToken},
          ),
        );
      }
      final qp = Map<String, String>.from(uri.queryParameters);
      qp['download'] = '1';
      results.add(uri.replace(queryParameters: qp));
    } else if (host.contains('onedrive.live.com')) {
      if (str.contains('redir?')) {
        results.add(Uri.parse(str.replaceFirst('redir?', 'download?')));
      }
      if (str.contains('view.aspx?')) {
        results.add(Uri.parse(str.replaceFirst('view.aspx?', 'download.aspx?')));
      }
      if (str.contains('edit.aspx?')) {
        results.add(Uri.parse(str.replaceFirst('edit.aspx?', 'download.aspx?')));
      }
      final qp = Map<String, String>.from(uri.queryParameters);
      qp['download'] = '1';
      results.add(uri.replace(queryParameters: qp));
    } else {
      final qp = Map<String, String>.from(uri.queryParameters);
      qp['download'] = '1';
      results.add(uri.replace(queryParameters: qp));
    }

    return results;
  }

  static Future<Uri?> _resolveRedirectUri(Uri startUri) async {
    final client = _createIpv4HttpClient();
    try {
      var current = startUri;
      for (int hop = 0; hop < 5; hop++) {
        final req =
            await client.getUrl(current).timeout(const Duration(seconds: 4));
        req.followRedirects = false;
        req.headers.set(
          HttpHeaders.userAgentHeader,
          'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/126.0 Mobile Safari/537.36',
        );
        final res = await req.close().timeout(const Duration(seconds: 4));
        await res.drain<void>().timeout(const Duration(seconds: 2));

        if (res.isRedirect ||
            res.statusCode == 301 ||
            res.statusCode == 302 ||
            res.statusCode == 303 ||
            res.statusCode == 307 ||
            res.statusCode == 308) {
          final loc = res.headers.value(HttpHeaders.locationHeader);
          if (loc == null || loc.isEmpty) break;
          current = current.resolve(loc);
        } else {
          break;
        }
      }
      return current;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static Future<Uint8List> _fetchBytesIpv4(Uri startUri) async {
    final client = _createIpv4HttpClient();
    try {
      var current = startUri;
      final cookies = <Cookie>[];

      for (int hop = 0; hop < 7; hop++) {
        final req =
            await client.getUrl(current).timeout(const Duration(seconds: 8));
        req.followRedirects = false;
        req.headers.set(
          HttpHeaders.userAgentHeader,
          'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/126.0 Mobile Safari/537.36',
        );
        req.headers.set(HttpHeaders.acceptHeader, '*/*');
        if (cookies.isNotEmpty) {
          req.cookies.addAll(cookies);
        }

        final res = await req.close().timeout(const Duration(seconds: 8));
        cookies.addAll(res.cookies);

        if (res.isRedirect ||
            res.statusCode == 301 ||
            res.statusCode == 302 ||
            res.statusCode == 303 ||
            res.statusCode == 307 ||
            res.statusCode == 308) {
          await res.drain<void>().timeout(const Duration(seconds: 3));
          final loc = res.headers.value(HttpHeaders.locationHeader);
          if (loc == null || loc.isEmpty) {
            throw Exception('Redirect OneDrive kosong.');
          }
          current = current.resolve(loc);
          continue;
        }

        if (res.statusCode < 200 || res.statusCode >= 300) {
          await res.drain<void>().timeout(const Duration(seconds: 3));
          throw Exception('HTTP ${res.statusCode} dari server OneDrive.');
        }

        final builder = BytesBuilder(copy: false);
        await for (final chunk in res.timeout(const Duration(seconds: 10))) {
          builder.add(chunk);
          if (builder.length > 35 * 1024 * 1024) {
            throw Exception('Ukuran file melebihi 35 MB.');
          }
        }
        return builder.takeBytes();
      }
      throw Exception('Terlalu banyak pengalihan (redirect) pada OneDrive.');
    } finally {
      client.close(force: true);
    }
  }

  static bool _isZipXlsxBytes(Uint8List bytes) {
    return bytes.length >= 4 &&
        bytes[0] == 0x50 &&
        bytes[1] == 0x4B &&
        (bytes[2] == 0x03 || bytes[2] == 0x05 || bytes[2] == 0x07);
  }

  // ==========================================================================
  // PARSER SPREADSHEET (.XLSX ZIP/XML & .CSV)
  // ==========================================================================
  static Map<String, List<List<String>>> parseSpreadsheetBytes(
    Uint8List bytes,
    String fileName,
  ) {
    if (_isZipXlsxBytes(bytes)) {
      return _parseXlsxArchive(bytes);
    }
    if (fileName.toLowerCase().endsWith('.xls')) {
      throw Exception(
        'Format .xls lama (97-2003) tidak didukung langsung. Simpan ulang file sebagai .xlsx atau .csv.',
      );
    }
    return _parseCsvBytes(bytes, fileName);
  }

  static Map<String, List<List<String>>> _parseCsvBytes(
    Uint8List bytes,
    String fileName,
  ) {
    final text = utf8.decode(bytes, allowMalformed: true);
    final lines = const LineSplitter().convert(text);
    if (lines.isEmpty) return {};

    final firstLine = lines.first;
    final delimiter = ';'.allMatches(firstLine).length >
            ','.allMatches(firstLine).length
        ? ';'
        : ',';

    final rows = <List<String>>[];
    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      rows.add(_splitCsvLine(line, delimiter));
    }
    final sheetName = fileName.replaceAll(RegExp(r'\.[^.]+$'), '');
    return {sheetName.isEmpty ? 'Sheet1' : sheetName: rows};
  }

  static List<String> _splitCsvLine(String line, String delimiter) {
    final result = <String>[];
    final buf = StringBuffer();
    bool inQuotes = false;
    for (int i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
          buf.write('"');
          i++;
        } else {
          inQuotes = !inQuotes;
        }
      } else if (ch == delimiter && !inQuotes) {
        result.add(buf.toString().trim());
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    result.add(buf.toString().trim());
    return result;
  }

  static Map<String, List<List<String>>> _parseXlsxArchive(Uint8List bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final fileMap = <String, ArchiveFile>{};
    for (final f in archive) {
      if (f.isFile) {
        fileMap[f.name] = f;
      }
    }

    // 1. Baca sharedStrings.xml jika ada
    final sharedStrings = <String>[];
    final ssFile = fileMap['xl/sharedStrings.xml'];
    if (ssFile != null) {
      final ssXml =
          utf8.decode(ssFile.content as List<int>, allowMalformed: true);
      final siRegex = RegExp(r'<si\b[^>]*>(.*?)</si>', dotAll: true);
      final tRegex = RegExp(r'<t\b[^>]*>(.*?)</t>', dotAll: true);
      for (final siMatch in siRegex.allMatches(ssXml)) {
        final siBody = siMatch.group(1) ?? '';
        final sb = StringBuffer();
        for (final tMatch in tRegex.allMatches(siBody)) {
          sb.write(_decodeXmlEntities(tMatch.group(1) ?? ''));
        }
        sharedStrings.add(sb.toString());
      }
    }

    // 2. Petakan nama sheet dari workbook.xml & workbook.xml.rels
    final relTargets = <String, String>{};
    final relsFile = fileMap['xl/_rels/workbook.xml.rels'];
    if (relsFile != null) {
      final relsXml =
          utf8.decode(relsFile.content as List<int>, allowMalformed: true);
      final relRegex = RegExp(r'<Relationship\b([^>]+)/?>');
      for (final m in relRegex.allMatches(relsXml)) {
        final attrs = m.group(1) ?? '';
        final id = _extractAttr(attrs, 'Id');
        var target = _extractAttr(attrs, 'Target');
        if (id != null && target != null) {
          if (target.startsWith('/')) {
            target = target.substring(1);
          } else if (!target.startsWith('xl/')) {
            target = 'xl/$target';
          }
          relTargets[id] = target;
        }
      }
    }

    final sheetEntries = <MapEntry<String, String>>[];
    final wbFile = fileMap['xl/workbook.xml'];
    if (wbFile != null) {
      final wbXml =
          utf8.decode(wbFile.content as List<int>, allowMalformed: true);
      final sheetRegex = RegExp(r'<sheet\b([^>]+)/?>');
      for (final m in sheetRegex.allMatches(wbXml)) {
        final attrs = m.group(1) ?? '';
        final rawName = _extractAttr(attrs, 'name') ?? 'Sheet';
        final name = _decodeXmlEntities(rawName);
        final rId = _extractAttr(attrs, 'r:id') ?? _extractAttr(attrs, 'id');
        if (rId != null && relTargets.containsKey(rId)) {
          sheetEntries.add(MapEntry(name, relTargets[rId]!));
        }
      }
    }

    if (sheetEntries.isEmpty) {
      final wsKeys = fileMap.keys
          .where((k) =>
              k.startsWith('xl/worksheets/sheet') && k.endsWith('.xml'))
          .toList()
        ..sort();
      for (int i = 0; i < wsKeys.length; i++) {
        sheetEntries.add(MapEntry('Sheet${i + 1}', wsKeys[i]));
      }
    }

    // 3. Parse tiap worksheet XML
    final result = <String, List<List<String>>>{};
    for (final entry in sheetEntries) {
      final wsFile = fileMap[entry.value];
      if (wsFile == null) continue;
      final wsXml =
          utf8.decode(wsFile.content as List<int>, allowMalformed: true);
      result[entry.key] = _parseWorksheetXml(wsXml, sharedStrings);
    }

    return result;
  }

  static List<List<String>> _parseWorksheetXml(
    String xml,
    List<String> sharedStrings,
  ) {
    final rows = <List<String>>[];
    final rowRegex = RegExp(r'<row\b[^>]*>(.*?)</row>', dotAll: true);
    final cellRegex = RegExp(
      r'<c\b([^/>]*)(?:>(.*?)</c>|/>)',
      dotAll: true,
    );
    final vRegex = RegExp(r'<v\b[^>]*>(.*?)</v>', dotAll: true);
    final tRegex = RegExp(r'<t\b[^>]*>(.*?)</t>', dotAll: true);

    for (final rowMatch in rowRegex.allMatches(xml)) {
      final rowBody = rowMatch.group(1) ?? '';
      final rowCells = <String>[];
      int fallbackCol = 0;

      for (final cellMatch in cellRegex.allMatches(rowBody)) {
        final attrs = cellMatch.group(1) ?? '';
        final cellBody = cellMatch.group(2) ?? '';
        final ref = _extractAttr(attrs, 'r');
        final colIdx = ref != null ? _colRefToIndex(ref) : fallbackCol;
        fallbackCol = colIdx + 1;

        while (rowCells.length <= colIdx) {
          rowCells.add('');
        }

        final cellType = _extractAttr(attrs, 't') ?? '';
        String val = '';

        if (cellType == 'inlineStr') {
          final sb = StringBuffer();
          for (final tm in tRegex.allMatches(cellBody)) {
            sb.write(_decodeXmlEntities(tm.group(1) ?? ''));
          }
          val = sb.toString();
        } else {
          final vm = vRegex.firstMatch(cellBody);
          final rawV = vm != null ? (vm.group(1) ?? '').trim() : '';
          if (cellType == 's') {
            final idx = int.tryParse(rawV);
            if (idx != null && idx >= 0 && idx < sharedStrings.length) {
              val = sharedStrings[idx];
            }
          } else if (cellType == 'str' || cellType == 'e') {
            val = _decodeXmlEntities(rawV);
          } else if (cellType == 'b') {
            val = rawV == '1' ? 'TRUE' : 'FALSE';
          } else {
            val = _decodeXmlEntities(rawV);
          }
        }

        rowCells[colIdx] = val.trim();
      }

      if (rowCells.any((c) => c.isNotEmpty)) {
        rows.add(rowCells);
      }
    }

    return rows;
  }

  static String? _extractAttr(String attrs, String name) {
    final m = RegExp('\\b$name="([^"]*)"').firstMatch(attrs);
    return m?.group(1);
  }

  static int _colRefToIndex(String cellRef) {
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
    return col > 0 ? col - 1 : 0;
  }

  static String _decodeXmlEntities(String input) {
    if (!input.contains('&')) return input;
    return input
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
          final code = int.tryParse(m.group(1)!, radix: 16);
          return code != null ? String.fromCharCode(code) : m.group(0)!;
        })
        .replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
          final code = int.tryParse(m.group(1)!);
          return code != null ? String.fromCharCode(code) : m.group(0)!;
        });
  }

  // ==========================================================================
  // EKSTRAK TABEL "BELUM TUNTAS" DARI WORKBOOK
  // ==========================================================================
  static ParsedBelumTuntasTable extractBelumTuntasTable(dynamic sheetsMap) {
    final parsed = tryExtractBelumTuntasTable(sheetsMap);
    if (parsed == null) {
      final map = sheetsMap as Map<String, dynamic>;
      throw Exception(
        'Tabel dengan judul/sheet "BELUM TUNTAS" tidak ditemukan.\n'
        'Sheet tersedia: ${map.keys.join(", ")}',
      );
    }
    return parsed;
  }

  static ParsedBelumTuntasTable? tryExtractBelumTuntasTable(dynamic sheetsMap) {
    final map = sheetsMap as Map<String, dynamic>;
    if (map.isEmpty) return null;

    // Kumpulkan nomor HP dari sheet Pengirim jika ikut ada di workbook yang sama
    final extraPhones = <String, List<String>>{};
    for (final entry in map.entries) {
      if (entry.key.toUpperCase().contains('PENGIRIM')) {
        final rows = entry.value as List<List<String>>;
        for (final row in rows.skip(1)) {
          String? kode;
          String? phone;
          for (final cell in row) {
            final up = cell.trim().toUpperCase();
            if (kode == null && RegExp(r'^[A-Z]{2,6}\d{2,8}$').hasMatch(up)) {
              kode = up;
            }
            final norm = normalizePhone(cell);
            if (phone == null && norm.startsWith('0') && norm.length >= 8) {
              phone = norm;
            }
          }
          if (kode != null && phone != null) {
            extraPhones.putIfAbsent(kode, () => []);
            if (!extraPhones[kode]!.contains(phone)) {
              extraPhones[kode]!.add(phone);
            }
          }
        }
      }
    }

    // Cari marker "BELUM TUNTAS" di dalam sheet
    for (final entry in map.entries) {
      final sheetName = entry.key;
      final rows = entry.value as List<List<String>>;
      if (rows.isEmpty) continue;

      int markerRow = -1;
      int startCol = 0;

      for (int r = 0; r < rows.length; r++) {
        for (int c = 0; c < rows[r].length; c++) {
          final cellUp = rows[r][c].toUpperCase().trim();
          if (cellUp.contains('BELUM TUNTAS')) {
            markerRow = r;
            startCol = c;
            break;
          }
        }
        if (markerRow >= 0) break;
      }

      if (markerRow == -1 && sheetName.toUpperCase().contains('BELUM TUNTAS')) {
        markerRow = -1;
        startCol = 0;
      } else if (markerRow == -1) {
        continue;
      }

      // Cari baris header setelah markerRow
      int headerRowIdx = -1;
      for (int r = markerRow + 1; r < rows.length && r <= markerRow + 8; r++) {
        final slice = rows[r].skip(startCol).toList();
        final joined = slice.join(' ').toLowerCase();
        if (joined.contains('kode') ||
            joined.contains('id') ||
            joined.contains('nama') ||
            joined.contains('saldo') ||
            joined.contains('tagihan')) {
          headerRowIdx = r;
          break;
        }
      }

      if (headerRowIdx == -1) continue;

      final rawHeaders = rows[headerRowIdx].skip(startCol).toList();
      while (rawHeaders.isNotEmpty && rawHeaders.last.trim().isEmpty) {
        rawHeaders.removeLast();
      }
      if (rawHeaders.isEmpty) continue;

      final dataRows = <List<String>>[];
      int emptyStreak = 0;

      for (int r = headerRowIdx + 1; r < rows.length; r++) {
        final slice = rows[r]
            .skip(startCol)
            .take(rawHeaders.length)
            .map((e) => e.trim())
            .toList();
        while (slice.length < rawHeaders.length) {
          slice.add('');
        }

        final nonEmpty = slice.where((c) => c.isNotEmpty).length;
        if (nonEmpty == 0) {
          emptyStreak++;
          if (emptyStreak >= 2 && dataRows.isNotEmpty) break;
          continue;
        }
        emptyStreak = 0;

        final joinedUpper = slice.join(' ').toUpperCase();
        if (joinedUpper.startsWith('TOTAL') ||
            joinedUpper.contains('SUDAH LUNAS') ||
            joinedUpper.contains('SELESAI')) {
          break;
        }

        dataRows.add(slice);
      }

      return ParsedBelumTuntasTable(
        headers: rawHeaders,
        rows: dataRows,
        sourceSheet: sheetName,
        extraPhoneMap: extraPhones,
      );
    }

    return null;
  }

  // ==========================================================================
  // HELPER KONVERSI ANGKA, TANGGAL, TELEPON, BOOLEAN
  // ==========================================================================
  static bool isTruthy(String val) {
    final v = val.trim().toUpperCase();
    return v == '1' ||
        v == 'TRUE' ||
        v == 'YA' ||
        v == 'YES' ||
        v == 'Y' ||
        v == 'AKTIF' ||
        v == 'SUSPEND';
  }

  static int parseOtomaxNumber(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return 0;
    bool isNeg = false;
    if (s.startsWith('(') && s.endsWith(')')) {
      isNeg = true;
      s = s.substring(1, s.length - 1);
    }
    if (s.contains('-')) {
      isNeg = true;
    }
    s = s.replaceAll(RegExp(r'rp', caseSensitive: false), '').trim();

    if (RegExp(r'^-?\d+\.\d{1,2}$').hasMatch(s)) {
      final d = double.tryParse(s);
      if (d != null) return d.round();
    }

    final digitsOnly = s.replaceAll(RegExp(r'[^0-9]'), '');
    if (digitsOnly.isEmpty) return 0;
    final val = int.tryParse(digitsOnly) ?? 0;
    return isNeg ? -val : val;
  }

  static DateTime? parseOtomaxDate(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;

    final serial = double.tryParse(s);
    if (serial != null && serial > 30000 && serial < 70000) {
      final days = serial.floor();
      final fraction = serial - days;
      final base = DateTime(1899, 12, 30).add(Duration(days: days));
      final seconds = (fraction * 86400).round();
      return base.add(Duration(seconds: seconds));
    }

    final m = RegExp(
      r'(\d{1,2})[/\-](\d{1,2})[/\-](\d{2,4})(?:\s+(\d{1,2})[:.](\d{1,2}))?',
    ).firstMatch(s);
    if (m != null) {
      final d = int.parse(m.group(1)!);
      final mo = int.parse(m.group(2)!);
      var y = int.parse(m.group(3)!);
      if (y < 100) y += 2000;
      final h = m.group(4) != null ? int.parse(m.group(4)!) : 0;
      final min = m.group(5) != null ? int.parse(m.group(5)!) : 0;
      if (mo >= 1 && mo <= 12 && d >= 1 && d <= 31) {
        return DateTime(y, mo, d, h, min);
      }
    }

    return DateTime.tryParse(s);
  }

  static String formatDisplayDate(String raw, DateTime? dt) {
    if (dt == null) return raw.trim();
    final d = dt.day.toString().padLeft(2, '0');
    final m = dt.month.toString().padLeft(2, '0');
    if (dt.hour == 0 && dt.minute == 0) {
      return '$d/$m/${dt.year}';
    }
    final h = dt.hour.toString().padLeft(2, '0');
    final min = dt.minute.toString().padLeft(2, '0');
    return '$d/$m/${dt.year} $h.$min';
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
}

// ============================================================================
// EKSPOR BACKUP TABEL BELUM TUNTAS KE FILE .XLSX VALID
// ============================================================================
class BelumTuntasExcelExporter {
  static Uint8List buildBackupXlsx({
    required List<String> headers,
    required List<BelumTuntasItem> items,
  }) {
    final effectiveHeaders = headers.isNotEmpty
        ? headers
        : <String>[
            'Kode',
            'Nama',
            'Upline',
            'Penjab',
            'Jadwal',
            'Keterangan',
            'Aktivitas',
            'Saldo',
            'Tagihan',
            'No HP',
          ];

    final allRows = <List<String>>[
      ['TABEL BELUM TUNTAS'],
      effectiveHeaders,
    ];

    for (final item in items) {
      if (item.rawValues.isNotEmpty) {
        allRows.add(item.rawValues);
      } else {
        allRows.add([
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

    final sheetXml = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
      ..writeln(
          '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">')
      ..writeln('<sheetData>');

    for (int r = 0; r < allRows.length; r++) {
      final rowNum = r + 1;
      sheetXml.writeln('<row r="$rowNum">');
      final row = allRows[r];
      for (int c = 0; c < row.length; c++) {
        final cellRef = '${_indexToColRef(c)}$rowNum';
        final escaped = _escapeXml(row[c]);
        sheetXml.writeln(
          '<c r="$cellRef" t="inlineStr"><is><t>$escaped</t></is></c>',
        );
      }
      sheetXml.writeln('</row>');
    }

    sheetXml.writeln('</sheetData></worksheet>');

    const contentTypes = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
  <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
</Types>''';

    const rootRels = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
</Relationships>''';

    const workbookXml = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
  <sheets>
    <sheet name="Belum Tuntas" sheetId="1" r:id="rId1"/>
  </sheets>
</workbook>''';

    const workbookRels = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
</Relationships>''';

    final archive = Archive();
    _addXmlFile(archive, '[Content_Types].xml', contentTypes);
    _addXmlFile(archive, '_rels/.rels', rootRels);
    _addXmlFile(archive, 'xl/workbook.xml', workbookXml);
    _addXmlFile(archive, 'xl/_rels/workbook.xml.rels', workbookRels);
    _addXmlFile(archive, 'xl/worksheets/sheet1.xml', sheetXml.toString());

    final encoded = ZipEncoder().encode(archive);
    return Uint8List.fromList(encoded ?? const []);
  }

  static void _addXmlFile(Archive archive, String path, String content) {
    final data = utf8.encode(content);
    archive.addFile(ArchiveFile(path, data.length, data));
  }

  static String _indexToColRef(int index) {
    int n = index + 1;
    final sb = StringBuffer();
    while (n > 0) {
      final rem = (n - 1) % 26;
      sb.writeCharCode(65 + rem);
      n = (n - 1) ~/ 26;
    }
    return sb.toString().split('').reversed.join();
  }

  static String _escapeXml(String s) {
    return s
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }
}
